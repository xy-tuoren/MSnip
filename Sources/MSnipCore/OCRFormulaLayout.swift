import CoreGraphics
import Foundation

/// 单行公式的墨迹分块。仅在底色平整、主体同排、上下标与主体之间有空隙时使用。
/// 矩形都是原图像素、左上原点。等号的两条横线以及 i 上的点按横坐标自然归为一字。
public struct OCRFormulaLayout {
    public struct Script {
        public let baseIndex: Int
        public let rect: CGRect
        public let isUpper: Bool
    }
    public let stems: [CGRect]
    public let scripts: [Script]
    private let background: CGColor

    public init?(image: CGImage) {
        let w = image.width, h = image.height
        guard w >= 8, h >= 8, w <= 2400, h <= 640, w * h <= 900_000 else { return nil }
        let sampler = PixelSampler(cgImage: image)
        let (br, bg, bb) = sampler.sampleRGB(px: 0, py: 0)
        func contrast(_ x: Int, _ y: Int) -> Int {
            let (r, g, b) = sampler.sampleRGB(px: x, py: y)
            return max(abs(r - br), abs(g - bg), abs(b - bb))
        }
        // 截图可为暗底。若边界背景不一致，不擦写原文，也不跑局部识别。
        for step in 0...6 {
            let x = (w - 1) * step / 6, y = (h - 1) * step / 6
            if max(contrast(x, 0), contrast(x, h-1), contrast(0, y), contrast(w-1, y)) > 32 { return nil }
        }
        background = CGColor(srgbRed: CGFloat(br)/255, green: CGFloat(bg)/255, blue: CGFloat(bb)/255, alpha: 1)
        guard let glyphs = Self.glyphRects(width: w, height: h, foreground: { contrast($0, $1) > 107 }),
              glyphs.count >= 2 else { return nil }
        let tall = glyphs.map(\.height).max()!
        let bottoms = glyphs.filter { $0.height >= tall * 0.70 }.map(\.maxY).compactSorted()
        let baseline = bottoms[(bottoms.count - 1) / 2]

        var bases: [CGRect] = [], marks: [Script] = []
        var index = 0
        while index < glyphs.count {
            let base = glyphs[index]
            bases.append(base)
            index += 1
            guard index < glyphs.count, let upper = Self.position(of: glyphs[index], after: base, baseline: baseline) else { continue }
            var mark = glyphs[index]
            index += 1
            // 连续的幂/下标作为整体读，防止将 12 写成 ^12（只有 1 是上标）。
            while index < glyphs.count {
                let next = glyphs[index]
                guard next.minX - mark.maxX <= base.height * 0.28,
                      abs(next.midY - mark.midY) <= mark.height * 0.22,
                      abs(next.height - mark.height) <= mark.height * 0.30 else { break }
                mark = mark.union(next)
                index += 1
            }
            marks.append(Script(baseIndex: bases.count - 1, rect: mark, isUpper: upper))
        }
        guard !marks.isEmpty, marks.count <= 8 else { return nil }
        // 多排公式、分数线和矩阵交给原离线识字；此处按一字一槽对齐，不能跨排配对。
        let reference = bases.map(\.midY).compactSorted()[bases.count / 2]
        let typicalHeight = bases.map(\.height).compactSorted()[bases.count / 2]
        guard bases.allSatisfy({ abs($0.midY - reference) <= typicalHeight * 0.55 && $0.height <= typicalHeight * 1.85 && $0.width < typicalHeight * 3 }) else { return nil }
        stems = bases
        scripts = marks
    }

