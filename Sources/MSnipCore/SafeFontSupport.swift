import AppKit
import Foundation

/// 防御 AppKit 非可选 `NSFont` 工厂在极端系统运行时瞬态返回 `nil` (`0x0`)，
/// 并为高频重绘路径提供离散字号缓存，避免把空指针桥接进 `[NSAttributedString.Key: Any]`。
public enum SafeFontSupport {
    /// 通过不透明指针读取底层对象位模式，防止 Swift/LLVM 基于非可选 `NSFont` 语义折叠判空。
    @inline(never)
    private static func rawPointerBits(at address: UnsafeRawPointer) -> UInt {
        address.load(as: UInt.self)
    }

    @inline(never)
    public static func nonNilFont(_ font: NSFont) -> NSFont? {
        withUnsafePointer(to: font) { rawPointerBits(at: $0) } == 0 ? nil : font
    }

    /// 依次尝试候选字体工厂，返回首个底层指针非空的 `NSFont`。
    public static func firstValidFont(_ providers: [() -> NSFont?]) -> NSFont? {
        for provider in providers {
            if let font = provider(), let valid = nonNilFont(font) {
                return valid
            }
        }
        return nil
    }

    public static func monospacedSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        firstValidFont([
            { NSFont.monospacedSystemFont(ofSize: size, weight: weight) },
            { NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) },
            { NSFont.systemFont(ofSize: size, weight: weight) }
        ])
    }

    public static func monospacedDigitSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        firstValidFont([
            { NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) },
            { NSFont.systemFont(ofSize: size, weight: weight) }
        ])
    }

    public static func roundedSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        firstValidFont([
            {
                guard let base = nonNilFont(NSFont.systemFont(ofSize: size, weight: weight)) else { return nil }
                return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
            },
            { NSFont.systemFont(ofSize: size, weight: weight) },
            { NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) }
        ])
    }

    public static func systemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        firstValidFont([
            { NSFont.systemFont(ofSize: size, weight: weight) },
            { NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) }
        ])
    }

    /// 仅在确认 `font` 底层指针非空时写入 `.font` 键，防止 `0x0` 进入 CoreText 属性字典引发崩溃。
    public static func textAttributes(font: NSFont?, color: NSColor) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
        if let font, let valid = nonNilFont(font) {
            attrs[.font] = valid
        }
        return attrs
    }
}

/// 录屏倒计时文本属性缓存：按离散字号缓存圆角数字属性，并缓存固定字号底部格式角标属性。
/// 仅在成功解析出非空字体时写入缓存，瞬态获取失败时退化为不含 `.font` 的安全字典并在后续帧重试。
public final class CountdownTextStyleCache {
    public typealias NumberFontResolver = (CGFloat) -> NSFont?
    public typealias BadgeFontResolver = () -> NSFont?

    private let numberColor: NSColor
    private let badgeColor: NSColor
    private let resolveNumberFont: NumberFontResolver
    private let resolveBadgeFont: BadgeFontResolver
    private var cachedNumberAttrs: [Int: [NSAttributedString.Key: Any]] = [:]
    private var cachedBadgeAttrs: [NSAttributedString.Key: Any]?

    public init(
        numberColor: NSColor = .white,
        badgeColor: NSColor,
        badgeFontSize: CGFloat = 9.5,
        resolveNumberFont: @escaping NumberFontResolver = { SafeFontSupport.roundedSystemFont(ofSize: $0, weight: .bold) },
        resolveBadgeFont: BadgeFontResolver? = nil
    ) {
        self.numberColor = numberColor
        self.badgeColor = badgeColor
        self.resolveNumberFont = resolveNumberFont
        self.resolveBadgeFont = resolveBadgeFont ?? { SafeFontSupport.monospacedSystemFont(ofSize: badgeFontSize, weight: .bold) }
    }

    public func numberAttributes(forSize size: CGFloat) -> [NSAttributedString.Key: Any] {
        let key = max(1, Int(size.rounded()))
        if let cached = cachedNumberAttrs[key] { return cached }
        let font = resolveNumberFont(CGFloat(key)).flatMap(SafeFontSupport.nonNilFont)
        let attrs = SafeFontSupport.textAttributes(font: font, color: numberColor)
        if font != nil { cachedNumberAttrs[key] = attrs }
        return attrs
    }

    public func badgeAttributes() -> [NSAttributedString.Key: Any] {
        if let cached = cachedBadgeAttrs { return cached }
        let font = resolveBadgeFont().flatMap(SafeFontSupport.nonNilFont)
        let attrs = SafeFontSupport.textAttributes(font: font, color: badgeColor)
        if font != nil { cachedBadgeAttrs = attrs }
        return attrs
    }
}
