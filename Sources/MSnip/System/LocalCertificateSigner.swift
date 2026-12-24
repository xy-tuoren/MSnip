import AppKit
import Foundation
import MSnipCore

extension ToastHUD {
    /// 无默认参数的精准重载，避免全仓 160+ 处高频调用各自展开 9 参默认参数初始化代码
    @MainActor @inline(never)
    static func show(message: String) {
        show(message: message, subtitle: nil, preview: nil, swatch: nil, near: nil, actionTitle: nil, logFailure: nil, essential: false, onAction: nil)
    }

    @MainActor @inline(never)
    static func show(message: String, essential: Bool) {
        show(message: message, subtitle: nil, preview: nil, swatch: nil, near: nil, actionTitle: nil, logFailure: nil, essential: essential, onAction: nil)
    }

    @MainActor @inline(never)
    static func show(message: String, subtitle: String?) {
        show(message: message, subtitle: subtitle, preview: nil, swatch: nil, near: nil, actionTitle: nil, logFailure: nil, essential: false, onAction: nil)
    }

    @MainActor @inline(never)
    static func show(message: String, subtitle: String?, essential: Bool) {
        show(message: message, subtitle: subtitle, preview: nil, swatch: nil, near: nil, actionTitle: nil, logFailure: nil, essential: essential, onAction: nil)
    }

    @MainActor @inline(never)
    static func show(message: String, actionTitle: String?, onAction: (() -> Void)?) {
        show(message: message, subtitle: nil, preview: nil, swatch: nil, near: nil, actionTitle: actionTitle, logFailure: nil, essential: false, onAction: onAction)
    }

    @MainActor @inline(never)
    static func show(message: String, actionTitle: String?, essential: Bool, onAction: (() -> Void)?) {
        show(message: message, subtitle: nil, preview: nil, swatch: nil, near: nil, actionTitle: actionTitle, logFailure: nil, essential: essential, onAction: onAction)
    }
}

/// 本机固定代码签名证书管理与应用续签：
/// - 应用内更新时沿用本机固定证书对独立副本重签（任意步骤失败自动回退未改动的官方原包）；
/// - 提供幂等的 App 内「一键开启升级免重授权限」流程（生成 10 年期 `MSnip Local Signer`、引导系统信任、取消/失败清理半成品、副本重签后原子替换并重启）。
enum LocalCertificateSigner {
    // 1 字节状态位：低 4 位为缓存的签名类别（15=未初始化），最高位 0x80 表示正在开启
    nonisolated(unsafe) private static var stateBits: UInt8 = 0x0F

    private static var currentKind: CodeSignatureKind {
        let raw = stateBits & 0x0F
        if raw == 0x0F {
            let detected = inspectSignature(of: Bundle.main.bundleURL).kind.rawValue & 0x0F
            stateBits = (stateBits & 0xF0) | detected
            return CodeSignatureKind(rawValue: detected) ?? .unknown
        }
        return CodeSignatureKind(rawValue: raw) ?? .unknown
    }

    static var isLocalCertificateSigned: Bool { currentKind == .localCertificate }

    /// 仅当当前运行的是 `ad-hoc` 签名包且安装位置可原地替换时，才展示「一键开启升级免重授权限」入口
    @inline(never)
    static var canOfferOneClickEnable: Bool {
        guard currentKind == .adHoc,
              Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") != nil else { return false }
        let appURL = Bundle.main.bundleURL
        guard UpdateCheck.isSelfReplaceable(bundlePath: appURL.path) else { return false }
        let fm = FileManager.default
        return fm.isWritableFile(atPath: appURL.path)
            && fm.isWritableFile(atPath: appURL.deletingLastPathComponent().path)
    }

    // MARK: - 进程与签名检查