    // y 的下伸笔画和它右下的数字可能占用同一列像素。先按真正相连的笔画拆开，再把横向
    // 大幅重叠的部分合成字形（等号、i/j 的点等）。噪声图及时退出，避免昂贵的逐字识别。
    private static func glyphRects(width: Int, height: Int, foreground: (Int, Int) -> Bool) -> [CGRect]? {
        var ink = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width where foreground(x, y) { ink[y * width + x] = 1 }
        }
        var parts: [CGRect] = [], pending: [Int] = []
        for start in ink.indices where ink[start] != 0 {
            pending.removeAll(keepingCapacity: true)
            pending.append(start)
            ink[start] = 0
            var cursor = 0, minX = width, maxX = 0, minY = height, maxY = 0
            while cursor < pending.count {
                let point = pending[cursor], x = point % width, y = point / width
                cursor += 1
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                for ny in max(0, y-1)...min(height-1, y+1) {
                    for nx in max(0, x-1)...min(width-1, x+1) {
                        let n = ny * width + nx
                        if ink[n] == 1 { ink[n] = 0; pending.append(n) }
                    }
                }
                if pending.count > 32_768 { return nil }
            }
            if pending.count >= 3 { parts.append(CGRect(x: minX, y: minY, width: maxX-minX+1, height: maxY-minY+1)) }
            if parts.count > 120 { return nil }
        }
        parts.compactSort { $0.minX < $1.minX }
        var glyphs: [CGRect] = []
        for part in parts {
            if let last = glyphs.last, min(last.maxX, part.maxX) - part.minX >= min(last.width, part.width) * 0.5 {
                glyphs[glyphs.count - 1] = last.union(part)
            } else { glyphs.append(part) }
        }
        return glyphs
    }

    private static func position(of mark: CGRect, after base: CGRect, baseline: CGFloat) -> Bool? {
        guard base.width >= 4, mark.height >= 5, mark.height >= base.height * 0.30, mark.height <= base.height * 0.84,
              mark.minX - base.maxX <= max(3, base.height * 0.32) else { return nil }
        let delta = (base.maxY - mark.maxY) / base.height
        if delta > 0.32 && mark.midY < base.midY { return true }
        // 有下伸笔画的 y/g 等以同排字母的基线为准。
        let bottom = max(base.maxY - base.height * 0.30, min(base.maxY, baseline))
        if mark.maxY > bottom + base.height * 0.05 && mark.midY > base.midY { return false }
        return nil
    }

    /// 保留上下文重新识别主体，防止把升高的小字并进字母。只在内存副本上涂底色。
    public func stemImage(from image: CGImage) -> CGImage? {
        guard let ctx = Self.context(width: image.width, height: image.height) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.setFillColor(background)
        for mark in scripts {
            let r = mark.rect
            ctx.fill(CGRect(x: r.minX, y: CGFloat(image.height)-r.maxY, width: r.width, height: r.height).insetBy(dx: -0.3, dy: -0.3))
        }
        return ctx.makeImage()
    }

    public func isolatedGlyph(_ rect: CGRect, from image: CGImage) -> CGImage? {
        guard let crop = image.cropping(to: rect) else { return nil }
        let height: CGFloat = 52, width = height * rect.width / rect.height
        let canvasWidth = max(112, Int(ceil(width + 32)))
        guard canvasWidth <= 512, let ctx = Self.context(width: canvasWidth, height: 98) else { return nil }
        ctx.setFillColor(background)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: 98))
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: (CGFloat(canvasWidth)-width)/2, y: (98-height)/2, width: width, height: height))
        return ctx.makeImage()
    }

    private static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// 相似大小写只在同排有独立小写参考字、字高和基线都相符时才采用局部 OCR 的小写候选。
    public func hasLowercaseReference(at index: Int, in body: [Character]) -> Bool {
        guard body.count == stems.count, body.indices.contains(index), "COSUVWXZ".contains(body[index]) else { return false }
        let target = stems[index]
        return body.indices.contains { i in
            i != index && "acemnosuvwxz".contains(body[i]) && abs(stems[i].height - target.height) <= target.height * 0.10
                && abs(stems[i].maxY - target.maxY) <= target.height * 0.12
        }
    }

    /// 主体少字、多字或挂靠位置不是操作数时拒绝局部改写。
    public func applying(digits: [String], to body: String) -> String? {
        guard digits.count == scripts.count, !body.contains(where: \.isNewline) else { return nil }
        let chars = body.filter { !$0.isWhitespace }
        guard chars.count == stems.count else { return nil }
        var result = "", mark = 0
        for (i, char) in chars.enumerated() {
            result.append(char)
            guard mark < scripts.count && scripts[mark].baseIndex == i else { continue }
            let value = digits[mark]
            guard char.isLetter || char.isNumber || ")]".contains(char), (1...4).contains(value.count),
                  value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            result += scripts[mark].isUpper ? "^" : "_"
            result += value.count == 1 ? value : "{" + value + "}"
            mark += 1
        }
        return result
    }
}
