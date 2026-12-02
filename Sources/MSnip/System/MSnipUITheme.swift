import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// MSnip 统一双模语义设计令牌（浅色 Daylight Porcelain / 深色 Carbon Dark，随窗口 `effectiveAppearance` 实时切换）
enum MSnipUITheme {
    private static func dyn(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    // MARK: - Core Palette Tokens
    static let canvasBg       = dyn(light: NSColor(srgbRed: 0.961, green: 0.965, blue: 0.978, alpha: 1.0), dark: NSColor(srgbRed: 0.067, green: 0.075, blue: 0.090, alpha: 1.0))
    static let sidebarBg      = dyn(light: NSColor(srgbRed: 0.929, green: 0.938, blue: 0.957, alpha: 1.0), dark: NSColor(srgbRed: 0.153, green: 0.176, blue: 0.216, alpha: 1.0))
    static let cardBg         = dyn(light: NSColor(srgbRed: 0.992, green: 0.994, blue: 1.000, alpha: 0.97), dark: NSColor(srgbRed: 0.106, green: 0.120, blue: 0.149, alpha: 0.96))
    static let cardSolid      = dyn(light: NSColor.white, dark: NSColor(srgbRed: 0.106, green: 0.122, blue: 0.153, alpha: 1.0))
    static let subtleFill     = dyn(light: NSColor(srgbRed: 0.945, green: 0.955, blue: 0.973, alpha: 1.0), dark: NSColor(srgbRed: 0.153, green: 0.173, blue: 0.212, alpha: 1.0))
    static let transWellFill  = dyn(light: NSColor(srgbRed: 0.953, green: 0.973, blue: 1.000, alpha: 1.0), dark: NSColor(srgbRed: 0.094, green: 0.125, blue: 0.180, alpha: 1.0))
    static let hoverFill      = dyn(light: NSColor(srgbRed: 0.060, green: 0.110, blue: 0.220, alpha: 0.065), dark: NSColor.white.withAlphaComponent(0.09))
    static let activeSoftFill = dyn(light: NSColor(srgbRed: 0.047, green: 0.431, blue: 0.953, alpha: 0.13), dark: NSColor(srgbRed: 0.280, green: 0.565, blue: 1.000, alpha: 0.20))

    static let borderHairline = dyn(light: NSColor(srgbRed: 0.080, green: 0.120, blue: 0.200, alpha: 0.11), dark: NSColor.white.withAlphaComponent(0.10))
    static let borderStrong   = dyn(light: NSColor(srgbRed: 0.080, green: 0.120, blue: 0.200, alpha: 0.18), dark: NSColor.white.withAlphaComponent(0.18))

    static let inkPrimary     = dyn(light: NSColor(srgbRed: 0.078, green: 0.098, blue: 0.137, alpha: 1.0), dark: NSColor(srgbRed: 0.949, green: 0.961, blue: 0.980, alpha: 1.0))
    static let inkSecondary   = dyn(light: NSColor(srgbRed: 0.318, green: 0.357, blue: 0.427, alpha: 1.0), dark: NSColor(srgbRed: 0.640, green: 0.686, blue: 0.761, alpha: 1.0))
    static let inkMuted       = dyn(light: NSColor(srgbRed: 0.475, green: 0.514, blue: 0.584, alpha: 1.0), dark: NSColor(srgbRed: 0.480, green: 0.525, blue: 0.600, alpha: 1.0))
    static let inkTrans       = dyn(light: NSColor(srgbRed: 0.055, green: 0.180, blue: 0.360, alpha: 1.0), dark: NSColor(srgbRed: 0.815, green: 0.895, blue: 1.000, alpha: 1.0))

    static let accent         = dyn(light: NSColor(srgbRed: 0.047, green: 0.431, blue: 0.953, alpha: 1.0), dark: NSColor(srgbRed: 0.290, green: 0.588, blue: 1.000, alpha: 1.0))
    static let accentHover    = dyn(light: NSColor(srgbRed: 0.035, green: 0.365, blue: 0.835, alpha: 1.0), dark: NSColor(srgbRed: 0.220, green: 0.510, blue: 0.950, alpha: 1.0))
    static let success        = dyn(light: NSColor(srgbRed: 0.051, green: 0.580, blue: 0.408, alpha: 1.0), dark: NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 1.0))
    static let warning        = dyn(light: NSColor(srgbRed: 0.847, green: 0.467, blue: 0.024, alpha: 1.0), dark: NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1.0))
    static let danger         = dyn(light: NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1.0), dark: NSColor(srgbRed: 0.965, green: 0.365, blue: 0.380, alpha: 1.0))

    // MARK: - CoreGraphics Primitives

    static func drawPorcelainBar(ctx: CGContext, bounds: CGRect, radius: CGFloat = 9.5) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(cardBg.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(borderStrong.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func drawPrimaryCTA(ctx: CGContext, rect: CGRect, radius: CGFloat = 6.5, color: NSColor = accent, hovered: Bool) {
        let top = (color === danger)
            ? NSColor(srgbRed: 0.96, green: 0.27, blue: 0.36, alpha: 1.0)
            : (color === accent ? NSColor(srgbRed: 0.14, green: 0.53, blue: 1.0, alpha: 1.0) : color)
        let bot = (color === danger)
            ? NSColor(srgbRed: 0.84, green: 0.14, blue: 0.24, alpha: 1.0)
            : (color === accent ? NSColor(srgbRed: 0.04, green: 0.39, blue: 0.92, alpha: 1.0) : color)
        drawGradientCTA(ctx: ctx, rect: rect, radius: radius, topColor: top, bottomColor: bot, hovered: hovered)
    }

    static func drawGradientCTA(ctx: CGContext, rect: CGRect, radius: CGFloat, topColor: NSColor, bottomColor: NSColor, hovered: Bool) {
        let t = hovered ? (topColor.blended(withFraction: 0.10, of: .black) ?? topColor) : topColor
        let b = hovered ? (bottomColor.blended(withFraction: 0.10, of: .black) ?? bottomColor) : bottomColor
        let p = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        ctx.saveGState()
        ctx.addPath(p)
        ctx.clip()
        if let g = CGGradient(colorsSpace: cs, colors: [t.cgColor, b.cgColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        }
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: max(1, radius - 0.5), cornerHeight: max(1, radius - 0.5), transform: nil))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 商业级定制菜单栏矢量图标（「非对称双层取景快门 + 右上快门星点」，自带立体层叠辨识度，原生自适应 @1x/@2x 与浅/深色菜单栏）
    static func menuBarIcon(recording: Bool = false) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let ink = recording ? NSColor.labelColor : NSColor.black

            // 1) 后层左上同心圆弧取景 L 框（象征裁切与选区）
            let back = CGMutablePath()
            back.move(to: CGPoint(x: 2.2, y: 6.2))
            back.addLine(to: CGPoint(x: 2.2, y: 13.1))
            back.addArc(tangent1End: CGPoint(x: 2.2, y: 15.8), tangent2End: CGPoint(x: 4.9, y: 15.8), radius: 2.7)
            back.addLine(to: CGPoint(x: 11.6, y: 15.8))
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(1.65)
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.addPath(back); ctx.strokePath()

            // 2) 前层悬浮实心光学镜头卡片（象征截图贴图与镜头，中空圆孔在 @1x 下依旧锐利）
            let cardRect = CGRect(x: 5.4, y: 2.2, width: 10.6, height: 10.6)
            let card = CGPath(roundedRect: cardRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)
            let holeR: CGFloat = 2.45
            let hole = CGPath(ellipseIn: CGRect(x: cardRect.midX - holeR, y: cardRect.midY - holeR, width: holeR * 2, height: holeR * 2), transform: nil)
            ctx.setFillColor(ink.cgColor)
            ctx.addPath(card); ctx.addPath(hole)
            ctx.fillPath(using: .evenOdd)

            // 3) 右上角标志性快门星点（呼应 AppIcon 珊瑚指示灯；录屏中与镜头中心同步点亮珊瑚红）
            if recording {
                let coral = NSColor(srgbRed: 0.98, green: 0.24, blue: 0.35, alpha: 1.0)
                ctx.setFillColor(coral.cgColor)
                ctx.fillEllipse(in: CGRect(x: cardRect.midX - 1.9, y: cardRect.midY - 1.9, width: 3.8, height: 3.8))
                ctx.fillEllipse(in: CGRect(x: 13.1, y: 13.4, width: 3.1, height: 3.1))
            } else {
                ctx.setFillColor(ink.cgColor)
                ctx.fillEllipse(in: CGRect(x: 13.3, y: 13.5, width: 2.7, height: 2.7))
            }
            return true
        }
        img.isTemplate = !recording
        return img
    }

    static func drawStatusDot(ctx: CGContext, center: CGPoint, color: NSColor, halo: Bool = false) {
        ctx.saveGState()
        if halo {
            ctx.setFillColor(color.withAlphaComponent(0.18).cgColor)
            ctx.fillEllipse(in: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))
        }
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7))
        ctx.restoreGState()
    }

    static func systemSymbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    static func menuSymbol(_ name: String, pt: CGFloat = 13) -> NSImage? {
        guard let base = systemSymbol(name) else { return nil }
        let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: .medium)
        let img = base.withSymbolConfiguration(cfg) ?? base
        img.isTemplate = true
        return img
    }
}

