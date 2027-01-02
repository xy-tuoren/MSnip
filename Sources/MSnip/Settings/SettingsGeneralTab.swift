import AppKit
import Foundation
import MSnipCore

/// 通用设置页控件盒
@MainActor
final class GeneralModeControls {
    var exportFmtPill: GeekDropdownPill?; var export1xSwitch: GeekToggleSwitch?; var terminalAdaptSwitch: GeekToggleSwitch?
    var appearanceSegment: GeekSegmentControl?; var surfaceStyleSegment: GeekSegmentControl?
    var autoUpdateSegment: GeekSegmentControl?
    var captureToolPill: GeekDropdownPill?; var languagePill: GeekDropdownPill?; var themeToggleBtn: GeekButton?
    var gifPresetSegment: GeekSegmentControl?; var mp4ResSegment: GeekSegmentControl?
    var mp4FpsSegment: GeekSegmentControl?; var mp4AudioModeSegment: GeekSegmentControl?
    var recordCursorSwitch: GeekToggleSwitch?; var recordAudioSwitch: GeekToggleSwitch?; var recordMicSwitch: GeekToggleSwitch?
    var recCard: GeekCardView?; var mp4AudioModeRow: GeekFlippedView?; var belowRecContainer: GeekFlippedView?
    var extra = GeneralExtraControls()
}

