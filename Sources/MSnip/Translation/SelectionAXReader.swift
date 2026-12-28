import AppKit
import ApplicationServices
import Carbon
import Foundation
import MSnipCore

/// 在目标进程的辅助功能树里读选区。坐标用 Quartz 屏幕点（主屏左上为原点）。
/// 跨进程查询可能等到超时，放在非主执行器上运行，鼠标监听与悬浮窗仍能响应下一次手势。
enum SelectionAXReader {
    /// 跨执行器只传递不可变身份，外部不能通过身份对象读写 AX 属性或修改超时。
    struct Identity: @unchecked Sendable, Equatable {
        private let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
        static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
    }

    struct Probe: Sendable {
        // 手势前后必须比较同一种原文，不能把补出的换行当作一次新划词。
        var rawSelection: SelectionReading = .unavailable
        fileprivate var paragraphs: String?
        var selection: SelectionReading {
            if let paragraphs, case .text(_, let range, let bounds) = rawSelection {
                return .text(paragraphs, range: range, bounds: bounds)
            }
            return rawSelection
        }
        var window: Identity?
        var frame: CGRect?
        var element: Identity?
        var isEditable = false
        var trimTrailingLineSpaces = false
        var permitsMenuCopy = false
        /// 仅在应用没有实现按位置查询控件时使用，不能跨窗口沿用上次的核验结果。
        var menuWindowID: CGWindowID?

        func sameWindow(as other: Probe) -> Bool {
            if let window, let previous = other.window, window != previous { return false }
            return !SelectionGestureFilter.didWindowGeometryChange(before: other.frame, after: frame)
        }

        func differentElement(from other: Probe) -> Bool {
            guard let element, let previous = other.element else { return false }
            return element != previous
        }
    }

    enum MenuItemProbe {
        case enabled(AXUIElement, verified: Bool), disabled, unavailable

        var item: AXUIElement? {
            if case .enabled(let item, _) = self { return item }
            return nil
        }

        var verified: Bool {
            if case .enabled(_, true) = self { return true }
            return false
        }

        var availability: SelectionGestureFilter.MenuCommandAvailability {
            switch self {
            case .enabled:     return .enabled
            case .disabled:    return .disabled
            case .unavailable: return .unavailable
            }
        }
    }

    private static let timeout: Float = 0.06

