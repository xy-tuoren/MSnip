#if DEBUG
import AppKit
import Carbon
import MSnipCore

/// 通过实际窗口和表单事件核对持久化次数，所有凭据和文件操作都由内存替身承接。
@MainActor
enum DebugSettingsPersistenceAudit {
    static func run() -> [String] {
        var profile = TranslationProviderProfile.makePreset(.openAICompatible)
        profile.isEnabled = false
        profile.apiKey = " fixture-key "
        var translation = TranslationSettingsConfig(profiles: [profile])
        var ocr = OCRRecognitionConfig(), latex = LatexRecognitionConfig()
        ocr.baiduSecretKey = " fixture-ocr "
        latex.simpleTexToken = " fixture-latex "
        var writes: [String] = [], notifications = 0
        var failOCR = false, failTranslation = false, readModes: [Bool] = []
        let settings = TranslationSettingsWindow()
        settings.persistence = SettingsPersistence(
            loadTranslation: { translation },
            loadOCR: { readModes.append(translation.preferKeychainStorage); return ocr },
            loadLatex: { readModes.append(translation.preferKeychainStorage); return latex },
            saveTranslation: {
                writes.append("translation")
                guard !failTranslation else { return false }
                translation = $0
                return true
            },
            saveOCR: { config, keychain, _ in
                writes.append(keychain ? "ocr.keychain" : "ocr.file")
                guard !failOCR else { return false }
                ocr = config
                return true
            },
            saveLatex: { config, keychain, _ in latex = config; writes.append(keychain ? "latex.keychain" : "latex.file"); return true },
            notify: { notifications += 1 }, saveWindowSize: { _ in })
        var appConfig = AppConfig()
        appConfig.hotKeysEnabled = false  // 扫描页不向 Carbon 注册任何热键
        settings.appConfigProvider = { appConfig }
        settings.onAppConfigMutated = { $0(&appConfig); writes.append("app") }
        let event = Notification(name: NSWindow.didResignKeyNotification)
        var failures: [String] = []
        func expect(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
        func expectEvents(_ expected: [String], _ count: Int, _ message: String) {
            expect(writes == expected && notifications == count, "\(message) (writes=\(writes), notifications=\(notifications))")
            writes.removeAll(); notifications = 0
        }

        settings.prepareToShow(tab: .general)
        if let toggle = settings.modeControls.extra.autoAddScreenshotsToShelfSwitch {
            let legacy = try? JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
            expect(toggle.isOn && legacy?.autoAddScreenshotsToShelf == true, "Existing configurations should include screenshots")
            for on in [false, true] {
                toggle.onToggle?(on)
                settings.refreshGeneralPageUI()
                let data = try? JSONEncoder().encode(appConfig)
                let roundTrip = data.flatMap { try? JSONDecoder().decode(AppConfig.self, from: $0) }
                expect(toggle.isOn == on && roundTrip?.autoAddScreenshotsToShelf == on, "Shelf setting must round-trip")
                expectEvents(["app"], 0, "Save each shelf change once")
            }
        } else { failures.append("Missing screenshot automation switch") }
        if let cursorToggle = settings.modeControls.captureCursorSwitch {
            let legacy = try? JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
            let invalid = try? JSONDecoder().decode(AppConfig.self, from: Data(#"{"showCursorInScreenshot":"yes"}"#.utf8))
            expect(!cursorToggle.isOn && !appConfig.showCursorInScreenshot
                   && legacy?.showCursorInScreenshot == false && invalid?.showCursorInScreenshot == false,
                   "Screenshot cursor must default to off")
            expect(GeekAccessibility.name(of: cursorToggle) == L("截图时显示鼠标光标"),
                   "Screenshot cursor switch must expose its row label")
            for on in [true, false] {
                cursorToggle.onToggle?(on)
                settings.refreshGeneralPageUI()
                let data = try? JSONEncoder().encode(appConfig)
                let roundTrip = data.flatMap { try? JSONDecoder().decode(AppConfig.self, from: $0) }
                expect(cursorToggle.isOn == on && appConfig.showCursorInScreenshot == on && roundTrip?.showCursorInScreenshot == on,
                       "Screenshot cursor setting must round-trip")
                expectEvents(["app"], 0, "Save each screenshot cursor change once")
            }
            let allowedModes = [OverlayQuickLaunchMode.standard, .quickOCR, .quickSilentOCR,
                                .quickTranslate, .quickLongShot, .quickLatex, .quickRecord]
                .filter(\.allowsScreenshotCursor)
            expect(allowedModes == [.standard], "Only standard screenshot overlay should freeze the pointer")
        } else { failures.append("Missing screenshot cursor switch") }
        // 只有一个持久化选项。旧开关与未知值都能回退，不把刷新 UI 当成用户操作。
        func decodedMode(_ json: String) -> AutoSnapMode? {
            (try? JSONDecoder().decode(AppConfig.self, from: Data(json.utf8)))?.autoSnapMode
        }
        expect(decodedMode("{}") == .windowAndControls, "Auto-detect default")
        expect(decodedMode(#"{"autoSnapEnabled":true}"#) == .windowAndControls, "Legacy auto-detect on")
        expect(decodedMode(#"{"autoSnapEnabled":false}"#) == .off, "Legacy auto-detect off")
        expect(decodedMode(#"{"autoSnapMode":99,"autoSnapEnabled":false}"#) == .off, "Unknown auto-detect mode")
        expect(decodedMode(#"{"autoSnapMode":1,"autoSnapEnabled":false}"#) == .windowOnly, "New mode takes precedence")
        for mode in [AutoSnapMode.windowOnly, .off, .windowAndControls] {
            let control = settings.autoSnapSegment!
            let segment = control.segmentRects()[mode.rawValue]
            let point = control.convert(CGPoint(x: segment.midX, y: segment.midY), to: nil)
            guard let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                               windowNumber: control.window?.windowNumber ?? 0, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1) else {
                failures.append("Could not create auto-detect click")
                continue
            }
            control.mouseDown(with: click)
            control.mouseDown(with: click)
            expect(appConfig.autoSnapMode == mode, "Auto-detect selection must update the app config")
            if let data = try? JSONEncoder().encode(appConfig),
               let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                expect((saved["autoSnapEnabled"] as? Bool) == (mode != .off), "Keep legacy auto-detect key for downgrades")
                expect(decodedMode(String(decoding: data, as: UTF8.self)) == mode, "Auto-detect mode must round-trip")
            } else { failures.append("Could not encode auto-detect settings") }
            control.selectedIndex = (mode.rawValue + 1) % 3
            settings.refreshGeneralPageUI()
            expect(control.selectedIndex == mode.rawValue, "Reload saved auto-detect mode")
            expectEvents(["app"], 0, "Save each auto-detect change exactly once")
        }
        if let pill = settings.modeControls.captureToolPill {
            let tools = CaptureToolPreference.choices
            expect(appConfig.captureTool == .none && pill.selectedIndex == 0, "No capture tool by default")
            for json in [#"{"lastTool":3}"#, #"{"captureTool":99}"#, #"{"captureTool":10}"#] {
                let decoded = try? JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
                expect(decoded?.captureTool == CaptureToolPreference.none, "Legacy or unsupported capture tools must remain off")
            }
            expect(GeekAccessibility.name(of: pill) == L("框选后默认工具") && pill.items == tools.map(\.title)
                   && tools.contains(.lastUsed) && tools.contains(.fixed(.rect)) && !tools.contains(.fixed(.eraser)),
                   "Wrong capture tool label or choices")
            let original = appConfig.annotations
            for (index, tool) in tools.enumerated() {
                pill.onSelect?(index)
                pill.onSelect?(index)
                let data = try? JSONEncoder().encode(appConfig)
                let saved = data.flatMap { try? JSONDecoder().decode(AppConfig.self, from: $0) }
                expect(saved?.captureTool == tool && appConfig.annotations == original, "Capture tool must persist independently")
                pill.selectedIndex = -1
                settings.refreshGeneralPageUI()
                expect(pill.selectedIndex == index && (pill.accessibilityValue() as? String) == tool.title,
                       "Reload the selected capture tool")
                expectEvents(index == 0 ? [] : ["app"], 0, "Only a changed capture tool should be saved")
            }
            pill.onSelect?(0)
            expect(appConfig.captureTool == .none, "Allow disabling the capture tool")
            expectEvents(["app"], 0, "Save the disabled capture tool once")
        } else { failures.append("Missing capture tool menu") }
        for tab in TranslationSettingsWindow.SettingsTab.allCases {
            settings.switchTab(tab)
            settings.windowDidResignKey(event)
        }
        settings.windowWillClose(event)
        expectEvents([], 0, "Browsing, losing focus and closing must not save")
        expect(translation.profiles == [profile], "Browsing must preserve disabled services and their original fields")

        let second = TranslationProviderProfile.makePreset(.googleFree)
        translation.profiles.append(second)
        settings.prepareToShow(tab: .translation)
        // 翻译窗在设置打开期间独立更新偏好，改名不能将旧快照写回。
        translation.targetLang = .ja
        translation.autoMergeLineBreaks = true
        translation.activeProfileID = second.id
        translation.compareProfileIDs = [second.id, profile.id]
        settings.nameField.stringValue = "Renamed fixture"
        settings.controlTextDidEndEditing(Notification(name: NSText.didEndEditingNotification, object: settings.nameField))
        settings.switchTab(.ocrAndLatex)
        expectEvents(["translation"], 1, "Editing a service must save and notify once")
        expect(translation.targetLang == .ja && translation.autoMergeLineBreaks &&
               translation.activeProfileID == second.id && translation.compareProfileIDs == [second.id, profile.id],
               "Renaming a profile must preserve changes from another window")
        expect(translation.profiles[0].name == "Renamed fixture" && translation.profiles[0].apiKey == profile.apiKey,
               "Renaming must preserve the original credential")

        settings.ocrLatex.ocrVisionModelField?.stringValue = "fixture-model"
        settings.switchTab(.general)
        settings.windowDidResignKey(event)
        expect(ocr.visionModelOverride == "fixture-model", "Leaving the OCR tab must commit its active field")
        expectEvents(["ocr.file"], 1, "An OCR edit must not write translation or LaTeX")

        settings.switchTab(.ocrAndLatex)
        settings.ocrLatex.ocrVisionModelField?.stringValue = "second-model"
        settings.ocrLatex.latexVisionModelField?.stringValue = "formula-model"
        settings.switchTab(.general)
        expectEvents(["ocr.file", "latex.file"], 1, "One form commit must coalesce two changed domains into one notification")

        failTranslation = true
        expect(!settings.changeCredentialStorage(to: true) && !translation.preferKeychainStorage &&
               !settings.keychainSwitch.isOn && settings.footerTipLabel.stringValue == L("自动保存"),
               "A rejected storage change must reset the switch and the draft")
        expectEvents(["translation"], 0, "A rejected storage change must not migrate OCR or LaTeX")
        failTranslation = false
        readModes.removeAll()
        failOCR = true
        expect(!settings.changeCredentialStorage(to: true), "Partial migration must be reported")
        expect(readModes == [false, false] && translation.preferKeychainStorage, "Migration must read both domains in their original mode")
        expectEvents(["translation", "ocr.keychain", "latex.keychain"], 1, "Enabling keychain must migrate both domains")
        settings.isPinned = false
        expect(!settings.canAutoCloseSettings, "An unsaved OCR draft on an inactive tab must prevent automatic close")
        failOCR = false
        settings.windowDidResignKey(event)
        expectEvents(["ocr.keychain"], 1, "Retry only the recognition domain whose save failed")
        expect(settings.canAutoCloseSettings, "A successful retry must release the draft protection")
        readModes.removeAll()
        failOCR = true
        expect(!settings.changeCredentialStorage(to: false), "Failed migration out must be reported")
        expect(translation.preferKeychainStorage && readModes == [true, true], "Failed migration must keep the former read mode")
        expectEvents(["ocr.file", "latex.file", "latex.keychain"], 0, "A partial migration out must restore the previously committed domain")
        failOCR = false
        expect(settings.changeCredentialStorage(to: false), "Retry migration after restoring access")
        expectEvents(["ocr.file", "latex.file", "translation"], 1, "Disable vault reads after durable file writes")
        expect(!translation.preferKeychainStorage && ocr.baiduSecretKey == " fixture-ocr " && latex.simpleTexToken == " fixture-latex ",
               "Migrating both ways must preserve recognition credentials")
        settings.windowWillClose(event)
        expectEvents([], 0, "Closing after migration must not write again")

        // 下一组单服务用例不沿用上面的双引擎和默认服务。
        translation = TranslationSettingsConfig(profiles: [profile])
        // 每个入口各用一个新窗口。普通切页、权限通知都不能顺带构建或扫描别的页面。
        typealias Tab = TranslationSettingsWindow.SettingsTab
        for tab in Tab.allCases {
            let fresh = TranslationSettingsWindow()
            fresh.persistence = settings.persistence
            fresh.appConfigProvider = { appConfig }
            var suspensions = 0
            fresh.onBeginHotKeyRecording = { suspensions += 1 }
            fresh.prepareToShow(tab: tab)
            guard let first = fresh.loadedPages[tab], let win = fresh.window else {
                failures.append("Missing settings page for direct entry to \(tab)"); continue
            }
            expect(fresh.loadedPages.count == 1 && !first.isHidden && first.window === win
                   && fresh.tabSegment.selectedIndex == tab.rawValue, "Direct entry must mount only \(tab)")
            let entryScan = fresh.shortcutAudit.pendingScan
            expect((entryScan != nil) == (tab == .shortcuts) && suspensions == 0,
                   "Only Shortcuts should schedule a scan, without suspending hotkeys while reading preferences")
            fresh.refreshOCRAndLatexUI()  // 模拟权限通知
            expect(fresh.ocrLatex.hasLoadedConfigs == (tab == .ocrAndLatex), "Load recognition settings only on the OCR tab")
            switch tab {
            case .general:
                var active = false, retries = 0
                fresh.isPriorityTapActiveProvider = { active }
                fresh.onReapplyHotKeys = { active = true; retries += 1 }
                appConfig.hotKeysEnabled = true; appConfig.forcePriorityHotKeys = true
                fresh.isPriorityTapSuspendedProvider = { true }
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                expect(retries == 0 && !active, "Settings refresh must respect a suspended event tap")
                fresh.isPriorityTapSuspendedProvider = { false }
                fresh.refreshPermissionsRows(accessibilityGranted: false)
                expect(retries == 0, "Wait for Accessibility permission before retrying priority hotkeys")
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                expect(retries == 1 && suspensions == 0 && fresh.shortcutAudit.pendingScan == nil && fresh.hotKeyEnableSwitch == nil,
                       "Recover priority hotkeys without building or scanning the Shortcuts tab")
                appConfig.hotKeysEnabled = false; appConfig.forcePriorityHotKeys = false
            case .shortcuts:
                expect(fresh.hotKeyEnableSwitch?.isOn == false, "Direct Shortcuts entry must show the configured switch")
                fresh.switchShortcutSubMode(1)
            case .ocrAndLatex:
                expect(fresh.ocrLatex.ocrVisionModelField?.stringValue == ocr.visionModelOverride,
                       "Direct OCR entry must load the configured model")
                failures += auditSelectionHelp(fresh)
            case .translation:
                expect(fresh.apiKeySecureField?.stringValue == profile.apiKey && fresh.removeBtn?.isEnabled == false,
                       "Direct Models entry must show the selected profile and protect the last service")
            }

            win.setContentSize(TranslationSettingsWindow.minWindowSize)
            let next: Tab = tab == .general ? .translation : .general
            fresh.switchTab(next)
            let compactFrame = TranslationSettingsWindow.pageFrame(for: TranslationSettingsWindow.minWindowSize)
            expect(first.isHidden && fresh.loadedPages[next]?.frame == compactFrame, "First visit after resizing must fit the window")
            expect(compactFrame.minY == fresh.topBarView.frame.maxY && compactFrame.maxY == fresh.footerBarView.frame.minY,
                   "The resized settings page must meet both bars without gaps or overlap")
            if tab == .general {
                // 最窄窗口也要能切换全部标签，并区分手动检查和打开更新。
                var actions: [String] = []
                fresh.onCheckForUpdatesNow = { actions.append("check") }
                fresh.onOpenUpdatePage = { actions.append("open") }
                for version in [nil, "1.2.3", nil] {
                    fresh.refreshAvailableUpdate(version)
                    let tabs = fresh.tabSegment!, brand = fresh.brandTitleView!
                    expect(brand.frame.maxX <= tabs.frame.minX && tabs.frame.maxX <= fresh.modeControls.themeToggleBtn!.frame.minX
                           && tabs.proportionalFittingWidth <= tabs.frame.width && tabs.frame.height >= 34,
                           "Settings tabs must fit between the version and theme controls without shrinking their click height")
                    expect(brand.bounds.contains(brand.interactiveRect) && brand.accessibilityPerformPress(),
                           "The version action must remain reachable at the minimum window size")
                }
                expect(actions == ["check", "open", "check"], "The version action must follow the available update")
                expect(tabPressRestoresAppearance(fresh.tabSegment),
                       "Settings tabs must show one selection while hovering, pressing and dragging across tabs")
            }
            if tab == .shortcuts {
                fresh.shortcutAudit.snapshot = .empty
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                expect(entryScan?.isCancelled == true && fresh.shortcutAudit.pendingScan == nil,
                       "Leaving Shortcuts cancels the scan and permission updates must not restart it")
            }
            fresh.switchTab(tab)
            expect(fresh.loadedPages.count == 2 && fresh.loadedPages[tab] === first && !first.isHidden
                   && fresh.loadedPages[next]?.isHidden == true, "Revisiting \(tab) must reuse its page")
            if tab == .shortcuts {
                expect(fresh.shortcutModeSegment?.selectedIndex == 1, "Keep the shortcut subpage on return")
                fresh.switchTab(.ocrAndLatex)
                fresh.ocrLatex.textTransHotKeyBtn?.onClick?()
                expect(fresh.activeTab == .shortcuts && fresh.shortcutModeSegment.selectedIndex == 0 && !fresh.globalShortcutsBox.isHidden,
                       "The text translation shortcut link must open Global Hotkeys")
                if let pill = fresh.hotKeyPills[.textTranslate] {
                    expect(pill.visibleRect.contains(pill.bounds), "Reveal the text translation hotkey in the scroll viewport")
                } else { failures.append("Missing text translation hotkey") }
                let linkScan = fresh.shortcutAudit.pendingScan
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                expect(linkScan != nil && linkScan == fresh.shortcutAudit.pendingScan && suspensions == 0,
                       "The shortcut link and subsequent refresh must share a single scan")
                let manual = fresh.rescanHotKeyConflicts()
                expect(linkScan?.isCancelled == true && fresh.shortcutAudit.snapshot === manual,
                       "A manual scan takes precedence over the pending scan")
                fresh.scheduleHotKeyScan()
            }
            expectEvents([], 0, "Direct entry and navigation must not write settings")

            if tab == .translation { fresh.nameField.stringValue = "Close fixture" }
            if tab == .ocrAndLatex { fresh.ocrLatex.ocrVisionModelField?.stringValue = "close-fixture" }
            let closingScan = fresh.shortcutAudit.pendingScan
            fresh.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: win))
            if tab == .shortcuts {
                expect(closingScan?.isCancelled == true && fresh.shortcutAudit.pendingScan == nil,
                       "Closing settings must cancel the pending scan")
            }
            switch tab {
            case .translation:
                expect(translation.profiles.first?.name == "Close fixture", "Closing Models must commit the active field")
                expectEvents(["translation"], 1, "Save only the edited service on close")
            case .ocrAndLatex:
                expect(ocr.visionModelOverride == "close-fixture", "Closing OCR must commit the active field")
                expectEvents(["ocr.file"], 1, "Save only the edited recognition config on close")
            default: expectEvents([], 0, "Closing an unedited tab must not write settings")
            }
        }

        // 没打开过「模型与服务」页就在「识字与翻译」页换默认翻译引擎：服务列表还没建，不能崩溃，也不能顺带建页
        var engines = [TranslationProviderProfile.makePreset(.openAICompatible), TranslationProviderProfile.makePreset(.openAICompatible)]
        for i in engines.indices { engines[i].apiKey = "fixture-key" }
        let pending = TranslationProviderProfile(name: "Custom", kind: .openAICompatible,
            endpoint: "https://translation.example/v1", model: "test", customHeadersJSON: #"{"User-Agent":"fixture"}"#)
        engines.append(pending)
        var pickConfig = TranslationSettingsConfig(profiles: engines)
        let picker = TranslationSettingsWindow()
        picker.persistence = SettingsPersistence(
            loadTranslation: { pickConfig }, loadOCR: { ocr }, loadLatex: { latex },
            saveTranslation: { pickConfig = $0; return true },
            saveOCR: { _, _, _ in true }, saveLatex: { _, _, _ in true },
            notify: {}, saveWindowSize: { _ in })
        picker.appConfigProvider = { appConfig }
        picker.prepareToShow(tab: .ocrAndLatex)
        if picker.ocrLatex.transEnginePill?.onCustomClick != nil {
            picker.selectTranslationEngine(profileID: engines[1].id)
            expect(pickConfig.activeProfileID == engines[1].id && picker.loadedPages[.translation] == nil,
                   "Picking the default engine before opening Models must save it without building that tab")
            picker.selectTranslationEngine(profileID: pending.id)
            picker.switchTab(.translation)
            expect(picker.tableView?.selectedRow == 1, "Models must show the engine picked on the OCR tab")
            picker.tableView.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            picker.onSetAsPrimaryClicked()
            expect(picker.setDefaultBtn.isHidden && !picker.setDefaultBtn.isEnabled && picker.testBtn.title == L("测试并启用")
                   && pickConfig.activeProfileID == engines[1].id, "An unverified service must not have a shortcut to activation")
            let success = (ok: true, message: "OK")
            picker.finishProfileTest((false, "HTTP 401"), tested: pending)
            expect(pickConfig.activeProfileID == engines[1].id && !pickConfig.profiles[2].isConfiguredReady,
                   "A failed test must keep the previous service")
            picker.modelField.stringValue = "other"
            picker.finishProfileTest(success, tested: pending)
            expect(picker.draft.profiles[2].model == "other" && !picker.draft.profiles[2].isConfiguredReady,
                   "Ignore a late result for a different model, even before editing ends")
            picker.modelField.stringValue = pending.model
            picker.commitCurrentFormEdits()
            let save = picker.persistence.saveTranslation
            picker.persistence.saveTranslation = { _ in false }
            picker.finishProfileTest(success, tested: pending)
            picker.persistence.saveTranslation = save
            picker.flushActiveSettingsPage()
            expect(picker.draft == pickConfig && pickConfig.activeProfileID == engines[1].id && !pickConfig.profiles[2].isConfiguredReady,
                   "A failed save must not leave a pending activation in the draft")
            picker.finishProfileTest(success, tested: pending)
            expect(pickConfig.resolvedActiveProfile?.id == pending.id && !picker.setDefaultBtn.isHidden
                   && picker.testBtn.title == L("测试连接"), "Successful keyless activation must match actual dispatch")
            picker.extraField2.stringValue = "{}"
            picker.controlTextDidChange(Notification(name: NSText.didChangeNotification, object: picker.extraField2))
            expect(picker.setDefaultBtn.isHidden && picker.draft.profiles[2].configurationIssue == .needsVerification,
                   "Changing headers must immediately invalidate the keyless service")
        } else { failures.append("Missing default translation engine picker") }
        picker.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: picker.window))

        // 录入热键期间会临时挂起底层事件监听（tapActive = false），已获辅助功能权限时顶部不得误报「需要辅助功能权限」或弹出「去授权」
        var recCfg = AppConfig()
        recCfg.hotKeysEnabled = true
        recCfg.forcePriorityHotKeys = true
        var tapActive = true
        let recWin = TranslationSettingsWindow()
        recWin.persistence = settings.persistence
        recWin.appConfigProvider = { recCfg }
        recWin.isPriorityTapActiveProvider = { tapActive }
        recWin.onBeginHotKeyRecording = { tapActive = false }
        recWin.onEndHotKeyRecording = { tapActive = true }
        recWin.prepareToShow(tab: .shortcuts)
        tapActive = false
        recWin.isPriorityTapSuspendedProvider = { true }
        recWin.refreshShortcutsPageUI(accessibilityGranted: true)
        expect(recWin.shortcutAudit.priorityPermBtn?.isHidden == true &&
               recWin.shortcutAudit.priorityStatusLabel?.stringValue == L("已暂停"),
               "Suspended input monitoring should not prompt the user to grant Accessibility")
        recWin.isPriorityTapSuspendedProvider = { false }
        // 已打开优先接管但只绑定双击修饰键时，刷新权限不能反复拆装只读监听。
        let savedBindings = recCfg
        for action in GlobalHotKeyAction.allCases { recCfg.setGlobalCombo(nil, for: action) }
        recCfg.setGlobalCombo(KeyCombo.modifierDoubleTap(carbonModifier: UInt32(optionKey)), for: .capture)
        var retried = false
        recWin.onReapplyHotKeys = { retried = true }
        for granted in [true, false] {
            recWin.refreshShortcutsPageUI(accessibilityGranted: granted)
            expect(!retried && recWin.shortcutAudit.priorityPermBtn?.isHidden == true &&
                   recWin.shortcutAudit.priorityStatusLabel?.stringValue == L("无需接管"),
                   "Modifier-only shortcuts must not prompt for or retry priority override")
        }
        recWin.onReapplyHotKeys = nil
        recCfg = savedBindings
        tapActive = true
        recWin.refreshShortcutsPageUI(accessibilityGranted: true)
        let beforeRecording = recWin.shortcutAudit.pendingScan
        recWin.hotKeyPills[.capture]?.onClick?()
        expect(beforeRecording?.isCancelled == true && recWin.shortcutAudit.pendingScan == nil,
               "Starting a recording must replace the background scan with a current snapshot")
        recWin.refreshShortcutsPageUI(accessibilityGranted: true)
        expect(recWin.isRecordingHotKey && !tapActive && recWin.shortcutAudit.priorityPermBtn?.isHidden == true,
               "Pausing priority tap for hotkey recording must not show false Accessibility warning when already granted")
        recWin.refreshShortcutsPageUI(accessibilityGranted: false)
        if let permBtn = recWin.shortcutAudit.priorityPermBtn, let statusLbl = recWin.shortcutAudit.priorityStatusLabel {
            expect(!permBtn.isHidden && statusLbl.frame.maxX <= permBtn.frame.minX,
                   "Missing Accessibility must still show authorize button without overlapping status text")
        } else { failures.append("Missing priority takeover status controls") }
        var committed = false
        recWin.shortcutAudit.pendingSingleCommit = { committed = true }
        recWin.isPinned = true
        recWin.windowDidResignKey(event)
        expect(!recWin.isRecordingHotKey && tapActive && !committed && recWin.shortcutAudit.pendingSingleCommit == nil,
               "Losing focus must discard an unfinished shortcut and restore global hotkeys even when pinned")
        recWin.switchShortcutSubMode(1)
        recWin.canvasKeyPills.values.first?.onClick?()
        expect(recWin.isRecordingHotKey, "Missing canvas shortcut recording fixture")
        recWin.windowDidResignKey(event)
        expect(!recWin.isRecordingHotKey && tapActive, "Losing focus must also end canvas shortcut recording")
        recWin.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: recWin.window))
        failures += auditStatusMenu()
        failures += auditSigningRow()
        failures += auditHotKeyFallback()
        failures += auditModifierHotKeys()
        failures += auditAppSwitch()
        failures += auditTranslationSwitch()
        failures += auditTranslationOutsideClicks()
        failures += auditAnnotationPreferences()
        failures += auditCaptureTool()
        failures += auditCrosshair()
        failures += auditSpaceWindowSnap()
        failures += auditPolylineInput()
        failures += auditToolbarSymbols()
        return failures
    }

    /// 只模拟界面读到的权限和快捷键，不改变系统授权或注册全局热键。
    private static func auditSelectionHelp(_ settings: TranslationSettingsWindow) -> [String] {
        let state = settings.ocrLatex
        guard let toggle = state.selectionBubbleSwitch, let help = state.selectionHelpButton,
              let permission = state.selectionPermissionRow, let next = state.selectionCompactRow,
              let label = state.selectionCard?.subviews.compactMap({ $0 as? NSTextField }).first
        else { return ["Missing selection help controls"] }
        let provider = settings.appConfigProvider, wasOn = toggle.isOn
        defer {
            settings.appConfigProvider = provider
            toggle.isOn = wasOn
            settings.relayoutOCRLatexCards()
        }
        var config = AppConfig()
        let key = GlobalHotKeyAction.textTranslate.rawValue
        config.globalHotKeyOverrides[key] = .custom(KeyCombo(keyCode: UInt32(kVK_F4), carbonModifiers: 0))
        settings.appConfigProvider = { config }
        toggle.isOn = true
        let end = settings.layoutTranslateSection(topY: 18, accessibilityGranted: true)
        guard !help.isHidden, permission.isHidden, next.frame.minY == 44,
              help.frame.minX >= label.frame.maxX, help.frame.maxX < toggle.frame.minX, help.frame.midY == toggle.frame.midY,
              help.toolTip == config.selectionHelp, help.toolTip?.contains("F4") == true,
              help.accessibilityLabel() == L("划词工具条帮助"), help.accessibilityHelp() == help.toolTip, help.onClick != nil
        else { return ["Selection help must sit next to the label, use the current shortcut and take no extra row"] }
        config.hotKeysEnabled = false
        let menuHelp = config.selectionHelp
        settings.refreshTextTranslateHotKeyBadge()
        guard help.toolTip == menuHelp, !menuHelp.contains("F4") else { return ["Disabled shortcuts must use the menu hint"] }
        config.hotKeysEnabled = true
        config.globalHotKeyOverrides[key] = .custom(KeyCombo(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(cmdKey), isDoubleTap: true))
        settings.refreshTextTranslateHotKeyBadge()
        guard help.toolTip == menuHelp, help.accessibilityHelp() == menuHelp else { return ["Double Copy must keep the menu hint"] }
        let missing = settings.layoutTranslateSection(topY: 18, accessibilityGranted: false)
        guard help.isHidden, !permission.isHidden, permission.frame.minY == 44,
              next.frame.minY == permission.frame.maxY, missing - end == permission.frame.height,
              permission.subviews.contains(where: { $0 is GeekButton && !$0.isHidden })
        else { return ["Missing Accessibility permission must keep the grant button visible"] }
        toggle.isOn = false
        _ = settings.layoutTranslateSection(topY: 18, accessibilityGranted: false)
        return help.isHidden && permission.isHidden && next.isHidden ? [] : ["Disabled selection must hide help and permission controls"]
    }

    /// Debug 包通常没有证书行。只切换界面状态，不读取钥匙串或触发证书操作。
    private static func auditSigningRow() -> [String] {
        let settings = TranslationSettingsWindow()
        let host = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: 840, height: 180))
        let card = settings.buildPermissionsCard(y: 0, cardX: 0, cardW: host.bounds.width, in: host, signing: .enabled(canRemove: true))
        guard let row = card.subviews.compactMap({ $0 as? GeekCustomDrawView }).last,
              let action = card.subviews.compactMap({ $0 as? GeekButton }).first(where: { $0.title == L("移除证书") }) else {
            return ["Missing local certificate row"]
        }
        func fits(_ status: String) -> Bool {
            let w = GeekTheme.measureTextWidth(status, font: .systemFont(ofSize: 12.5, weight: .medium))
            return action.frame.midY == row.frame.midY && action.frame.height >= 28 && action.frame.width >= action.fittingWidth
                && row.frame.maxX == card.bounds.maxX - 16 && action.frame.maxX + w + 8 <= row.frame.maxX
                && (row.accessibilityValue() as? String)?.hasSuffix(status) == true
        }
        let width = TranslationSettingsWindow.minWindowSize.width
        card.frame.size.width = width - 2 * TranslationSettingsWindow.adaptiveSidePad(for: width)
        guard action.style == .dangerGhost, action.isEnabled, !action.isHidden, fits(L("已开启")) else {
            return ["Certificate removal must leave room for the enabled status after resizing"]
        }
        settings.updateSigningRow(row, action: action, state: .removed(canEnable: true))
        guard action.style == .subtle, action.accessibilityLabel() == L("一键开启"), fits(L("证书已移除")) else {
            return ["Re-enabling must fit beside the removed status and replace the removal action"]
        }
        settings.updateSigningRow(row, action: action, state: .removed(canEnable: false))
        guard action.isHidden, !action.isEnabled, action.onClick == nil else {
            return ["A read-only installation must clear the certificate action"]
        }
        settings.updateSigningRow(row, action: action, state: .available)
        guard !action.isHidden, action.isEnabled, action.frame.maxX == row.frame.maxX else {
            return ["The initial enable action must use the full trailing space"]
        }
        return []
    }

    /// 同一窗口按住、跨过相邻标签再拖回。悬停只能改变字和图标，不能在滑块上多画一块底色。
    private static func tabPressRestoresAppearance(_ tabs: GeekSegmentControl) -> Bool {
        let frames = tabs.segmentRects(), index = tabs.selectedIndex
        guard frames.count >= 2, frames.indices.contains(index), let window = tabs.window,
              let bitmap = tabs.bitmapImageRepForCachingDisplay(in: tabs.bounds),
              let pixels = bitmap.bitmapData else { return false }
        func snapshot() -> Data {
            let count = bitmap.bytesPerRow * bitmap.pixelsHigh
            pixels.update(repeating: 0, count: count)
            tabs.cacheDisplay(in: tabs.bounds, to: bitmap)
            return Data(bytes: pixels, count: count)
        }
        func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) -> NSEvent? {
            let point = tabs.convert(CGPoint(x: x, y: y), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        let selected = frames[index], neighbor = frames[index == 0 ? 1 : index - 1]
        guard let down = mouse(.leftMouseDown, x: selected.midX, y: 1),
              let up = mouse(.leftMouseUp, x: selected.midX, y: 1),
              let hover = mouse(.mouseMoved, x: neighbor.midX, y: neighbor.midY),
              let across = mouse(.leftMouseDragged, x: neighbor.midX, y: neighbor.midY),
              let back = mouse(.leftMouseDragged, x: selected.midX, y: 1),
              let outside = mouse(.leftMouseDragged, x: selected.midX, y: -1) else { return false }
        let rest = snapshot()
        tabs.mouseMoved(with: hover)
        let over = snapshot()
        // 选中块顶边往内两点，在图标和文字上方取一行空白像素。
        let row = Int((neighbor.minY + 2) * CGFloat(bitmap.pixelsHigh) / tabs.bounds.height)
        let band = row * bitmap.bytesPerRow..<(row + 1) * bitmap.bytesPerRow
        guard over != rest, over[band] == rest[band] else { return false }
        tabs.mouseDown(with: down)
        let depressed = snapshot()
        tabs.mouseDragged(with: across)
        guard snapshot() == rest else { return false }
        tabs.mouseDragged(with: back)
        guard depressed != rest, snapshot() == depressed, tabs.segmentRects() == frames else { return false }
        tabs.mouseUp(with: up)
        guard snapshot() == rest else { return false }
        tabs.mouseDown(with: down)
        tabs.mouseDragged(with: outside)
        let restored = snapshot() == rest
        tabs.mouseUp(with: up)
        return restored && tabs.selectedIndex == index
    }

    /// 划词浮窗可能没收到单独的失焦事件。流式翻译中第一次切到外部应用就应该关闭。
    private static func auditTranslationSwitch() -> [String] {
        let translation = TextTranslateWindowController()
        translation.debugPrepareParallelForAudit()
        guard let panel = translation.window else { return ["Missing translation panel"] }
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFront(nil)
        defer { if panel.isVisible { translation.isPinned = false; panel.close() } }
        var closes = 0
        translation.onWindowClosed = { closes += 1 }
        let center = NotificationCenter.default
        func leave() { center.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
        func returnToApp() { center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
        translation.isPinned = true
        leave()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard panel.isVisible, closes == 0 else { return ["Pinned translation dismissed on app switch"] }
        returnToApp()
        translation.isPinned = false
        leave()
        returnToApp()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard panel.isVisible, closes == 0 else { return ["Reactivated translation dismissed"] }
        translation.scheduleStreamingRelayout()
        leave()
        let deadline = Date().addingTimeInterval(1)
        while closes == 0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return closes == 1 && !panel.isVisible && translation.window == nil
            ? [] : ["Translation needs a second click to close after losing app focus"]
    }

    /// 不发送桌面鼠标事件。应用从未获得焦点时，不能依赖任何失焦通知。
    private static func auditTranslationOutsideClicks() -> [String] {
        for sentence in [false, true] {
            let translation = TextTranslateWindowController()
            if sentence { translation.debugPrepareParallelForAudit() }
            else { translation.debugPrepareForAudit() }
            guard let panel = translation.window else { return ["Missing click fixture"] }
            let windowID = CGWindowID(panel.windowNumber)
            // isVisible 可以比 WindowServer 先变成 false。只查询本次测试的透明窗口。
            func isOnScreen() -> Bool? {
                guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]] else { return nil }
                return rows.first?[kCGWindowIsOnscreen as String] as? Bool == true
            }
            var click: ((TimeInterval) -> Void)?
            var closes = 0, watches = 0
            var hiddenAtRemoval = false
            translation.observeExternalClicks = { handler in
                watches += 1
                click = handler
                return {
                    hiddenAtRemoval = !panel.isVisible && isOnScreen() == false
                    watches -= 1
                    click = nil
                }
            }
            translation.onWindowClosed = { closes += 1 }
            translation.isPinned = false
            translation.applyWindowLevelAndPin()
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.orderFront(nil)
            CATransaction.flush()
            defer { if panel.isVisible { panel.close() } }
            guard isOnScreen() == true else { return ["Translation missing from WindowServer before outside click"] }
            translation.syncOutsideClickMonitor()
            guard let first = click, watches == 1 else { return ["Missing outside click monitor"] }
            translation.isPinned = true
            translation.syncOutsideClickMonitor()
            first(ProcessInfo.processInfo.systemUptime)
            guard panel.isVisible, watches == 0 else { return ["Pinned window still monitoring clicks"] }
            translation.isPinned = false
            translation.syncOutsideClickMonitor()
            translation.syncOutsideClickMonitor()
            guard let current = click, watches == 1 else { return ["Duplicate or missing click monitor"] }
            first(ProcessInfo.processInfo.systemUptime)
            current(0)
            translation.isSuppressingAutoClose = true
            current(ProcessInfo.processInfo.systemUptime)
            translation.isSuppressingAutoClose = false
            guard panel.isVisible, closes == 0 else { return ["Stale or suppressed click dismissed translation"] }
            if sentence { translation.scheduleStreamingRelayout() }
            current(ProcessInfo.processInfo.systemUptime)
            guard closes == 1, !panel.isVisible, translation.window == nil, watches == 0, click == nil else {
                return ["First outside click must immediately close the inactive panel and remove its monitor"]
            }
            guard hiddenAtRemoval else { return ["Translation must be off screen before removing the click monitor"] }
            current(ProcessInfo.processInfo.systemUptime)
            guard closes == 1 else { return ["Late outside click closed the same panel twice"] }
        }
        return []
    }

    /// 只给离屏测试进程发送应用通知。失去键盘焦点与离开应用要分开测试。
    private static func auditAppSwitch() -> [String] {
        let settings = TranslationSettingsWindow()
        var saved = TranslationSettingsConfig(profiles: [.makePreset(.openAICompatible)])
        var allowSave = false, writes = 0, closes = 0
        var config = AppConfig()
        settings.appConfigProvider = { config }
        settings.onAppConfigMutated = { $0(&config) }
        settings.persistence = SettingsPersistence(
            loadTranslation: { saved }, loadOCR: { OCRRecognitionConfig() }, loadLatex: { LatexRecognitionConfig() },
            saveTranslation: { value in
                writes += 1
                guard allowSave else { return false }
                saved = value
                return true
            },
            saveOCR: { _, _, _ in true }, saveLatex: { _, _, _ in true }, notify: {}, saveWindowSize: { _ in })
        settings.persistence.saveApp = { _ in allowSave }
        settings.onWindowClosed = { closes += 1 }
        settings.prepareToShow(tab: .translation)
        guard let win = settings.window else { return ["Missing settings focus fixture"] }
        defer { if win.isVisible { win.close() } }
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.minX).min() ?? 0) - win.frame.width - 10, y: 0))
        win.orderFront(nil)
        settings.isPinned = false
        settings.syncPinButtonAndWindowLevel()
        guard settings.topPinBtn.style == .ghost, settings.topPinBtn.symbolName == "pin" else {
            return ["Settings must show a borderless pin when unpinned"]
        }
        let center = NotificationCenter.default
        let lostKey = Notification(name: NSWindow.didResignKeyNotification, object: win)
        func leave() { center.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
        func reenter() { center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.22)) }

        settings.windowDidResignKey(lostKey)
        settle()
        guard win.isVisible, closes == 0, writes == 0 else { return ["Internal focus change must keep Settings open"] }
        settings.switchTab(.general)
        guard let field = settings.modeControls.extra.filenameField, win.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView else { return ["Missing filename field editor"] }
        editor.string = "fixture-{date}"
        editor.didChangeText()
        settings.windowDidResignKey(lostKey)
        guard config.filenameTemplate == "fixture-{date}" else { return ["Losing focus must commit an active filename edit"] }
        settings.switchTab(.translation)
        settings.nameField.stringValue = "Pending fixture"
        settings.windowDidResignKey(lostKey)
        leave()
        settle()
        guard !settings.canAutoCloseSettings, closes == 0, writes == 1, settings.footerTipLabel.stringValue == L("未保存"),
              settings.draft.profiles.first?.name == "Pending fixture" else { return ["Failed save lost the settings draft"] }
        reenter()
        settings.appConfigSaveFailed = true
        allowSave = true
        settings.windowDidResignKey(lostKey)
        guard settings.canAutoCloseSettings, !settings.appConfigSaveFailed, writes == 2, settings.footerTipLabel.stringValue == L("自动保存"),
              saved.profiles.first?.name == "Pending fixture" else { return ["Failed settings retry"] }
        settings.appConfigSaveFailed = true
        allowSave = false
        settings.windowDidResignKey(lostKey)
        guard !settings.canAutoCloseSettings else { return ["Unsaved general settings must prevent automatic close"] }
        allowSave = true
        settings.windowDidResignKey(lostKey)

        leave()
        reenter()
        settle()
        guard closes == 0 else { return ["Returning immediately must cancel automatic close"] }
        leave()
        settings.isPinned = true
        settings.syncPinButtonAndWindowLevel()
        settle()
        guard closes == 0, settings.topPinBtn.symbolName == "pin.fill", settings.topPinBtn.style == .accent else {
            return ["Pinning must highlight the pin and cancel a pending close"]
        }
        reenter()
        settings.isPinned = false
        settings.syncPinButtonAndWindowLevel()
        settings.autoClose.keepOpenForExternalAction()
        leave()
        settle()
        guard closes == 0 else { return ["Opening a key or permission page closed Settings"] }
        reenter()
        leave()
        let deadline = Date().addingTimeInterval(1)
        while closes == 0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard closes == 1, !win.isVisible, writes == 2 else { return ["Settings must close exactly once after a normal app switch"] }
        return []
    }
}
#endif