    /// 执行外部系统工具：capture 0=丢弃输出 / 1=读 stdout / 2=读 stderr（单向读避免管道死锁）
    @inline(never)
    static func exec(_ path: String, _ args: [String], _ capture: Int8) -> (Int32, Data) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        let pipe = (capture != 0) ? Pipe() : nil
        proc.standardOutput = (capture == 1) ? pipe : FileHandle.nullDevice
        proc.standardError = (capture == 2) ? pipe : FileHandle.nullDevice
        do { try proc.run() } catch { return (-1, Data()) }
        let data = pipe?.fileHandleForReading.readDataToEndOfFile() ?? Data()
        proc.waitUntilExit()
        return (proc.terminationStatus, data)
    }

    @inline(never)
    static func makePrivateTempDir(_ tag: String) -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("msnip-\(tag)-\(UUID().uuidString)", isDirectory: true)
        return (try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil ? dir : nil
    }

    @inline(never)
    static func inspectSignature(of appURL: URL) -> CodeSignatureInfo {
        let (_, data) = exec("/usr/bin/codesign", ["-dvvv", appURL.path], 2)
        return UpdateCheck.parseCodeSignature(codesignOutput: String(decoding: data, as: UTF8.self))
    }

    private static func listValidIdentities() -> [SigningIdentity] {
        let (st, data) = exec("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], 1)
        return st == 0 ? UpdateCheck.parseSigningIdentities(securityOutput: String(decoding: data, as: UTF8.self)) : []
    }

    /// 对临时 Mach-O 副本实际执行签名与严格校验，排除未受信任或私钥不可用的半成品证书
    @inline(never)
    private static func findVerifiedIdentity(in candidates: [SigningIdentity]) -> SigningIdentity? {
        guard !candidates.isEmpty, let dir = makePrivateTempDir("probe") else { return nil }
        defer { try? FileManager.default.removeItem(at: dir) }
        var args = ["-c", #"PATH=/usr/bin:/bin;d="$1";shift;cp /usr/bin/true "$d/p"||exit 1;for s in "$@";do codesign -f -o runtime -s "$s" "$d/p" 2>/dev/null&&codesign -v --strict "$d/p" 2>/dev/null&&printf %s "$s"&&exit 0;done;exit 1"#, "--", dir.path]
        for item in candidates { args.append(item.sha1) }
        let (st, out) = exec("/bin/sh", args, 1)
        guard st == 0 else { return nil }
        let matched = String(decoding: out, as: UTF8.self)
        for item in candidates where item.sha1 == matched { return item }
        return nil
    }

    /// 拷贝源 `.app` 至临时目录独立副本、保留/兜底音频 entitlement 并完成重签与严格验证
    @inline(never)
    private static func stageAndResign(source: URL, identity: SigningIdentity, in dir: URL) -> URL? {
        let staged = dir.appendingPathComponent("MSnip.app", isDirectory: true)
        let entURL = dir.appendingPathComponent("e.plist")
        let script = #"PATH=/usr/bin:/bin;ditto "$1" "$2"||exit 1;codesign -d --entitlements - --xml "$2">"$3" 2>/dev/null;[ -s "$3" ]&&plutil -lint -s "$3"||printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>' >"$3";grep -q com.apple.security.device.audio-input "$3"||/usr/libexec/PlistBuddy -c "Add :com.apple.security.device.audio-input bool true" "$3" >/dev/null 2>&1;([ "$6" = 1 ]&&codesign -f -o runtime --entitlements "$3" -i "$5" -s "$4" --signature-size=2048 "$2" 2>/dev/null||codesign -f -o runtime --entitlements "$3" -i "$5" -s "$4" "$2" 2>/dev/null)&&codesign -v --deep --strict "$2" 2>/dev/null&&codesign -d --entitlements - --xml "$2" 2>/dev/null|grep -q com.apple.security.device.audio-input"#
        let compact = (identity.name == UpdateCheck.localSignerCommonName) ? "1" : "0"
        guard exec("/bin/sh", ["-c", script, "--", source.path, staged.path, entURL.path, identity.sha1, UpdateCheck.bundleIdentifier, compact], 0).0 == 0 else {
            return nil
        }
        let info = inspectSignature(of: staged)
        return (info.isStableCertificate && info.leafAuthority == identity.name) ? staged : nil
    }

    /// 原子替换目标 `.app` 并按签名变化精确决定是否清理旧 TCC 僵尸记录（更新与一键启证共用）
    @inline(never)
    static func atomicReplaceAndResetTCC(
        targetAppURL: URL,
        stagedAppURL: URL,
        backupName: String,
        previousSignature: CodeSignatureInfo,
        finalSignature: CodeSignatureInfo
    ) -> Bool {
        let fm = FileManager.default
        guard (try? fm.replaceItemAt(targetAppURL, withItemAt: stagedAppURL, backupItemName: backupName, options: .usingNewMetadataOnly)) != nil else {
            return false
        }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: targetAppURL.path)
        if UpdateCheck.shouldResetTCCAfterReplace(previous: previousSignature, final: finalSignature) {
            for service in ["ScreenCapture", "Accessibility", "Microphone"] {
                _ = exec("/usr/bin/tccutil", ["reset", service, UpdateCheck.bundleIdentifier], 0)
            }
        }
        return true
    }

    /// 应用内更新安全续签：在独立副本上尝试用本机固定证书重签，任意步骤失败自动回退未改动的官方原包
    @inline(never)
    static func resignStagedUpdateIfApplicable(
        stagedAppURL: URL,
        stageDir: URL,
        currentSignature: CodeSignatureInfo,
        stagedSignature: CodeSignatureInfo
    ) -> (appURL: URL, finalSignature: CodeSignatureInfo) {
        let candidates = UpdateCheck.resignIdentityCandidates(
            current: currentSignature,
            staged: stagedSignature,
            availableIdentities: listValidIdentities()
        )
        guard let identity = findVerifiedIdentity(in: candidates) else {
            return (stagedAppURL, stagedSignature)
        }
        let resignedDir = stageDir.appendingPathComponent("resigned", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: resignedDir, withIntermediateDirectories: true)) != nil,
              let resignedApp = stageAndResign(source: stagedAppURL, identity: identity, in: resignedDir) else {
            try? FileManager.default.removeItem(at: resignedDir)
            MSnipLog.warning(.app, "Update resign fallback to ad-hoc")
            return (stagedAppURL, stagedSignature)
        }
        let finalSig = inspectSignature(of: resignedApp)
        MSnipLog.info(.app, "Update resigned: sig=\(finalSig.logTag)")
        return (resignedApp, finalSig)
    }

    // MARK: - 一键建证、信任与安全重签替换

    /// 供权限引导窗口与设置页共用的主线程一键开启入口（防重入、GCD 后台执行、明确反馈并在成功后重启）
    @MainActor @inline(never)
    static func startOneClickEnable(onBusyChanged: @escaping @MainActor (Bool) -> Void) {
        guard (stateBits & 0x80) == 0 else { return }
        guard canOfferOneClickEnable else {
            ToastHUD.show(message: L("当前安装位置无法自动启用本机证书"), essential: true)
            return
        }
        stateBits |= 0x80
        onBusyChanged(true)
        ToastHUD.showProgress(
            message: L("正在配置本机签名证书…"),
            subtitle: L("如弹出系统授权框，请验证密码或触控 ID"),
            progress: 0.35
        )
        let targetAppURL = Bundle.main.bundleURL
        DispatchQueue.global(qos: .userInitiated).async {
            let code = enablePersistentLocalSigning(targetAppURL: targetAppURL)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    stateBits &= 0x7F
                    onBusyChanged(false)
                    let msg = (code == 0) ? L("✓ 已开启升级免重授权限，正在重启 MSnip…")
                        : (code == 1 ? L("已取消配置本机证书") : L("开启本机证书失败，请检查钥匙串权限后重试"))
                    ToastHUD.show(message: msg, essential: true)
                    if code == 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MSnipRelauncher.relaunch() }
                    }
                }
            }
        }
    }

    /// 幂等开启流程（后台执行）：返回 0 成功 / 1 取消 / 2 失败
    @inline(never)
    private static func enablePersistentLocalSigning(targetAppURL: URL) -> Int32 {
        let currentSig = inspectSignature(of: targetAppURL)
        let existing = UpdateCheck.preferredLocalIdentityCandidates(from: listValidIdentities())
        let identity: SigningIdentity
        if let verified = findVerifiedIdentity(in: existing) {
            identity = verified
        } else {
            let (created, cancelled) = createAndTrustLocalSignerCertificate()
            guard let created else { return cancelled ? 1 : 2 }
            identity = created
        }

        // 严禁原地重签运行中的 Bundle.main（Apple Silicon 内核会直接 SIGKILL），必须在独立临时目录重签副本
        guard let stageDir = makePrivateTempDir("resign"),
              let stagedAppURL = stageAndResign(source: targetAppURL, identity: identity, in: stageDir) else {
            MSnipLog.warning(.app, "Enable local signing failed: resign")
            return 2
        }
        defer { try? FileManager.default.removeItem(at: stageDir) }
        let finalSig = inspectSignature(of: stagedAppURL)
        guard atomicReplaceAndResetTCC(
            targetAppURL: targetAppURL,
            stagedAppURL: stagedAppURL,
            backupName: "MSnip.app.resign-backup",
            previousSignature: currentSig,
            finalSignature: finalSig
        ) else {
            MSnipLog.warning(.app, "Enable local signing failed: replace")
            return 2
        }
        MSnipLog.info(.app, "Enabled local signing: sig=\(finalSig.logTag)")
        return 0
    }

    @inline(never)
    private static func createAndTrustLocalSignerCertificate() -> (SigningIdentity?, Bool) {
        let keychain = NSHomeDirectory() + "/Library/Keychains/login.keychain-db"
        guard let tmpDir = makePrivateTempDir("certgen") else { return (nil, false) }
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 通过位置参数传路径与一次性口令，零 shell 注入；先清理未受信任半成品，再按 scripts/setup-cert.sh 参数建证与信任，取消或失败按 SHA-1 清除半成品
        let script = #"PATH=/usr/bin:/bin;d="$1";k="$2";p="$3";n="$4";v=$(security find-identity -v -p codesigning 2>/dev/null);for h in $(security find-certificate -a -Z -c "$n" "$k" 2>/dev/null|awk '/SHA-1 hash:/{print $3}');do printf %s "$v"|grep -qi "$h"||security delete-identity -Z "$h" "$k" 2>/dev/null||security delete-certificate -Z "$h" "$k" 2>/dev/null||true;done;printf '[req]\ndistinguished_name=d\nx509_extensions=e\nprompt=no\n[d]\nCN=%s\nO=MSnip Local Development\n[e]\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\nsubjectKeyIdentifier=hash\n' "$n">"$d/o"&&openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/k" -out "$d/c" -days 3650 -config "$d/o" 2>/dev/null&&s=$(openssl x509 -noout -fingerprint -sha1 -in "$d/c" 2>/dev/null|sed 's/.*=//;s/://g')&&(openssl pkcs12 -export -legacy -inkey "$d/k" -in "$d/c" -out "$d/p" -passout "pass:$p" 2>/dev/null||openssl pkcs12 -export -inkey "$d/k" -in "$d/c" -out "$d/p" -passout "pass:$p" 2>/dev/null)&&security import "$d/p" -k "$k" -P "$p" -T /usr/bin/codesign >/dev/null 2>&1||exit 11;security add-trusted-cert -r trustRoot -p codeSign -k "$k" "$d/c";r=$?;[ $r -ne 0 ]&&[ -n "$s" ]&&(security delete-identity -Z "$s" "$k" 2>/dev/null||security delete-certificate -Z "$s" "$k" 2>/dev/null||true);exit $r"#
        let (st, errData) = exec("/bin/sh", ["-c", script, "--", tmpDir.path, keychain, UUID().uuidString, UpdateCheck.localSignerCommonName], 2)
        if st != 0 {
            let cancelled = UpdateCheck.isUserCancelledTrustError(status: st, stderr: String(decoding: errData, as: UTF8.self))
            if !cancelled { MSnipLog.warning(.app, "Enable local signing failed: cert-\(st)") }
            return (nil, cancelled)
        }
        if let verified = findVerifiedIdentity(in: UpdateCheck.preferredLocalIdentityCandidates(from: listValidIdentities())) {
            return (verified, false)
        }
        MSnipLog.warning(.app, "Enable local signing failed: verify")
        return (nil, false)
    }
}
