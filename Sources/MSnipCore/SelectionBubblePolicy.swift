import CoreGraphics
import Foundation

/// 明确的空选区和应用未提供选区不同。前者不能尝试菜单拷贝，遇到受保护内容立即停止。
public enum SelectionReading: Equatable, Sendable {
    case text(String, range: NSRange? = nil, bounds: CGRect? = nil)
    case empty, unavailable, blocked
}

public enum SelectionBubbleStep: Equatable, Sendable {
    case show, retry, stop
    /// 终端程序自行高亮并复制，绝不能按拷贝菜单或发送按键。
    case readTerminalCopy
    /// 仅限用户明确开启的应用，且重试后仍未提供原生选区。
    case copyFromMenu
}

extension SelectionGestureFilter {
    /// 去掉终端字符网格在每行末尾补齐的水平空白，保留行首缩进与原换行符，与终端 `⌘C` 行为一致。
    public static func trimmingTrailingLineSpaces(in raw: String) -> String {
        let u = raw.utf8
        guard !u.isEmpty else { return raw }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(u.count)
        var i = u.startIndex
        while i < u.endIndex {
            var lineEnd = i
            while lineEnd < u.endIndex && u[lineEnd] != 0x0A && u[lineEnd] != 0x0D {
                lineEnd = u.index(after: lineEnd)
            }
            var trimmedEnd = lineEnd
            while trimmedEnd > i {
                let prev = u.index(before: trimmedEnd)
                let b = u[prev]
                if b == 0x20 || b == 0x09 { trimmedEnd = prev } else { break }
            }
            bytes.append(contentsOf: u[i..<trimmedEnd])
            if lineEnd < u.endIndex {
                bytes.append(u[lineEnd])
                i = u.index(after: lineEnd)
            } else {
                break
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func canRestoreParagraphs(in text: String) -> Bool {
        (2...16_384).contains(text.utf16.count)
    }

    /// 只在网页返回的每段文字都与选区逐个 UTF-16 码元吻合时补换行。
    /// 返回 nil 让调用方保留整份原文，不能把校验过的半截当作选区。
    public static func restoringParagraphs(in text: String, next: () -> String?) -> String? {
        guard canRestoreParagraphs(in: text) else { return nil }
        let source = text as NSString
        // Safari 已用制表符分隔同行表格单元格，不能再把每个单元格拆成一行。
        func separated(_ ch: Character?) -> Bool { ch?.isNewline == true || ch == "\t" }
        var offset = 0
        var result = ""
        for _ in 0..<64 {
            guard let part = next(), !part.isEmpty else { return nil }
            let count = (part as NSString).length
            guard count <= source.length - offset,
                  source.compare(part, options: .literal, range: NSRange(location: offset, length: count)) == .orderedSame
            else { return nil }
            if offset > 0, !separated(result.last), !separated(part.first) {
                result.append("\n")
            }
            result.append(part)
            offset += count
            if offset == source.length {
                return (result as NSString).length > offset ? result : nil
            }
        }
        return nil
    }
}

/// 一次松手后的检查。普通应用默认只读选区，终端可额外核对自行复制的内容。
public struct SelectionBubbleInspection {
    public static let finalDelayMS = 245
    public static let delaysMS = [40, 120, finalDelayMS]
    private let before: SelectionReading
    private let clickCount: Int
    public private(set) var canReadTerminalCopy: Bool
    private var missingSelection = true

    public init(before: SelectionReading, clickCount: Int, canReadTerminalCopy: Bool) {
        self.before = before
        self.clickCount = clickCount
        self.canReadTerminalCopy = canReadTerminalCopy
        if case .text = before { missingSelection = false }
    }

    public mutating func step(_ after: SelectionReading, differentElement: Bool, final: Bool,
                              menuCopyAllowed: Bool = false) -> SelectionBubbleStep {
        guard before != .blocked else { return .stop }
        switch after {
        case .blocked: return .stop
        case .empty, .unavailable:
            if after == .empty { missingSelection = false }
            guard final else { return .retry }
            if missingSelection && menuCopyAllowed { return .copyFromMenu }
            return canReadTerminalCopy ? .readTerminalCopy : .stop
        case .text(let text, let range, let bounds):
            // 旧选区随后消失时，也不能把别处写入的剪贴板当成新选区。
            canReadTerminalCopy = false
            missingSelection = false
            guard SelectionGestureFilter.isValidBubbleSelection(text) else { return .stop }
            guard clickCount < 2, !differentElement,
                  case .text(let old, let oldRange, let oldBounds) = before, old == text else { return .show }
            if let range, let oldRange {
                if range != oldRange { return .show }
            } else if SelectionGestureFilter.didWindowGeometryChange(before: oldBounds, after: bounds) {
                return .show
            }
            return final ? .stop : .retry
        }
    }
}

/// 划词工具条的垂直弹出位置偏好（默认上方；下方优先避开 PopClip 与编辑器顶栏）
public enum SelectionBubblePlacementMode: String, CaseIterable, Codable, Equatable, Sendable {
    case above
    case below

    public var title: String {
        switch self {
        case .above: return L("上方")
        case .below: return L("下方")
        }
    }
}

/// 坐标均为 AppKit 全局屏幕点（左下角原点）。位置（上方/下方）与形态（完整条/收起小图标）正交组合。
public enum SelectionBubblePlacement {
    public static let singleSize = CGSize(width: 26, height: 26)

    /// 只按直接显示的完整工具条计算一次避让与贴边，折叠和展开都使用这个矩形。
    public static func frame(
        near cursor: CGPoint,
        screenVisibleFrame vf: CGRect,
        bubbleSize size: CGSize = singleSize,
        margin: CGFloat = 8,
        selection: CGRect? = nil,
        mode: SelectionBubblePlacementMode = .above
    ) -> CGRect {
        let screen = vf.insetBy(dx: margin, dy: margin)
        var x = cursor.x - size.width * 0.5
        let top = cursor.y + 10, bottom = cursor.y - 12 - size.height
        var y = mode == .above
            ? (top + size.height <= screen.maxY ? top : bottom)
            : (bottom >= screen.minY ? bottom : top)

        if let selection, !selection.isEmpty, !selection.isInfinite,
           selection.insetBy(dx: -20, dy: -20).contains(cursor) {
            let preferBelow = mode == .below || (selection.height > 32 && cursor.y < selection.midY)
            let above = max(cursor.y, selection.maxY) + 6
            let below = min(cursor.y, selection.minY) - size.height - 6
            if below >= screen.minY && (preferBelow || above + size.height > screen.maxY) {
                y = below
            } else if above + size.height <= screen.maxY {
                y = above
            } else {
                placeBeside(selection, cursor: cursor, size: size, screen: screen, x: &x)
            }
        }
        x = max(screen.minX, min(x, screen.maxX - size.width))
        y = max(screen.minY, min(y, screen.maxY - size.height))
        return CGRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }

    public static func compactFrame(in bar: CGRect) -> CGRect {
        CGRect(x: bar.midX - singleSize.width / 2, y: bar.midY - singleSize.height / 2,
               width: singleSize.width, height: singleSize.height)
    }

    /// 两项中次项为复制时，外框最多再移 23.5pt。贴边优先向屏内展开，侧移避让时则远离选区。
    public static func expandsLeft(_ bar: CGRect, near cursor: CGPoint, screen: CGRect) -> Bool {
        if bar.maxX + 32 > screen.maxX { return true }
        if bar.minX - 32 < screen.minX { return false }
        return bar.maxX < cursor.x || (bar.minX <= cursor.x && bar.midX > screen.midX)
    }

    private static func placeBeside(_ selection: CGRect, cursor: CGPoint, size: CGSize, screen: CGRect, x: inout CGFloat) {
        let right = selection.maxX + 6
        let left = selection.minX - size.width - 6
        if right + size.width <= screen.maxX && (cursor.x >= selection.midX || left < screen.minX) {
            x = right
        } else if left >= screen.minX {
            x = left
        }
    }

    /// 小图标展开时的重排策略：将收起态展示的首图标（最匹配的上下文动作或顺位第一）留在中央，
    /// 其余动作按优先级由近及远交替铺向左右两侧；上下文注入动作保持连续聚集在中央，不拆分分隔线。
    public static func centeredExpansionOrder(
        for actions: [SelectionResolvedAction], expandingLeft: Bool = false
    ) -> (actions: [SelectionResolvedAction], primaryIndex: Int) {
        let count = actions.count
        guard count > 1 else { return (actions, 0) }
        // 两项时把复制组留在屏幕空间充足的一侧。复制本身为首项时，多出的按钮放左边。
        let copy = count.isMultiple(of: 2) ? actions.firstIndex(of: .standard(.copy)) : nil
        let mirrored = copy == 0 || (count == 2 && copy == 1 && expandingLeft)
        let leftCount = mirrored ? count / 2 : (count - 1) / 2
        var out: [SelectionResolvedAction] = []
        out.reserveCapacity(count)
        for i in actions.indices {
            let offset = mirrored ? leftCount - i : i - leftCount
            let index = offset > 0 ? offset * 2 - 1 : -offset * 2
            out.append(actions[index])
        }
        // 偶数项时把带箭头的复制放在按钮较少的一侧，减少中央按钮两边的宽差。
        if let copy, count > 2, !copy.isMultiple(of: 2) {
            let distance = (copy + 1) / 2
            out.swapAt(max(0, leftCount - distance), leftCount + distance)
        }
        return (out, leftCount)
    }
}