extension NSMenuItem {
    private static let setImageVisSel = Selector(("setPreferredImageVisibility:"))
    private static let setImageVisIMP: (@convention(c) (AnyObject, Selector, Int) -> Void)? = {
        guard let m = class_getInstanceMethod(NSMenuItem.self, setImageVisSel) else { return nil }
        return unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, Int) -> Void).self)
    }()

    /// 设置菜单项图标或缩略图，并在 macOS 27+ 显式声明 `preferredImageVisibility = .visible (1)`，避免 `sdk 27.0` 默认隐藏子菜单图标与位图缩略图
    func setVisibleImage(_ img: NSImage?) {
        self.image = img
        if img != nil, let fn = Self.setImageVisIMP {
            fn(self, Self.setImageVisSel, 1)
        }
    }
}

extension MSnipUITheme {

    /// 返回鼠标当前所在的显示器（多屏场景下比 `NSScreen.main` 更准确，后台 `.accessory` 应用也不偏移）
    @MainActor
    static var activeScreen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// 将窗口精确置于鼠标当前所在显示器可视区域的几何正中心（解决 AppKit 原生 `center()` 垂直偏上与多屏错位问题）
    @MainActor
    static func centerOnActiveScreen(_ window: NSWindow) {
        guard let vf = activeScreen?.visibleFrame else {
            window.center()
            return
        }
        window.setFrameOrigin(NSPoint(
            x: round(vf.midX - window.frame.width * 0.5),
            y: round(vf.midY - window.frame.height * 0.5)
        ))
    }
}