    private static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    private static func focusedElement(in app: AXUIElement, pid: pid_t) -> AXUIElement? {
        if let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: app)) { return focus }
        var owner: pid_t = 0
        guard let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide())),
              AXUIElementGetPid(focus, &owner) == .success, owner == pid else { return nil }
        return focus
    }

    /// 仅在应用未实现命中查询时才向 WindowServer 取窗口列表。超时、空命中和其他错误均不放宽。
    static func menuWindowID(at point: CGPoint, pid: pid_t, frame: CGRect, status: AXError, secure: Bool,
                             windows: @autoclosure () -> [[String: Any]]?) -> CGWindowID? {
        guard status == .notImplemented, !secure, frame.contains(point), let windows = windows() else { return nil }
        var found: CGWindowID?
        // 列表按从前到后排列。遮挡层即使属于同一进程，也不能跳过去点后面的窗口。
        for row in windows {
            if (row[kCGWindowAlpha as String] as? Double) == 0 { continue }
            guard let data = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: data) else { return nil }
            guard rect.contains(point) else { continue }
            let owner = row[kCGWindowOwnerPID as String] as? pid_t
            let layer = row[kCGWindowLayer as String] as? Int
            let matches = owner == pid && !SelectionGestureFilter.didWindowGeometryChange(before: frame, after: rect)
            if found != nil {
                // 同一应用有两个重合的窗口，无法靠边界确定哪个是焦点窗口。
                if matches { return nil }
                continue
            }
            // 程序坞有一个覆盖整个显示器的透明层。只跳过该层，实际的程序坞或第三方浮窗仍挡住落点。
            if layer == Int(kCGDockWindowLevel), let owner,
               NSRunningApplication(processIdentifier: owner)?.bundleIdentifier == "com.apple.dock" {
                var display: CGDirectDisplayID = 0, count: UInt32 = 0
                if CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 1,
                   CGDisplayBounds(display) == rect { continue }
            }
            guard matches, layer == 0,
                  let id = row[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID else { return nil }
            found = id
        }
        return found
    }

    private static func attributes(_ keys: CFArray, of element: AXUIElement) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &values) == .success,
              let attributes = values as? [AnyObject], attributes.count == CFArrayGetCount(keys) else { return nil }
        return attributes
    }

    private static func isInput(_ role: String) -> Bool {
        role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole
    }

    static func read(pid: pid_t, at point: CGPoint? = nil, preflight: Bool = false,
                     trimTrailingLineSpaces: Bool = false, checkMenuWindow: Bool = false) async -> Probe {
        inspect(pid: pid, at: point, preflight: preflight, trimTrailingLineSpaces: trimTrailingLineSpaces,
                checkMenuWindow: checkMenuWindow, verifiedHit: nil)
    }

    private static func inspect(pid: pid_t, at point: CGPoint?, preflight: Bool, trimTrailingLineSpaces: Bool,
                                checkMenuWindow: Bool, verifiedHit: AXUIElement?) -> Probe {
        let blocked = Probe(rawSelection: .blocked)
        guard pid > 0, AXIsProcessTrusted(), !Task.isCancelled else { return blocked }
        let app = application(pid)
        var probe = Probe()
        probe.trimTrailingLineSpaces = trimTrailingLineSpaces
        let window = point == nil ? nil : focusedWindow(of: app)
        if let window {
            probe.window = Identity(window)
            probe.frame = windowFrame(window)
        }
        guard !Task.isCancelled else { return blocked }
        // Chromium 收到应用级 AXRole 查询才按需建立网页 AX 树。只读角色即可，无需强开屏幕阅读器模式。
        _ = attribute(kAXRoleAttribute, of: app)
        var hit: AXUIElement?
        if let point {
            let status = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
            if status != .success { hit = nil }
            // 微信等自绘窗口提供标准菜单和焦点窗口，但没有实现 AX 命中查询。
            if checkMenuWindow, hit == nil, let frame = probe.frame {
                probe.menuWindowID = menuWindowID(
                    at: point, pid: pid, frame: frame, status: status, secure: IsSecureEventInputEnabled(),
                    windows: CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String: Any]]
                )
                // 系统若仍能提供命中控件，照常沿它的父链检查密码框、表格和保护标记。
                if probe.menuWindowID != nil { hit = verifiedHit }
            }
        }
        let focused = focusedElement(in: app, pid: pid)
        // 有些自绘正文没有焦点元素，但仍有可辨认的窗口和标准菜单。
        probe.permitsMenuCopy = point == nil ? (focused != nil || focusedWindow(of: app) != nil)
                                             : (probe.window != nil && (hit != nil || probe.menuWindowID != nil))

        // 命中的字块、承载选区的文档、焦点输入框可能是不同节点。先检查两条父链的密码保护，再取任何文字。
        // GPU/Metal 终端（如 Ghostty）对 hit 节点的批量查询可能超时或不支持，此时应跳出当前链继续检查 focused，而非直接放弃。
        let ancestryAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute,
                                  "AXContainsProtectedContent", "AXEditable"] as CFArray
        var restore = !preflight
        var candidates: [(element: AXUIElement, role: String)] = []
        var hitChrome = false
        let fallbackWindow = probe.menuWindowID == nil ? nil : window
        for (isHitLeaf, leaf) in [(true, hit), (false, focused ?? fallbackWindow)] {
            var current = leaf
            for _ in 0..<12 {
                guard !Task.isCancelled else { return blocked }
                guard let node = current, !candidates.contains(where: { CFEqual($0.element, node) }) else { break }
                AXUIElementSetMessagingTimeout(node, timeout)
                guard let attrs = attributes(ancestryAttributes, of: node) else {
                    probe.permitsMenuCopy = false
                    break
                }
                let role = attrs[0] as? String ?? ""
                if role.isEmpty || role == kAXCellRole { probe.permitsMenuCopy = false }
                // 非激活面板本身就是 AXWindow，通常没有指回自身的 AXWindow 属性。
                if role == kAXWindowRole, let window, !CFEqual(node, window) { probe.permitsMenuCopy = false }
                if role == kAXSecureTextFieldSubrole || attrs[1] as? String == kAXSecureTextFieldSubrole
                    || (attrs[3] as? NSNumber)?.boolValue == true { return blocked }
                let chrome = (isHitLeaf && hit != nil && CFEqual(node, hit!) && SelectionGestureFilter.isIgnoredChromeRole(role))
                    || (point != nil && (role == kAXScrollBarRole || role == kAXSplitterRole || role == kAXSliderRole))
                if chrome {
                    // 正文起拖松手略微越界时仍检查焦点正文选区，但不能认领终端自动复制。
                    if preflight || !isHitLeaf { return blocked }
                    candidates.removeAll()
                    hitChrome = true
                    break
                }
                if role == kAXWindowRole || role == kAXApplicationRole { break }
                // 富文本输入框下的静态文字也能返回网页 marker，保留编辑器原文。
                if isInput(role) || (attrs[4] as? NSNumber)?.boolValue == true { restore = false }
                candidates.append((node, role))
                if role == "AXWebArea" { break }
                current = asElement(attrs[2])
            }
        }
        for node in candidates {
            guard !Task.isCancelled else { return blocked }
            var markers: CFTypeRef?
            let reading = selectedText(
                of: node.element, role: node.role, needBounds: point != nil,
                trimTrailingLineSpaces: trimTrailingLineSpaces, markers: &markers
            )
            if case .text(let text, _, _) = reading {
                probe.rawSelection = reading
                probe.element = Identity(node.element)
                probe.isEditable = isEditableElement(node.element, role: node.role)
                if restore, let markers, !probe.isEditable {
                    probe.paragraphs = paragraphs(text, markers: markers, of: node.element)
                    if Task.isCancelled { return blocked }
                }
                return probe
            }
            // 网页、终端等常有空的子节点。只认正在操作的输入框确实报告了空选区。
            if case .empty = reading, let focused, CFEqual(node.element, focused),
               hit.map({ CFEqual(node.element, $0) }) ?? (probe.menuWindowID != nil) { probe.rawSelection = .empty }
        }
        return hitChrome ? blocked : probe
    }

    private static func focusedWindow(of app: AXUIElement) -> AXUIElement? {
        guard let win = asElement(attribute(kAXFocusedWindowAttribute, of: app))
            ?? asElement(attribute(kAXMainWindowAttribute, of: app)) else { return nil }
        AXUIElementSetMessagingTimeout(win, timeout)
        return win
    }

    /// 点击相对路径后才读取源窗口公开的文档或工作目录，不从标题、终端输出或剪贴板推断。
    static func pathContext(pid: pid_t) -> (window: AXUIElement?, document: String?) {
        guard pid > 0, AXIsProcessTrusted() else { return (nil, nil) }
        guard let window = focusedWindow(of: application(pid)) else { return (nil, nil) }
        for key in [kAXDocumentAttribute, kAXURLAttribute] {
            let value = attribute(key, of: window)
            if let url = value as? URL, url.isFileURL { return (window, url.absoluteString) }
            if let s = value as? String, s.hasPrefix("/") || s.lowercased().hasPrefix("file://") { return (window, s) }
        }
        return (window, nil)
    }

    /// 读取目标进程前台窗口的几何矩形（用于校验拖选前后窗口未移动或缩放，排除标题栏拖拽与缩放分栏）
    private static func windowFrame(_ win: AXUIElement) -> CGRect? {
        let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard let attrs = attributes(frameAttributes, of: win),
              CFGetTypeID(attrs[0]) == AXValueGetTypeID(), CFGetTypeID(attrs[1]) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(attrs[0] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(attrs[1] as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func editorFocus(pid: pid_t, bundleID: String?) async -> EditorFocusClassification {
        guard ClipboardTerminalAdapter.isEditorBundleID(bundleID) else { return .indeterminate }
        return EditorTerminalFocusDetector.detectFocusedTarget(pid: pid)
    }

    /// 非激活浮层不会改变 frontmostApplication。接受终端写入或点菜单前复核命中和焦点的归属。
    static func recheckSelection(pid: pid_t, at point: CGPoint, probe: Probe, forMenu: Bool = false) async -> SelectionReading {
        guard !Task.isCancelled, AXIsProcessTrusted() else { return .blocked }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var hit: AXUIElement?
        let hitStatus = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
        let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: system))
        let windowOnly = forMenu && probe.menuWindowID != nil
        guard hit != nil || (!forMenu && focus != nil)
            || (windowOnly && (hitStatus == .notImplemented || hitStatus == .noValue)) else { return .blocked }
        for case let element? in [hit, focus] {
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return .blocked }
            // 同一进程的非激活浮窗也可能盖在正文上。菜单命令只作用于焦点窗口。
            if forMenu {
                AXUIElementSetMessagingTimeout(element, timeout)
                let window = asElement(attribute(kAXWindowAttribute, of: element))
                    ?? (attribute(kAXRoleAttribute, of: element) as? String == kAXWindowRole ? element : nil)
                if let window, Identity(window) != probe.window { return .blocked }
            }
        }
        // 等待期间可能切换了同一应用的窗口或焦点。
        let current = inspect(pid: pid, at: point, preflight: false, trimTrailingLineSpaces: probe.trimTrailingLineSpaces,
                              checkMenuWindow: windowOnly, verifiedHit: hit)
        guard current.sameWindow(as: probe), probe.window == nil || current.window != nil else { return .blocked }
        if forMenu && (!current.permitsMenuCopy || current.menuWindowID != probe.menuWindowID) { return .blocked }
        return current.selection
    }

    /// 判断目标应用当前键盘焦点是否位于可编辑输入框（供翻译小窗区分「替换选中草稿」与普通「回填」）
    static func isFocusedElementEditable(pid: pid_t) -> Bool {
        guard pid > 0, AXIsProcessTrusted(), let el = focusedElement(in: application(pid), pid: pid) else { return false }
        AXUIElementSetMessagingTimeout(el, timeout)
        let role = attribute(kAXRoleAttribute, of: el) as? String ?? ""
        return isEditableElement(el, role: role)
    }

    private static func isEditableElement(_ element: AXUIElement, role: String) -> Bool {
        if !isInput(role), (attribute("AXEditable", of: element) as? NSNumber)?.boolValue == true { return true }
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
    }

    /// 键盘焦点所在元素的 AX 角色（快捷键取词与回填时按焦点判断，而不是鼠标位置）
    static func focusedElementRole(pid: pid_t) -> String? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        guard let focused = focusedElement(in: application(pid), pid: pid) else { return nil }
        AXUIElementSetMessagingTimeout(focused, timeout)
        return attribute(kAXRoleAttribute, of: focused) as? String
    }

    /// 只扫描顶栏前几个菜单的一级项，查找快捷键为 `⌘<key>`（不带其他修饰键）的标准菜单项，如「拷贝」`C`、「粘贴」`V`。
    /// 优先第 3 位「编辑」，跳过书签 / 历史这类大菜单；跨进程查询，放在非主执行器上调用
    static func probeMenuItem(pid: pid_t, commandKey: String) -> MenuItemProbe {
        guard pid > 0, AXIsProcessTrusted() else { return .unavailable }
        guard let menuBar = asElement(attribute(kAXMenuBarAttribute, of: application(pid))) else { return .unavailable }
        AXUIElementSetMessagingTimeout(menuBar, timeout)
        guard let topItems = attribute(kAXChildrenAttribute, of: menuBar) as? [AXUIElement], topItems.count > 1 else {
            return .unavailable
        }
        // macOS 标准菜单栏顺序为 Apple(0) / 应用(1) / 文件(2) / 编辑(3)，优先查编辑位以在 1 次遍历内命中
        let menuItemShortcutAttributes = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute] as CFArray
        let probeOrder = [3, 2, 4, 1].filter { $0 < topItems.count }
        for idx in probeOrder {
            if Task.isCancelled { return .unavailable }
            let barItem = topItems[idx]
            AXUIElementSetMessagingTimeout(barItem, timeout)
            guard let menus = attribute(kAXChildrenAttribute, of: barItem) as? [AXUIElement],
                  let menu = menus.first else { continue }
            AXUIElementSetMessagingTimeout(menu, timeout)
            guard let items = attribute(kAXChildrenAttribute, of: menu) as? [AXUIElement] else { continue }
            for item in items.prefix(40) {
                if Task.isCancelled { return .unavailable }
                AXUIElementSetMessagingTimeout(item, timeout)
                guard let attrs = attributes(menuItemShortcutAttributes, of: item) else { continue }
                guard let cmdChar = attrs[0] as? String, cmdChar.uppercased() == commandKey.uppercased() else { continue }
                // 0 (kAXMenuItemModifierNone) 表示只按 ⌘；排除 ⇧⌘ / ⌥⌘ / ⌃⌘ 组合（如「粘贴并匹配样式」）与不带 ⌘ 的项
                let mods = (attrs[1] as? NSNumber)?.uint32Value
                guard mods == nil || mods == 0 else { continue }
                let enabled = (attrs[2] as? NSNumber)?.boolValue
                // 主动调用仍兼容属性不全的菜单。自动划词必须确认只有 ⌘ 修饰键且菜单可用。
                return enabled == false ? .disabled : .enabled(item, verified: mods == 0 && enabled == true)
            }
        }
        return .unavailable
    }

    /// 不发键盘事件，直接触发目标应用的菜单项（如「拷贝」「粘贴」）
    @discardableResult
    static func pressMenuItem(_ item: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(item, timeout)
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    private static func selectedText(of node: AXUIElement, role: String, needBounds: Bool,
                                     trimTrailingLineSpaces: Bool, markers: inout CFTypeRef?) -> SelectionReading {
        func clean(_ raw: String?) -> String? {
            guard let raw else { return nil }
            return nonblank(trimTrailingLineSpaces ? SelectionGestureFilter.trimmingTrailingLineSpaces(in: raw) : raw)
        }
        // 选中文字、范围和网页 marker 一次读取，减少跨进程往返。部分应用只支持单项查询。
        let selectionAttributes = ["AXSelectedTextMarkerRange", kAXSelectedTextAttribute,
                                   kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute] as CFArray
        let batch = attributes(selectionAttributes, of: node)
        func read(_ index: Int, _ name: String) -> CFTypeRef? {
            guard let batch else { return attribute(name, of: node) }
            let value = batch[index]
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value
        }
        // 网页跨节点的选区以文档 marker 为准。只交回原节点查询，不自行解码。
        if let selected = read(0, "AXSelectedTextMarkerRange"),
           let text = string(for: selected, attribute: "AXStringForTextMarkerRange", of: node) {
            markers = selected
            let rect = needBounds ? bounds(for: selected, attribute: "AXBoundsForTextMarkerRange", of: node) : nil
            return .text(text, bounds: rect)
        }
        let selected = read(1, kAXSelectedTextAttribute) as? String
        var text = clean(selected)
        guard let (value, span) = selectedRange(read(2, kAXSelectedTextRangeAttribute),
                                               ranges: read(3, kAXSelectedTextRangesAttribute)) else {
            if let text { return .text(text) }
            return .unavailable
        }
        if span.length == 0 {
            if let text { return .text(text) }
            return selected == "" && (role == kAXTextAreaRole || role == kAXTextFieldRole) ? .empty : .unavailable
        }

        if text == nil { text = clean(parameterized(kAXStringForRangeParameterizedAttribute, value, of: node) as? String) }
        // 部分富文本控件只提供带样式的选文。优先按范围读取，避免取整个文档。
        if text == nil, let rich = parameterized(kAXAttributedStringForRangeParameterizedAttribute, value, of: node)
            as? NSAttributedString, rich.length == span.length {
            text = clean(rich.string)
        }
        // 仅在有非空选区的原生文本框中才允许取全文并按 UTF-16 范围截取。
        if text == nil, SelectionGestureFilter.isTextElementRole(role),
           let full = attribute(kAXValueAttribute, of: node) as? String {
            text = clean(SelectionGestureFilter.selectedSubstring(in: full, range: span))
        }
        guard let text else { return .unavailable }
        let rect = needBounds ? bounds(for: value, attribute: kAXBoundsForRangeParameterizedAttribute, of: node) : nil
        return .text(text, range: span, bounds: rect)
    }

    /// 只有单一连续选区才按范围取词。明确的空选区优先，不能拼接多光标的几段文字。
    static func selectedRange(_ single: CFTypeRef?, ranges: @autoclosure () -> CFTypeRef?) -> (AXValue, NSRange)? {
        let raw: CFTypeRef
        if let single, CFGetTypeID(single) != CFNullGetTypeID() {
            raw = single
        } else {
            guard let list = ranges() as? [AnyObject], list.count == 1 else { return nil }
            raw = list[0]
        }
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        var range = CFRange()
        guard AXValueGetValue(value, .cfRange, &range), range.location >= 0,
              range.location != NSNotFound, range.length >= 0,
              range.length <= Int.max - range.location else { return nil }
        return (value, NSRange(location: range.location, length: range.length))
    }

    private static func bounds(for range: CFTypeRef, attribute: String, of node: AXUIElement) -> CGRect? {
        var rect = CGRect.zero
        guard let value = parameterized(attribute, range, of: node), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgRect, &rect), !rect.isEmpty, !rect.isInfinite else { return nil }
        return rect
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func asElement(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func string(for range: CFTypeRef, attribute: String, of node: AXUIElement) -> String? {
        nonblank(parameterized(attribute, range, of: node) as? String)
    }

    private static func parameterized(_ name: String, _ parameter: CFTypeRef, of node: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(node, name as CFString, parameter, &value) == .success else { return nil }
        return value
    }

    private static func nonblank(_ text: String?) -> String? {
        guard let text, !text.trimmed.isEmpty else { return nil }
        return text
    }
}

extension SelectionAXReader {
    // 旧 SDK 不一定声明了这些接口。只使用系统的 Copy 函数，不解码应用私有的 marker 字节。
    private struct Markers {
        typealias Copy = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
        let type: CFTypeID
        let start: Copy
        let end: Copy
        static let shared = Markers()

        private init?() {
            let handle = UnsafeMutableRawPointer(bitPattern: -2)
            guard let getType = dlsym(handle, "AXTextMarkerRangeGetTypeID"),
                  let first = dlsym(handle, "AXTextMarkerRangeCopyStartMarker"),
                  let last = dlsym(handle, "AXTextMarkerRangeCopyEndMarker") else { return nil }
            type = unsafeBitCast(getType, to: (@convention(c) () -> CFTypeID).self)()
            start = unsafeBitCast(first, to: Copy.self)
            end = unsafeBitCast(last, to: Copy.self)
        }
    }

    /// Chromium 可在同一段里混排链接、粗体和软折行。只按返回选区的节点确认的段落边界分行。
    private static func paragraphs(_ text: String, markers: CFTypeRef, of node: AXUIElement) -> String? {
        guard SelectionGestureFilter.canRestoreParagraphs(in: text), !Task.isCancelled else { return nil }
        // 跨进程查询不能在调用中取消。缩短单次等待，再限制整次恢复所用时间。
        AXUIElementSetMessagingTimeout(node, 0.01)
        defer { AXUIElementSetMessagingTimeout(node, timeout) }
        let deadline = DispatchTime.now().uptimeNanoseconds &+ 25_000_000
        func ready() -> Bool { !Task.isCancelled && DispatchTime.now().uptimeNanoseconds < deadline }
        let result = paragraphText(text, markers: markers) { key, parameter in
            guard ready() else { return nil }
            if let parameter { return parameterized(key, parameter, of: node) }
            return attribute(key, of: node)
        }
        return ready() ? result : nil
    }

    static func paragraphText(_ text: String, markers: CFTypeRef,
                              query: (String, CFTypeRef?) -> CFTypeRef?) -> String? {
        guard let api = Markers.shared, CFGetTypeID(markers) == api.type,
              let a = api.start(markers)?.takeRetainedValue(), let b = api.end(markers)?.takeRetainedValue()
        else { return nil }
        func ordered(_ left: CFTypeRef, _ right: CFTypeRef) -> CFTypeRef? {
            guard let range = query("AXTextMarkerRangeForUnorderedTextMarkers", [left, right] as CFArray),
                  CFGetTypeID(range) == api.type else { return nil }
            return range
        }
        // 反向拖选的锚点在后。跨节点的 AXIndexForTextMarker 不一定是文档内的连续偏移。
        guard let range = ordered(a, b), let first = api.start(range)?.takeRetainedValue(),
              let end = api.end(range)?.takeRetainedValue() else { return nil }
        var cursor = first
        func step() -> String? {
            // 段尾可能超过鼠标松开的位置。先取较早的端点，不读取末段中未选中的文字。
            guard let next = query("AXNextParagraphEndTextMarkerForTextMarker", cursor),
                  CFGetTypeID(next) == CFGetTypeID(first),
                  let tail = ordered(next, end), let stop = api.start(tail)?.takeRetainedValue() else { return nil }
            if CFEqual(cursor, stop) { return "" }
            if CFEqual(cursor, first), CFEqual(stop, end) { return nil }
            guard let segment = ordered(cursor, stop), let origin = api.start(segment)?.takeRetainedValue(),
                  CFEqual(origin, cursor), let part = query("AXStringForTextMarkerRange", segment) as? String else { return nil }
            if part.isEmpty { return "" }
            cursor = stop
            return part
        }
        let result = SelectionGestureFilter.restoringParagraphs(in: text) {
            guard let part = step() else { return nil }
            if !part.isEmpty { return part }
            // 全选时可能从容器边界起步。先确认文字起点与它之间没有字符，避免读到选区前面的内容。
            guard CFEqual(cursor, first),
                  let element = asElement(query("AXUIElementForTextMarker", first)),
                  let extent = query("AXTextMarkerRangeForUIElement", element), CFGetTypeID(extent) == api.type,
                  let start = api.start(extent)?.takeRetainedValue(), !CFEqual(start, first),
                  let gap = ordered(first, start),
                  (query("AXLengthForTextMarkerRange", gap) as? NSNumber)?.intValue == 0,
                  let adjusted = ordered(start, end),
                  let entire = query("AXStringForTextMarkerRange", adjusted) as? String,
                  entire.utf16.elementsEqual(text.utf16) else { return nil }
            cursor = start
            return step()
        }
        guard result != nil, let current = query("AXSelectedTextMarkerRange", nil),
              CFEqual(current, markers) else { return nil }
        return result
    }
}
