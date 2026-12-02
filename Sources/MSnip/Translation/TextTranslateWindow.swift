import AppKit
import Foundation
import MSnipCore

/// 轻量划词 / 输入二合一纯文本翻译浮窗面板（支持 `Esc` 关闭、`⌘↩` 复制、`⌥↩` 回填、`⌘±/0` 缩放字号）
final class TextTranslatePanel: NSPanel {
    var onEscape: (() -> Void)?
    var onQuickCopy: (() -> Void)?
    var onPasteBack: (() -> Void)?
    var onFontZoom: ((Int) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 || event.keyCode == 76 {
            if flags == .command { onQuickCopy?(); return true }
            if flags == .option { onPasteBack?(); return true }
        }
        if flags == .command || flags == [.command, .shift] {
            let ch = event.charactersIgnoringModifiers ?? ""
            if ch == "=" || ch == "+" { onFontZoom?(1); return true }
            if ch == "-" || ch == "_" { onFontZoom?(-1); return true }
            if ch == "0" { onFontZoom?(0); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 独立纯文本翻译浮窗控制器（划词翻译 + 输入翻译合体，关闭即按 `OnDemandWindowSlot` 彻底释放视图与图层内存）
@MainActor
final class TextTranslateWindowController: NSObject, NSWindowDelegate, NSTextViewDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }
    var onOpenSettings: (() -> Void)?
    var onOpenAccessibilityGuide: (() -> Void)?
    var onFontSizeChanged: ((CGFloat) -> Void)?
    var historyItemsProvider: (() -> [TextTranslationHistoryItem])?
    var onRecordHistory: ((TextTranslationHistoryItem) -> Void)?
    var onClearHistory: (() -> Void)?

    var window: TextTranslatePanel?
    var editorFontSize: CGFloat = 13.5

    // 顶栏与语种控制条
    var titleLabel: NSTextField!
    var topStatusLabel: NSTextField!
    var historyBtn: OCRPillButton!
    var settingsBtn: OCRPillButton!
    var themeBtn: OCRPillButton!
    var pinBtn: OCRPillButton!

    var controlDivider: NSView!
    var sourceLangPill: LightDropdownPill!
    var swapLangBtn: OCRPillButton!
    var targetLangPill: LightDropdownPill!
    var enginePill: LightDropdownPill!

    // 辅助功能未授权轻提醒（仅划词入口且未授权时显示）
    var axBanner: NSView!
    var axBannerLabel: NSTextField!
    var axGrantBtn: OCRPillButton!

    // 原文卡片
    var sourceCard: NSView!
    var sourceDivider: NSView!
    var sourceHeaderLabel: NSTextField!
    var sourceCountLabel: NSTextField!
    var mergeLinesBtn: OCRPillButton!
    var splitCodeBtn: OCRPillButton!
    var clearBtn: OCRPillButton!
    var translateNowBtn: OCRPillButton!
    var sourceScrollView: NSScrollView!
    var sourceTextView: NSTextView!
    var sourcePlaceholderLabel: NSTextField!

    // 译文卡片
    var resultCard: NSView!
    var resultDivider: NSView!
    var resultHeaderLabel: NSTextField!
    var resultBadgeLabel: NSTextField!
    var resultScrollView: NSScrollView!
    var resultTextView: NSTextView!

    // 底栏
    var hintLabel: NSTextField!
    var pasteBackBtn: OCRPillButton!
    var copyBtn: OCRPillButton!

    // 会话状态
    var sourceApp: NSRunningApplication?
    var rawSourceBeforeMerge: String?
    var isPinned: Bool = ResultWindowKind.textTranslate.isAlwaysOnTop
    var autoMergeLines: Bool = TranslationService.shared.settings.autoMergeLineBreaks
    var selectedSourceLang: TranslationSourceLang = TranslationService.shared.settings.sourceLang
    var selectedTargetLang: TranslationTargetLang = TranslationService.shared.settings.targetLang
    var selectedEngineID: UUID? = TranslationService.shared.settings.activeProfileID
    var needsAccessibilityBanner = false
    var isSuppressingAutoClose = false
    var isApplyingProgrammaticSourceEdit = false
    var translationToken: UInt64 = 0
    var translationTask: Task<Void, Never>?
    var pendingAutoCloseWork: DispatchWorkItem?
    nonisolated(unsafe) var appearanceObserver: NSObjectProtocol?

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
    }

    /// 呈现轻量翻译浮窗：`initialText` 非空时立即自动翻译（划词翻译），为空时聚焦原文输入框（输入翻译）
    func present(
        initialText: String? = nil,
        sourceApp: NSRunningApplication? = nil,
        needsAccessibilityHint: Bool = false,
        anchorPoint: NSPoint? = nil
    ) {
        translationTask?.cancel()
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        translationToken &+= 1

        let cfg = TranslationService.shared.settings
        selectedSourceLang = cfg.sourceLang
        selectedTargetLang = cfg.targetLang
        selectedEngineID = cfg.activeProfileID
        autoMergeLines = cfg.autoMergeLineBreaks
        isPinned = ResultWindowKind.textTranslate.isAlwaysOnTop
        self.sourceApp = sourceApp
        self.needsAccessibilityBanner = needsAccessibilityHint && (initialText == nil)

        ensureWindowCreated()
        guard let win = window else { return }

        syncControlsFromState()

        let trimmed = initialText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            rawSourceBeforeMerge = trimmed
            let prepared = autoMergeLines ? TextTranslationPipeline.mergeLineBreaks(trimmed) : trimmed
            setSourceTextProgrammatically(prepared)
            resultTextView.string = ""
            resultBadgeLabel.stringValue = ""
            topStatusLabel.stringValue = ""
        } else {
            rawSourceBeforeMerge = nil
            setSourceTextProgrammatically("")
            resultTextView.string = ""
            resultBadgeLabel.stringValue = ""
            topStatusLabel.stringValue = ""
        }

        updateSourceMetaAndPlaceholder()
        updatePasteBackButtonVisibility()
        relayoutContent()

        if !win.isVisible {
            let frame = resolveInitialFrame(near: anchorPoint ?? NSEvent.mouseLocation, minSize: win.minSize)
            win.setFrame(frame, display: true)
        }
        applyWindowLevelAndPin()
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)

