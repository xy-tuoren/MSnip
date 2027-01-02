#if DEBUG
import AppKit
import CryptoKit
import Foundation
import MSnipCore

extension DebugSettingsPersistenceAudit {
    /// 核对自动更新设置绑定、UpdateInstaller 校验暂存与原子替换，以及 UpdateChecker 三档调度/空闲恢复/模式切换与退出清理主路径
    static func auditAutoUpdateSettings() -> [String] {
        var failures: [String] = []
        func expect(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }

        auditAutoUpdateConfigAndSegment(expect: expect, failures: &failures)
        auditUpdateInstallerAndCheckerOrchestration(expect: expect)
        return failures
    }

    private static func auditAutoUpdateConfigAndSegment(expect: (Bool, String) -> Void, failures: inout [String]) {
        func decodedMode(_ json: String) -> AutoUpdateMode? {
            (try? JSONDecoder().decode(AppConfig.self, from: Data(json.utf8)))?.autoUpdateMode
        }
        expect(decodedMode("{}") == .checkOnly, "Default autoUpdateMode must be checkOnly")
        expect(decodedMode(#"{"autoUpdateMode":"off"}"#) == .off, "Decode off autoUpdateMode")
        expect(decodedMode(#"{"autoUpdateMode":"autoInstall"}"#) == .autoInstall, "Decode autoInstall autoUpdateMode")
        expect(decodedMode(#"{"autoUpdateMode":"unsupported"}"#) == .checkOnly, "Unknown autoUpdateMode must fall back to checkOnly")
        expect(decodedMode(#"{"autoUpdateMode":2}"#) == .checkOnly, "Non-string autoUpdateMode must fall back to checkOnly")

        let suite = "MSnip.autoupdate.ui." + UUID().uuidString
        guard let prefs = UserDefaults(suiteName: suite) else {
            failures.append("Could not create isolated UserDefaults suite")
            return
        }
        defer { prefs.removePersistentDomain(forName: suite) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("msnip-audit-ui-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        var appConfig = AppConfig()
        appConfig.hotKeysEnabled = false
        var writes: [String] = []
        let checker = UpdateChecker(currentVersion: "1.5.0", defaults: prefs, tempDirectory: tempRoot)
        checker.modeProvider = { appConfig.autoUpdateMode }
        var probeCount = 0
        checker.debugProbeHandler = { _ in probeCount += 1; return (.upToDate, nil) }

        let settings = TranslationSettingsWindow()
        settings.persistence = SettingsPersistence(
            loadTranslation: { TranslationSettingsConfig(profiles: [.makePreset(.openAICompatible)]) },
            loadOCR: { OCRRecognitionConfig() },
            loadLatex: { LatexRecognitionConfig() },
            saveTranslation: { _ in true },
            saveOCR: { _, _, _ in true },
            saveLatex: { _, _, _ in true },
            notify: {},
            saveWindowSize: { _ in }
        )
        settings.appConfigProvider = { appConfig }
        settings.onAppConfigMutated = { mutate in
            let prev = appConfig.autoUpdateMode
            mutate(&appConfig)
            writes.append("app")
            if appConfig.autoUpdateMode != prev {
                checker.applyMode(appConfig.autoUpdateMode)
            }
        }
        settings.prepareToShow(tab: .general)
        defer { settings.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: settings.window)) }

        guard let control = settings.modeControls.autoUpdateSegment else {
            failures.append("Missing auto-update segment control")
            return
        }
        let allModes = AutoUpdateMode.all
        expect(GeekAccessibility.name(of: control) == L("自动更新")
               && control.items == allModes.map(\.title)
               && control.selectedIndex == 1,
               "Wrong auto-update label, choices, or initial selection")

        // 首击当前已选中的 .checkOnly（下标 1）必须零写盘，再依次遍历三档并核对 refreshGeneralPageUI 无多余写盘
        let clickSequence: [(Int, AutoUpdateMode)] = [(1, .checkOnly), (0, .off), (1, .checkOnly), (2, .autoInstall)]
        for (index, mode) in clickSequence {
            let rects = control.segmentRects()
            guard rects.indices.contains(index) else {
                failures.append("Missing segment rect for auto-update mode \(mode.configKey)")
                continue
            }
            let wasAlreadySelected = (appConfig.autoUpdateMode == mode)
            let rect = rects[index]
            let point = control.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            guard let click = NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: control.window?.windowNumber ?? 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ) else {
                failures.append("Could not synthesize click for auto-update segment")
                continue
            }
            control.mouseDown(with: click)
            control.mouseDown(with: click)
            expect(appConfig.autoUpdateMode == mode, "Clicking auto-update segment must update AppConfig")
            expect(writes == (wasAlreadySelected ? [] : ["app"]), "Auto-update segment must save only when changed (writes=\(writes))")
            writes.removeAll()

            if let data = try? JSONEncoder().encode(appConfig),
               let roundTrip = try? JSONDecoder().decode(AppConfig.self, from: data) {
                expect(roundTrip.autoUpdateMode == mode, "Auto-update mode must round-trip in AppConfig JSON")
            } else {
                failures.append("Failed to encode AppConfig with autoUpdateMode=\(mode.configKey)")
            }

            control.selectedIndex = (index + 1) % allModes.count
            settings.refreshGeneralPageUI()
            expect(control.selectedIndex == index && writes.isEmpty,
                   "refreshGeneralPageUI must restore autoUpdateMode without triggering writes")
        }
    }

    private static func auditUpdateInstallerAndCheckerOrchestration(expect: (Bool, String) -> Void) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("msnip-audit-orch-\(UUID().uuidString)", isDirectory: true)
        let tempDir = root.appendingPathComponent("tmp", isDirectory: true)
        let appsDir = root.appendingPathComponent("apps", isDirectory: true)
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        defer {
            ToastHUD.dismissImmediate()
            try? fm.removeItem(at: root)
        }

        // 1) cleanupStaleAutoUpdateDirs 仅清理 msnip-autoupd-*，保留前台 msnip-upd-*
        let stale1 = tempDir.appendingPathComponent("msnip-autoupd-stale1", isDirectory: true)
        let stale2 = tempDir.appendingPathComponent("msnip-autoupd-stale2", isDirectory: true)
        let fgKeep = tempDir.appendingPathComponent("msnip-upd-keep", isDirectory: true)
        try? fm.createDirectory(at: stale1, withIntermediateDirectories: true)
        try? fm.createDirectory(at: stale2, withIntermediateDirectories: true)
        try? fm.createDirectory(at: fgKeep, withIntermediateDirectories: true)
        UpdateInstaller.cleanupStaleAutoUpdateDirs(in: tempDir)
        expect(!fm.fileExists(atPath: stale1.path) && !fm.fileExists(atPath: stale2.path) && fm.fileExists(atPath: fgKeep.path),
               "cleanupStaleAutoUpdateDirs must remove only msnip-autoupd-* directories")

        // 2) UpdateInstaller 真实合成 .app + zip 校验拦截与原子替换验证
        let targetApp = appsDir.appendingPathComponent("MSnip.app", isDirectory: true)
        guard makeSyntheticSignedApp(at: targetApp, version: "1.5.0"),
              let (validZip, validSHA) = makeSyntheticAppZip(in: root, name: "v160.zip", version: "1.6.0", validMachO: true),
              let (badArchZip, badArchSHA) = makeSyntheticAppZip(in: root, name: "badarch.zip", version: "1.6.0", validMachO: false) else {
            expect(false, "Failed to build synthetic signed app bundles for UpdateInstaller audit")
            return
        }
        let v160 = AppVersion("1.6.0")!

        if let badShaDir = UpdateInstaller.makeStageDir("autoupd", in: tempDir) {
            let badShaZip = badShaDir.appendingPathComponent("u.zip")
            try? fm.copyItem(at: validZip, to: badShaZip)
            do {
                _ = try UpdateInstaller.stageVerifiedPackage(
                    zipURL: badShaZip, stageDir: badShaDir, expectedVersion: v160,
                    expectedSHA256: String(repeating: "0", count: 64), targetAppURL: targetApp
                )
                expect(false, "stageVerifiedPackage must reject mismatched SHA-256")
            } catch let err as UpdateInstallError {
                expect(err == .checksumMismatch, "Expected checksumMismatch, got \(err.logTag)")
            } catch {
                expect(false, "Unexpected error on SHA-256 mismatch")
            }
            try? fm.removeItem(at: badShaDir)
        }

        if let badMachDir = UpdateInstaller.makeStageDir("autoupd", in: tempDir) {
            let badMachCopy = badMachDir.appendingPathComponent("u.zip")
            try? fm.copyItem(at: badArchZip, to: badMachCopy)
            do {
                _ = try UpdateInstaller.stageVerifiedPackage(
                    zipURL: badMachCopy, stageDir: badMachDir, expectedVersion: v160,
                    expectedSHA256: badArchSHA, targetAppURL: targetApp
                )
                expect(false, "stageVerifiedPackage must reject invalid Mach-O executable")
            } catch let err as UpdateInstallError {
                expect(err == .invalidPackage, "Expected invalidPackage, got \(err.logTag)")
            } catch {
                expect(false, "Unexpected error on invalid Mach-O")
            }
            try? fm.removeItem(at: badMachDir)
        }

        // 3) UpdateChecker 真实编排：off 静默拦截、菜单文案联动、繁忙通知后无事件空闲自动恢复、切离模式回收与退出替换清理
        let suite = "MSnip.autoupdate.orch." + UUID().uuidString
        guard let prefs = UserDefaults(suiteName: suite) else {
            expect(false, "Failed to create orchestration UserDefaults suite")
            return
        }
        defer { prefs.removePersistentDomain(forName: suite) }

        var mode: AutoUpdateMode = .off
        var isIdle = false
        var silentProbes = 0
        var manualProbes = 0
        var relaunches: [[String]] = []

        let asset = ReleaseAsset(
            name: "MSnip-v1.6.0-macOS-\(UpdateCheck.currentArch).zip",
            downloadURL: URL(string: "https://github.com/xy-tuoren/MSnip/releases/download/v1.6.0/MSnip-v1.6.0-macOS-\(UpdateCheck.currentArch).zip")!,
            sha256: validSHA,
            size: 1024
        )
        let release160 = ReleaseInfo(version: v160, pageURL: UpdateCheck.releasesPage, asset: asset, releaseNotes: "· 自动更新")

        let checker = UpdateChecker(
            currentVersion: "1.5.0",
            defaults: prefs,
            tempDirectory: tempDir,
            targetAppURLProvider: { targetApp }
        )
        checker.modeProvider = { mode }
        checker.isIdleForAutoRestart = { isIdle }
        checker.canPresentNoticeNow = { true }
        checker.debugIdleRecheckInterval = 0.015
        checker.debugIdleQuietPeriod = 0.015
        checker.debugProbeHandler = { userInitiated in
            if userInitiated { manualProbes += 1 } else { silentProbes += 1 }
            return (.upToDate, nil)
        }
        checker.debugRelaunchHandler = { args in relaunches.append(args) }

        // off 档位严禁发起任何静默检查，仅放行用户主动点击检查
        checker.start()
        checker.checkIfDue()
        checker.checkSilently()
        checker.checkSilentlyFromMenu()
        expect(silentProbes == 0, "off mode must block all silent update checks (got \(silentProbes))")
        checker.check(userInitiated: true)
        expect(manualProbes == 1, "off mode must still allow user-initiated check")

        // 繁忙态（例如设置窗或就绪 ToastHUD 仍在屏）暂存免掉权限包，随后面板消失恢复空闲（不主动调 handleIdleStateChanged）必须自动完成替换并以 --tray 静默重启
        mode = .autoInstall
        isIdle = false
        let stableSig = CodeSignatureInfo(kind: .localCertificate, leafAuthority: UpdateCheck.localSignerCommonName,
                                          teamIdentifier: nil, cdHash: "aa", designatedRootSHA1: String(repeating: "A", count: 40))
        if let idleStageDir = UpdateInstaller.makeStageDir("autoupd", in: tempDir),
           let stagedForIdle = stageCopy(validZip: validZip, validSHA: validSHA, stageDir: idleStageDir, version: v160, targetApp: targetApp) {
            let preservingBundle = StagedUpdateBundle(
                version: v160, sha256: validSHA, stageDir: idleStageDir,
                installAppURL: stagedForIdle.installAppURL, previousSignature: stableSig, finalSignature: stableSig
            )
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            let sep = NSMenuItem.separator()
            checker.onAvailabilityChanged = {
                AppController.syncUpdateMenuItem(item: item, sep: sep, checker: checker)
            }

            checker.debugStage(preservingBundle, for: release160)
            expect(checker.hasStagedUpdate, "Checker must expose hasStagedUpdate when staged version matches available")
            expect(!item.isHidden && item.title == L("重启以更新到 %@…", "1.6.0"),
                   "syncUpdateMenuItem must show restart menu title when staged (got \(item.title))")
            expect(relaunches.isEmpty, "Must not auto-restart while busy / transient ToastHUD is visible")

            // 模拟就绪 ToastHUD 自然消失后进入空闲（不手动调用 handleIdleStateChanged）
            ToastHUD.dismissImmediate()
            isIdle = true
            let deadline = Date().addingTimeInterval(0.35)
            while relaunches.isEmpty && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            expect(relaunches == [["--tray"]], "Idle recovery after transient panel dismissal must auto-apply and relaunch with --tray (got \(relaunches))")
            expect(readShortVersion(of: targetApp) == "1.6.0" && !fm.fileExists(atPath: idleStageDir.path) && item.isHidden,
                   "Idle auto-apply must atomically upgrade target .app to 1.6.0, hide menu item, and delete stageDir")
        } else {
            expect(false, "Failed to stage synthetic package for idle recovery test")
        }

        // 切离 autoInstall 必须立即取消预下载令牌并删除暂存包目录
        _ = makeSyntheticSignedApp(at: targetApp, version: "1.5.0")
        if let switchStageDir = UpdateInstaller.makeStageDir("autoupd", in: tempDir),
           let switchBundle = stageCopy(validZip: validZip, validSHA: validSHA, stageDir: switchStageDir, version: v160, targetApp: targetApp) {
            isIdle = false
            mode = .autoInstall
            let token = UpdateDownloadCancelToken()
            checker.debugStage(switchBundle, for: release160)
            checker.debugBindPreDownload(version: v160, token: token)
            mode = .checkOnly
            checker.applyMode(.checkOnly)
            expect(token.isCancelled && !checker.hasStagedUpdate && !fm.fileExists(atPath: switchStageDir.path),
                   "Switching away from autoInstall must cancel pre-download and remove staged temp directory")
        }

        // handleAppWillTerminate 退出时原子替换暂存包（不拉起新进程）并清扫全部竞态残留的 msnip-autoupd-* 目录
        relaunches.removeAll()
        _ = makeSyntheticSignedApp(at: targetApp, version: "1.5.0")
        let orphanInFlight = tempDir.appendingPathComponent("msnip-autoupd-inflight", isDirectory: true)
        try? fm.createDirectory(at: orphanInFlight, withIntermediateDirectories: true)
        if let quitStageDir = UpdateInstaller.makeStageDir("autoupd", in: tempDir),
           let quitBundle = stageCopy(validZip: validZip, validSHA: validSHA, stageDir: quitStageDir, version: v160, targetApp: targetApp) {
            isIdle = false
            mode = .autoInstall
            let quitChecker = UpdateChecker(
                currentVersion: "1.5.0",
                defaults: prefs,
                tempDirectory: tempDir,
                targetAppURLProvider: { targetApp }
            )
            quitChecker.modeProvider = { mode }
            quitChecker.isIdleForAutoRestart = { isIdle }
            quitChecker.debugRelaunchHandler = { args in relaunches.append(args) }
            quitChecker.debugStage(quitBundle, for: release160)
            quitChecker.handleAppWillTerminate()
            let remainingAutoDirs = ((try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix(UpdateCheck.autoUpdateTempPrefix) }
            expect(readShortVersion(of: targetApp) == "1.6.0"
                   && relaunches.isEmpty
                   && remainingAutoDirs.isEmpty
                   && fm.fileExists(atPath: fgKeep.path),
                   "handleAppWillTerminate must replace target .app without relaunch and sweep all msnip-autoupd-* dirs")
        } else {
            expect(false, "Failed to stage synthetic package for termination apply test")
        }
    }

    private static func stageCopy(
        validZip: URL, validSHA: String, stageDir: URL, version: AppVersion, targetApp: URL
    ) -> StagedUpdateBundle? {
        let zipCopy = stageDir.appendingPathComponent("update.zip")
        guard (try? FileManager.default.copyItem(at: validZip, to: zipCopy)) != nil else { return nil }
        return try? UpdateInstaller.stageVerifiedPackage(
            zipURL: zipCopy, stageDir: stageDir, expectedVersion: version, expectedSHA256: validSHA, targetAppURL: targetApp
        )
    }

    private static func readShortVersion(of appURL: URL) -> String? {
        guard let data = try? Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return nil
        }
        return plist["CFBundleShortVersionString"] as? String
    }

    private static func makeSyntheticSignedApp(at appURL: URL, version: String, validMachO: Bool = true) -> Bool {
        let fm = FileManager.default
        try? fm.removeItem(at: appURL)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        guard (try? fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)) != nil else { return false }
        let plist: [String: Any] = [
            "CFBundleIdentifier": UpdateCheck.bundleIdentifier,
            "CFBundleName": "MSnip",
            "CFBundleExecutable": "MSnip",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": version
        ]
        guard let plistData = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
              (try? plistData.write(to: appURL.appendingPathComponent("Contents/Info.plist"))) != nil else {
            return false
        }
        let binURL = macOSDir.appendingPathComponent("MSnip")
        if validMachO {
            let thinArch = (UpdateCheck.currentArch == "arm64") ? "arm64e" : "x86_64"
            let extracted = LocalCertificateSigner.exec("/usr/bin/lipo", ["-thin", UpdateCheck.currentArch, "/usr/bin/true", "-output", binURL.path], 0).0 == 0
                || LocalCertificateSigner.exec("/usr/bin/lipo", ["-thin", thinArch, "/usr/bin/true", "-output", binURL.path], 0).0 == 0
            guard extracted else { return false }
            return LocalCertificateSigner.exec("/usr/bin/codesign", ["-f", "-s", "-", appURL.path], 0).0 == 0
        } else {
            return (try? Data("not-a-macho-binary".utf8).write(to: binURL)) != nil
        }
    }

    private static func makeSyntheticAppZip(in dir: URL, name: String, version: String, validMachO: Bool) -> (URL, String)? {
        let fm = FileManager.default
        let buildDir = dir.appendingPathComponent("build-\(name)", isDirectory: true)
        defer { try? fm.removeItem(at: buildDir) }
        let appURL = buildDir.appendingPathComponent("MSnip.app", isDirectory: true)
        guard makeSyntheticSignedApp(at: appURL, version: version, validMachO: validMachO) else { return nil }
        let zipURL = dir.appendingPathComponent(name)
        try? fm.removeItem(at: zipURL)
        guard LocalCertificateSigner.exec("/usr/bin/ditto", ["-c", "-k", "--keepParent", appURL.path, zipURL.path], 0).0 == 0,
              let data = try? Data(contentsOf: zipURL) else { return nil }
        let sha = CloudRequestHelper.hexString(Data(SHA256.hash(data: data)))
        return (zipURL, sha)
    }
}
#endif
