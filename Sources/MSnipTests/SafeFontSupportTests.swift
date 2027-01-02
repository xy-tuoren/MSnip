import AppKit
import CoreGraphics
import Foundation
import MSnipCore

private final class NilReturningFontFixture: NSObject {
    @objc(monospacedSystemFontOfSize:weight:)
    class func monospacedSystemFont(ofSize size: CGFloat, weight: CGFloat) -> NSFont? { nil }
}

private final class ValidReturningFontFixture: NSObject {
    static let expected = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static var lastSize: CGFloat = 0
    static var lastWeight: CGFloat = 0

    @objc(monospacedSystemFontOfSize:weight:)
    class func monospacedSystemFont(ofSize size: CGFloat, weight: CGFloat) -> NSFont? {
        lastSize = size
        lastWeight = weight
        return expected
    }
}

private func renderOffscreenText(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGSize {
    let ns = text as NSString
    let sz = ns.size(withAttributes: attributes)
    let w = max(24, Int(ceil(sz.width)) + 8)
    let h = max(24, Int(ceil(sz.height)) + 8)
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    ns.draw(at: CGPoint(x: 4, y: 4), withAttributes: attributes)
    NSGraphicsContext.restoreGraphicsState()
    return sz
}

func testSafeFontSupport() {
    let realMono = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold)
    let realFallback = NSFont.systemFont(ofSize: 9.5, weight: .bold)
    let monoSel = #selector(NSFont.monospacedSystemFont(ofSize:weight:))

    // 1) 通过 ObjC IMP 合法接收可空返回值：类工厂返回 nil 或未实现 selector 时必须安全返回 nil
    let nilFromObjC = SafeFontSupport.invokeSizedWeightFactory(
        on: NilReturningFontFixture.self, selector: monoSel, size: 9.5, weight: .bold
    )
    check(nilFromObjC == nil, "ObjC 字体工厂返回 nil 时必须安全返回 nil")

    let missingSelector = SafeFontSupport.invokeSizedWeightFactory(
        on: NSObject.self, selector: monoSel, size: 9.5, weight: .bold
    )
    check(missingSelector == nil, "未实现目标类方法时必须安全返回 nil")

    let validFromObjC = SafeFontSupport.invokeSizedWeightFactory(
        on: ValidReturningFontFixture.self, selector: monoSel, size: 10.5, weight: .bold
    )
    check(validFromObjC === ValidReturningFontFixture.expected, "ObjC 字体工厂返回有效实例时应原样透传")
    check(ValidReturningFontFixture.lastSize == 10.5 && ValidReturningFontFixture.lastWeight == NSFont.Weight.bold.rawValue,
          "ObjC 字体工厂参数传递应精确匹配字号与字重")

    // 2) 候选链逐级兜底：跳过返回 nil 的工厂，命中首个有效字体；全部为空时返回 nil
    let secondHit = SafeFontSupport.firstValidFont([
        { SafeFontSupport.invokeSizedWeightFactory(on: NilReturningFontFixture.self, selector: monoSel, size: 9.5, weight: .bold) },
        { realFallback },
        { realMono }
    ])
    check(secondHit === realFallback, "首选返回 nil 时应回退到第二个有效字体")

    let thirdHit = SafeFontSupport.firstValidFont([
        { nil },
        { nil },
        { realMono }
    ])
    check(thirdHit === realMono, "前两项均为空时应回退到第三项有效字体")

    let allNil = SafeFontSupport.firstValidFont([{ nil }, { nil }])
    check(allNil == nil, "全部候选字体为空时应安全返回 nil")

    // 3) 属性字典构造：绝不把 nil 放进 .font；缺 .font 时 CoreText 测量与绘制也不崩溃
    let nilAttrs = SafeFontSupport.textAttributes(font: nilFromObjC, color: .white)
    check(nilAttrs[.font] == nil, "传入 nil 字体时属性字典绝不能写入 .font 键")
    check((nilAttrs[.foregroundColor] as? NSColor) == .white, "安全属性字典应保留前景色")
    let fallbackSz = renderOffscreenText("MP4", attributes: nilAttrs)
    check(fallbackSz.width > 0 && fallbackSz.height > 0, "缺 .font 的回退属性字典应可被 CoreText 安全测量与绘制")

    let validAttrs = SafeFontSupport.textAttributes(font: realMono, color: .white)
    check((validAttrs[.font] as? NSFont) === realMono, "有效字体应正常写入属性字典")

    // 4) 倒计时缓存：60Hz 连续请求同字号仅解析 1 次，不同离散字号各自独立缓存
    var numberCalls: [CGFloat] = []
    var badgeCalls = 0
    let cache = CountdownTextStyleCache(
        numberColor: .white,
        badgeColor: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.62),
        resolveNumberFont: { size in
            numberCalls.append(size)
            return SafeFontSupport.roundedSystemFont(ofSize: size, weight: .bold)
        },
        resolveBadgeFont: {
            badgeCalls += 1
            return SafeFontSupport.monospacedSystemFont(ofSize: 9.5, weight: .bold)
        }
    )

    for _ in 0..<120 {
        let numAttrs = cache.numberAttributes(forSize: 41)
        let capAttrs = cache.badgeAttributes()
        check(numAttrs[.font] is NSFont, "缓存命中的倒计时数字属性应含有效字体")
        check(capAttrs[.font] is NSFont, "缓存命中的倒计时角标属性应含有效字体")
    }
    check(numberCalls == [41], "120 帧同字号倒计时数字字体应仅解析 1 次，实际 \(numberCalls.count)")
    check(badgeCalls == 1, "120 帧倒计时角标字体应仅解析 1 次，实际 \(badgeCalls)")

    _ = cache.numberAttributes(forSize: 24)
    _ = cache.numberAttributes(forSize: 24)
    check(numberCalls == [41, 24], "切换离散字号应按字号独立缓存")

    // 5) 瞬态失败不污染缓存：前两次返回 nil 退化为安全无字体字典，第 3 次恢复后写入缓存
    var transientBadgeAttempts = 0
    var transientNumberAttempts = 0
    let flakyCache = CountdownTextStyleCache(
        numberColor: .white,
        badgeColor: .white,
        resolveNumberFont: { size in
            transientNumberAttempts += 1
            return transientNumberAttempts <= 2 ? nil : SafeFontSupport.systemFont(ofSize: size, weight: .bold)
        },
        resolveBadgeFont: {
            transientBadgeAttempts += 1
            return transientBadgeAttempts <= 2 ? nil : realMono
        }
    )

    for attempt in 1...2 {
        let cap = flakyCache.badgeAttributes()
        let num = flakyCache.numberAttributes(forSize: 36)
        check(cap[.font] == nil && num[.font] == nil, "第 \(attempt) 次瞬态返回 nil 时不应把空字体写入属性字典")
        let sz = renderOffscreenText("GIF", attributes: cap)
        check(sz.width > 0 && sz.height > 0, "瞬态降级属性字典应可安全渲染")
    }
    check(transientBadgeAttempts == 2 && transientNumberAttempts == 2, "瞬态失败结果不应被永久缓存")

    for _ in 0..<5 {
        let cap = flakyCache.badgeAttributes()
        let num = flakyCache.numberAttributes(forSize: 36)
        check((cap[.font] as? NSFont) === realMono, "工厂恢复后应缓存有效角标字体")
        check(num[.font] is NSFont, "工厂恢复后应缓存有效数字字体")
    }
    check(transientBadgeAttempts == 3 && transientNumberAttempts == 3, "恢复成功后后续帧应命中缓存")

    // 6) 真实系统字体 API 烟测
    let sysMono = SafeFontSupport.monospacedSystemFont(ofSize: 9.5, weight: .bold)
    let sysMonoDigit = SafeFontSupport.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    let sysRounded = SafeFontSupport.roundedSystemFont(ofSize: 41, weight: .bold)
    check(sysMono != nil && abs((sysMono?.pointSize ?? 0) - 9.5) < 0.01, "系统等宽字体应正常解析")
    check(sysMonoDigit != nil && abs((sysMonoDigit?.pointSize ?? 0) - 11.5) < 0.01, "系统等宽数字字体应正常解析")
    check(sysRounded != nil && abs((sysRounded?.pointSize ?? 0) - 41) < 0.01, "系统圆角字体应正常解析")
}