        isSuppressingAutoClose = true
        NSApp.activate(ignoringOtherApps: true)
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
        ResultWindowChrome.alignTrafficLights(in: win, barHeight: 32, customX: [12])
        if trimmed.isEmpty {
            win.makeFirstResponder(sourceTextView)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.isSuppressingAutoClose = false
        }

        if !trimmed.isEmpty {
            triggerTranslation()
        }
    }

    func ensureWindowCreated() {
        if window != nil { return }
        let panel = TextTranslatePanel(
            contentRect: NSRect(x: 0, y: 0, width: 450, height: 326),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = L("文本翻译")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 410, height: 270)
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.closeWindow() }
        panel.onQuickCopy = { [weak self] in self?.copyTranslation(closeAfterIfUnpinned: false) }
        panel.onPasteBack = { [weak self] in self?.performPasteBack() }
        panel.onFontZoom = { [weak self] step in self?.adjustFontSize(step) }

        let root = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        root.wantsLayer = true
        panel.contentView = root
        self.window = panel

        buildSubtree(in: root)
        applyFontSize(editorFontSize)
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)
        syncControlsFromState()
        relayoutContent()

        appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance) }
        }
    }

    func closeWindow() {
        FloatingTooltipHUD.hideAll()
        LanguagePickerPopover.shared.closeIfShown()
        window?.close()
    }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        relayoutContent()
        if let f = window?.frame { ResultWindowKind.textTranslate.saveFrame(f) }
    }

    func windowDidMove(_ notification: Notification) {
        if let f = window?.frame { ResultWindowKind.textTranslate.saveFrame(f) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        isSuppressingAutoClose = false
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: 32, customX: [12])
        if let win = window { ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: true) }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isPinned, !isSuppressingAutoClose else { return }
        pendingAutoCloseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isPinned, !self.isSuppressingAutoClose,
                      let win = self.window, win.isVisible, !win.isKeyWindow,
                      !LanguagePickerPopover.shared.isShown,
                      NSApp.keyWindow == nil else { return }
                self.closeWindow()
            }
        }
        pendingAutoCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    func windowWillClose(_ notification: Notification) {
        FloatingTooltipHUD.hideAll()
        translationTask?.cancel(); translationTask = nil
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        LanguagePickerPopover.shared.closeIfShown()
        if let f = window?.frame { ResultWindowKind.textTranslate.saveFrame(f) }
        sourceApp = nil
        if let obs = appearanceObserver {
            NotificationCenter.default.removeObserver(obs)
            appearanceObserver = nil
        }
        sourceTextView?.delegate = nil
        window?.delegate = nil; window?.contentView = nil; window = nil
        onWindowClosed?()
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        guard !isApplyingProgrammaticSourceEdit else { return }
        rawSourceBeforeMerge = nil
        if needsAccessibilityBanner && !sourceTextView.string.isEmpty {
            needsAccessibilityBanner = false
            relayoutContent()
        }
        updateSourceMetaAndPlaceholder()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard textView === sourceTextView else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if textView.hasMarkedText() { return false }
            let mods = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            if mods.contains(.shift) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            if mods.isEmpty {
                triggerTranslation()
                return true
            }
        }
        return false
    }

    // MARK: - Actions & Translation

    func syncControlsFromState() {
        sourceLangPill.customDisplayTitle = selectedSourceLang.shortDisplayName
        targetLangPill.customDisplayTitle = selectedTargetLang.shortDisplayName
        mergeLinesBtn.isToggledOn = autoMergeLines

        let enabled = TranslationService.shared.selectableProfiles
        enginePill.items = enabled.map(\.displayName)
        if let id = selectedEngineID, let idx = enabled.firstIndex(where: { $0.id == id }) {
            enginePill.selectedIndex = idx
        } else {
            enginePill.selectedIndex = 0
        }
        syncPinButton()
    }

    private func syncPinButton() {
        pinBtn.isToggledOn = isPinned
        pinBtn.symbolName = isPinned ? "pin.fill" : "pin"
        pinBtn.toolTip = isPinned
            ? L("当前已固定置顶（点击取消固定，失焦后自动收起）")
            : L("固定在屏幕上（当前失焦自动收起，点击钉住保持显示）")
    }

    private func applyWindowLevelAndPin() {
        guard let win = window else { return }
        ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: true)
        syncPinButton()
    }

    func togglePin() {
        isPinned.toggle()
        ResultWindowKind.textTranslate.isAlwaysOnTop = isPinned
        syncPinButton()
    }

    func toggleMergeLineBreaks() {
        autoMergeLines.toggle()
        mergeLinesBtn.isToggledOn = autoMergeLines
        TranslationService.shared.updateSettings { $0.autoMergeLineBreaks = autoMergeLines }

        let current = sourceTextView.string
        guard !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if autoMergeLines {
            if rawSourceBeforeMerge == nil { rawSourceBeforeMerge = current }
            setSourceTextProgrammatically(TextTranslationPipeline.mergeLineBreaks(current))
        } else if let original = rawSourceBeforeMerge {
            setSourceTextProgrammatically(original)
        }
        updateSourceMetaAndPlaceholder()
        triggerTranslation()
    }

    func applySplitCodeIdentifiers() {
        let current = sourceTextView.string
        guard !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let split = TextTranslationPipeline.splitCodeIdentifiers(current)
        guard split != current else { return }
        rawSourceBeforeMerge = nil
        setSourceTextProgrammatically(split)
        updateSourceMetaAndPlaceholder()
        triggerTranslation()
    }

    func swapLanguages() {
        let sample = sourceTextView.string
        guard let swapped = TranslationLanguageSwap.swap(source: selectedSourceLang, target: selectedTargetLang, sampleText: sample) else {
            topStatusLabel.stringValue = L("自定义目标风格不支持直接互换")
            topStatusLabel.textColor = MSnipUITheme.warning
            relayoutContent()
            return
        }
        selectedSourceLang = swapped.source
        selectedTargetLang = swapped.target
        sourceLangPill.customDisplayTitle = swapped.source.shortDisplayName
        targetLangPill.customDisplayTitle = swapped.target.shortDisplayName
        TranslationService.shared.updateSettings {
            $0.sourceLang = swapped.source
            $0.targetLang = swapped.target
        }
        let existingResult = resultTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if !existingResult.isEmpty, resultBadgeLabel.stringValue.hasPrefix("✓") {
            rawSourceBeforeMerge = nil
            setSourceTextProgrammatically(existingResult)
            updateSourceMetaAndPlaceholder()
        }
        triggerTranslationIfNonEmpty()
    }

    func clearInput() {
        translationTask?.cancel()
        translationToken &+= 1
        rawSourceBeforeMerge = nil
        setSourceTextProgrammatically("")
        resultTextView.string = ""
        resultBadgeLabel.stringValue = ""
        topStatusLabel.stringValue = ""
        updateSourceMetaAndPlaceholder()
        window?.makeFirstResponder(sourceTextView)
    }

    func triggerTranslationIfNonEmpty() {
        guard !sourceTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        triggerTranslation()
    }

    func triggerTranslation() {
        let source = sourceTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            window?.makeFirstResponder(sourceTextView)
            return
        }
        translationTask?.cancel()
        translationToken &+= 1
        let token = translationToken
        resultTextView.string = L("正在翻译…")
        resultBadgeLabel.stringValue = L("正在请求翻译…")
        resultBadgeLabel.textColor = MSnipUITheme.accent
        topStatusLabel.stringValue = ""
        relayoutContent()

        let srcLang = selectedSourceLang
        let dstLang = selectedTargetLang
        let engID = selectedEngineID
        let hostWin = self.window

        translationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let res = try await TranslationService.shared.translateDocument(
                    text: source,
                    sourceOverride: srcLang,
                    targetOverride: dstLang,
                    profileOverrideID: engID,
                    hostWindow: hostWin,
                    onStreamChunk: { [weak self] partial in
                        guard let self, self.translationToken == token else { return }
                        self.resultTextView.string = partial
                    }
                )
                guard !Task.isCancelled, self.translationToken == token else { return }
                self.resultTextView.string = res.translatedText
                let fbNote = res.usedFallback ? L(" (备选)") : ""
                self.resultBadgeLabel.stringValue = "✓ \(res.providerName)\(fbNote) · \(res.elapsedMs)ms"
                self.resultBadgeLabel.textColor = MSnipUITheme.success
                self.relayoutContent()
                self.onRecordHistory?(TextTranslationHistoryItem(
                    sourceText: source,
                    translatedText: res.translatedText,
                    sourceLang: srcLang,
                    targetLang: dstLang,
                    providerName: res.providerName
                ))
            } catch {
                guard !Task.isCancelled, self.translationToken == token else { return }
                self.resultTextView.string = L("翻译未完成：%@\n\n点击右上角设置图标可切换免费的 macOS 原生离线翻译或检查 API Key。", error.localizedDescription)
                self.resultBadgeLabel.stringValue = L("翻译未完成")
                self.resultBadgeLabel.textColor = MSnipUITheme.warning
                self.relayoutContent()
            }
        }
    }

    func copyTranslation(closeAfterIfUnpinned: Bool) {
        let text = resultTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { NSSound.beep(); return }
        ClipboardAndSave.copyText(text)
        topStatusLabel.stringValue = L("✓ 已复制译文")
        topStatusLabel.textColor = MSnipUITheme.success
        relayoutContent()
        if closeAfterIfUnpinned && !isPinned { closeWindow() }
    }

    func performPasteBack() {
        let text = resultTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { NSSound.beep(); return }
        guard let target = sourceApp, !target.isTerminated else {
            copyTranslation(closeAfterIfUnpinned: false)
            return
        }
        guard AXIsProcessTrusted() else {
            needsAccessibilityBanner = true
            relayoutContent()
            ToastHUD.show(message: L("请先授予「辅助功能」权限以支持一键回填"), actionTitle: L("前往授权 ›")) { [weak self] in
                self?.onOpenAccessibilityGuide?()
            }
            return
        }
        let appToRestore = target
        if !isPinned { closeWindow() }
        _ = SelectionTextGrabber.pasteBack(text: text, to: appToRestore)
    }

    func showHistoryMenu() {
        let items = historyItemsProvider?() ?? []
        let menu = NSMenu()
        if items.isEmpty {
            let empty = NSMenuItem(title: L("暂无翻译记录"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for (idx, item) in items.prefix(15).enumerated() {
                let mi = NSMenuItem(title: item.previewLine, action: #selector(pickHistoryItem(_:)), keyEquivalent: "")
                mi.tag = idx
                mi.target = self
                menu.addItem(mi)
            }
            menu.addItem(.separator())
            let clear = NSMenuItem(title: L("清空翻译历史"), action: #selector(clearHistoryMenu), keyEquivalent: "")
            clear.target = self
            menu.addItem(clear)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: historyBtn.bounds.height + 4), in: historyBtn)
    }

    @objc private func pickHistoryItem(_ sender: NSMenuItem) {
        let items = historyItemsProvider?() ?? []
        guard items.indices.contains(sender.tag) else { return }
        let entry = items[sender.tag]
        selectedSourceLang = entry.sourceLang
        selectedTargetLang = entry.targetLang
        sourceLangPill.customDisplayTitle = entry.sourceLang.shortDisplayName
        targetLangPill.customDisplayTitle = entry.targetLang.shortDisplayName
        rawSourceBeforeMerge = nil
        setSourceTextProgrammatically(entry.sourceText)
        resultTextView.string = entry.translatedText
        resultBadgeLabel.stringValue = "✓ \(entry.providerName)"
        resultBadgeLabel.textColor = MSnipUITheme.success
        updateSourceMetaAndPlaceholder()
        relayoutContent()
    }

    @objc private func clearHistoryMenu() {
        onClearHistory?()
    }

    // MARK: - Helpers

    func setSourceTextProgrammatically(_ text: String) {
        isApplyingProgrammaticSourceEdit = true
        sourceTextView.string = text
        isApplyingProgrammaticSourceEdit = false
    }

    func updateSourceMetaAndPlaceholder() {
        let count = sourceTextView.string.count
        sourcePlaceholderLabel.isHidden = (count > 0)
        sourceCountLabel.stringValue = count > 0 ? L("%@ 字", count) : ""
        relayoutContent()
    }

    private func updatePasteBackButtonVisibility() {
        let canPasteBack = (sourceApp != nil && !(sourceApp?.isTerminated ?? true))
        pasteBackBtn.isHidden = !canPasteBack
        if let appName = sourceApp?.localizedName, !appName.isEmpty {
            pasteBackBtn.toolTip = L("将译文直接回填至「%@」的光标或选区处 (⌥↩)", appName)
        }
    }

    private func adjustFontSize(_ step: Int) {
        editorFontSize = (step == 0) ? 13.5 : min(22.0, max(11.0, editorFontSize + CGFloat(step) * 1.5))
        applyFontSize(editorFontSize)
        onFontSizeChanged?(editorFontSize)
    }

    private func applyFontSize(_ size: CGFloat) {
        let font = NSFont.systemFont(ofSize: size)
        sourceTextView?.font = font
        resultTextView?.font = font
        if let para = sourceTextView?.defaultParagraphStyle {
            sourceTextView?.typingAttributes = [.font: font, .foregroundColor: ResultTheme.inkPrimary, .paragraphStyle: para]
            resultTextView?.typingAttributes = [.font: font, .foregroundColor: ResultTheme.inkTrans, .paragraphStyle: para]
        }
    }

    private func resolveInitialFrame(near point: NSPoint, minSize: NSSize) -> NSRect {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return NSRect(x: 200, y: 200, width: 450, height: 326) }
        if isPinned {
            return ResultWindowKind.textTranslate.resolveInitialFrame(
                defaultSize: NSSize(width: 450, height: 326), minSize: minSize, on: screen
            )
        }
        let vf = screen.visibleFrame
        let saved = ResultWindowKind.textTranslate.savedSize
        let w = min(max(minSize.width, saved?.width ?? 450), vf.width - 24)
        let h = min(max(minSize.height, saved?.height ?? 326), vf.height - 24)
        let rawX = point.x + 14
        let rawY = point.y - h - 14
        let x = min(max(vf.minX + 12, rawX), vf.maxX - w - 12)
        let y = min(max(vf.minY + 12, rawY), vf.maxY - h - 12)
        return NSRect(x: round(x), y: round(y), width: round(w), height: round(h))
    }
}
