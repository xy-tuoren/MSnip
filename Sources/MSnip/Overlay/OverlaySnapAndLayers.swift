import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 覆盖层的悬停吸附、后台探测与手动切层过渡。
extension OverlayView {
    func refreshAutoSnapAtCurrentMouse() {
        guard let win = window else { return }
        let winPt = win.convertPoint(fromScreen: NSEvent.mouseLocation)
        let localPt = convert(winPt, from: nil)
        if bounds.contains(localPt) {
            lastMousePoint = localPt
            updateAutoSnap(at: localPt, immediate: true)
        }
    }

    /// 首帧、跨窗和系统栏立即出框。同一窗口内由落点精查提交切换，避免临时窗口框抢占高亮。
    func updateAutoSnap(at localPoint: CGPoint, previousPoint: CGPoint? = nil, immediate: Bool = false, fastWindowOnly: Bool? = nil) {
        guard selection == nil else { return }
        guard autoSnapEnabled else {
            if !autoSnap.stack.isEmpty || autoSnap.displayedRect != nil {
                autoSnap.clearTargets()
                syncGPUChromeLayers()
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let dist = previousPoint.map { hypot(localPoint.x - $0.x, localPoint.y - $0.y) } ?? 0
        if previousPoint != nil && !immediate {
            let dtMove = max(0.004, min(0.12, now - autoSnap.lastMoveUptime))
            let instSpeed = dist / CGFloat(dtMove)
            autoSnap.smoothedSpeed = (dtMove > 0.08) ? instSpeed : (autoSnap.smoothedSpeed * 0.65 + instSpeed * 0.35)
        } else {
            autoSnap.smoothedSpeed = 0
        }
        autoSnap.lastMoveUptime = now

        let isFastSweep = !immediate && (fastWindowOnly != true) && (autoSnap.smoothedSpeed > 950.0)
        let fast = regionDetector.fastMemoryHierarchy(at: localPoint, in: snapshot, windowOnly: fastWindowOnly == true, panelsOnly: isFastSweep)
        let crossedWindow: Bool = {
            switch (autoSnap.activeWindowRect, fast.winRect) {
            case (nil, nil): return false
            case (let a?, let b?): return !Self.isSameRegion(a, b, tol: 8)
            default: return true
            }
        }()
        if let anchor = autoSnap.tierAnchorPoint {
            if !crossedWindow, hoveredAutoRect?.contains(localPoint) == true,
               hypot(localPoint.x - anchor.x, localPoint.y - anchor.y) <= 14 { return }
            autoSnap.tierAnchorPoint = nil
            autoSnap.manualTierIndex = nil
        }

        if fast.isComplete || hoveredAutoRect == nil || crossedWindow {
            autoSnap.discardHoverProbe()
            autoSnap.activeWindowRect = fast.winRect
            autoSnap.confirmedPoint = fast.isComplete ? localPoint : nil
            autoSnap.stickyTrail.reset(to: fast.hierarchy.preferredRect)
            applyDetectedSnapStack(fast.hierarchy, animated: !crossedWindow)
        }
        if fast.isComplete || fastWindowOnly == true { return }
        let current = hoveredAutoRect
        autoSnap.hoverDwell.moved(to: localPoint, current: current)
        if isFastSweep, current?.contains(localPoint) == true {
            // 在同一个框内扫过时只推迟精查。离开当前框后，即使仍在快速移动，也定期探测新位置。
            autoSnap.discardHoverProbe()
            scheduleTrailingSnapSettle(after: 0.055)
            return
        }
        if !isFastSweep, fast.hasFineHit, let cached = fast.hierarchy.preferredRect, let current {
            autoSnap.hoverDwell.noteCacheHit(cached, current: current, point: localPoint, now: now)
        }

        let minInterval: TimeInterval = (isFastSweep || dist > 14.0) ? 0.038 : 0.020
        let elapsed = now - autoSnap.lastQueryDispatchUptime
        if immediate || elapsed >= minInterval {
            dispatchRefinedSnapQuery(at: localPoint)
        } else {
            scheduleTrailingSnapSettle(after: max(0.016, minInterval - elapsed))
        }
    }

    private func dispatchRefinedSnapQuery(at localPoint: CGPoint) {
        autoSnap.settleTimer?.invalidate(); autoSnap.settleTimer = nil
        autoSnap.lastQueryDispatchUptime = ProcessInfo.processInfo.systemUptime
        autoSnap.querySeq &+= 1
        let seq = autoSnap.querySeq
        let token = autoSnap.cancelToken
        regionDetector.requestLatestHierarchy(at: localPoint, in: snapshot) { [weak self] refined, winRect in
            guard let self, self.selection == nil, self.dragOp == nil, self.autoSnap.tierAnchorPoint == nil,
                  self.autoSnap.cancelToken == token, seq > self.autoSnap.appliedSeq,
                  let live = self.lastMousePoint else { return }
            let current = self.autoSnap.confirmedPoint == nil ? nil : self.hoveredAutoRect
            let sameWindow = self.isSameSnapWindow(winRect)
            // 同一窗口里光标还在当前框内时不换成更大的外层框（见 AutoSnapStickyTrail）；真正落位后才记下
            var trail = self.autoSnap.stickyTrail
            if !sameWindow { trail.reset() }
            let stable = trail.resolve(refined.stabilizingBoundary(keeping: current, at: live), at: live)
            guard let target = stable.preferredRect,
                  AutoSnapPolicy.refinedResultMayApply(target: target, queryPoint: localPoint, livePoint: live, current: current) else { return }
            self.autoSnap.appliedSeq = seq
            let delay = self.autoSnap.hoverDwell.remainingDelay(for: target, current: current, point: live,
                                                                now: ProcessInfo.processInfo.systemUptime)
            if delay > 0 {
                self.scheduleTrailingSnapSettle(after: delay)
                return
            }
            self.autoSnap.stickyTrail = trail
            self.autoSnap.confirmedPoint = localPoint
            self.autoSnap.activeWindowRect = winRect
            self.applyDetectedSnapStack(stable, animated: sameWindow)
        }
    }

    /// 探测结果所在窗口是否就是当前高亮所在的窗口
    func isSameSnapWindow(_ winRect: CGRect?) -> Bool {
        switch (autoSnap.activeWindowRect, winRect) {
        case (nil, nil): return true
        case (let a?, let b?): return Self.isSameRegion(a, b, tol: 8)
        default: return false
        }
    }

    private func scheduleTrailingSnapSettle(after delay: TimeInterval) {
        if let timer = autoSnap.settleTimer {
            if timer.fireDate.timeIntervalSinceNow <= delay { return }
            timer.invalidate()
        }
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.autoSnap.settleTimer = nil
                self.autoSnap.smoothedSpeed = 0
                guard self.selection == nil, self.dragOp == nil, let pt = self.lastMousePoint, self.bounds.contains(pt) else { return }
                self.dispatchRefinedSnapQuery(at: pt)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        autoSnap.settleTimer = t
    }

    /// `animated` 为 false（首帧、跨窗口、系统栏）时直接到位
    private func applyDetectedSnapStack(_ hierarchy: AutoSnapHierarchy, animated: Bool) {
        guard let target = hierarchy.preferredRect else { return }
        if hoveredAutoRect != target { autoSnap.scrollAccumulator = 0 }
        autoSnap.stack = hierarchy.rects
        autoSnap.index = hierarchy.preferredIndex
        glideDisplayedSnap(to: target, kind: animated ? .hover : nil)
    }

    /// 真实目标已立即生效（点击、尺寸标注与截取都用它），这里只让画面上的框追过去：
    /// 能过渡时从当前画面位置起播（中途换目标会顺势转向），结束时精确落在目标边界上；否则直接到位
    private func glideDisplayedSnap(to target: CGRect, kind: SnapGlide.Kind?) {
        let previous = autoSnap.displayedRect
        if let from = previous, let kind,
           let duration = SnapGlide.duration(from: from, to: target, kind: kind,
                                              reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
            autoSnap.glideFrom = from
            autoSnap.glideStart = CACurrentMediaTime()
            autoSnap.glideDuration = duration
            autoSnap.isGliding = true
            if !isOverlayVSyncActive { startOverlayVSync() }
            invalidateAutoSnapTransition(from: previous, to: from)
        } else {
            stopSnapGlide(cancelPendingQuery: false)
            autoSnap.displayedRect = target
            invalidateAutoSnapTransition(from: previous, to: target)
        }
    }

    func stepAutoSnapTier(by step: Int) {
        guard autoSnap.stack.count > 1 else { return }
        let nextIdx = min(max(0, autoSnap.index + step), autoSnap.stack.count - 1)
        guard nextIdx != autoSnap.index else { return }
        autoSnap.discardHoverProbe()
        autoSnap.confirmedPoint = nil
        autoSnap.index = nextIdx
        autoSnap.manualTierIndex = nextIdx
        autoSnap.tierAnchorPoint = lastMousePoint
        if let target = hoveredAutoRect {
            autoSnap.stickyTrail.reset(to: target)
            glideDisplayedSnap(to: target, kind: .tierChange)
        }
    }

    /// 启动统一 VSync 驱动循环（`CADisplayLink` 锁定屏幕最高刷新率，每帧直读实时硬件指针 `NSEvent.mouseLocation`，消除非激活面板事件队列拖尾）
    func startOverlayVSync() {
        guard autoSnap.vsyncLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onOverlayVSyncTick(_:)))
        let maxFPS = Float(max(60, snapshot.screen.maximumFramesPerSecond))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: maxFPS, maximum: maxFPS, preferred: maxFPS)
        link.add(to: .main, forMode: .common)
        autoSnap.vsyncLink = link
    }

    func stopOverlayVSync() {
        stopSnapGlide(cancelPendingQuery: true)
        autoSnap.vsyncLink?.invalidate()
        autoSnap.vsyncLink = nil
        autoSnap.lastPolledScreenPoint = nil
    }

    var isOverlayVSyncActive: Bool { autoSnap.vsyncLink != nil }

    func stopSnapGlide(cancelPendingQuery: Bool = true) {
        if cancelPendingQuery {
            autoSnap.cancelToken &+= 1
            autoSnap.discardHoverProbe()
        }
        autoSnap.isGliding = false
    }

    func autoSnapHudText(for targetRect: CGRect) -> String {
        let pxW = Int((targetRect.width * snapshot.scaleFactor).rounded())
        let pxH = Int((targetRect.height * snapshot.scaleFactor).rounded())
        let prefix = isRecordingMode ? L("录屏 · ") : quickLaunchMode.hudPrefix
        let tierInfo: String
        if autoSnap.stack.count > 1 {
            let kind = semanticTierLabel(for: targetRect)
            tierInfo = L("  ·  %@ %@/%@ 滚轮切层", kind, autoSnap.index + 1, autoSnap.stack.count)
        } else {
            let pxX = Int((targetRect.minX * snapshot.scaleFactor).rounded())
            let pxY = Int((targetRect.minY * snapshot.scaleFactor).rounded())
            tierInfo = "  (\(pxX),\(pxY))"
        }
        return "\(prefix)\(pxW) × \(pxH) px\(tierInfo)"
    }

    private func semanticTierLabel(for rect: CGRect) -> String {
        if Self.isSameRegion(rect, bounds, tol: 4) { return L("全屏") }
        if let winRect = autoSnap.activeWindowRect, Self.isSameRegion(rect, winRect, tol: 6) { return L("窗口") }
        if rect.width <= 160 && rect.height <= 72 { return L("控件") }
        return L("区域")
    }

    @objc private func onOverlayVSyncTick(_ link: CADisplayLink) {
        stepOverlayVSync()
    }

    private func stepOverlayVSync() {
        let screenPt = NSEvent.mouseLocation
        let sf = snapshot.screen.frame
        if sf.contains(screenPt) {
            if !snapshot.isSamplerReady {
                snapshot.preheatSamplerInBackground { [weak self] in
                    guard let self else { return }
                    if self.selection == nil { self.refreshAutoSnapAtCurrentMouse() }
                    self.syncMagnifierView()
                }
            }
            let localPt = CGPoint(x: screenPt.x - sf.minX, y: sf.maxY - screenPt.y)
            if autoSnap.lastPolledScreenPoint != screenPt {
                autoSnap.lastPolledScreenPoint = screenPt
                if dragOp == nil && NSEvent.pressedMouseButtons == 0 {
                    processLiveHoverPoint(localPt)
                } else {
                    lastMousePoint = localPt
                    syncMagnifierView()
                }
            }
        } else if autoSnap.lastPolledScreenPoint != nil {
            autoSnap.lastPolledScreenPoint = nil
            clearAllChromeHover()
        }
        if autoSnap.isGliding {
            advanceSnapGlide()
        }
    }

    private func advanceSnapGlide() {
        guard selection == nil, let target = hoveredAutoRect else {
            stopSnapGlide(cancelPendingQuery: false)
            return
        }
        let previous = autoSnap.displayedRect
        let progress = autoSnap.glideDuration > 0 ? (CACurrentMediaTime() - autoSnap.glideStart) / autoSnap.glideDuration : 1
        autoSnap.displayedRect = SnapGlide.frame(from: autoSnap.glideFrom, to: target, progress: progress)
        if progress >= 1 { stopSnapGlide(cancelPendingQuery: false) }
        invalidateAutoSnapTransition(from: previous, to: autoSnap.displayedRect)
    }

    private static func isSameRegion(_ a: CGRect, _ b: CGRect, tol: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tol &&
        abs(a.minY - b.minY) <= tol &&
        abs(a.maxX - b.maxX) <= tol &&
        abs(a.maxY - b.maxY) <= tol
    }
}

