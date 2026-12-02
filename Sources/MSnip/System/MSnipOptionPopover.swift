import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 统一选项条目模型（供单选下拉、多选对照清单、历史记录与模型列表共用）
struct MSnipOptionItem {
    let id: String
    let title: String
    let subtitle: String?
    let symbol: String?
    let isSelected: Bool
    let isEnabled: Bool

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        symbol: String? = nil,
        isSelected: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.isSelected = isSelected
        self.isEnabled = isEnabled
    }
}

/// 弹窗底部固定动作条（如「切回单引擎模式」「清空翻译历史」）
struct MSnipOptionFooterAction {
    let title: String
    let symbol: String?
    let isDestructive: Bool
    let onAction: () -> Void

    init(title: String, symbol: String? = nil, isDestructive: Bool = false, onAction: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isDestructive = isDestructive
        self.onAction = onAction
    }
}

/// 全软件统一的现代下拉选择器弹窗（与 `LanguagePickerPopover` / `ProviderAddAndPresetPopover` 视觉一致）
/// - 支持单选下拉（引擎 / 导出格式 / 历史 / 模型列表）与常驻多选清单（多引擎并行对照）；
/// - 自动跟随浅色 / 深色主题，支持键盘 `↑ / ↓ / ↩ / Esc`，关窗即清空内容与回调，保持零内存驻留。
@MainActor
final class MSnipOptionPopover: NSObject, NSPopoverDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static let shared = MSnipOptionPopover()

    private let popover = NSPopover()

    #if DEBUG
    /// 仅 Debug 离屏渲染：已构建好的弹窗内容视图
    var debugContentView: NSView? { popover.contentViewController?.view }
    #endif

    private var isDark = true
    private var isMultiSelect = false
    private var showLeadingGutter = true
    private var maxSelectionCount: Int?
    private var headerTitle: String?
    private var headerSubtitle: String?
    private var emptyMessage: String = L("暂无可用选项")
    private var isSearchable = false
    private var searchPlaceholder: String = L("搜索…")
    private var popoverWidth: CGFloat = 220
    private var maxListHeight: CGFloat = 288

    private var allItems: [MSnipOptionItem] = []
    private var filteredIndices: [Int] = []
    private var highlightedRow: Int = -1

    private var itemsProvider: (() -> [MSnipOptionItem])?
    private var footerProvider: (() -> MSnipOptionFooterAction?)?
    private var currentFooter: MSnipOptionFooterAction?
    private var onSelectSingle: ((Int, MSnipOptionItem) -> Void)?
    private var onToggleMulti: ((Int, MSnipOptionItem) -> Void)?

    private var rootView: OptionPopoverRootView?
    private var headerBadgeLabel: NSTextField?
    private var searchField: NSTextField?
    private var scrollView: NSScrollView?
    private var tableView: OptionPopoverTableView?
    private var emptyLabel: NSTextField?
    private var footerDivider: NSView?
    private var footerRowView: OptionFooterRowView?

    private var currentAnchorID: ObjectIdentifier?
    private var lastClosedAnchorID: ObjectIdentifier?
    private var lastClosedUptime: TimeInterval = 0

    private override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    var isShown: Bool { popover.isShown }

    func closeIfShown() {
        if popover.isShown { popover.performClose(nil) }
    }

    /// 弹出单选下拉列表（点击即选中并收起）
    func showSingleSelect(
        anchoredTo anchor: NSView,
        preferredEdge: NSRectEdge = .maxY,
        dark: Bool,
        headerTitle: String? = nil,
        headerSubtitle: String? = nil,
        items: [MSnipOptionItem],
        emptyMessage: String? = nil,
        searchable: Bool = false,
        searchPlaceholder: String? = nil,
        footer: MSnipOptionFooterAction? = nil,
        minWidth: CGFloat? = nil,
        maxWidth: CGFloat = 340,
        onSelect: @escaping (Int, MSnipOptionItem) -> Void
    ) {
        if shouldConsumeToggleBounce(for: anchor) { return }
        resetState()
        self.isDark = dark
        self.isMultiSelect = false
        self.maxSelectionCount = nil
        self.headerTitle = headerTitle
        self.headerSubtitle = headerSubtitle
        self.emptyMessage = emptyMessage ?? L("暂无可用选项")
        self.isSearchable = searchable
        self.searchPlaceholder = searchPlaceholder ?? L("搜索…")
        self.allItems = items
        self.showLeadingGutter = items.contains { $0.isSelected || $0.symbol != nil }
        self.currentFooter = footer
        self.onSelectSingle = onSelect
        self.maxListHeight = searchable ? 260 : 288
        present(anchoredTo: anchor, preferredEdge: preferredEdge, minWidth: minWidth, maxWidth: maxWidth)
    }

    /// 弹出多选对照清单（点击行实时切换勾选状态，保持弹窗展开以便连续选择）
    func showMultiSelect(
        anchoredTo anchor: NSView,
        preferredEdge: NSRectEdge = .maxY,
        dark: Bool,
        headerTitle: String,
        headerSubtitle: String? = nil,
        maxSelection: Int? = nil,
        itemsProvider: @escaping () -> [MSnipOptionItem],
        footerProvider: (() -> MSnipOptionFooterAction?)? = nil,
        minWidth: CGFloat = 248,
        maxWidth: CGFloat = 320,
        onToggle: @escaping (Int, MSnipOptionItem) -> Void
    ) {
        if shouldConsumeToggleBounce(for: anchor) { return }
        resetState()
        self.isDark = dark
        self.isMultiSelect = true
        self.showLeadingGutter = true
        self.maxSelectionCount = maxSelection
        self.headerTitle = headerTitle
        self.headerSubtitle = headerSubtitle
        self.emptyMessage = L("暂无可用选项")
        self.isSearchable = false
        self.itemsProvider = itemsProvider
        self.footerProvider = footerProvider
        self.allItems = itemsProvider()
        self.currentFooter = footerProvider?()
        self.onToggleMulti = onToggle
        self.maxListHeight = 280
        present(anchoredTo: anchor, preferredEdge: preferredEdge, minWidth: minWidth, maxWidth: maxWidth)
    }

    private func shouldConsumeToggleBounce(for anchor: NSView) -> Bool {
        let aid = ObjectIdentifier(anchor)
        if popover.isShown {
            let same = (currentAnchorID == aid)
            popover.performClose(nil)
            return same
        }
        if lastClosedAnchorID == aid, ProcessInfo.processInfo.systemUptime - lastClosedUptime < 0.18 {
            lastClosedAnchorID = nil
            return true
        }
        return false
    }

    private func present(anchoredTo anchor: NSView, preferredEdge: NSRectEdge, minWidth: CGFloat?, maxWidth: CGFloat) {
        let baseMinW = minWidth ?? max(164, min(anchor.bounds.width, maxWidth))
        popoverWidth = computeIdealWidth(minWidth: baseMinW, maxWidth: maxWidth)
        filteredIndices = Array(allItems.indices)
        highlightedRow = -1

        let vc = NSViewController()
        let root = OptionPopoverRootView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: 100))
        root.wantsLayer = true
        root.layer?.backgroundColor = ResultTheme.cgColor(isDark ? GeekTheme.cardBg : MSnipUITheme.cardSolid, dark: isDark)
        vc.view = root
        self.rootView = root

        buildContent(in: root)
        relayoutContent()

        popover.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        popover.contentViewController = vc
        currentAnchorID = ObjectIdentifier(anchor)

        #if DEBUG
        if DebugSettingsSnapshot.suppressPopoverPresentation { return }
        #endif
        guard anchor.window != nil else { return }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: preferredEdge)
        if let sf = searchField {
            sf.window?.makeFirstResponder(sf)
        } else if let tv = tableView {
            tv.window?.makeFirstResponder(tv)
        }
    }

    private func computeIdealWidth(minWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let subFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        let leadW: CGFloat = showLeadingGutter ? 34 : 16
        var needed = minWidth

        if let ht = headerTitle, !ht.isEmpty {
            let badgeSpace: CGFloat = (isMultiSelect && maxSelectionCount != nil) ? 46 : 0
            needed = max(needed, GeekTheme.measureTextWidth(ht, font: .systemFont(ofSize: 12.0, weight: .semibold)) + 28 + badgeSpace)
        }
        if let hs = headerSubtitle, !hs.isEmpty {
            needed = max(needed, GeekTheme.measureTextWidth(hs, font: subFont) + 28)
        }
        for item in allItems {
            var rowW = leadW + GeekTheme.measureTextWidth(item.title, font: titleFont) + 20
            if let sub = item.subtitle, !sub.isEmpty {
                rowW += 18 + GeekTheme.measureTextWidth(sub, font: subFont)
            }
            needed = max(needed, rowW)
        }
        if let footer = currentFooter {
            needed = max(needed, 34 + GeekTheme.measureTextWidth(footer.title, font: .systemFont(ofSize: 12.0, weight: .medium)) + 18)
        }
        return min(maxWidth, ceil(needed))
    }

    private func buildContent(in root: OptionPopoverRootView) {
        let W = popoverWidth
        let dividerCG = ResultTheme.cgColor(isDark ? GeekTheme.divider : MSnipUITheme.borderHairline, dark: isDark)

        // 1) 可选头部（标题 + 多选计数徽章 + 说明副标题）
        if let title = headerTitle, !title.isEmpty {
            let hasSub = (headerSubtitle?.isEmpty == false)
            let headerH: CGFloat = hasSub ? 44 : 30

            let tLbl = NSTextField(labelWithString: title)
            tLbl.font = .systemFont(ofSize: 12.0, weight: .semibold)
            tLbl.textColor = isDark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary
            tLbl.lineBreakMode = .byTruncatingTail
            let badgeW: CGFloat = (isMultiSelect && maxSelectionCount != nil) ? 40 : 0
            GeekTheme.placeCentered(tLbl, x: 12, width: W - 24 - badgeW, centerY: hasSub ? 15.5 : headerH * 0.5)
            root.addSubview(tLbl)

            if isMultiSelect, maxSelectionCount != nil {
                let badge = NSTextField(labelWithString: "")
                badge.font = .monospacedDigitSystemFont(ofSize: 11.0, weight: .semibold)
                badge.alignment = .right
                GeekTheme.placeCentered(badge, x: W - 50, width: 38, centerY: hasSub ? 15.5 : headerH * 0.5)
                root.addSubview(badge)
                headerBadgeLabel = badge
            }

            if let sub = headerSubtitle, !sub.isEmpty {
                let sLbl = NSTextField(labelWithString: sub)
                sLbl.font = .systemFont(ofSize: 10.5, weight: .regular)
                sLbl.textColor = isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
                sLbl.lineBreakMode = .byTruncatingTail
                GeekTheme.placeCentered(sLbl, x: 12, width: W - 24, centerY: 32.0)
                root.addSubview(sLbl)
            }

            let div = NSView(frame: NSRect(x: 0, y: headerH, width: W, height: 1))
            div.wantsLayer = true
            div.layer?.backgroundColor = dividerCG
            root.addSubview(div)
        }

        // 2) 可选搜索框（用于拉取到的模型列表等长列表）
        if isSearchable {
            let searchY = headerAreaHeight + 8
            let box = OptionPopoverRootView(frame: NSRect(x: 10, y: searchY, width: W - 20, height: 30))
            box.wantsLayer = true
            box.layer?.backgroundColor = ResultTheme.cgColor(isDark ? GeekTheme.inputBg : MSnipUITheme.subtleFill, dark: isDark)
            box.layer?.cornerRadius = 7.5
            box.layer?.cornerCurve = .continuous
            box.layer?.borderWidth = 1.0
            box.layer?.borderColor = ResultTheme.cgColor(isDark ? GeekTheme.borderStrong : MSnipUITheme.borderStrong, dark: isDark)
            root.addSubview(box)

            let icon = OptionSearchGlyph(tint: isDark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
            icon.frame = NSRect(x: 8, y: 0, width: 15, height: 30)
            box.addSubview(icon)

            let sf = NSTextField()
            sf.isBordered = false
            sf.drawsBackground = false
            sf.focusRingType = .none
            let sfFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
            sf.font = sfFont
            sf.textColor = isDark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary
            sf.placeholderAttributedString = NSAttributedString(
                string: searchPlaceholder,
                attributes: [.font: sfFont, .foregroundColor: isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted]
            )
            sf.cell?.isScrollable = true
            sf.cell?.wraps = false
            GeekTheme.placeCentered(sf, x: 26, width: box.bounds.width - 34, centerY: 15.0)
            sf.delegate = self
            box.addSubview(sf)
            searchField = sf
        }

        // 3) 滚动选项表
        let scroll = NSScrollView(frame: NSRect(x: 0, y: listTopY, width: W, height: 60))
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none

        let tv = OptionPopoverTableView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.style = .plain
        tv.headerView = nil
        tv.backgroundColor = .clear
        tv.intercellSpacing = NSSize(width: 0, height: 1)
        tv.selectionHighlightStyle = .none
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("OptCol"))
        col.width = W
        tv.addTableColumn(col)
        tv.dataSource = self
        tv.delegate = self
        tv.onRowClicked = { [weak self] row in self?.activateRow(at: row) }
        tv.onMoveHighlight = { [weak self] delta in self?.moveHighlight(by: delta) }
        tv.onConfirmHighlight = { [weak self] in self?.confirmHighlightedRow() }
        tv.onCancel = { [weak self] in self?.closeIfShown() }
        scroll.documentView = tv
        root.addSubview(scroll)
        scrollView = scroll
        tableView = tv

        let empty = NSTextField(labelWithString: emptyMessage)
        empty.font = .systemFont(ofSize: 12.0, weight: .regular)
        empty.textColor = isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
        empty.alignment = .center
        empty.isHidden = true
        root.addSubview(empty)
        emptyLabel = empty

        // 4) 底部动作分割线与动作行（按需显隐）
        let fDiv = NSView(frame: .zero)
        fDiv.wantsLayer = true
        fDiv.layer?.backgroundColor = dividerCG
        fDiv.isHidden = true
        root.addSubview(fDiv)
        footerDivider = fDiv

        let fRow = OptionFooterRowView(dark: isDark)
        fRow.isHidden = true
        fRow.onClick = { [weak self] in self?.triggerFooterAction() }
        root.addSubview(fRow)
        footerRowView = fRow
    }

    private var headerAreaHeight: CGFloat {
        guard let t = headerTitle, !t.isEmpty else { return 0 }
        return (headerSubtitle?.isEmpty == false ? 44 : 30) + 1
    }

    private var listTopY: CGFloat {
        headerAreaHeight + (isSearchable ? 44 : 5)
    }

    private func relayoutContent() {
        guard let root = rootView, let scroll = scrollView, let tv = tableView else { return }
        let W = popoverWidth
        let rowStep: CGFloat = 31 // 30pt 行高 + 1pt 行间距
        let hasItems = !filteredIndices.isEmpty
        let rawListH: CGFloat = hasItems ? CGFloat(filteredIndices.count) * rowStep : 42
        let listH = min(rawListH, maxListHeight)
        let listY = listTopY

        scroll.frame = NSRect(x: 0, y: listY, width: W, height: listH)
        tv.tableColumns.first?.width = W
        if let empty = emptyLabel {
            empty.isHidden = hasItems
            empty.stringValue = (isSearchable && !(searchField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
                ? L("没有匹配的选项")
                : emptyMessage
            GeekTheme.placeCentered(empty, x: 12, width: W - 24, centerY: listY + listH * 0.5)
        }

        var totalH = listY + listH + 5
        if let footer = currentFooter, let fDiv = footerDivider, let fRow = footerRowView {
            let fY = listY + listH + 4
            fDiv.frame = NSRect(x: 0, y: fY, width: W, height: 1)
            fDiv.isHidden = false
            fRow.configure(title: footer.title, symbol: footer.symbol, isDestructive: footer.isDestructive)
            fRow.frame = NSRect(x: 0, y: fY + 3, width: W, height: 30)
            fRow.isHidden = false
            totalH = fY + 36
        } else {
            footerDivider?.isHidden = true
            footerRowView?.isHidden = true
        }

        updateHeaderBadge()
        root.frame = NSRect(x: 0, y: 0, width: W, height: totalH)
        popover.contentSize = NSSize(width: W, height: totalH)
        tv.reloadData()
    }

    private func updateHeaderBadge() {
        guard let badge = headerBadgeLabel, let cap = maxSelectionCount else { return }
        let count = allItems.filter(\.isSelected).count
        badge.stringValue = "\(count)/\(cap)"
        badge.textColor = count >= 2
            ? (isDark ? GeekTheme.accent : MSnipUITheme.accent)
            : (isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted)
    }

    // MARK: - 交互与键盘导航

    private func activateRow(at row: Int) {
        guard filteredIndices.indices.contains(row) else { return }
        let origIdx = filteredIndices[row]
        guard allItems.indices.contains(origIdx) else { return }
        let item = allItems[origIdx]
        guard item.isEnabled else { return }

        if isMultiSelect {
            onToggleMulti?(origIdx, item)
            if let provider = itemsProvider {
                allItems = provider()
                filteredIndices = Array(allItems.indices)
            }
            if let fProvider = footerProvider {
                currentFooter = fProvider()
            }
            relayoutContent()
        } else {
            let callback = onSelectSingle
            popover.performClose(nil)
            callback?(origIdx, item)
        }
    }

    private func triggerFooterAction() {
        guard let action = currentFooter?.onAction else { return }
        popover.performClose(nil)
        action()
    }

    private func moveHighlight(by delta: Int) {
        guard !filteredIndices.isEmpty else { return }
        let count = filteredIndices.count
        var next = highlightedRow
        for _ in 0..<count {
            if next < 0 {
                next = delta > 0 ? 0 : count - 1
            } else {
                next = (next + delta + count) % count
            }
            if allItems[filteredIndices[next]].isEnabled { break }
        }
        highlightedRow = next
        tableView?.reloadData()
        tableView?.scrollRowToVisible(next)
    }

    private func confirmHighlightedRow() {
        let target = highlightedRow >= 0 ? highlightedRow : filteredIndices.indices.first ?? -1
        guard target >= 0 else { return }
        activateRow(at: target)
    }

    // MARK: - 搜索过滤

    func controlTextDidChange(_ obj: Notification) {
        let q = (searchField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            filteredIndices = Array(allItems.indices)
        } else {
            filteredIndices = allItems.indices.filter { idx in
                let it = allItems[idx]
                return it.title.lowercased().contains(q) || (it.subtitle?.lowercased().contains(q) ?? false)
            }
        }
        highlightedRow = filteredIndices.isEmpty ? -1 : 0
        relayoutContent()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveHighlight(by: 1); return true
        case #selector(NSResponder.moveUp(_:)):
            moveHighlight(by: -1); return true
        case #selector(NSResponder.insertNewline(_:)):
            confirmHighlightedRow(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            closeIfShown(); return true
        default:
            return false
        }
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { filteredIndices.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 30 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredIndices.indices.contains(row) else { return nil }
        let item = allItems[filteredIndices[row]]
        return OptionRowView(
            item: item,
            multiSelect: isMultiSelect,
            showLeadingGutter: showLeadingGutter,
            keyboardFocused: row == highlightedRow,
            dark: isDark
        )
    }

    // MARK: - NSPopoverDelegate（零驻留清理）

    func popoverWillClose(_ notification: Notification) {
        lastClosedAnchorID = currentAnchorID
        lastClosedUptime = ProcessInfo.processInfo.systemUptime
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        resetState()
    }

    private func resetState() {
        currentAnchorID = nil
        allItems.removeAll()
        filteredIndices.removeAll()
        highlightedRow = -1
        itemsProvider = nil
        footerProvider = nil
        currentFooter = nil
        onSelectSingle = nil
        onToggleMulti = nil
        rootView = nil
        headerBadgeLabel = nil
        searchField = nil
        scrollView = nil
        tableView = nil
        emptyLabel = nil
        footerDivider = nil
        footerRowView = nil
    }
}

// MARK: - 内部轻量绘制视图

private final class OptionPopoverRootView: NSView {
    override var isFlipped: Bool { true }
}

private final class OptionSearchGlyph: NSView {
    let tint: NSColor
    override var isFlipped: Bool { true }
    init(tint: NSColor) { self.tint = tint; super.init(frame: .zero) }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        GeekTheme.drawSymbol("magnifyingglass", pointSize: 12.0, weight: .semibold, in: bounds, alpha: 0.88, tint: tint)
    }
}

private final class OptionPopoverTableView: NSTableView {
    var onRowClicked: ((Int) -> Void)?
    var onMoveHighlight: ((Int) -> Void)?
    var onConfirmHighlight: (() -> Void)?
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0 { onRowClicked?(r) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: onMoveHighlight?(1)      // ↓
        case 126: onMoveHighlight?(-1)     // ↑
        case 36, 76, 49: onConfirmHighlight?() // ↩ / 空格
        case 53: onCancel?()               // Esc
        default: super.keyDown(with: event)
        }
    }
}

