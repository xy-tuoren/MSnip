import AppKit
import Foundation
import MSnipCore

/// 检查更新、后台按日静默探测与应用内自动升级协调器：
/// - `关闭`：后台不定时联网，打开设置或展开菜单也不自动探测，仅在用户主动点击设置窗左上角版本号时查询；
/// - `自动检查`（默认）：启动延迟 60 秒及每 24 小时由系统 `NSBackgroundActivityScheduler` 静默检查（优先官网边缘镜像并复用 `ETag`），发现新版点亮菜单/设置顶栏并对每个版本最多提示一次；
/// - `自动更新`：安装路径可写时在后台静默下载、完成 SHA-256 / 架构 / 签名校验与本机固定证书续签并暂存；完全空闲且不重置系统权限时自动替换并静默重启，否则提示一键重启并在退出应用时自动完成替换。
@MainActor
final class UpdateChecker {
    enum Outcome { case upToDate, available(ReleaseInfo), failed }

    private(set) var available: ReleaseInfo?
    private(set) var isInstalling = false
    var modeProvider: () -> AutoUpdateMode = { .checkOnly }
    var isIdleForAutoRestart: () -> Bool = { false }
    var canPresentNoticeNow: () -> Bool = { true }
    var onAvailabilityChanged: (() -> Void)?

    var hasStagedUpdate: Bool {
        guard let bundle = stagedBundle, let release = available else { return false }
        return bundle.version == release.version
    }

    let currentVersion: String?
    private let defaults: UserDefaults
    private let tempDirectory: URL
    private let targetAppURLProvider: () -> URL
    private var scheduler: NSBackgroundActivityScheduler?
    private var launchCheckWork: DispatchWorkItem?
    private var idleApplyWork: DispatchWorkItem?
    private var pendingIdleRecheckWork: DispatchWorkItem?
    private var isChecking = false
    private var isResolvingBeforeInstall = false
    private var lastAttemptAt: Date?
    private var lastPreDownloadFailureAt: Date?
    private var downloadSessionToken: UInt64 = 0
    private var isDownloadingPhase = false
    private var lastProgressFraction: Double = 0.02
    private var lastStatusSubtitle: String = ""
    private var pendingCompletions: [(Outcome) -> Void] = []

    private var stagedBundle: StagedUpdateBundle?
    private var preDownloadVersion: AppVersion?
    private var preDownloadCancelToken: UpdateDownloadCancelToken?
    private var promotedPreDownloadToForeground = false

    #if DEBUG
    var debugProbeHandler: ((Bool) -> (Outcome, ReleaseInfo?))?
    var debugRelaunchHandler: (([String]) -> Void)?
    var debugIdleQuietPeriod: TimeInterval?
    var debugIdleRecheckInterval: TimeInterval?
    #endif

    init(
        currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        defaults: UserDefaults = .standard,
        tempDirectory: URL = FileManager.default.temporaryDirectory,
        targetAppURLProvider: @escaping () -> URL = { Bundle.main.bundleURL }
    ) {
        self.currentVersion = currentVersion; self.defaults = defaults
        self.tempDirectory = tempDirectory; self.targetAppURLProvider = targetAppURLProvider
    }

    private enum Key {
        static var latestVersion: String { "MSnipUpdateLatestVersion" }
        static var latestPage: String { "MSnipUpdateLatestPage" }
        static var latestAssetName: String { "MSnipUpdateLatestAssetName" }
        static var latestAssetURL: String { "MSnipUpdateLatestAssetURL" }
        static var latestAssetSHA256: String { "MSnipUpdateLatestAssetSHA256" }
        static var latestAssetSize: String { "MSnipUpdateLatestAssetSize" }
        static var latestNotes: String { "MSnipUpdateLatestNotes" }
        static var latestNotesChecked: String { "MSnipUpdateLatestNotesChecked" }
        static var lastCheckedAt: String { "MSnipUpdateLastCheckedAt" }
        static var etag: String { "MSnipUpdateETag" }
        static var etagEndpoint: String { "MSnipUpdateETagEndpoint" }
        static var notifiedVersion: String { "MSnipUpdateNotifiedVersion" }
        static var readyNotifiedVersion: String { "MSnipUpdateReadyNotifiedVersion" }
    }