/// 清爽浅色白底自定义下拉胶囊选择器（替代生硬的系统旧式 `NSPopUpButton`）
final class LightDropdownPill: NSView {
    var items: [String] = [] { didSet { needsDisplay = true } }
    var itemSubtitles: [String] = [] { didSet { needsDisplay = true } }
    var selectedIndex: Int = 0 { didSet { needsDisplay = true } }
    var customDisplayTitle: String? { didSet { needsDisplay = true } }
    var symbolName: String? { didSet { needsDisplay = true } }
    var fontSize: CGFloat = 12 { didSet { needsDisplay = true } }
    var onSelect: ((Int) -> Void)?
    var onCustomClick: ((NSView) -> Void)?

    private var hovered = false { didSet { needsDisplay = true } }
    private var hoverToolTip: String?
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var toolTip: String? {
        get { hoverToolTip }
        set {
            hoverToolTip = newValue
            super.toolTip = nil
            if hovered { FloatingTooltipHUD.show(newValue, anchorRectInView: bounds, of: self) }
        }
    }

    init(symbol: String? = nil, items: [String] = [], selectedIndex: Int = 0) {
        self.symbolName = symbol
        self.items = items
        self.selectedIndex = selectedIndex
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        FloatingTooltipHUD.show(hoverToolTip, anchorRectInView: bounds, of: self)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        FloatingTooltipHUD.hide(for: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hovered = false
            FloatingTooltipHUD.hide(for: self)
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        if let custom = onCustomClick {
            custom(self)
            return
        }
        guard !items.isEmpty else { return }
        let opts = items.enumerated().map { idx, title in
            MSnipOptionItem(
                id: "\(idx)",
                title: title,
                subtitle: itemSubtitles.indices.contains(idx) ? itemSubtitles[idx] : nil,
                isSelected: customDisplayTitle == nil && idx == selectedIndex
            )
        }
        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: self,
            dark: ResultWindowChrome.prefersDarkAppearance,
            items: opts,
            minWidth: max(168, bounds.width)
        ) { [weak self] idx, _ in
            guard let self, self.items.indices.contains(idx) else { return }
            self.selectedIndex = idx
            self.onSelect?(idx)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let compact = bounds.height <= 23
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let cornerR: CGFloat = compact ? 5.5 : 6.5
        let path = CGPath(roundedRect: r, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
        ctx.saveGState()
        ctx.setFillColor((hovered ? ResultTheme.subtleFill : ResultTheme.cardSolid).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor((hovered ? ResultTheme.accent.withAlphaComponent(0.45) : ResultTheme.borderStrong).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(path)
        ctx.strokePath()

        var leftX: CGFloat = compact ? 7 : 9
        if let sym = symbolName {
            let symPt: CGFloat = compact ? 10.5 : 12.0
            let w = max(compact ? 12 : 14, GeekTheme.symbolEntry(sym, pointSize: symPt, weight: .medium)?.pointSize.width ?? (compact ? 12 : 14))
            GeekTheme.drawSymbol(sym, pointSize: symPt, weight: .medium, in: CGRect(x: leftX, y: 0, width: w, height: bounds.height), alpha: 0.92, tint: ResultTheme.accent)
            leftX += w + (compact ? 4 : 5)
        }

        let currentTitle = customDisplayTitle ?? (items.indices.contains(selectedIndex) ? items[selectedIndex] : L("未选择"))
        let rightPad: CGFloat = compact ? 17 : 20
        let textMaxW = max(24, bounds.width - leftX - rightPad)
        GeekTheme.drawText(
            currentTitle,
            in: CGRect(x: leftX, y: 0, width: textMaxW, height: bounds.height),
            font: .systemFont(ofSize: fontSize, weight: .medium),
            color: ResultTheme.inkPrimary
        )

        ToolbarView.drawSmallChevron(ctx: ctx, x: bounds.width - (compact ? 8.5 : 10), centerY: bounds.midY, active: hovered)
        ctx.restoreGState()
    }
}

// MARK: - 全局亮暗外观协调器

extension Notification.Name {
    /// 全局外观（明亮 / 暗黑 / 跟随系统）变更通知，所有打开窗口实时同步
    static let msnipAppearanceDidChange = Notification.Name("top.xy.msnip.appearanceDidChange")
}

/// 全局唯一外观协调器：
/// - 统一托管 `GeekTheme.currentMode` 与 `ResultWindowChrome.prefersDarkAppearance`；
/// - 自动监听 `NSApp.effectiveAppearance`，确保 `.system` 模式下随 macOS 日夜切换实时刷新全部窗口与通知卡片。
@MainActor
final class AppAppearanceCoordinator {
    static let shared = AppAppearanceCoordinator()

    private var onPersistMode: ((AppAppearanceMode) -> Void)?
    private var appAppearanceObs: NSKeyValueObservation?
    private var lastResolvedDark: Bool = false

    private init() {}

    func start(initialMode: AppAppearanceMode, onPersist: @escaping (AppAppearanceMode) -> Void) {
        self.onPersistMode = onPersist
        GeekTheme.currentMode = initialMode
        let dark = GeekTheme.isDark
        ResultWindowChrome.prefersDarkAppearance = dark
        lastResolvedDark = dark

        if appAppearanceObs == nil {
            appAppearanceObs = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.handleSystemAppearanceChanged() }
            }
        }
    }

    @discardableResult
    func setMode(_ mode: AppAppearanceMode, persist: Bool) -> Bool {
        let modeChanged = (GeekTheme.currentMode != mode)
        GeekTheme.currentMode = mode
        let dark = GeekTheme.isDark
        let resolvedChanged = (dark != lastResolvedDark)
        ResultWindowChrome.prefersDarkAppearance = dark
        lastResolvedDark = dark
        if persist { onPersistMode?(mode) }
        if modeChanged || resolvedChanged {
            broadcastChange()
            return true
        }
        return false
    }

    func toggleDarkLight() {
        setMode(GeekTheme.isDark ? .light : .dark, persist: true)
    }

    private func handleSystemAppearanceChanged() {
        guard GeekTheme.currentMode == .system else { return }
        let dark = GeekTheme.isDark
        guard dark != lastResolvedDark else { return }
        lastResolvedDark = dark
        ResultWindowChrome.prefersDarkAppearance = dark
        broadcastChange()
    }

    private static let floatingPanelID = NSUserInterfaceItemIdentifier("MSnip.GeekThemedFloatingPanel")

    @MainActor
    static func bindFloatingPanelAppearance(_ panel: NSWindow) {
        panel.identifier = floatingPanelID
        panel.appearance = GeekTheme.windowAppearance
    }

    private func broadcastChange() {
        ToastHUD.refreshAppearanceIfVisible()
        let targetApp = GeekTheme.windowAppearance
        for win in NSApp.windows where win.identifier == Self.floatingPanelID {
            win.appearance = targetApp
            if let root = win.contentView { ResultWindowChrome.invalidateSubtree(root) }
        }
        NotificationCenter.default.post(name: .msnipAppearanceDidChange, object: nil)
    }
}