/// 设置窗口「通用」标签页
extension TranslationSettingsWindow {
    func buildGeneralPage(in page: GeekFlippedView) {
        let cardX: CGFloat = 28, cardW = page.bounds.width - 56, insetX: CGFloat = 16
        let rowH: CGFloat = 44, segH: CGFloat = 28, segY: CGFloat = 8, sectionGap: CGFloat = 20

        let scroll = NSScrollView(frame: page.bounds)
        scroll.autoresizingMask = [.width, .height]
        configureVerticalScroll(scroll)
        let content = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: 904))
        content.autoresizingMask = [.width]
        scroll.documentView = content; page.addSubview(scroll)

        // 1) 系统权限（录屏、辅助功能及按需展示的升级免重授权限入口）
        let permCard = buildPermissionsCard(y: 18, cardX: cardX, cardW: cardW, in: content)

        // 2) 基础
        let baseCard = makeSettingsCard(title: L("基础"), rows: 10, y: permCard.frame.maxY + sectionGap, cardX: cardX, cardW: cardW, in: content)

        modeControls.appearanceSegment = addSegmentRow(
            L("外观模式"), row: 0, width: 276, items: AppAppearanceMode.allCases.map(\.title),
            symbols: ["circle.lefthalf.filled", "sun.max", "moon"], selectedIndex: 2,
            tip: L("切换全应用窗口、悬浮通知与暂存架的外观主题（也可点击右上角一键切换）"), in: baseCard
        ) { [weak self] idx in
            guard AppAppearanceMode.allCases.indices.contains(idx) else { return }
            self?.applyAppearanceMode(AppAppearanceMode.allCases[idx], persist: true)
        }
        modeControls.surfaceStyleSegment = addSegmentRow(
            L("界面质感"), row: 1, width: 276, items: AppSurfaceStyle.allCases.map(\.title), selectedIndex: 0,
            tip: L("经典：纯色与烤瓷高对比界面；磨砂：微颗粒亚克力毛玻璃（全系统一致）；液态玻璃：macOS 26+ 原生折射玻璃，旧系统自动回退晶透磨砂（系统开启「降低透明度」时自动退回经典）"), in: baseCard
        ) { [weak self] idx in
            guard AppSurfaceStyle.allCases.indices.contains(idx) else { return }
            self?.applySurfaceStyle(AppSurfaceStyle.allCases[idx], persist: true)
        }
        autoSnapSegment = addSegmentRow(
            L("截图时自动识别"), row: 2, width: 276, items: [L("关闭"), L("仅窗口"), L("窗口与控件")],
            selectedIndex: AutoSnapMode.windowAndControls.rawValue,
            tip: L("「仅窗口」忽略窗口内的按钮和面板。三种模式都能拖拽框选。截图时按「开 / 关自动识别」（默认 U）可临时切换。"),
            in: baseCard, onSelect: bindIndexedConfig { cfg, idx in
                guard let mode = AutoSnapMode(rawValue: idx), cfg.autoSnapMode != mode else { return false }
                cfg.autoSnapMode = mode; return true
            }
        )
        let dropdownWidth: CGFloat = 160
        let tools = CaptureToolPreference.choices
        modeControls.captureToolPill = addDropdownRow(
            L("框选后默认工具"), row: 3, width: dropdownWidth, symbol: "pencil", items: tools.map(\.title),
            tip: L("选好截图区域后自动启用标注工具。按住空格键拖动可移动选区。"), in: baseCard,
            onSelect: bindIndexedConfig { cfg, idx in
                guard tools.indices.contains(idx), cfg.captureTool != tools[idx] else { return false }
                cfg.captureTool = tools[idx]; return true
            }
        )
        modeControls.languagePill = addDropdownRow(
            L("界面语言"), row: 4, width: dropdownWidth, symbol: "globe", items: MSnipInterfaceLanguage.allCases.map(\.nativeName),
            tip: L("切换 MSnip 的界面语言（重启后生效）；「跟随系统」时按 macOS 首选语言自动选择"), in: baseCard
        ) { idx in
            let all = MSnipInterfaceLanguage.allCases
            guard all.indices.contains(idx), all[idx] != MSnipInterfaceLanguage.current() else { return }
            MSnipInterfaceLanguage.apply(all[idx])
            ToastHUD.show(message: L("界面语言将在重启 MSnip 后切换"), actionTitle: L("立即重启 ›"), essential: true) {
                MSnipRelauncher.relaunch(arguments: ["--settings"])
            }
        }
        loginSwitch = addSwitchRow(L("开机自动启动"), row: 5, in: baseCard) { on in _ = LaunchAtLoginManager.setEnabled(on) }
        let updateModes = AutoUpdateMode.all
        modeControls.autoUpdateSegment = addSegmentRow(
            L("自动更新"), row: 6, width: 276, items: updateModes.map(\.title),
            selectedIndex: Int(AutoUpdateMode.checkOnly.rawValue),
            tip: L("关闭：仅在点击左上角版本号时检查；自动检查（默认）：后台每日静默检查并提醒一次；自动更新：后台静默下载校验，空闲且不掉权限时自动替换重启，或在退出时完成升级"),
            in: baseCard, onSelect: bindIndexedConfig { cfg, idx in
                guard updateModes.indices.contains(idx), cfg.autoUpdateMode != updateModes[idx] else { return false }
                cfg.autoUpdateMode = updateModes[idx]; return true
            }
        )
        menuBarIconSwitch = addBoolSwitchRow(
            L("在菜单栏中显示"), row: 7, isOn: true,
            tip: L("隐藏后快捷键仍然有效；在启动台或访达中再次打开 MSnip 即可回到设置"), in: baseCard, \.showMenuBarIcon
        )
        tipsSwitch = addBoolSwitchRow(L("截图时显示快捷键提示"), row: 8, in: baseCard, \.showShortcutTips)

        let saveY = baseCard.bounds.height - rowH
        baseCard.addHairline(atY: saveY)
        addRowLabel(L("截图保存位置"), y: saveY, height: rowH, in: baseCard)
        let chooseBtn = GeekButton(title: L("更改"), style: .subtle)
        let openDirBtn = GeekButton(title: L("打开"), style: .subtle)
        let openW = openDirBtn.widthFitting(atLeast: 56), chooseW = chooseBtn.widthFitting(atLeast: 56)
        let openX = cardW - insetX - openW
        let chooseX = openX - 8 - chooseW
        saveDirPathLabel = .msnipLabel("~/Pictures/MSnip", size: 12.0, color: GeekTheme.inkSecondary, align: .right, mono: true, truncate: .byTruncatingMiddle)
        saveDirPathLabel.usesSingleLineMode = true
        saveDirPathLabel.cell?.truncatesLastVisibleLine = true
        saveDirPathLabel.toolTip = "~/Pictures/MSnip"
        GeekTheme.placeCentered(saveDirPathLabel, x: 124, width: max(80, chooseX - 124 - 14), centerY: saveY + rowH * 0.5)
        saveDirPathLabel.autoresizingMask = [.width]
        baseCard.addSubview(saveDirPathLabel)

        chooseBtn.frame = NSRect(x: chooseX, y: saveY + segY, width: chooseW, height: segH)
        chooseBtn.autoresizingMask = [.minXMargin]
        chooseBtn.onClick = { [weak self] in self?.chooseQuickSaveDirectory() }
        baseCard.addSubview(chooseBtn)

        openDirBtn.frame = NSRect(x: openX, y: saveY + segY, width: openW, height: segH)
        openDirBtn.autoresizingMask = [.minXMargin]
        openDirBtn.onClick = { [weak self] in
            NSWorkspace.shared.open(ClipboardAndSave.resolveQuickSaveDirectory(preferred: self?.appConfigProvider?().lastSaveDirectory))
        }
        baseCard.addSubview(openDirBtn)

        // 3) 格式与安全（取色和录屏格式分别在截图放大镜和录屏控制栏切换）
        let fmtCard = makeSettingsCard(title: L("格式与安全"), rows: 4, y: baseCard.frame.maxY + sectionGap, cardX: cardX, cardW: cardW, in: content)

        let supportedFmts = CaptureExportFormat.supportedFormats
        modeControls.exportFmtPill = addDropdownRow(
            L("截图保存格式"), row: 0, width: 276, symbol: "photo", items: supportedFmts.map(\.menuTitle),
            tip: L("快存与另存为的默认图片格式（按当前 macOS 原生硬件编码能力自动列出支持格式，低版本系统安全兼容）"), in: fmtCard,
            onSelect: bindIndexedConfig({ cfg, idx in
                let list = CaptureExportFormat.supportedFormats
                guard list.indices.contains(idx) else { return false }
                cfg.exportImageFormat = list[idx]; return true
            }, after: { $0.updateFilenamePreview() })
        )

        modeControls.export1xSwitch = addBoolSwitchRow(
            L("高分屏保存缩为标准尺寸"), row: 1,
            tip: L("仅对保存的图片文件生效：在 Retina 高分屏（2×）上自动缩为 1× 标准尺寸，避免发文档或网页时大一倍并减小体积；普通 1080p 屏与剪贴板原图不受影响"),
            in: fmtCard, \.exportAt1xScale
        )
        modeControls.terminalAdaptSwitch = addBoolSwitchRow(
            L("终端、编辑器与访达粘贴适配"), row: 2, isOn: true,
            tip: L("开启后，独立终端自动粘贴临时 PNG 路径，访达自动粘贴文件；主流编辑器内置终端按 ⌘V 自动适配路径，切回 AI 聊天框/Markdown/微信/浏览器自动保持纯净图像（编辑器自动感应需开启辅助功能；截图时也可按 ⇧⌘C 或 ⌥↩ 强制带路径复制）"),
            in: fmtCard, \.terminalPasteAdaptEnabled
        )
        let kcTip = CredentialVault.hasStableCodeSignature()
            ? L("将翻译与公式 API 密钥存入 macOS 登录钥匙串，本地 JSON 自动脱敏留空")
            : L("将密钥转存至系统钥匙串（提示：建议先在上方「系统权限」开启升级免重授权限，以免更新后反复弹窗）")
        keychainSwitch = addSwitchRow(L("钥匙串加密存储 API 密钥"), row: 3, tip: kcTip, in: fmtCard) { [weak self] on in
            guard let self else { return }
            let saved = self.withAutoCloseSuppressed { self.changeCredentialStorage(to: on) }
            if !saved {
                ToastHUD.show(message: L("密钥存储方式未完全切换"), subtitle: L("请检查钥匙串和配置目录的访问权限"), essential: true)
            }
        }

        let bottomY = appendRecordingAndBackupCards(in: content, startY: fmtCard.frame.maxY + sectionGap, cardX: cardX, cardW: cardW)
        content.frame.size.height = bottomY + 24
    }

    func refreshGeneralPageUI() {
        guard loginSwitch != nil else { return }
        let cfg = appConfigProvider?() ?? AppConfig()
        modeControls.appearanceSegment?.selectedIndex = AppAppearanceMode.allCases.firstIndex(of: appConfigProvider?().appearanceMode ?? GeekTheme.currentMode) ?? 0
        modeControls.surfaceStyleSegment?.selectedIndex = AppSurfaceStyle.allCases.firstIndex(of: appConfigProvider?().surfaceStyle ?? GeekTheme.currentSurfaceStyle) ?? 0
        LaunchAtLoginManager.refreshCache()
        loginSwitch.isOn = LaunchAtLoginManager.isEnabled
        modeControls.autoUpdateSegment?.selectedIndex = Int(cfg.autoUpdateMode.rawValue)
        menuBarIconSwitch?.isOn = cfg.showMenuBarIcon
        tipsSwitch.isOn = cfg.showShortcutTips
        autoSnapSegment.selectedIndex = cfg.autoSnapMode.rawValue
        modeControls.captureToolPill?.selectedIndex = CaptureToolPreference.choices.firstIndex(of: cfg.captureTool) ?? 0
        modeControls.languagePill?.selectedIndex = MSnipInterfaceLanguage.allCases.firstIndex(of: .current()) ?? 0
        keychainSwitch?.isOn = draft.preferKeychainStorage
        let supportedFmts = CaptureExportFormat.supportedFormats
        let resolvedFmt = cfg.exportImageFormat.resolvedForCurrentOS
        if let eIdx = supportedFmts.firstIndex(of: resolvedFmt) { modeControls.exportFmtPill?.selectedIndex = eIdx }
        modeControls.export1xSwitch?.isOn = cfg.exportAt1xScale
        modeControls.terminalAdaptSwitch?.isOn = cfg.terminalPasteAdaptEnabled
        let resolvedDir = ClipboardAndSave.resolveQuickSaveDirectory(preferred: cfg.lastSaveDirectory).path
        saveDirPathLabel.stringValue = resolvedDir.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        saveDirPathLabel.toolTip = resolvedDir

        refreshRecordingControlsUI(with: cfg)
    }

    func refreshPermissionsRows(accessibilityGranted: Bool = RegionDetector.checkAccessibilityPermission(prompt: false),
                                deferScreenCheck: Bool = false) {
        pendingScreenCheck?.cancel()
        pendingScreenCheck = nil
        if activeTab == .shortcuts {
            if !isRecordingHotKey { refreshShortcutsPageUI(accessibilityGranted: accessibilityGranted) }
            return
        }
        retryPriorityHotKeysIfNeeded(with: appConfigProvider?() ?? AppConfig(), accessibilityGranted: accessibilityGranted)
        guard activeTab == .general, screenPermRow != nil else { return }
        if deferScreenCheck && !ScreenCapturer.runtimeVerifiedAccess {
            pendingScreenCheck = Task.detached(priority: .userInitiated) { [weak self] in
                guard !Task.isCancelled else { return }
                let granted = CGPreflightScreenCaptureAccess()
                await self?.showScreenPermission(granted)
            }
        } else {
            showScreenPermission(ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess())
        }

        GeekDotLabel.update(axPermRow, dotColor: accessibilityGranted ? GeekTheme.emerald : GeekTheme.inkMuted, text: L("辅助功能"), detail: accessibilityGranted ? L("已授权") : "")
        axPermBtn.isHidden = accessibilityGranted
    }

    private func showScreenPermission(_ granted: Bool) {
        guard !Task.isCancelled, activeTab == .general else { return }
        pendingScreenCheck = nil
        let ok = granted || ScreenCapturer.runtimeVerifiedAccess
        GeekDotLabel.update(screenPermRow, dotColor: ok ? GeekTheme.emerald : GeekTheme.amber, text: L("屏幕录制"), detail: ok ? L("已授权") : "")
        screenPermBtn.isHidden = ok
    }

    func chooseQuickSaveDirectory() {
        let pickedURL: URL? = withAutoCloseSuppressed {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false; panel.prompt = L("设为保存目录")
            panel.directoryURL = ClipboardAndSave.resolveQuickSaveDirectory(preferred: appConfigProvider?().lastSaveDirectory)
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url = pickedURL else { return }
        onAppConfigMutated? { $0.lastSaveDirectory = url.path }
        refreshGeneralPageUI()
    }

    @inline(never) func addSectionHeader(_ text: String, x: CGFloat, y: CGFloat, in parent: NSView) {
        let lbl = NSTextField.msnipLabel(text, size: 12.0, weight: .semibold, color: GeekTheme.inkSecondary)
        lbl.sizeToFit()
        GeekTheme.placeCentered(lbl, x: x, width: max(180, ceil(lbl.frame.width) + 4), centerY: y + 8.0)
        parent.addSubview(lbl)
    }

    @inline(never) func addRowLabel(_ text: String, y: CGFloat, height: CGFloat, in card: NSView, toolTip: String? = nil, help: GeekButton? = nil) {
        let lbl = NSTextField.msnipLabel(text, size: 13.5, color: GeekTheme.inkPrimary); lbl.sizeToFit()
        lbl.toolTip = toolTip
        GeekTheme.placeCentered(lbl, x: 16, width: lbl.frame.width + (help == nil ? 6 : 0), centerY: y + height * 0.5)
        card.addSubview(lbl)
        if let help {
            help.frame = NSRect(x: lbl.frame.maxX, y: y + (height - 26) * 0.5, width: 26, height: 26)
            card.addSubview(help)
        }
    }

    @inline(never)
    func makeSettingsCard(title: String, rows: Int, y: CGFloat, cardX: CGFloat, cardW: CGFloat, in content: NSView) -> GeekCardView {
        addSectionHeader(title, x: cardX + 16, y: y, in: content)
        let card = GeekSurfaceView.card(frame: NSRect(x: cardX, y: y + 24, width: cardW, height: 44 * CGFloat(rows)))
        card.autoresizingMask = [.width]
        content.addSubview(card)
        return card
    }

    @inline(never)
    func addDynamicSectionCard(
        title: String, rows: Int, cardX: CGFloat, cardW: CGFloat, headerX: CGFloat, in content: NSView
    ) -> (NSTextField, GeekCardView) {
        let hdr = NSTextField.msnipLabel(title, size: 12.0, weight: .semibold, color: GeekTheme.inkSecondary)
        GeekTheme.placeCentered(hdr, x: headerX, width: 180, centerY: 0)
        content.addSubview(hdr)
        let card = GeekSurfaceView.card(frame: NSRect(x: cardX, y: 0, width: cardW, height: 44 * CGFloat(rows)))
        card.autoresizingMask = [.width]
        content.addSubview(card)
        return (hdr, card)
    }

    @inline(never)
    func addCustomDropdownRow(
        _ title: String, row: Int, width: CGFloat, symbol: String? = nil,
        displayTitle: String? = nil, tip: String? = nil, in card: GeekCardView,
        onCustomClick: @escaping (NSView) -> Void
    ) -> GeekDropdownPill {
        let pill = addDropdownRow(title, row: row, width: width, symbol: symbol, items: [], tip: tip, in: card, onSelect: nil)
        if let displayTitle { pill.customDisplayTitle = displayTitle }
        pill.onCustomClick = onCustomClick
        return pill
    }

    @inline(never)
    func bindBoolConfig(
        _ keyPath: WritableKeyPath<AppConfig, Bool>,
        after: (@MainActor (TranslationSettingsWindow) -> Void)? = nil
    ) -> (Bool) -> Void {
        { [weak self] on in
            guard let self else { return }
            self.onAppConfigMutated? { $0[keyPath: keyPath] = on }
            after?(self)
        }
    }

    @inline(never)
    func bindIndexedConfig(
        _ apply: @escaping (inout AppConfig, Int) -> Bool,
        after: (@MainActor (TranslationSettingsWindow) -> Void)? = nil
    ) -> (Int) -> Void {
        { [weak self] idx in
            guard let self else { return }
            if var probe = self.appConfigProvider?(), !apply(&probe, idx) { return }
            self.onAppConfigMutated? { _ = apply(&$0, idx) }
            after?(self)
        }
    }

    @inline(never)
    func addDynSegmentRow(
        _ title: String, cardW: CGFloat, width: CGFloat = 276, items: [String], tip: String? = nil,
        in card: GeekCardView, onSelect: @escaping (Int) -> Void
    ) -> (GeekFlippedView, GeekSegmentControl) {
        let row = makeOCRLatexDynRow(title, cardW: cardW, in: card, tip: tip)
        let seg = GeekSegmentControl(items: items, selectedIndex: 0)
        seg.frame = NSRect(x: cardW - 16 - width, y: 8, width: width, height: 28)
        seg.autoresizingMask = [.minXMargin]
        seg.toolTip = tip
        seg.onSelect = onSelect
        row.addSubview(seg)
        return (row, seg)
    }

    @inline(never)
    func addBoolSwitchRow(
        _ title: String, row: Int, isOn: Bool = false, tip: String? = nil, in card: GeekCardView,
        _ keyPath: WritableKeyPath<AppConfig, Bool>
    ) -> GeekToggleSwitch {
        addSwitchRow(title, row: row, isOn: isOn, tip: tip, in: card, onToggle: bindBoolConfig(keyPath))
    }

    @inline(never)
    func addDynSwitchRow(
        _ title: String, cardW: CGFloat, isOn: Bool = true, tip: String? = nil, in card: GeekCardView,
        onToggle: @escaping (Bool) -> Void
    ) -> (GeekFlippedView, GeekToggleSwitch) {
        let row = makeOCRLatexDynRow(title, cardW: cardW, in: card, tip: tip)
        let sw = GeekToggleSwitch(isOn: isOn)
        sw.toolTip = tip
        sw.frame = NSRect(x: cardW - 16 - 38, y: 11, width: 38, height: 22)
        sw.autoresizingMask = [.minXMargin]
        sw.onToggle = onToggle
        row.addSubview(sw)
        return (row, sw)
    }

    @inline(never)
    func addSwitchRow(
        _ title: String, row: Int, isOn: Bool = false, tip: String? = nil, help: GeekButton? = nil, in card: GeekCardView,
        onToggle: @escaping (Bool) -> Void
    ) -> GeekToggleSwitch {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip, help: help)
        let sw = GeekToggleSwitch(isOn: isOn)
        sw.toolTip = tip
        sw.frame = NSRect(x: card.bounds.width - 16 - 38, y: y + 11, width: 38, height: 22)
        sw.autoresizingMask = [.minXMargin]
        sw.onToggle = onToggle
        card.addSubview(sw)
        return sw
    }

    @inline(never)
    func addSegmentRow(
        _ title: String, row: Int, width: CGFloat, items: [String], symbols: [String]? = nil,
        selectedIndex: Int = 0, mono: Bool = false, tip: String? = nil, in card: GeekCardView,
        onSelect: @escaping (Int) -> Void
    ) -> GeekSegmentControl {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let seg = GeekSegmentControl(items: items, symbols: symbols, selectedIndex: selectedIndex, mono: mono)
        seg.toolTip = tip
        seg.frame = NSRect(x: card.bounds.width - 16 - width, y: y + 8, width: width, height: 28)
        seg.autoresizingMask = [.minXMargin]
        seg.onSelect = onSelect
        card.addSubview(seg)
        return seg
    }

    @inline(never)
    func addDropdownRow(
        _ title: String, row: Int, width: CGFloat, symbol: String? = nil, items: [String],
        selectedIndex: Int = 0, tip: String? = nil, in card: GeekCardView,
        onSelect: ((Int) -> Void)?
    ) -> GeekDropdownPill {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let pill = GeekDropdownPill(symbol: symbol, items: items, selectedIndex: selectedIndex)
        pill.helpText = tip
        pill.frame = NSRect(x: card.bounds.width - 16 - width, y: y + 8, width: width, height: 28)
        pill.autoresizingMask = [.minXMargin]
        pill.onSelect = onSelect
        card.addSubview(pill)
        return pill
    }

    func revealConfigDirectory() {
        flushActiveSettingsPage()
        if !FileManager.default.fileExists(atPath: AppConfig.configURL.path) { appConfigProvider?().save() }
        NSWorkspace.shared.open(AppConfig.configURL.deletingLastPathComponent())
    }
}
