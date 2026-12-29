import Darwin
import Foundation
import MSnipCore

/// 监听当前运行中的 `.app` 包与可执行文件在磁盘上是否被外部替换（例如 `brew upgrade` 或访达拖拽覆盖）。
/// 一旦原始 inode 变更或消失，回调通知主控制器立刻卸载主动式 `CGEventTap`，防止旧进程因 TCC `cdhash` 失配锁死全局输入。
@MainActor
final class BundleReplacementWatcher {
    private var sources: [DispatchSourceFileSystemObject] = []
    private var executablePath: String = ""
    private var initialIdentity: ExecutableFileIdentity?
    private var hasNotified = false
    private var onReplaced: (() -> Void)?

    deinit {
        for source in sources {
            source.cancel()
        }
    }

    func start(
        bundlePath: String = Bundle.main.bundlePath,
        executablePath: String? = Bundle.main.executablePath,
        onReplaced: @escaping @MainActor () -> Void
    ) {
        stop()
        guard bundlePath.hasSuffix(".app"),
              let execPath = executablePath,
              let identity = ExecutableFileIdentity.current(atPath: execPath) else {
            return
        }
        self.executablePath = execPath
        self.initialIdentity = identity
        self.onReplaced = onReplaced
        self.hasNotified = false

        for path in [bundlePath, execPath] {
            if let source = makeWatcher(forPath: path) {
                sources.append(source)
                source.resume()
            }
        }
    }

    func stop() {
        let active = sources
        sources.removeAll()
        for source in active {
            source.cancel()
        }
        initialIdentity = nil
        onReplaced = nil
    }

    private func makeWatcher(forPath path: String) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.delete, .rename, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.checkForReplacement()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        return source
    }

    private func checkForReplacement() {
        guard !hasNotified, let initialIdentity else { return }
        guard initialIdentity.hasChanged(atPath: executablePath) else { return }
        hasNotified = true
        let callback = onReplaced
        stop()
        callback?()
    }
}