// MARK: - GPU 图层合成与选区遮罩更新

/// 覆盖层光标形态去重枚举（杜绝 `mouseMoved` 每次触发都发起同步 WindowServer `NSCursor.set()` IPC）
enum OverlayCursorKind: Equatable {
    case crosshair
    case arrow
    case openHand

    func apply() {
        switch self {
        case .crosshair: NSCursor.crosshair.set()
        case .arrow:     NSCursor.arrow.set()
        case .openHand:  NSCursor.openHand.set()
        }
    }
}

/// 纯 GPU 硬件合成的四边暗化遮罩 + 自动吸附高亮框（零 CPU 全屏位图重绘、零 GPU 纹理上传）
final class OverlayDimAndSnapView: NSView {
    private let dimTop = CALayer()
    private let dimBottom = CALayer()
    private let dimLeft = CALayer()
    private let dimRight = CALayer()
    private let snapBorder = CALayer()

    private static let dimColor = NSColor.black.withAlphaComponent(0.46).cgColor

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        guard let root = layer else { return }
        root.isGeometryFlipped = true
        for l in [dimTop, dimBottom, dimLeft, dimRight] {
            l.backgroundColor = Self.dimColor
            l.isOpaque = false
            root.addSublayer(l)
        }
        snapBorder.backgroundColor = nil
        snapBorder.borderWidth = 2.0
        snapBorder.isHidden = true
        root.addSublayer(snapBorder)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(highlightRect: CGRect?, showDim: Bool, showSnapBorder: Bool, borderColor: CGColor) {
        let w = bounds.width, h = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if !showDim {
            dimTop.isHidden = true; dimBottom.isHidden = true
            dimLeft.isHidden = true; dimRight.isHidden = true
        } else if let raw = highlightRect, raw.width > 0, raw.height > 0 {
            let hl = raw.intersection(bounds)
            if hl.isNull || hl.width <= 0 || hl.height <= 0 {
                dimTop.isHidden = false; dimTop.frame = bounds
                dimBottom.isHidden = true; dimLeft.isHidden = true; dimRight.isHidden = true
            } else {
                let topH = max(0, hl.minY), botH = max(0, h - hl.maxY)
                let leftW = max(0, hl.minX), rightW = max(0, w - hl.maxX)
                dimTop.isHidden = topH <= 0; dimTop.frame = CGRect(x: 0, y: 0, width: w, height: topH)
                dimBottom.isHidden = botH <= 0; dimBottom.frame = CGRect(x: 0, y: hl.maxY, width: w, height: botH)
                dimLeft.isHidden = leftW <= 0; dimLeft.frame = CGRect(x: 0, y: hl.minY, width: leftW, height: hl.height)
                dimRight.isHidden = rightW <= 0; dimRight.frame = CGRect(x: hl.maxX, y: hl.minY, width: rightW, height: hl.height)
            }
        } else {
            dimTop.isHidden = false; dimTop.frame = bounds
            dimBottom.isHidden = true; dimLeft.isHidden = true; dimRight.isHidden = true
        }

        if showSnapBorder, let raw = highlightRect, raw.width > 0, raw.height > 0 {
            snapBorder.isHidden = false
            snapBorder.borderColor = borderColor
            snapBorder.frame = raw.insetBy(dx: -0.5, dy: -0.5)
        } else {
            snapBorder.isHidden = true
        }
    }
}