    private var lastCheckedDate: Date? {
        let ts = defaults.double(forKey: Key.lastCheckedAt)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    func start() {
        guard currentVersion != nil else { return }
        UpdateInstaller.cleanupStaleAutoUpdateDirs(in: tempDirectory)
        restoreLastResult()
        applyMode(modeProvider(), isInitialLaunch: true)
    }

    func applyMode(_ mode: AutoUpdateMode, isInitialLaunch: Bool = false) {
        guard currentVersion != nil else { return }
        if mode == .autoInstall { lastPreDownloadFailureAt = nil }
        if UpdateCheck.shouldScheduleBackgroundChecks(mode: mode) {
            ensureBackgroundScheduler()
            if isInitialLaunch {
                scheduleLaunchDueCheck()
            } else {
                launchCheckWork?.cancel(); launchCheckWork = nil
                if UpdateCheck.isDue(lastCheck: lastCheckedDate, now: Date(), interval: UpdateCheck.checkInterval) {
                    check(userInitiated: false)
                } else {
                    coordinatePostCheckActions(userInitiated: false)
                }
            }
        } else {
            launchCheckWork?.cancel(); launchCheckWork = nil
            cancelIdleTimers()
            scheduler?.invalidate(); scheduler = nil
        }

        if mode != .autoInstall {
            cancelIdleTimers()
            if !promotedPreDownloadToForeground { cancelSilentPreDownload() }
            discardStagedBundle()
        } else if isInitialLaunch, available != nil {
            DispatchQueue.mainAfter(8.0) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.modeProvider() == .autoInstall else { return }
                    self.coordinatePostCheckActions(userInitiated: false)
                }
            }
        }
    }

    private func ensureBackgroundScheduler() {
        guard scheduler == nil else { return }
        let s = NSBackgroundActivityScheduler(identifier: "top.xy.msnip.update-check")
        s.repeats = true
        s.interval = UpdateCheck.checkInterval
        s.tolerance = 2 * 3600
        s.qualityOfService = .utility
        s.schedule { [weak self] completion in
            completion(.finished)
            DispatchQueue.onMain { [weak self] in self?.checkIfDue() }
        }
        scheduler = s
    }

    private func scheduleLaunchDueCheck() {
        launchCheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.launchCheckWork = nil
                self.checkIfDue()
            }
        }
        launchCheckWork = work
        DispatchQueue.mainAfter(UpdateCheck.launchCheckDelay, execute: work)
    }

    func checkIfDue() {
        guard currentVersion != nil, !isInstalling,
              UpdateCheck.shouldAllowSilentCheck(mode: modeProvider()) else { return }
        guard UpdateCheck.isDue(lastCheck: lastCheckedDate, now: Date(), interval: UpdateCheck.checkInterval) else {
            coordinatePostCheckActions(userInitiated: false)
            return
        }
        check(userInitiated: false)
    }

    func checkSilently() {
        guard currentVersion != nil, !isInstalling,
              UpdateCheck.shouldAllowSilentCheck(mode: modeProvider()) else { return }
        check(userInitiated: false)
    }

    func checkSilentlyFromMenu() {
        guard currentVersion != nil, !isInstalling,
              UpdateCheck.shouldAllowSilentCheck(mode: modeProvider()) else { return }
        let now = Date()
        if let lastAttemptAt {
            let sinceAttempt = now.timeIntervalSince(lastAttemptAt)
            if sinceAttempt >= 0 && sinceAttempt < 60 { return }
        }
        guard UpdateCheck.isDue(lastCheck: lastCheckedDate, now: now, interval: UpdateCheck.menuRefreshInterval) else { return }
        check(userInitiated: false)
    }

    func handleIdleStateChanged() {
        guard currentVersion != nil, !isInstalling else { return }
        if canPresentNoticeNow() {
            coordinatePostCheckActions(userInitiated: false)
        }
        evaluateStagedBundleIfNeeded()
    }

    func handleAppWillTerminate() {
        defer { UpdateInstaller.cleanupStaleAutoUpdateDirs(in: tempDirectory) }
        launchCheckWork?.cancel(); launchCheckWork = nil
        cancelIdleTimers()
        scheduler?.invalidate(); scheduler = nil
        cancelSilentPreDownload(waitUpTo: 0.25)

        guard let bundle = stagedBundle else { return }
        stagedBundle = nil
        guard !isInstalling,
              UpdateCheck.shouldApplyStagedOnTermination(
                  mode: modeProvider(),
                  stagedVersion: bundle.version,
                  availableVersion: available?.version,
                  currentVersion: currentVersion
              ) else {
            bundle.cleanup()
            return
        }
        isInstalling = true
        do {
            try UpdateInstaller.applyStaged(bundle, targetAppURL: targetAppURLProvider())
            MSnipLog.info(.app, "Auto-update applied on quit: \(bundle.version)")
            clearCachedRelease()
        } catch {
            let tag = (error as? UpdateInstallError)?.logTag ?? "replace"
            MSnipLog.warning(.app, "Auto-update on quit failed: \(tag)")
        }
        isInstalling = false
    }

    func canInstallInPlace(for release: ReleaseInfo) -> Bool {
        guard currentVersion != nil, release.asset != nil else { return false }
        let appURL = targetAppURLProvider()
        guard UpdateCheck.isSelfReplaceable(bundlePath: appURL.path) else { return false }
        let fm = FileManager.default
        return fm.isWritableFile(atPath: appURL.path)
            && fm.isWritableFile(atPath: appURL.deletingLastPathComponent().path)
    }

    func check(userInitiated: Bool, completion: ((Outcome) -> Void)? = nil) {
        if let completion { pendingCompletions.append(completion) }
        guard !isChecking else { return }
        guard let currentVersion else { finish(.failed, userInitiated: userInitiated); return }
        isChecking = true
        lastAttemptAt = Date()
        #if DEBUG
        if let debugProbeHandler {
            let (out, rel) = debugProbeHandler(userInitiated)
            finish(out, userInitiated: userInitiated, parsedRelease: rel)
            return
        }
        #endif

        let cached = cachedRelease()
        let canReuseETag = cached?.asset != nil && defaults.bool(forKey: Key.latestNotesChecked)
        let savedETag = canReuseETag ? defaults.string(forKey: Key.etag) : nil
        let savedETagEndpoint = canReuseETag ? defaults.string(forKey: Key.etagEndpoint) : nil
        let session = URLSession(configuration: .ephemeral)
        UpdateInstaller.probeReleaseEndpoints(
            index: 0, currentVersion: currentVersion, cached: cached,
            savedETag: savedETag, savedETagEndpoint: savedETagEndpoint, session: session
        ) { [weak self] outcome, parsedRelease, newETag, newETagEndpoint, clearCache in
            session.finishTasksAndInvalidate()
            DispatchQueue.onMain { [weak self] in
                self?.finish(outcome, userInitiated: userInitiated, parsedRelease: parsedRelease,
                             newETag: newETag, newETagEndpoint: newETagEndpoint, clearCache: clearCache)
            }
        }
    }

    func performUpdate() {
        cancelIdleTimers()
        if isInstalling {
            if !ToastHUD.isShowingProgress, let release = available {
                let sub = isDownloadingPhase
                    ? (lastStatusSubtitle.isEmpty ? L("正在下载更新，请稍候…") : lastStatusSubtitle)
                    : L("完成后将自动校验并重启")
                showInstallProgress(downloading: isDownloadingPhase, version: release.version.description,
                                    subtitle: sub, fraction: isDownloadingPhase ? lastProgressFraction : 1.0)
            }
            return
        }
        guard !isResolvingBeforeInstall else { return }

        if let release = available, let bundle = stagedBundle, bundle.version == release.version {
            applyStagedAndRelaunch(bundle: bundle, release: release, silentBackgroundRestart: false)
            return
        }
        if let release = available, preDownloadVersion == release.version {
            promotePreDownloadToForeground(for: release)
            return
        }

        let fallback = available
        let isFresh = !UpdateCheck.isDue(lastCheck: lastCheckedDate, now: Date(), interval: UpdateCheck.preInstallFreshnessWindow)
        if isFresh, let fallback {
            executeUpdate(for: fallback)
            return
        }
        isResolvingBeforeInstall = true
        ToastHUD.show(message: L("正在检查更新…"), essential: true)
        check(userInitiated: true) { [weak self] outcome in
            guard let self else { return }
            self.isResolvingBeforeInstall = false
            switch outcome {
            case .available(let latest):
                if let bundle = self.stagedBundle, bundle.version == latest.version {
                    self.applyStagedAndRelaunch(bundle: bundle, release: latest, silentBackgroundRestart: false)
                } else if self.preDownloadVersion == latest.version {
                    self.promotePreDownloadToForeground(for: latest)
                } else {
                    self.executeUpdate(for: latest)
                }
            case .upToDate:
                ToastHUD.show(message: L("✓ 已是最新版本（%@）", self.currentVersion ?? "-"), essential: true)
            case .failed:
                if let fallback { self.executeUpdate(for: fallback) }
                else { ToastHUD.show(message: L("检查更新失败，请检查网络后重试"), essential: true) }
            }
        }
    }

    private func executeUpdate(for release: ReleaseInfo) {
        guard let asset = release.asset else { openReleasePage(for: release); return }
        guard canInstallInPlace(for: release) else {
            ToastHUD.show(message: L("当前安装位置无法自动覆盖，已打开发布页"), essential: true)
            openReleasePage(for: release)
            return
        }
        cancelSilentPreDownload()
        discardStagedBundle()
        startDownloadSession(release: release, asset: asset, foreground: true)
    }

    func openReleasePage(for release: ReleaseInfo? = nil) {
        let isFresh = !UpdateCheck.isDue(lastCheck: lastCheckedDate, now: Date(), interval: UpdateCheck.menuRefreshInterval)
        let targetURL = release?.pageURL ?? (isFresh ? available?.pageURL : nil) ?? UpdateCheck.releasesPage
        NSWorkspace.shared.open(targetURL)
    }

    // MARK: - Download, Pre-Stage, Foreground Promotion & Safe Apply

    private func coordinatePostCheckActions(userInitiated: Bool) {
        guard !isInstalling, let release = available else { return }
        let mode = modeProvider()
        let canAutoReplace = canInstallInPlace(for: release)

        if UpdateCheck.shouldShowAutoCheckNotice(
            mode: mode,
            userInitiated: userInitiated,
            canInstallAutomatically: canAutoReplace,
            version: release.version,
            lastNotifiedVersion: defaults.string(forKey: Key.notifiedVersion)
        ) {
            if canPresentNoticeNow() {
                defaults.set(release.version.description, forKey: Key.notifiedVersion)
                let installed = currentVersion ?? "-"
                let actionTitle = canAutoReplace ? L("立即更新 ›") : L("查看更新 ›")
                ToastHUD.show(
                    message: L("MSnip %@ 已发布", release.version.description),
                    subtitle: L("当前版本 %@", installed),
                    actionTitle: actionTitle,
                    essential: true
                ) { [weak self] in self?.performUpdate() }
            } else {
                schedulePendingIdleRecheckIfNeeded()
            }
            return
        }

        guard mode == .autoInstall, canAutoReplace, let asset = release.asset else { return }
        if let staged = stagedBundle, staged.version == release.version, staged.sha256 == asset.sha256 {
            evaluateStagedBundleIfNeeded()
            return
        }
        guard preDownloadVersion == nil else { return }
        if !userInitiated, let failAt = lastPreDownloadFailureAt,
           !UpdateCheck.isDue(lastCheck: failAt, now: Date(), interval: UpdateCheck.menuRefreshInterval) {
            return
        }
        startDownloadSession(release: release, asset: asset, foreground: false)
    }

    private func startDownloadSession(release: ReleaseInfo, asset: ReleaseAsset, foreground: Bool) {
        let cancelToken: UpdateDownloadCancelToken?
        if foreground {
            isInstalling = true
            promotedPreDownloadToForeground = true
            preDownloadVersion = nil
            preDownloadCancelToken = nil
            cancelToken = nil
        } else {
            discardStagedBundle()
            let tok = UpdateDownloadCancelToken()
            preDownloadVersion = release.version
            preDownloadCancelToken = tok
            promotedPreDownloadToForeground = false
            cancelToken = tok
        }

        isDownloadingPhase = true
        lastProgressFraction = 0.02
        lastStatusSubtitle = L("正在连接下载服务器…")
        downloadSessionToken &+= 1
        let sessionToken = downloadSessionToken
        let versionLabel = release.version.description
        if foreground {
            showInstallProgress(downloading: true, version: versionLabel, subtitle: lastStatusSubtitle, fraction: 0.02)
        }

        let targetAppURL = targetAppURLProvider()
        let tempDir = tempDirectory
        let userAgent = "MSnip/\(currentVersion ?? "0")"
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        cfg.waitsForConnectivity = false

        let reportStatus: @Sendable (String, Double?) -> Void = { [weak self] subtitle, resetFraction in
            DispatchQueue.onMain { [weak self] in
                guard let self, self.downloadSessionToken == sessionToken, self.isDownloadingPhase else { return }
                if let resetFraction { self.lastProgressFraction = resetFraction }
                self.lastStatusSubtitle = subtitle
                if self.promotedPreDownloadToForeground {
                    self.showInstallProgress(downloading: true, version: versionLabel, subtitle: subtitle, fraction: self.lastProgressFraction)
                }
            }
        }
        let reportProgress: @Sendable (Int64, Int64) -> Void = { [weak self] written, expected in
            DispatchQueue.onMain { [weak self] in
                guard let self, self.downloadSessionToken == sessionToken, self.isDownloadingPhase else { return }
                let (frac, sub) = UpdateInstaller.progressDisplay(written: written, expected: expected, fallbackSize: asset.size)
                self.lastProgressFraction = frac
                self.lastStatusSubtitle = sub
                if self.promotedPreDownloadToForeground {
                    self.showInstallProgress(downloading: true, version: versionLabel, subtitle: sub, fraction: frac)
                }
            }
        }
        let reportVerifying: @Sendable () -> Void = { [weak self] in
            DispatchQueue.onMain { [weak self] in
                guard let self, self.downloadSessionToken == sessionToken else { return }
                self.isDownloadingPhase = false
                self.lastProgressFraction = 1.0
                self.lastStatusSubtitle = L("完成后将自动校验并重启")
                if self.promotedPreDownloadToForeground {
                    self.showInstallProgress(downloading: false, version: versionLabel, subtitle: self.lastStatusSubtitle, fraction: 1.0)
                }
            }
        }

        let qos: DispatchQoS.QoSClass = foreground ? .userInitiated : .utility
        let tag = foreground ? "upd" : "autoupd"
        cancelToken?.enterWorker()
        DispatchQueue.global(qos: qos).async { [weak self] in
            let stagedBundle: StagedUpdateBundle?
            let stagedError: Error?
            do {
                defer { cancelToken?.leaveWorker() }
                stagedBundle = try UpdateInstaller.downloadVerifyAndStage(
                    release: release, asset: asset, userAgent: userAgent, configuration: cfg,
                    targetAppURL: targetAppURL, tempTag: tag, tempDirectory: tempDir, cancelToken: cancelToken,
                    onStatus: reportStatus, onProgress: reportProgress, onStartVerify: reportVerifying
                )
                stagedError = nil
            } catch {
                stagedBundle = nil
                stagedError = error
            }
            DispatchQueue.onMain { [weak self] in
                guard let self, self.downloadSessionToken == sessionToken else {
                    stagedBundle?.cleanup()
                    return
                }
                let runAsForeground = foreground || self.promotedPreDownloadToForeground
                self.preDownloadVersion = nil
                self.preDownloadCancelToken = nil
                self.promotedPreDownloadToForeground = false
                self.isDownloadingPhase = false
                self.lastProgressFraction = 0.02
                self.lastStatusSubtitle = ""

                if let bundle = stagedBundle {
                    self.lastPreDownloadFailureAt = nil
                    if runAsForeground {
                        self.isInstalling = false
                        self.applyStagedAndRelaunch(bundle: bundle, release: release, silentBackgroundRestart: false)
                        return
                    }
                    guard self.modeProvider() == .autoInstall,
                          let currentAvail = self.available,
                          currentAvail.version == bundle.version,
                          UpdateCheck.isNewer(currentAvail, than: self.currentVersion) else {
                        bundle.cleanup()
                        return
                    }
                    MSnipLog.info(.app, "Auto-update staged: \(bundle.version) (preservesTCC=\(bundle.preservesPermissions))")
                    self.stagedBundle = bundle
                    self.onAvailabilityChanged?()
                    self.evaluateStagedBundleIfNeeded()
                } else {
                    let error = stagedError ?? UpdateInstallError.downloadFailed
                    if runAsForeground {
                        self.isInstalling = false
                        self.presentInstallFailure(error)
                    } else if (error as? UpdateInstallError) != .cancelled {
                        self.lastPreDownloadFailureAt = Date()
                        let errTag = (error as? UpdateInstallError)?.logTag ?? "net-\((error as? URLError)?.code.rawValue ?? -1)"
                        MSnipLog.warning(.app, "Silent auto-update staging failed: \(errTag)")
                    }
                }
            }
        }
    }

    private func promotePreDownloadToForeground(for release: ReleaseInfo) {
        promotedPreDownloadToForeground = true
        isInstalling = true
        let sub = isDownloadingPhase
            ? (lastStatusSubtitle.isEmpty ? L("正在下载更新，请稍候…") : lastStatusSubtitle)
            : L("完成后将自动校验并重启")
        showInstallProgress(downloading: isDownloadingPhase, version: release.version.description,
                            subtitle: sub, fraction: isDownloadingPhase ? lastProgressFraction : 1.0)
    }

    private func evaluateStagedBundleIfNeeded() {
        guard !isInstalling, let bundle = stagedBundle, let release = available, bundle.version == release.version else {
            cancelIdleTimers()
            return
        }
        switch UpdateCheck.decideStagedUpdateAction(
            mode: modeProvider(),
            isIdle: isIdleForAutoRestart(),
            preservesPermissions: bundle.preservesPermissions
        ) {
        case .ignore:
            cancelIdleTimers()
        case .applyAndSilentRestart:
            pendingIdleRecheckWork?.cancel(); pendingIdleRecheckWork = nil
            scheduleQuietIdleAutoApply()
        case .notifyAndDefer:
            idleApplyWork?.cancel(); idleApplyWork = nil
            if defaults.string(forKey: Key.readyNotifiedVersion) != release.version.description {
                if canPresentNoticeNow() {
                    defaults.set(release.version.description, forKey: Key.readyNotifiedVersion)
                    defaults.set(release.version.description, forKey: Key.notifiedVersion)
                    let subtitle = bundle.preservesPermissions
                        ? L("将在空闲或退出时自动完成更新")
                        : L("重启后需重新确认系统权限")
                    ToastHUD.show(
                        message: L("MSnip %@ 已下载就绪", release.version.description),
                        subtitle: subtitle,
                        actionTitle: L("立即重启 ›"),
                        essential: true
                    ) { [weak self] in self?.performUpdate() }
                }
            }
            if bundle.preservesPermissions || defaults.string(forKey: Key.readyNotifiedVersion) != release.version.description {
                schedulePendingIdleRecheckIfNeeded()
            } else {
                pendingIdleRecheckWork?.cancel(); pendingIdleRecheckWork = nil
            }
        }
    }

    private func cancelIdleTimers() {
        idleApplyWork?.cancel(); idleApplyWork = nil
        pendingIdleRecheckWork?.cancel(); pendingIdleRecheckWork = nil
    }

    private func schedulePendingIdleRecheckIfNeeded() {
        guard pendingIdleRecheckWork == nil, !isInstalling else { return }
        var delay: TimeInterval = 2.5
        #if DEBUG
        if let d = debugIdleRecheckInterval { delay = d }
        #endif
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingIdleRecheckWork = nil
                self.handleIdleStateChanged()
            }
        }
        pendingIdleRecheckWork = work
        DispatchQueue.mainAfter(delay, execute: work)
    }

    private func scheduleQuietIdleAutoApply() {
        guard idleApplyWork == nil else { return }
        var delay = UpdateCheck.idleAutoApplyQuietPeriod
        #if DEBUG
        if let d = debugIdleQuietPeriod { delay = d }
        #endif
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.idleApplyWork = nil
                guard !self.isInstalling,
                      let bundle = self.stagedBundle,
                      let release = self.available,
                      bundle.version == release.version else { return }
                if UpdateCheck.decideStagedUpdateAction(
                    mode: self.modeProvider(),
                    isIdle: self.isIdleForAutoRestart(),
                    preservesPermissions: bundle.preservesPermissions
                ) == .applyAndSilentRestart {
                    self.applyStagedAndRelaunch(bundle: bundle, release: release, silentBackgroundRestart: true)
                } else {
                    self.evaluateStagedBundleIfNeeded()
                }
            }
        }
        idleApplyWork = work
        DispatchQueue.mainAfter(delay, execute: work)
    }

    private func applyStagedAndRelaunch(bundle: StagedUpdateBundle, release: ReleaseInfo, silentBackgroundRestart: Bool) {
        cancelIdleTimers()
        isInstalling = true
        stagedBundle = nil
        onAvailabilityChanged?()

        do {
            try UpdateInstaller.applyStaged(bundle, targetAppURL: targetAppURLProvider())
            MSnipLog.info(.app, "In-app update installed: \(release.version) (silent=\(silentBackgroundRestart))")
            clearCachedRelease()
            setAvailable(nil)
            if silentBackgroundRestart {
                triggerRelaunch(arguments: ["--tray"])
            } else {
                ToastHUD.show(message: L("✓ 更新已就绪，正在重启 MSnip…"), essential: true)
                DispatchQueue.mainAfter(0.25) { [weak self] in self?.triggerRelaunch(arguments: []) }
            }
        } catch {
            isInstalling = false
            if silentBackgroundRestart {
                let tag = (error as? UpdateInstallError)?.logTag ?? "replace"
                MSnipLog.warning(.app, "Silent auto-update apply failed: \(tag)")
            } else {
                presentInstallFailure(error)
            }
        }
    }

    private func triggerRelaunch(arguments: [String]) {
        #if DEBUG
        if let debugRelaunchHandler {
            debugRelaunchHandler(arguments)
            return
        }
        #endif
        if arguments.isEmpty { MSnipRelauncher.relaunch() }
        else { MSnipRelauncher.relaunch(arguments: arguments) }
    }

    private func cancelSilentPreDownload(waitUpTo: TimeInterval = 0) {
        guard preDownloadVersion != nil else { return }
        preDownloadCancelToken?.cancel(waitForCleanupUpTo: waitUpTo)
        preDownloadCancelToken = nil
        preDownloadVersion = nil
        promotedPreDownloadToForeground = false
        downloadSessionToken &+= 1
    }

    private func discardStagedBundle() {
        cancelIdleTimers()
        guard let bundle = stagedBundle else { return }
        stagedBundle = nil
        bundle.cleanup()
        onAvailabilityChanged?()
    }

    #if DEBUG
    func debugStage(_ bundle: StagedUpdateBundle, for release: ReleaseInfo) {
        setAvailable(release)
        stagedBundle = bundle
        onAvailabilityChanged?()
        evaluateStagedBundleIfNeeded()
    }

    func debugBindPreDownload(version: AppVersion, token: UpdateDownloadCancelToken) {
        preDownloadVersion = version
        preDownloadCancelToken = token
        promotedPreDownloadToForeground = false
    }
    #endif

    @inline(never)
    private func showInstallProgress(downloading: Bool, version: String, subtitle: String, fraction: Double) {
        ToastHUD.showProgress(
            message: downloading ? L("正在下载 MSnip %@…", version) : L("正在校验并安装 MSnip %@…", version),
            subtitle: subtitle,
            progress: fraction
        )
    }

    private func presentInstallFailure(_ error: Error) {
        let reason = (error as? UpdateInstallError)?.userMessage ?? L("下载超时或网络中断")
        let tag = (error as? UpdateInstallError)?.logTag ?? "net-\((error as? URLError)?.code.rawValue ?? -1)"
        MSnipLog.warning(.app, "In-app update failed: \(tag)")
        ToastHUD.show(message: L("自动更新失败：%@", reason), actionTitle: L("打开发布页 ›"), essential: true) { [weak self] in
            self?.openReleasePage()
        }
    }

    // MARK: - Cache & State

    private func setOrRemove(_ value: String?, forKey key: String) {
        if let value, !value.isEmpty { defaults.set(value, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }

    private func finish(
        _ outcome: Outcome,
        userInitiated: Bool,
        parsedRelease: ReleaseInfo? = nil,
        newETag: String? = nil,
        newETagEndpoint: String? = nil,
        clearCache: Bool = false
    ) {
        isChecking = false
        if clearCache {
            clearCachedRelease()
        } else if let parsedRelease {
            defaults.set(parsedRelease.version.description, forKey: Key.latestVersion)
            defaults.set(parsedRelease.pageURL.absoluteString, forKey: Key.latestPage)
            if let asset = parsedRelease.asset {
                defaults.set(asset.name, forKey: Key.latestAssetName)
                defaults.set(asset.downloadURL.absoluteString, forKey: Key.latestAssetURL)
                defaults.set(asset.sha256, forKey: Key.latestAssetSHA256)
                defaults.set(asset.size, forKey: Key.latestAssetSize)
            } else {
                clearCachedAsset()
            }
            setOrRemove(parsedRelease.releaseNotes, forKey: Key.latestNotes)
            defaults.set(true, forKey: Key.latestNotesChecked)
            if let newETag, !newETag.isEmpty {
                defaults.set(newETag, forKey: Key.etag)
                setOrRemove(newETagEndpoint, forKey: Key.etagEndpoint)
            } else {
                defaults.removeObject(forKey: Key.etag)
                defaults.removeObject(forKey: Key.etagEndpoint)
            }
        }
        switch outcome {
        case .available(let release):
            defaults.set(Date().timeIntervalSince1970, forKey: Key.lastCheckedAt)
            if userInitiated || available?.version != release.version { lastPreDownloadFailureAt = nil }
            if let staged = stagedBundle, staged.version != release.version { discardStagedBundle() }
            if let dlVer = preDownloadVersion, !promotedPreDownloadToForeground, dlVer != release.version {
                cancelSilentPreDownload()
            }
            setAvailable(release)
            if userInitiated { defaults.set(release.version.description, forKey: Key.notifiedVersion) }
            coordinatePostCheckActions(userInitiated: userInitiated)
        case .upToDate:
            defaults.set(Date().timeIntervalSince1970, forKey: Key.lastCheckedAt)
            if !promotedPreDownloadToForeground { cancelSilentPreDownload() }
            discardStagedBundle()
            setAvailable(nil)
        case .failed:
            break
        }
        let completions = pendingCompletions
        pendingCompletions = []
        completions.forEach { $0(outcome) }
    }

    private func clearCachedAsset() {
        for key in [Key.latestAssetName, Key.latestAssetURL, Key.latestAssetSHA256, Key.latestAssetSize] {
            defaults.removeObject(forKey: key)
        }
    }

    private func clearCachedRelease() {
        for key in [Key.latestVersion, Key.latestPage, Key.latestNotes, Key.latestNotesChecked, Key.lastCheckedAt, Key.etag, Key.etagEndpoint] {
            defaults.removeObject(forKey: key)
        }
        clearCachedAsset()
    }

    private func cachedRelease() -> ReleaseInfo? {
        guard let raw = defaults.string(forKey: Key.latestVersion), let version = AppVersion(raw) else { return nil }
        let page = defaults.string(forKey: Key.latestPage).flatMap(URL.init(string:)).flatMap { UpdateCheck.isTrustedReleasePage($0) ? $0 : nil }
        var asset: ReleaseAsset?
        if let name = defaults.string(forKey: Key.latestAssetName),
           let rawURL = defaults.string(forKey: Key.latestAssetURL),
           let url = URL(string: rawURL), UpdateCheck.isTrustedAssetURL(url),
           let sha = defaults.string(forKey: Key.latestAssetSHA256), sha.count == 64 {
            let size = (defaults.object(forKey: Key.latestAssetSize) as? NSNumber)?.int64Value ?? 0
            asset = ReleaseAsset(name: name, downloadURL: url, sha256: sha, size: size)
        }
        let notes = defaults.string(forKey: Key.latestNotes)
        return ReleaseInfo(version: version, pageURL: page ?? UpdateCheck.releasesPage, asset: asset, releaseNotes: notes)
    }

    private func restoreLastResult() {
        guard let release = cachedRelease() else { return }
        setAvailable(UpdateCheck.isNewer(release, than: currentVersion) ? release : nil)
    }

    private func setAvailable(_ release: ReleaseInfo?) {
        guard release != available else { return }
        available = release
        onAvailabilityChanged?()
    }
}
