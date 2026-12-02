import Foundation

/// 应用版本号（`1.2.0`、`v1.2`）：逐段按数字比较，缺的段视为 0（`1.2` 与 `1.2.0` 相等）。
/// 只接受纯数字段，`1.2.0-beta` 这类预发布写法解析失败，因此不会触发更新提醒。
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let components: [Int]

    public init?(_ text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespaces))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var comps: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 6, part.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(part) else { return nil }
            comps.append(n)
        }
        components = comps
    }

    public var description: String { components.map(String.init).joined(separator: ".") }

    private func padded(to count: Int) -> [Int] { components + Array(repeating: 0, count: max(0, count - components.count)) }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.components.count, b.components.count)
        return a.padded(to: n) == b.padded(to: n)
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.components.count, b.components.count)
        return a.padded(to: n).lexicographicallyPrecedes(b.padded(to: n))
    }
}

/// 对应当前芯片架构的正式安装包资产（带 GitHub 官方 SHA-256 校验摘要）
public struct ReleaseAsset: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let sha256: String
    public let size: Int64

    public init(name: String, downloadURL: URL, sha256: String, size: Int64) {
        self.name = name
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.size = size
    }
}

/// GitHub 上的一个正式发布版本
public struct ReleaseInfo: Equatable, Sendable {
    public let version: AppVersion
    public let pageURL: URL
    public let asset: ReleaseAsset?

    public init(version: AppVersion, pageURL: URL, asset: ReleaseAsset? = nil) {
        self.version = version
        self.pageURL = pageURL
        self.asset = asset
    }
}

/// 检查更新与应用内自更新的纯校验逻辑（零网络与全局状态，100% 可单测）
public enum UpdateCheck {
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/xy-tuoren/MSnip/releases/latest")!
    public static let repositoryPage = URL(string: "https://github.com/xy-tuoren/MSnip")!
    public static let releasesPage = URL(string: "https://github.com/xy-tuoren/MSnip/releases/latest")!
    public static let checkInterval: TimeInterval = 24 * 3600

    #if arch(arm64)
    public static let currentArch = "arm64"
    #else
    public static let currentArch = "x86_64"
    #endif

    /// 解析 `releases/latest` 的 JSON；草稿、预发布或版本号不规范时返回 nil。
    /// 发布页与安装包下载地址均严格限定在本仓库 github.com https 路径下，安装包必须携带合法 64 位 SHA-256 摘要。
    public static func parseLatestRelease(_ data: Data, arch: String = currentArch) -> ReleaseInfo? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let version = AppVersion(tag),
              obj["draft"] as? Bool != true,
              obj["prerelease"] as? Bool != true else { return nil }
        var page = releasesPage
        if let raw = obj["html_url"] as? String, let url = URL(string: raw), isTrustedReleasePage(url) { page = url }

        let expectedName = "MSnip-v\(version.description)-macOS-\(arch).zip"
        var matchedAsset: ReleaseAsset?
        if let assets = obj["assets"] as? [[String: Any]] {
            for item in assets {
                guard let name = item["name"] as? String, name == expectedName,
                      let rawURL = item["browser_download_url"] as? String,
                      let url = URL(string: rawURL), isTrustedAssetURL(url),
                      let rawDigest = item["digest"] as? String,
                      let sha = parseSHA256Digest(rawDigest) else { continue }
                let size = (item["size"] as? NSNumber)?.int64Value ?? 0
                matchedAsset = ReleaseAsset(name: name, downloadURL: url, sha256: sha, size: max(0, size))
                break
            }
        }
        return ReleaseInfo(version: version, pageURL: page, asset: matchedAsset)
    }

    public static func isTrustedReleasePage(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com" && url.path.hasPrefix("/xy-tuoren/MSnip/releases/")
    }

    public static func isTrustedAssetURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com"
            && url.path.hasPrefix("/xy-tuoren/MSnip/releases/download/")
            && url.path.hasSuffix(".zip")
    }

    /// 解析 GitHub API 的 `"sha256:<64位十六进制>"` 摘要（严格校验长度与十六进制字符）
    public static func parseSHA256Digest(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "sha256:"
        guard trimmed.lowercased().hasPrefix(prefix) else { return nil }
        let hex = String(trimmed.dropFirst(prefix.count)).lowercased()
        guard hex.count == 64, hex.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else { return nil }
        return hex
    }

    /// 判断当前应用包路径是否适合原地原子替换（排除开发构建、App Translocation 沙盒隔离路径及只读挂载卷）
    public static func isSelfReplaceable(bundlePath: String) -> Bool {
        guard bundlePath.hasSuffix(".app"),
              !bundlePath.contains("/AppTranslocation/"),
              !bundlePath.hasPrefix("/Volumes/") else { return false }
        return true
    }

    /// 从 `codesign -dv` 输出中提取 `TeamIdentifier=`；临时签名/本地证书返回 `not set` 时返回 nil
    public static func parseTeamIdentifier(codesignOutput: String) -> String? {
        for line in codesignOutput.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("TeamIdentifier=") else { continue }
            let val = line.dropFirst("TeamIdentifier=".count).trimmingCharacters(in: .whitespaces)
            return (!val.isEmpty && val != "not set") ? val : nil
        }
        return nil
    }

    /// 判断 `codesign -dv` 输出是否为临时 ad-hoc 签名（仅此场景下替换后需清理旧 CDHash 残留的失效 TCC 项）
    public static func isAdHocSigned(codesignOutput: String) -> Bool {
        codesignOutput.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespaces) == "Signature=adhoc"
        }
    }

    /// 若 `codesign -dvvv` 输出确认为临时 ad-hoc 签名，提取其唯一 `CDHash`（证书签名或提取失败一律返回 nil）
    public static func parseAdHocCDHash(codesignOutput: String) -> String? {
        guard isAdHocSigned(codesignOutput: codesignOutput) else { return nil }
        for line in codesignOutput.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("CDHash=") else { continue }
            let hash = trimmed.dropFirst("CDHash=".count).trimmingCharacters(in: .whitespaces).lowercased()
            if hash.count >= 20, hash.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) {
                return hash
            }
        }
        return nil
    }

    /// 校验解压出的可执行文件 Mach-O 头是否包含目标架构（防止错包替换）
    public static func matchesMachOArchitecture(headerData: Data, arch: String = currentArch) -> Bool {
        guard headerData.count >= 8 else { return false }
        let b = headerData.startIndex
        let magic = UInt32(headerData[b])
            | (UInt32(headerData[b + 1]) << 8)
            | (UInt32(headerData[b + 2]) << 16)
            | (UInt32(headerData[b + 3]) << 24)
        let cputype = UInt32(headerData[b + 4])
            | (UInt32(headerData[b + 5]) << 8)
            | (UInt32(headerData[b + 6]) << 16)
            | (UInt32(headerData[b + 7]) << 24)
        guard magic == 0xFEED_FACF else { return false } // MH_MAGIC_64 (little-endian)
        let expectedCPU: UInt32 = (arch == "arm64") ? 0x0100_000C : 0x0100_0007
        return cputype == expectedCPU
    }

    /// 距上次成功检查满 24 小时才再查；从没查过，或系统时间被往回调过（上次时间在未来）时立即检查
    public static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        return elapsed >= checkInterval || elapsed < 0
    }

    /// 只有比当前版本新的正式版才提醒；当前版本号读不出来（开发构建）时一律不提醒
    public static func isNewer(_ release: ReleaseInfo, than current: String?) -> Bool {
        guard let current, let installed = AppVersion(current) else { return false }
        return release.version > installed
    }
}