/// 独立缓存的尺寸/状态胶囊视图（带静态 `shadowPath`，过渡滑行期间仅 GPU 移动坐标，零文本重绘）
final class OverlayHudPillView: NSView {
    private static let textAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .semibold),
        .foregroundColor: MSnipUITheme.inkPrimary
    ]

    private var currentText: String = ""
    private var textSize: CGSize = .zero

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        isHidden = true
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(text: String?, anchorRect: CGRect?, containerBounds: CGRect) {
        guard let text, !text.isEmpty, let anchor = anchorRect else {
            if !isHidden { isHidden = true }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let textChanged = (text != currentText)
        if textChanged {
            currentText = text
            textSize = (text as NSString).size(withAttributes: Self.textAttrs)
            let w = ceil(textSize.width + 16), h: CGFloat = 24
            if frame.size != NSSize(width: w, height: h) {
                setFrameSize(NSSize(width: w, height: h))
                layer?.shadowPath = CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: 6, cornerHeight: 6, transform: nil)
            }
            needsDisplay = true
        }
        let w = frame.width, h = frame.height
        let bx = round(min(max(8, anchor.minX), containerBounds.width - w - 8))
        let by = round(anchor.minY >= (h + 10) ? (anchor.minY - h - 7) : (anchor.minY + 7))
        let origin = NSPoint(x: bx, y: by)
        if frame.origin != origin { setFrameOrigin(origin) }
        if isHidden { isHidden = false }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !currentText.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pill = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
        ctx.setFillColor(MSnipUITheme.cardBg.cgColor)
        ctx.addPath(pill); ctx.fillPath()
        ctx.setStrokeColor(MSnipUITheme.borderStrong.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(pill); ctx.strokePath()
        GeekTheme.drawText(
            currentText,
            in: bounds.insetBy(dx: 4, dy: 0),
            font: .monospacedDigitSystemFont(ofSize: 12.0, weight: .semibold),
            color: MSnipUITheme.inkPrimary,
            align: .center
        )
    }
}