private final class OptionRowView: NSView {
    let item: MSnipOptionItem
    let multiSelect: Bool
    let showLeadingGutter: Bool
    let keyboardFocused: Bool
    let dark: Bool
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(item: MSnipOptionItem, multiSelect: Bool, showLeadingGutter: Bool, keyboardFocused: Bool, dark: Bool) {
        self.item = item
        self.multiSelect = multiSelect
        self.showLeadingGutter = showLeadingGutter
        self.keyboardFocused = keyboardFocused
        self.dark = dark
        super.init(frame: .zero)
        self.toolTip = item.subtitle.map { $0.isEmpty ? item.title : "\(item.title) · \($0)" } ?? item.title
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { if item.isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func mouseEntered(with event: NSEvent) { if item.isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 6, dy: 1.5)
        let accent = dark ? GeekTheme.accent : MSnipUITheme.accent
        let showHover = hovered || keyboardFocused

        if item.isEnabled && (item.isSelected || showHover) {
            let p = CGPath(roundedRect: r, cornerWidth: 7.0, cornerHeight: 7.0, transform: nil)
            let fill: NSColor
            if item.isSelected && !multiSelect {
                fill = dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill
            } else if showHover {
                fill = dark ? GeekTheme.controlHover : MSnipUITheme.hoverFill
            } else {
                fill = (dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill).withAlphaComponent(dark ? 0.11 : 0.08)
            }
            ctx.setFillColor(fill.cgColor)
            ctx.addPath(p)
            ctx.fillPath()
        }

        var leftX: CGFloat = showLeadingGutter ? 32 : 14
        if multiSelect {
            let boxSize: CGFloat = 14
            let boxRect = CGRect(x: 13, y: round((bounds.height - boxSize) * 0.5), width: boxSize, height: boxSize)
            let boxPath = CGPath(roundedRect: boxRect, cornerWidth: 4.0, cornerHeight: 4.0, transform: nil)
            if item.isSelected {
                ctx.setFillColor(accent.cgColor)
                ctx.addPath(boxPath)
                ctx.fillPath()
                GeekTheme.drawSymbol("checkmark", pointSize: 8.5, weight: .bold, in: boxRect, alpha: 1.0, tint: .white)
            } else {
                let stroke = showHover
                    ? accent.withAlphaComponent(0.65)
                    : (dark ? GeekTheme.borderStrong : MSnipUITheme.borderStrong)
                ctx.setStrokeColor(stroke.cgColor)
                ctx.setLineWidth(1.1)
                ctx.addPath(boxPath)
                ctx.strokePath()
            }
            leftX = 33
        } else if item.isSelected {
            GeekTheme.drawSymbol("checkmark", pointSize: 11.0, weight: .bold, in: CGRect(x: 13, y: 0, width: 14, height: bounds.height), alpha: 1.0, tint: accent)
        } else if let sym = item.symbol {
            let tint = item.isEnabled ? (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary) : (dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted)
            GeekTheme.drawSymbol(sym, pointSize: 11.5, weight: .medium, in: CGRect(x: 13, y: 0, width: 15, height: bounds.height), alpha: 0.9, tint: tint)
        }

        let titleColor: NSColor
        if !item.isEnabled {
            titleColor = dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
        } else if item.isSelected {
            titleColor = accent
        } else {
            titleColor = dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary
        }

        let titleFont = NSFont.systemFont(ofSize: 12.5, weight: item.isSelected ? .semibold : .medium)
        var maxTitleRight = bounds.width - 14
        if let sub = item.subtitle, !sub.isEmpty {
            let subFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
            let subW = GeekTheme.measureTextWidth(sub, font: subFont)
            let titleW = GeekTheme.measureTextWidth(item.title, font: titleFont)
            if leftX + min(titleW, 176) + 10 + subW <= bounds.width - 12 {
                GeekTheme.drawText(
                    sub,
                    in: CGRect(x: bounds.width - subW - 14, y: 0, width: subW + 2, height: bounds.height),
                    font: subFont,
                    color: dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted,
                    align: .right
                )
                maxTitleRight = bounds.width - subW - 22
            }
        }
        GeekTheme.drawText(
            item.title,
            in: CGRect(x: leftX, y: 0, width: max(36, maxTitleRight - leftX), height: bounds.height),
            font: titleFont,
            color: titleColor
        )
    }
}

private final class OptionFooterRowView: NSView {
    let dark: Bool
    var onClick: (() -> Void)?
    private var title: String = ""
    private var symbol: String?
    private var isDestructive = false
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(dark: Bool) {
        self.dark = dark
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    func configure(title: String, symbol: String?, isDestructive: Bool) {
        self.title = title
        self.symbol = symbol
        self.isDestructive = isDestructive
        needsDisplay = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if hovered {
            let r = bounds.insetBy(dx: 6, dy: 1.5)
            let p = CGPath(roundedRect: r, cornerWidth: 7.0, cornerHeight: 7.0, transform: nil)
            let fill = isDestructive
                ? (dark ? GeekTheme.danger : MSnipUITheme.danger).withAlphaComponent(0.12)
                : (dark ? GeekTheme.controlHover : MSnipUITheme.hoverFill)
            ctx.setFillColor(fill.cgColor)
            ctx.addPath(p)
            ctx.fillPath()
        }
        let fg: NSColor
        if isDestructive {
            fg = hovered ? (dark ? GeekTheme.danger : MSnipUITheme.danger) : (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
        } else {
            fg = hovered ? (dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary) : (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
        }
        var leftX: CGFloat = 14
        if let sym = symbol {
            GeekTheme.drawSymbol(sym, pointSize: 11.0, weight: .medium, in: CGRect(x: 13, y: 0, width: 15, height: bounds.height), alpha: 0.92, tint: fg)
            leftX = 33
        }
        GeekTheme.drawText(
            title,
            in: CGRect(x: leftX, y: 0, width: max(40, bounds.width - leftX - 14), height: bounds.height),
            font: .systemFont(ofSize: 12.0, weight: .medium),
            color: fg
        )
    }
}
