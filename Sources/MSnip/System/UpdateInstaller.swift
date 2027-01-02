import CryptoKit
import Foundation
import MSnipCore

/// 已完成 SHA-256、Mach-O 架构、代码签名防降级校验及可选本机固定证书续签的待安装更新包（引用类型避免多字段结构体拷贝膨胀）
final class StagedUpdateBundle: Sendable {
    let version: AppVersion
    let sha256: String
    let stageDir: URL
    let installAppURL: URL
    let previousSignature: CodeSignatureInfo
    let finalSignature: CodeSignatureInfo

    init(
        version: AppVersion,
        sha256: String,
        stageDir: URL,
        installAppURL: URL,
        previousSignature: CodeSignatureInfo,
        finalSignature: CodeSignatureInfo
    ) {
        self.version = version
        self.sha256 = sha256
        self.stageDir = stageDir
        self.installAppURL = installAppURL
        self.previousSignature = previousSignature
        self.finalSignature = finalSignature
    }

    var preservesPermissions: Bool {
        !UpdateCheck.shouldResetTCCAfterReplace(previous: previousSignature, final: finalSignature)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: stageDir)
    }
}

/// 后台预下载任务取消令牌（切离「自动更新」档位、发现更新版本或应用退出时即时中止下载、唤醒重试等待并回收暂存目录）
final class UpdateDownloadCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private weak var currentTask: URLSessionDownloadTask?
    private var activeSemaphore: DispatchSemaphore?
    private var trackedStageDir: URL?
    private let backoffSemaphore = DispatchSemaphore(value: 0)
    private let workerGroup = DispatchGroup()

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func enterWorker() { workerGroup.enter() }
    func leaveWorker() { workerGroup.leave() }

    func trackStageDir(_ url: URL) {
        lock.lock()
        let isCanc = cancelled
        trackedStageDir = url
        lock.unlock()
        if isCanc { try? FileManager.default.removeItem(at: url) }
    }

    func bind(_ task: URLSessionDownloadTask, semaphore: DispatchSemaphore) -> Bool {
        lock.lock()
        if cancelled {
            lock.unlock()
            task.cancel()
            return false
        }
        currentTask = task
        activeSemaphore = semaphore
        lock.unlock()
        return true
    }

    func unbind(semaphore: DispatchSemaphore) {
        lock.lock()
        if activeSemaphore === semaphore { activeSemaphore = nil }
        lock.unlock()
    }

    func waitBackoff(_ seconds: TimeInterval) -> Bool {
        if isCancelled { return false }
        _ = backoffSemaphore.wait(timeout: .now() + seconds)
        return !isCancelled
    }

    func cancel(waitForCleanupUpTo timeout: TimeInterval = 0) {
        lock.lock()
        cancelled = true
        let task = currentTask
        let sem = activeSemaphore
        let dir = trackedStageDir
        currentTask = nil
        activeSemaphore = nil
        lock.unlock()
        task?.cancel()
        sem?.signal()
        backoffSemaphore.signal()
        if timeout > 0 {
            _ = workerGroup.wait(timeout: .now() + timeout)
        }
        if let dir {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}

enum UpdateInstallError: Error {
    case cancelled
    case downloadFailed
    case checksumMismatch
    case extractFailed
    case invalidPackage
    case invalidSignature
    case replaceFailed

    var logTag: String {
        switch self {
        case .cancelled:        return "cancelled"
        case .downloadFailed:   return "download"
        case .checksumMismatch: return "sha256"
        case .extractFailed:    return "extract"
        case .invalidPackage:   return "package"
        case .invalidSignature: return "codesign"
        case .replaceFailed:    return "replace"
        }
    }

    var userMessage: String {
        switch self {
        case .cancelled:        return L("更新已取消")
        case .downloadFailed:   return L("下载失败，请检查网络")
        case .checksumMismatch: return L("安装包完整性校验未通过")
        case .extractFailed:    return L("安装包解压失败")
        case .invalidPackage:   return L("安装包版本或架构校验失败")
        case .invalidSignature: return L("安装包签名校验未通过")
        case .replaceFailed:    return L("替换应用失败，请确认权限")
        }
    }
}

/// 安装包双线路探测、断点续传下载、完整性/签名核验、本机证书预重签暂存与原子替换落地
enum UpdateInstaller {
    @inline(never)
    nonisolated static func formatMB(_ bytes: Int64) -> String {
        String(format: "%.1f", max(0.0, Double(bytes) / 1_048_576.0))
    }

    nonisolated static func progressDisplay(written: Int64, expected: Int64, fallbackSize: Int64) -> (Double, String) {
        let total = expected > 0 ? expected : fallbackSize
        if total > 0 {
            let ratio = min(1.0, max(0.0, Double(written) / Double(total)))
            let frac = min(0.99, max(0.03, ratio))
            let sub = "\(min(99, Int((ratio * 100.0).rounded())))% · \(formatMB(written)) / \(formatMB(total)) MB"
            return (frac, sub)
        }
        return (min(0.95, 0.1 + Double(written) / 4_000_000.0), L("已下载 %@ MB", formatMB(written)))
    }

    nonisolated static func probeReleaseEndpoints(
        index: Int,
        currentVersion: String,
        cached: ReleaseInfo?,
        savedETag: String?,
        savedETagEndpoint: String?,
        session: URLSession,
        done: @escaping @Sendable (UpdateChecker.Outcome, ReleaseInfo?, String?, String?, Bool) -> Void
    ) {
        let endpoints = UpdateCheck.releaseAPIEndpoints
        guard index < endpoints.count else { done(.failed, nil, nil, nil, false); return }
        let endpoint = endpoints[index]
        var request = URLRequest(
            url: endpoint,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: (endpoint == UpdateCheck.mirrorLatestReleaseAPI) ? 10 : 15
        )
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MSnip/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let matchesETag = savedETagEndpoint == endpoint.absoluteString
            || (savedETagEndpoint == nil && endpoint == UpdateCheck.latestReleaseAPI)
        if let savedETag, !savedETag.isEmpty, matchesETag {
            request.setValue(savedETag, forHTTPHeaderField: "If-None-Match")
        }
        let host = endpoint.host ?? "-"
        session.dataTask(with: request) { data, response, error in
            if let error {
                MSnipLog.warning(.app, "Update check (\(host)) failed: URLError \((error as? URLError)?.code.rawValue ?? -1)")
                probeReleaseEndpoints(index: index + 1, currentVersion: currentVersion, cached: cached, savedETag: savedETag, savedETagEndpoint: savedETagEndpoint, session: session, done: done)
                return
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 304, let cached {
                done(UpdateCheck.isNewer(cached, than: currentVersion) ? .available(cached) : .upToDate, nil, nil, nil, false)
            } else if status == 200, let data, let release = UpdateCheck.parseLatestRelease(data) {
                MSnipLog.info(.app, "Update check (\(host)): latest=\(release.version) installed=\(currentVersion)")
                done(UpdateCheck.isNewer(release, than: currentVersion) ? .available(release) : .upToDate,
                     release, http?.value(forHTTPHeaderField: "ETag"), endpoint.absoluteString, false)
            } else if status == 404, endpoint == UpdateCheck.latestReleaseAPI {
                done(.upToDate, nil, nil, nil, true)
            } else {
                MSnipLog.warning(.app, "Update check (\(host)) failed: HTTP \(status)")
                probeReleaseEndpoints(index: index + 1, currentVersion: currentVersion, cached: cached, savedETag: savedETag, savedETagEndpoint: savedETagEndpoint, session: session, done: done)
            }
        }.resume()
    }

    @inline(never)
    nonisolated static func makeStageDir(_ tag: String, in tempDirectory: URL = FileManager.default.temporaryDirectory) -> URL? {
        let fm = FileManager.default
        let dir = tempDirectory.appendingPathComponent("msnip-\(tag)-\(UUID().uuidString)", isDirectory: true)
        return (try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil ? dir : nil
    }

    @inline(never)
    nonisolated static func cleanupStaleAutoUpdateDirs(in tempDirectory: URL = FileManager.default.temporaryDirectory) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: tempDirectory, includingPropertiesForKeys: nil) else { return }
        let prefix = UpdateCheck.autoUpdateTempPrefix
        for url in entries where url.lastPathComponent.hasPrefix(prefix) {
            try? fm.removeItem(at: url)
        }
    }

    @inline(never)
    nonisolated static func downloadVerifyAndStage(
        release: ReleaseInfo,
        asset: ReleaseAsset,
        userAgent: String,
        configuration: URLSessionConfiguration,
        targetAppURL: URL,
        tempTag: String,
        tempDirectory: URL = FileManager.default.temporaryDirectory,
        cancelToken: UpdateDownloadCancelToken?,
        onStatus: @escaping @Sendable (String, Double?) -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        onStartVerify: @escaping @Sendable () -> Void
    ) throws -> StagedUpdateBundle {
        if cancelToken?.isCancelled == true { throw UpdateInstallError.cancelled }
        guard let stageDir = makeStageDir(tempTag, in: tempDirectory) else {
            throw UpdateInstallError.replaceFailed
        }
        cancelToken?.trackStageDir(stageDir)
        var keepStageDir = false
        defer { if !keepStageDir { try? FileManager.default.removeItem(at: stageDir) } }

        let zipURL = stageDir.appendingPathComponent("update.zip")
        let candidates = UpdateCheck.downloadCandidates(for: asset)
        var lastError: Error = UpdateInstallError.downloadFailed
        var downloaded = false

        for (idx, candidateURL) in candidates.enumerated() {
            if cancelToken?.isCancelled == true { throw UpdateInstallError.cancelled }
            let hasNext = idx + 1 < candidates.count
            if idx > 0 { onStatus(L("正在切换备用线路下载…"), 0.02) }
            do {
                try downloadCandidateWithRetry(
                    url: candidateURL,
                    userAgent: userAgent,
                    destinationURL: zipURL,
                    configuration: configuration,
                    allowFreshRetry: !hasNext,
                    cancelToken: cancelToken,
                    onStatus: { onStatus($0, nil) },
                    onProgress: onProgress
                )
                try verifyZipDigestSync(zipURL: zipURL, expectedSHA256: asset.sha256)
                downloaded = true
                break
            } catch {
                try? FileManager.default.removeItem(at: zipURL)
                if cancelToken?.isCancelled == true { throw UpdateInstallError.cancelled }
                lastError = error
                let tag = (error as? UpdateInstallError)?.logTag ?? "net-\((error as? URLError)?.code.rawValue ?? -1)"
                MSnipLog.warning(.app, "Update download (\(candidateURL.host ?? "-")) failed: \(tag)")
            }
        }
        guard downloaded else { throw lastError }
        if cancelToken?.isCancelled == true { throw UpdateInstallError.cancelled }

        onStartVerify()
        let bundle = try stageVerifiedPackage(
            zipURL: zipURL,
            stageDir: stageDir,
            expectedVersion: release.version,
            expectedSHA256: asset.sha256,
            targetAppURL: targetAppURL
        )
        if cancelToken?.isCancelled == true { throw UpdateInstallError.cancelled }
        keepStageDir = true
        return bundle
    }

    @inline(never)
    nonisolated static func stageVerifiedPackage(
        zipURL: URL,
        stageDir: URL,
        expectedVersion: AppVersion,
        expectedSHA256: String,
        targetAppURL: URL
    ) throws -> StagedUpdateBundle {
        let fm = FileManager.default
        try verifyZipDigestSync(zipURL: zipURL, expectedSHA256: expectedSHA256)

        let extractDir = stageDir.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        guard LocalCertificateSigner.exec("/usr/bin/ditto", ["-xk", zipURL.path, extractDir.path], 0).0 == 0 else {
            throw UpdateInstallError.extractFailed
        }
        try? fm.removeItem(at: zipURL)

        let stagedAppURL = extractDir.appendingPathComponent("MSnip.app", isDirectory: true)
        let plistURL = stagedAppURL.appendingPathComponent("Contents/Info.plist")
        let binURL = stagedAppURL.appendingPathComponent("Contents/MacOS/MSnip")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == UpdateCheck.bundleIdentifier,
              let rawVer = plist["CFBundleShortVersionString"] as? String,
              AppVersion(rawVer) == expectedVersion,
              let binHandle = try? FileHandle(forReadingFrom: binURL) else {
            throw UpdateInstallError.invalidPackage
        }
        let headerData = binHandle.readData(ofLength: 8)
        binHandle.closeFile()
        guard UpdateCheck.matchesMachOArchitecture(headerData: headerData) else {
            throw UpdateInstallError.invalidPackage
        }
        guard LocalCertificateSigner.exec("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedAppURL.path], 0).0 == 0 else {
            throw UpdateInstallError.invalidSignature
        }
        let currentSignature = LocalCertificateSigner.inspectSignature(of: targetAppURL)
        let stagedSignature = LocalCertificateSigner.inspectSignature(of: stagedAppURL)
        guard UpdateCheck.validateUpdateSignature(current: currentSignature, staged: stagedSignature) else {
            throw UpdateInstallError.invalidSignature
        }

        let (installAppURL, finalSignature) = LocalCertificateSigner.resignStagedUpdateIfApplicable(
            stagedAppURL: stagedAppURL,
            stageDir: stageDir,
            currentSignature: currentSignature,
            stagedSignature: stagedSignature
        )
        if installAppURL != stagedAppURL {
            try? fm.removeItem(at: extractDir)
        }
        return StagedUpdateBundle(
            version: expectedVersion,
            sha256: expectedSHA256,
            stageDir: stageDir,
            installAppURL: installAppURL,
            previousSignature: currentSignature,
            finalSignature: finalSignature
        )
    }

    @inline(never)
    nonisolated static func applyStaged(_ bundle: StagedUpdateBundle, targetAppURL: URL) throws {
        defer { bundle.cleanup() }
        guard FileManager.default.fileExists(atPath: bundle.installAppURL.path),
              LocalCertificateSigner.exec("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.installAppURL.path], 0).0 == 0 else {
            throw UpdateInstallError.invalidSignature
        }
        let currentSignature = LocalCertificateSigner.inspectSignature(of: targetAppURL)
        guard UpdateCheck.validateUpdateSignature(current: currentSignature, staged: bundle.finalSignature) else {
            throw UpdateInstallError.invalidSignature
        }
        guard LocalCertificateSigner.atomicReplaceAndResetTCC(
            targetAppURL: targetAppURL,
            stagedAppURL: bundle.installAppURL,
            backupName: "MSnip.app.update-backup",
            previousSignature: currentSignature,
            finalSignature: bundle.finalSignature
        ) else {
            throw UpdateInstallError.replaceFailed
        }
    }

    @inline(never)
    nonisolated static func verifyZipDigestSync(zipURL: URL, expectedSHA256: String) throws {
        let attrs = try? FileManager.default.attributesOfItem(atPath: zipURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= 64 * 1024 * 1024, try sha256Hex(of: zipURL) == expectedSHA256 else {
            throw UpdateInstallError.checksumMismatch
        }
    }

    @inline(never)
    private nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { fh.closeFile() }
        var hasher = SHA256()
        while true {
            let chunk = fh.readData(ofLength: 262_144)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return CloudRequestHelper.hexString(Data(hasher.finalize()))
    }

    @inline(never)
    private nonisolated static func downloadCandidateWithRetry(
        url: URL,
        userAgent: String,
        destinationURL: URL,
        configuration: URLSessionConfiguration,
        allowFreshRetry: Bool,
        cancelToken: UpdateDownloadCancelToken?,
        onStatus: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) throws {
        let delegate = UpdateDownloadDelegate(destinationURL: destinationURL, cancelToken: cancelToken, onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var resumeData: Data?
        var didFreshRetry = false
        for attempt in 0..<3 {
            if cancelToken?.isCancelled == true { throw UpdateInstallError.cancelled }
            let err: Error?
            if let data = resumeData {
                err = delegate.runSync(session: session, resumeData: data)
            } else {
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                err = delegate.runSync(session: session, request: req)
            }
            guard let error = err else { return }
            if cancelToken?.isCancelled == true { throw UpdateInstallError.cancelled }
            let nextResume = ((error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data)
                .flatMap { $0.isEmpty ? nil : $0 }
            let canRetry = (attempt + 1 < 3) && UpdateCheck.isRetryableDownloadError(error)
            if canRetry, let nextResume {
                resumeData = nextResume
                onStatus(L("网络波动，正在断点续传…"))
                let waitSec = (attempt == 0) ? 0.8 : 1.6
                if let cancelToken { guard cancelToken.waitBackoff(waitSec) else { throw UpdateInstallError.cancelled } }
                else { Thread.sleep(forTimeInterval: waitSec) }
                continue
            }
            if canRetry, allowFreshRetry, !didFreshRetry {
                didFreshRetry = true
                resumeData = nil
                onStatus(L("正在连接下载服务器…"))
                if let cancelToken { guard cancelToken.waitBackoff(1.0) else { throw UpdateInstallError.cancelled } }
                else { Thread.sleep(forTimeInterval: 1.0) }
                continue
            }
            throw error
        }
    }
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let cancelToken: UpdateDownloadCancelToken?
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var semaphore: DispatchSemaphore?
    private var failure: Error?
    private var completedOK = false
    private var activeTaskID: Int?
    private var lastReportUptime: TimeInterval = 0

    init(destinationURL: URL, cancelToken: UpdateDownloadCancelToken?, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.cancelToken = cancelToken
        self.onProgress = onProgress
    }

    func runSync(session: URLSession, request: URLRequest) -> Error? {
        runTask(session.downloadTask(with: request))
    }

    func runSync(session: URLSession, resumeData: Data) -> Error? {
        runTask(session.downloadTask(withResumeData: resumeData))
    }

    private func runTask(_ task: URLSessionDownloadTask) -> Error? {
        let sem = DispatchSemaphore(value: 0)
        if let cancelToken, !cancelToken.bind(task, semaphore: sem) { return UpdateInstallError.cancelled }
        defer { cancelToken?.unbind(semaphore: sem) }
        lock.lock()
        semaphore = sem
        failure = nil
        completedOK = false
        activeTaskID = task.taskIdentifier
        lastReportUptime = 0
        lock.unlock()
        task.resume()
        sem.wait()
        if cancelToken?.isCancelled == true { return UpdateInstallError.cancelled }
        lock.lock()
        let err = completedOK ? nil : (failure ?? UpdateInstallError.downloadFailed)
        lock.unlock()
        return err
    }

    private func finish(taskID: Int, error: Error?) {
        lock.lock()
        guard activeTaskID == taskID else { lock.unlock(); return }
        activeTaskID = nil
        completedOK = (error == nil)
        failure = error
        let sem = semaphore
        semaphore = nil
        lock.unlock()
        sem?.signal()
    }

    private func emitProgress(taskID: Int, written: Int64, expected: Int64, force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard activeTaskID == taskID else { lock.unlock(); return }
        let shouldReport = force || (now - lastReportUptime) >= 0.08 || (expected > 0 && written >= expected)
        if shouldReport { lastReportUptime = now }
        lock.unlock()
        if shouldReport { onProgress(written, expected) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
        emitProgress(taskID: downloadTask.taskIdentifier, written: fileOffset, expected: expectedTotalBytes, force: true)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        emitProgress(taskID: downloadTask.taskIdentifier, written: totalBytesWritten, expected: totalBytesExpectedToWrite, force: false)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse,
              http.statusCode == 200 || http.statusCode == 206,
              downloadTask.response?.url?.scheme == "https" else {
            finish(taskID: downloadTask.taskIdentifier, error: UpdateInstallError.downloadFailed)
            return
        }
        do {
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.moveItem(at: location, to: destinationURL)
            finish(taskID: downloadTask.taskIdentifier, error: nil)
        } catch {
            finish(taskID: downloadTask.taskIdentifier, error: UpdateInstallError.downloadFailed)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(taskID: task.taskIdentifier, error: error ?? UpdateInstallError.downloadFailed)
    }
}
