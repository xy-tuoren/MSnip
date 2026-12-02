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

    /// 判定输入是否适合顺手查询 macOS 系统内建词典（单行、1–3 个词、含字母且非 URL/路径/代码表达式）
    public static func isLikelyDictionaryQuery(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 40, !s.contains("\n"), !s.contains("\r") else { return false }
        let lower = s.lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") || s.contains("@") || s.contains("/") || s.contains("\\") {
            return false
        }
        let forbidden: Set<UnicodeScalar> = ["{", "}", "(", ")", "[", "]", ";", "=", "<", ">", "`", "\""]
        var hasLetter = false
        for sc in s.unicodeScalars {
            if forbidden.contains(sc) { return false }
            if CharacterSet.letters.contains(sc) { hasLetter = true }
        }
        guard hasLetter else { return false }
        let words = s.split(whereSeparator: \.isWhitespace)
        return (1...3).contains(words.count)
    }

    /// 解析 `DCSCopyTextDefinition` 返回的原始词典纯文本为结构化词头、音标与简洁释义
    public static func parseSystemDictionaryEntry(_ raw: String, fallbackQuery: String) -> SystemDictionaryEntry? {
        let cleaned = raw
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        var headword = fallbackQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var phonetic: String?
        var body = cleaned

        // 格式 1：Apple 牛津/美式词典常见 `word | ˈwərd | noun ...`
        if let firstPipe = cleaned.firstIndex(of: "|") {
            let afterFirst = cleaned.index(after: firstPipe)
            if let secondPipe = cleaned[afterFirst...].firstIndex(of: "|") {
                let hw = cleaned[..<firstPipe].trimmingCharacters(in: .whitespacesAndNewlines)
                let ph = cleaned[afterFirst..<secondPipe].trimmingCharacters(in: .whitespacesAndNewlines)
                let rest = cleaned[cleaned.index(after: secondPipe)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !hw.isEmpty, hw.count <= 48, !rest.isEmpty {
                    headword = hw
                    if !ph.isEmpty, ph.count <= 48 { phonetic = "/\(ph)/" }
                    body = rest
                }
            }
        } else if let slashStart = cleaned.firstIndex(of: "/") {
            // 格式 2：斜杠音标 `word /wɜːd/ n. ...`
            let prefix = cleaned[..<slashStart].trimmingCharacters(in: .whitespacesAndNewlines)
            let afterStart = cleaned.index(after: slashStart)
            if !prefix.isEmpty, prefix.count <= 48,
               let slashEnd = cleaned[afterStart...].firstIndex(of: "/") {
                let ph = cleaned[afterStart..<slashEnd].trimmingCharacters(in: .whitespacesAndNewlines)
                let rest = cleaned[cleaned.index(after: slashEnd)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !ph.isEmpty, ph.count <= 48, !rest.isEmpty {
                    headword = prefix
                    phonetic = "/\(ph)/"
                    body = rest
                }
            }
        } else if body.lowercased().hasPrefix(headword.lowercased() + " ") {
            let dropped = body.dropFirst(headword.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !dropped.isEmpty { body = dropped }
        }

        // 压缩连续多余空白并限制超长百科词条体积，保持浮窗卡片清爽可读
        let compactBody = body
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !compactBody.isEmpty else { return nil }
        let finalDef = compactBody.count > 680 ? (String(compactBody.prefix(679)) + "…") : compactBody
        return SystemDictionaryEntry(headword: headword, phonetic: phonetic, definition: finalDef)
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

/// 解析后的 macOS 系统内建词典条目（零依赖、零联网、毫秒响应）
public struct SystemDictionaryEntry: Equatable, Sendable {
    public let headword: String
    public let phonetic: String?
    public let definition: String

    public init(headword: String, phonetic: String?, definition: String) {
        self.headword = headword
        self.phonetic = phonetic
        self.definition = definition
    }
}

/// 纯文本翻译浮窗按内容弹性计算高度结果（纯几何逻辑，100% 可单测）
public struct TextTranslateAutoHeightPlan: Equatable, Sendable {
    public let windowHeight: CGFloat
    public let sourceCardHeight: CGFloat
    public let dictionaryCardHeight: CGFloat
    public let resultsAreaHeight: CGFloat
    public let perResultCardHeights: [CGFloat]

    public static func compute(
        chromeHeight: CGFloat,
        sourceContentHeight: CGFloat,
        dictionaryContentHeight: CGFloat?,
        resultContentHeights: [CGFloat],
        cardHeaderHeight: CGFloat = 24,
        cardGap: CGFloat = 7,
        minWindowHeight: CGFloat = 240,
        maxWindowHeight: CGFloat = 580
    ) -> TextTranslateAutoHeightPlan {
        let clampedMax = max(minWindowHeight, maxWindowHeight)
        let cardVerticalChrome = cardHeaderHeight + 18 // header + scroll margins + text inset

        // 1) 原文卡按内容定高：一行字约 66pt（留一点输入余量取 72），长段落撑开至 168pt 后在卡内滚动
        let desiredSrc = min(168, max(72, ceil(sourceContentHeight) + cardVerticalChrome))

        // 2) 可选词典卡高度（仅命中词典时按内容占 66...126pt）
        let desiredDict: CGFloat
        if let dH = dictionaryContentHeight {
            desiredDict = min(126, max(66, ceil(dH) + cardVerticalChrome))
        } else {
            desiredDict = 0
        }

        // 3) 译文卡片组按内容定高：几个字只占一行高（约 66pt），多引擎并行时每张卡最高 168pt、超出在卡内滚动
        let count = max(1, resultContentHeights.count)
        let isParallel = count > 1
        let perCards: [CGFloat] = (0..<count).map { idx in
            let textH = idx < resultContentHeights.count ? resultContentHeights[idx] : 40
            let minH: CGFloat = isParallel ? 66 : 80
            let maxH: CGFloat = isParallel ? 168 : 260
            return min(maxH, max(minH, ceil(textH) + cardVerticalChrome))
        }
        let stackedResultsH = perCards.reduce(0, +) + CGFloat(max(0, count - 1)) * cardGap
        let desiredResultsArea = min(isParallel ? 330 : 260, stackedResultsH)

        let gapCount = 1 + (desiredDict > 0 ? 1 : 0)
        let rawTotal = chromeHeight + desiredSrc + desiredDict + desiredResultsArea + CGFloat(gapCount) * cardGap
        let finalWinH = min(clampedMax, max(minWindowHeight, round(rawTotal)))

        // 按最终窗口高度分配剩余空间给译文区（避免底部留白或溢出）
        let availBody = max(140, finalWinH - chromeHeight - CGFloat(gapCount) * cardGap)
        let finalSrc: CGFloat
        let finalDict: CGFloat
        let finalRes: CGFloat
        if desiredSrc + desiredDict + desiredResultsArea <= availBody {
            finalSrc = desiredSrc
            finalDict = desiredDict
            finalRes = max(66, availBody - finalSrc - finalDict)
        } else {
            // 空间受限时优先保证词典与原文不挤压译文阅读区
            finalDict = desiredDict > 0 ? min(desiredDict, 108) : 0
            finalSrc = min(desiredSrc, max(72, round((availBody - finalDict) * 0.36)))
            finalRes = max(66, availBody - finalSrc - finalDict)
        }
        return TextTranslateAutoHeightPlan(
            windowHeight: finalWinH,
            sourceCardHeight: finalSrc,
            dictionaryCardHeight: finalDict,
            resultsAreaHeight: finalRes,
            perResultCardHeights: perCards
        )
    }
}

/// 多引擎并行对照勾选状态机（保证至少保留 1 个有效引擎、最多 `maxCount` 个，退回单引擎时自动归一化清空 `compareIDs`）
public enum CompareEngineSelection {
    public static func effectiveSelected(
        compareIDs: [UUID],
        activeSingleID: UUID?,
        availableIDs: [UUID],
        maxCount: Int = 3
    ) -> [UUID] {
        let validSet = Set(availableIDs)
        var seen = Set<UUID>()
        let validCompare = compareIDs.filter { validSet.contains($0) && seen.insert($0).inserted }
        if validCompare.count >= 2 {
            return Array(validCompare.prefix(maxCount))
        }
        if let single = activeSingleID, validSet.contains(single) {
            return [single]
        }
        if let first = validCompare.first { return [first] }
        return availableIDs.first.map { [$0] } ?? []
    }

    public static func toggle(
        profileID: UUID,
        compareIDs: [UUID],
        activeSingleID: UUID?,
        availableIDs: [UUID],
        maxCount: Int = 3
    ) -> (activeSingleID: UUID?, compareIDs: [UUID]) {
        guard availableIDs.contains(profileID) else { return (activeSingleID, compareIDs) }
        var current = effectiveSelected(
            compareIDs: compareIDs,
            activeSingleID: activeSingleID,
            availableIDs: availableIDs,
            maxCount: maxCount
        )
        if let idx = current.firstIndex(of: profileID) {
            guard current.count > 1 else {
                return (current[0], [])
            }
            current.remove(at: idx)
        } else {
            guard current.count < maxCount else {
                return (activeSingleID ?? current.first, current.count >= 2 ? current : [])
            }
            current.append(profileID)
        }
        if current.count >= 2 {
            return (activeSingleID ?? current[0], current)
        }
        return (current.first, [])
    }
}