/// 独立 GPU 缓存的快捷键提示卡（内容仅在模式切换时绘制一次，避让移动零 `blur: 22` 重绘）
final class OverlayShortcutTipsView: NSView {
    private static let keycapKeyAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .bold),
        .foregroundColor: MSnipUITheme.inkPrimary
    ]
    private static let keycapDescAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
        .foregroundColor: MSnipUITheme.inkPrimary
    ]
    private static var textSizeCache: [String: CGSize] = [:]

    private var rows: [(key: String, desc: String)] = []
    private var hideKey: String = "H"
    private var maxKeyCapW: CGFloat = 0
    private var contentSignature: String = ""

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -8)
        isHidden = true
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func cachedSize(_ str: String, isKey: Bool) -> CGSize {
        let token = isKey ? "K:\(str)" : "D:\(str)"
        if let hit = textSizeCache[token] { return hit }
        let sz = (str as NSString).size(withAttributes: isKey ? keycapKeyAttrs : keycapDescAttrs)
        textSizeCache[token] = sz
        return sz
    }

    func updateContentIfNeeded(signature: String, rows: () -> [(key: String, desc: String)], hideKey: String) -> CGSize {
        if signature == contentSignature, frame.width > 10, frame.height > 10 { return frame.size }
        self.contentSignature = signature
        self.rows = rows()
        self.hideKey = hideKey
        var maxCap: CGFloat = 0, maxDesc: CGFloat = 0
        for row in self.rows {
            maxCap = max(maxCap, max(26, ceil(Self.cachedSize(row.key, isKey: true).width + 16)))
            maxDesc = max(maxDesc, ceil(Self.cachedSize(row.desc, isKey: false).width))
        }
        self.maxKeyCapW = maxCap
        let sz = CGSize(width: max(224, ceil(36 + maxCap + 14 + maxDesc)), height: ceil(40 + CGFloat(self.rows.count) * 32 - 6 + 15))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setFrameSize(sz)
        layer?.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: sz), cornerWidth: 12, cornerHeight: 12, transform: nil)
        CATransaction.commit()
        needsDisplay = true
        return sz
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !rows.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        let path = CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setFillColor(MSnipUITheme.cardBg.cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(MSnipUITheme.borderStrong.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(path); ctx.strokePath()

        let padX: CGFloat = 18
        let hdrH: CGFloat = 31
        GeekTheme.drawText(L("快捷键操作"), in: CGRect(x: padX, y: 0, width: rect.width * 0.5, height: hdrH), font: .systemFont(ofSize: 12.0, weight: .bold), color: MSnipUITheme.accent)
        GeekTheme.drawText(L("按 %@ 隐藏", hideKey), in: CGRect(x: padX, y: 0, width: rect.width - padX * 2, height: hdrH), font: .systemFont(ofSize: 11.0, weight: .medium), color: MSnipUITheme.inkMuted, align: .right)
        ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
        ctx.fill(CGRect(x: padX, y: 31, width: rect.width - padX * 2, height: 1))

        let keySpineRightX = round(padX + maxKeyCapW), descLeftX = round(keySpineRightX + 14)
        for (idx, row) in rows.enumerated() {
            let rowTopY = round(41 + CGFloat(idx) * 32)
            let kSz = Self.cachedSize(row.key, isKey: true)
            let capW = max(26, ceil(kSz.width + 16))
            let capRect = CGRect(x: keySpineRightX - capW, y: rowTopY, width: capW, height: 24)
            let capPath = CGPath(roundedRect: capRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
            ctx.setFillColor(MSnipUITheme.subtleFill.cgColor)
            ctx.addPath(capPath); ctx.fillPath()
            ctx.setStrokeColor(MSnipUITheme.borderStrong.cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(capPath); ctx.strokePath()
            GeekTheme.drawText(row.key, in: capRect.insetBy(dx: 4, dy: 0), font: .systemFont(ofSize: 12.5, weight: .bold), color: MSnipUITheme.inkPrimary, align: .center)
            GeekTheme.drawText(row.desc, in: CGRect(x: descLeftX, y: rowTopY, width: max(40, rect.width - descLeftX - padX), height: 24), font: .systemFont(ofSize: 13.5, weight: .medium), color: MSnipUITheme.inkPrimary)
        }
    }
}
