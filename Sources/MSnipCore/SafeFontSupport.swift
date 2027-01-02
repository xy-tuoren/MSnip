import AppKit
import Foundation
import ObjectiveC

/// 通过 Objective-C 运行时安全调用系统字体工厂，并为高频重绘路径提供离散字号缓存，
/// 避免个别 macOS 版本在并发字体回收时瞬态返回 `nil` 并被桥接进 CoreText 属性字典。
public enum SafeFontSupport {
    private typealias SizedWeightFactoryIMP = @convention(c) (AnyClass, Selector, CGFloat, CGFloat) -> Unmanaged<NSFont>?

    private static let monospacedSelector = #selector(NSFont.monospacedSystemFont(ofSize:weight:))
    private static let monospacedDigitSelector = #selector(NSFont.monospacedDigitSystemFont(ofSize:weight:))
    private static let systemSelector = #selector(NSFont.systemFont(ofSize:weight:))

    /// 以可空 `Unmanaged<NSFont>?` 接收 Objective-C 类工厂返回值，避免 `nonnull` 声明掩盖运行时 `nil`。
    public static func invokeSizedWeightFactory(
        on fontClass: AnyClass = NSFont.self,
        selector: Selector,
        size: CGFloat,
        weight: NSFont.Weight
    ) -> NSFont? {
        guard let metaclass = object_getClass(fontClass),
              class_respondsToSelector(metaclass, selector),
              let imp = class_getMethodImplementation(metaclass, selector) else {
            return nil
        }
        let fn = unsafeBitCast(imp, to: SizedWeightFactoryIMP.self)
        return autoreleasepool {
            fn(fontClass, selector, size, weight.rawValue)?.takeUnretainedValue()
        }
    }

    /// 依次尝试候选字体工厂，返回首个有效 `NSFont`。
    public static func firstValidFont(_ providers: [() -> NSFont?]) -> NSFont? {
        for provider in providers {
            if let font = provider() {
                return font
            }
        }
        return nil
    }

    public static func monospacedSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        firstValidFont([
            { invokeSizedWeightFactory(selector: monospacedSelector, size: size, weight: weight) },
            { invokeSizedWeightFactory(selector: monospacedDigitSelector, size: size, weight: weight) },
            { invokeSizedWeightFactory(selector: systemSelector, size: size, weight: weight) }
        ])
    }

    public static func monospacedDigitSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        firstValidFont([
            { invokeSizedWeightFactory(selector: monospacedDigitSelector, size: size, weight: weight) },
            { invokeSizedWeightFactory(selector: systemSelector, size: size, weight: weight) }
        ])
    }

    public static func roundedSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        firstValidFont([
            {
                guard let base = systemFont(ofSize: size, weight: weight) else { return nil }
                return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
            },
            { monospacedDigitSystemFont(ofSize: size, weight: weight) }
        ])
    }

    public static func systemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        firstValidFont([
            { invokeSizedWeightFactory(selector: systemSelector, size: size, weight: weight) },
            { invokeSizedWeightFactory(selector: monospacedDigitSelector, size: size, weight: weight) }
        ])
    }

    /// 仅在字体非空时写入 `.font` 键，防止空值进入 CoreText 属性字典引发崩溃。
    public static func textAttributes(font: NSFont?, color: NSColor) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
        if let font {
            attrs[.font] = font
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
        let font = resolveNumberFont(CGFloat(key))
        let attrs = SafeFontSupport.textAttributes(font: font, color: numberColor)
        if font != nil { cachedNumberAttrs[key] = attrs }
        return attrs
    }

    public func badgeAttributes() -> [NSAttributedString.Key: Any] {
        if let cached = cachedBadgeAttrs { return cached }
        let font = resolveBadgeFont()
        let attrs = SafeFontSupport.textAttributes(font: font, color: badgeColor)
        if font != nil { cachedBadgeAttrs = attrs }
        return attrs
    }
}
