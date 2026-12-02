import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 选区右侧悬浮三联快捷圆钮（停留在当前页面实时调节圆角比例、发光边滚动强度与整窗对齐）
final class OverlaySidePillsView: NSView {
    enum PillAction {
        case cycleCorner(optionHeld: Bool)
        case toggleGlow(optionHeld: Bool)
        case snapWindow(optionHeld: Bool)
    }

    var onAction: ((PillAction) -> Void)?
    var onScrollAdjust: ((Int, CGFloat) -> Void)?
    var hasCorner: Bool = false { didSet { needsDisplay = true } }
    var hasGlow: Bool = false { didSet { needsDisplay = true } }
    private var hoveredIdx: Int?

    override var isFlipped: Bool { true }
    static let pillSize: CGFloat = 30
    static let gap: CGFloat = 8
    static let viewSize = NSSize(width: 32, height: 30 * 3 + 8 * 2)

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.viewSize))
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 1.0).cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: 2)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    private func rectForSlot(_ idx: Int) -> CGRect {
        CGRect(x: 1, y: CGFloat(idx) * (Self.pillSize + Self.gap), width: Self.pillSize, height: Self.pillSize)
    }

    override var isHidden: Bool {
        didSet { if isHidden { clearHover() } }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    func updateHover(atLocalPoint p: CGPoint) {
        let hit = (0..<3).first(where: { rectForSlot($0).contains(p) })
        if hit != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if hit != hoveredIdx {
            hoveredIdx = hit
            needsDisplay = true
        }
        let tip: String?
        switch hit {
        case 0: tip = L("调节圆角比例（B · 滚轮微调 · ⌥+点击归零）")
        case 1: tip = L("调节发光边强度（G · 滚轮调节 · ⌥+点击关闭）")
        case 2: tip = L("对齐底层应用窗口（⌥+点击导出独立透明阴影窗口）")
        default: tip = nil
        }
        if let h = hit, let tip {
            FloatingTooltipHUD.show(tip, anchorRectInView: rectForSlot(h), of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    func clearHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredIdx != nil { hoveredIdx = nil; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover() }
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let idx = (0..<2).first(where: { rectForSlot($0).contains(p) }) else { return }
        let delta = event.hasPreciseScrollingDeltas ? (-event.scrollingDeltaY * 0.004) : (event.scrollingDeltaY > 0 ? 0.05 : -0.05)
        guard abs(delta) > 0.0005 else { return }
        onScrollAdjust?(idx, delta)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let idx = (0..<3).first(where: { rectForSlot($0).contains(p) }) else { return }
        switch idx {
        case 0: onAction?(.cycleCorner(optionHeld: event.modifierFlags.contains(.option)))
        case 1: onAction?(.toggleGlow(optionHeld: event.modifierFlags.contains(.option)))
        case 2: onAction?(.snapWindow(optionHeld: event.modifierFlags.contains(.option)))
        default: break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let specs: [(String, Bool)] = [
            ("rectangle.roundedtop", hasCorner),
            ("sun.max", hasGlow),
            ("macwindow", false)
        ]
        for (i, (sym, active)) in specs.enumerated() {
            let r = rectForSlot(i)
            let hov = (hoveredIdx == i)
            ctx.saveGState()
            let fill = active
                ? MSnipUITheme.accent
                : (hov ? MSnipUITheme.subtleFill : MSnipUITheme.cardBg)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: r)
            let border = active ? MSnipUITheme.accent : MSnipUITheme.borderStrong
            ctx.setStrokeColor(border.cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: r.insetBy(dx: 0.5, dy: 0.5))
            ctx.restoreGState()
            ToolbarView.drawSymbol(sym, in: r, alpha: 0.96, tint: active ? .white : MSnipUITheme.inkPrimary)
        }
    }
}

/// 选区锁定后的静默扫码与对齐底层窗口
@MainActor
extension OverlayView {
    /// 选区锁定后静默探测二维码/条码，命中即弹出一键打开链接/复制码值提示（未命中零干扰）。
    /// 框整张海报这类大选区时码常在其中，因此仍扫到 1400pt；识字子进程闲置 25 秒后自动退出
    func scheduleSilentBarcodeScan(for rect: CGRect) {
        barcodeScanTask?.cancel()
        barcodeScanTask = nil
        guard !isRecordingMode, quickLaunchMode == .standard,
              rect.width >= 36, rect.height >= 36, rect.width <= 1400, rect.height <= 1400 else { return }
        let s = max(1.0, snapshot.scaleFactor)
        let pxRect = CGRect(
            x: max(0, round(rect.minX * s)),
            y: max(0, round(rect.minY * s)),
            width: max(1, round(rect.width * s)),
            height: max(1, round(rect.height * s))
        )
        guard let cropped = snapshot.cgImage.cropping(to: pxRect) else { return }
        barcodeScanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled, self.selection == rect, !self.isDraggingSelectionBox else { return }
            let codes = await VisionTextExtractor.detectBarcodesOffMain(cgImage: cropped)
            guard !Task.isCancelled, self.selection == rect, let first = codes.first else { return }
            Self.presentBarcodeToast(first)
        }
    }

    static func presentBarcodeToast(_ payload: String) {
        let lower = payload.lowercased()
        let isURL = (lower.hasPrefix("http://") || lower.hasPrefix("https://")), url = isURL ? URL(string: payload) : nil
        let preview = payload.count > 44 ? String(payload.prefix(44)) + "…" : payload
        if let url {
            ToastHUD.show(message: L("识别到二维码链接：%@", preview), actionTitle: L("打开链接 ›")) {
                ClipboardAndSave.copyText(payload)
                NSWorkspace.shared.open(url)
            }
        } else {
            ToastHUD.show(message: L("识别到二维码/条码：%@", preview), actionTitle: L("复制码值 ›")) {
                ClipboardAndSave.copyText(payload)
                ToastHUD.show(message: L("✓ 已复制二维码/条码内容"))
            }
        }
    }

    /// 将当前选区直接贴合到底层独立窗口边界，停留在截图页继续标注
    func snapSelectionToUnderlyingWindow() {
        let probe = selection.map { CGPoint(x: $0.midX, y: $0.midY) }
            ?? lastMousePoint
            ?? CGPoint(x: bounds.midX, y: bounds.midY)
        guard let hit = regionDetector.topWindow(at: probe, in: snapshot) else {
            ToastHUD.show(message: L("当前位置下方未检测到独立应用窗口"))
            return
        }
        deactivateInPlaceTranslate()
        selection = hit.localRect
        ToastHUD.show(message: L("已对齐窗口：%@（⌥+点击可直出透明阴影图）", hit.ownerName.isEmpty ? L("当前窗口") : hit.ownerName))
    }
}
