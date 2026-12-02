import Foundation

/// 纯文本翻译预处理、隐私应用过滤与轻量内存历史环（零外部依赖，100% 可单测）
public enum TextTranslationPipeline {
    /// 智能合并 PDF / 终端复制带来的硬换行：单行文本原样清洗零宽字符，多行复用 `OCRTextFormatter.mergeTranscriptLines`
    public static func mergeLineBreaks(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.contains("\n") && !trimmed.contains("\r") {
            return OCRTextFormatter.sanitizeLine(trimmed)
        }
        return OCRTextFormatter.mergeTranscriptLines(trimmed)
    }

    /// 逐行拆分代码标识符（`camelCase` / `PascalCase` / `HTTPRequest` / `snake_case` / `kebab-case`），保留原有换行与标点结构
    public static func splitCodeIdentifiers(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized
            .components(separatedBy: "\n")
            .map(splitIdentifiersInLine)
            .joined(separator: "\n")
    }

    /// 判断文本是否包含适合一键合并的多行硬换行
    public static func hasMultipleLines(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("\n") || trimmed.contains("\r")
    }

    /// 密码管理器与凭据库前缀名单：划词 `⌘C` 兜底必须跳过，避免把敏感口令读入翻译框或写入剪贴板
    private static let sensitiveBundlePrefixes: [String] = [
        "com.1password.",
        "com.agilebits.onepassword",
        "com.apple.passwords",
        "com.apple.keychainaccess",
        "com.bitwarden.",
        "com.dashlane.",
        "org.keepassxc.",
        "com.lastpass.",
        "in.sinew.enpass",
        "com.enpass."
    ]

    public static func isSensitiveBundleID(_ bundleID: String?) -> Bool {
        guard let raw = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return false }
        return sensitiveBundlePrefixes.contains { raw.hasPrefix($0) }
    }

    private static func splitIdentifiersInLine(_ line: String) -> String {
        let scalars = Array(line.unicodeScalars)
        guard !scalars.isEmpty else { return "" }
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count + 8)

        func isLower(_ s: UnicodeScalar) -> Bool { (0x61...0x7A).contains(s.value) }
        func isUpper(_ s: UnicodeScalar) -> Bool { (0x41...0x5A).contains(s.value) }
        func isDigit(_ s: UnicodeScalar) -> Bool { (0x30...0x39).contains(s.value) }
        func isWordChar(_ s: UnicodeScalar) -> Bool { isLower(s) || isUpper(s) || isDigit(s) }

        var prevWasSpace = false
        for i in scalars.indices {
            let s = scalars[i]
            let prev: UnicodeScalar? = (i > 0) ? scalars[i - 1] : nil
            let next: UnicodeScalar? = (i + 1 < scalars.count) ? scalars[i + 1] : nil

            if s == "_" || (s == "-" && prev.map(isWordChar) == true && next.map(isWordChar) == true) {
                if !prevWasSpace && !out.isEmpty {
                    out.append(" ")
                    prevWasSpace = true
                }
                continue
            }

            if let p = prev, !prevWasSpace {
                let boundaryCamel = isUpper(s) && (isLower(p) || isDigit(p))
                let boundaryAcronym = isUpper(s) && isUpper(p) && next.map(isLower) == true
                if boundaryCamel || boundaryAcronym {
                    out.append(" ")
                }
            }
            out.append(s)
            prevWasSpace = s.properties.isWhitespace
        }
        return String(out)
    }
}

/// 单条内存翻译记录（不落盘，应用退出即清）
public struct TextTranslationHistoryItem: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let sourceText: String
    public let translatedText: String
    public let sourceLang: TranslationSourceLang
    public let targetLang: TranslationTargetLang
    public let providerName: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        sourceLang: TranslationSourceLang,
        targetLang: TranslationTargetLang,
        providerName: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.providerName = providerName
        self.createdAt = createdAt
    }

    public var previewLine: String {
        let single = sourceText
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if single.count <= 34 { return single }
        return String(single.prefix(33)) + "…"
    }
}

/// 有界内存翻译历史环（同原文同语种去重上浮，避免重复刷屏）
public struct TextTranslationHistoryRing: Sendable {
    public let maxCount: Int
    public private(set) var items: [TextTranslationHistoryItem] = []

    public init(maxCount: Int = 30) {
        self.maxCount = max(1, maxCount)
    }

    public mutating func record(_ item: TextTranslationHistoryItem) {
        let src = item.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = item.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, !dst.isEmpty else { return }
        items.removeAll {
            $0.sourceText == item.sourceText && $0.sourceLang == item.sourceLang && $0.targetLang == item.targetLang
        }
        items.insert(item, at: 0)
        if items.count > maxCount {
            items.removeLast(items.count - maxCount)
        }
    }

    public mutating func clear() {
        items.removeAll()
    }
}
