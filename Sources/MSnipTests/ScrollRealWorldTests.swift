import CoreGraphics
import Foundation
import MSnipCore

// 长截图回归：先画出整页文档，再按触控板、快速甩动等滚动轨迹切成视口帧，拼接结果须与整页逐像素一致。
// 「文字」用 2px 细笔画模拟，错开 1px 就对不上，与真实文字一样考验奇数位移。

private let scrollTestSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private let scrollTestBitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

/// 一整张位图（sRGB RGBA，首行在上），可按行拼出视口帧
private struct ScrollTestRaster {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, background: CGColor, draw: (CGContext) -> Void) {
        self.width = width
        self.height = height
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: scrollTestSpace, bitmapInfo: scrollTestBitmapInfo)!
            ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(background); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            draw(ctx)
        }
        pixels = buf
    }

    func copyRows(_ rows: Range<Int>, into out: inout [UInt8], at y: Int) {
        let rowBytes = width * 4
        out.replaceSubrange((y * rowBytes)..<((y + rows.count) * rowBytes),
                            with: pixels[(rows.lowerBound * rowBytes)..<(rows.upperBound * rowBytes)])
    }
}

private func scrollTestImage(_ buf: [UInt8], width: Int, height: Int) -> CGImage {
    CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: scrollTestSpace, bitmapInfo: CGBitmapInfo(rawValue: scrollTestBitmapInfo),
            provider: CGDataProvider(data: Data(buf) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

/// 画一行「文字」：每个字由一竖一横两笔 2px 细线组成，字形由 seed 决定
private func drawTextLine(_ ctx: CGContext, x: Int, y: Int, chars: Int, seed: Int, color: CGColor) {
    ctx.setFillColor(color)
    var s = UInt32(truncatingIfNeeded: seed &* 2_654_435_761 &+ 12_345)
    for c in 0..<chars {
        s = s &* 1_103_515_245 &+ 12_345
        let gx = x + c * 9
        ctx.fill(CGRect(x: gx + Int(s >> 28) % 6, y: y, width: 2, height: 10))
        ctx.fill(CGRect(x: gx, y: y + Int((s >> 20) & 7), width: 7, height: 2))
    }
}

/// 视口：整页正文按偏移滚动，可带固定顶栏 / 底栏，滚动时右缘可叠一个半透明滚动条滑块
private struct ScrollTestViewport {
    let page: ScrollTestRaster
    let height: Int
    var topBar: ScrollTestRaster?
    var bottomBar: ScrollTestRaster?
    var width: Int { page.width }
    var topH: Int { topBar?.height ?? 0 }
    var bottomH: Int { bottomBar?.height ?? 0 }
    var contentH: Int { height - topH - bottomH }
    var maxOffset: Int { page.height - contentH }
    /// 右缘滚动条区域宽度，与拼接器一致（320px 宽时为 17px）
    static func zoneWidth(_ w: Int) -> Int { min(max(10, w / 18), 42) }

    func frame(_ offset: Int, scrollerVisible: Bool = false) -> CGImage {
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        page.copyRows(offset..<(offset + contentH), into: &buf, at: topH)
        if let topBar { topBar.copyRows(0..<topH, into: &buf, at: 0) }
        if let bottomBar { bottomBar.copyRows(0..<bottomH, into: &buf, at: height - bottomH) }
        if scrollerVisible {
            // 浮层滑块：右缘 6px 宽，按 55% 混向中灰，位置随滚动进度下移
            let thumbH = max(24, contentH * contentH / page.height)
            let top = topH + (contentH - thumbH) * offset / max(1, maxOffset)
            for y in top..<(top + thumbH) {
                for x in (width - 9)..<(width - 3) {
                    let i = (y * width + x) * 4
                    for c in 0..<3 { buf[i + c] = UInt8((Int(buf[i + c]) * 45 + 110 * 55) / 100) }
                }
            }
        }
        return scrollTestImage(buf, width: width, height: height)
    }

    /// 标准答案：顶栏 + 从开始位置往下滚到过的全部正文 + 底栏
    func expected(from start: Int = 0, reachedOffset: Int) -> (pixels: [UInt8], height: Int) {
        let bodyH = reachedOffset - start + contentH, h = topH + bodyH + bottomH
        var buf = [UInt8](repeating: 0, count: width * h * 4)
        page.copyRows(start..<(start + bodyH), into: &buf, at: topH)
        if let topBar { topBar.copyRows(0..<topH, into: &buf, at: 0) }
        if let bottomBar { bottomBar.copyRows(0..<bottomH, into: &buf, at: h - bottomH) }
        return (buf, h)
    }
}

/// 触控板式惯性滚动：每次轻扫初速不同、逐帧衰减（位移多为奇数），扫完停几帧
private func trackpadOffsets(maxOffset: Int, firstSpeeds: [Double], decay: Double) -> [Int] {
    var out = [0, 0], pos = 0.0, i = 0
    while pos < Double(maxOffset) {
        var v = firstSpeeds[i % firstSpeeds.count]
        i += 1
        while v > 1.2, pos < Double(maxOffset) {
            pos = min(Double(maxOffset), pos + v); v *= decay
            out.append(Int(pos.rounded()))
        }
        out.append(Int(pos.rounded()))
    }
    return out + [Int(pos.rounded()), Int(pos.rounded())]
}

/// 逐帧喂给拼接器，分别返回正文与右缘滚动条区域里和标准答案不一致的行数；高度不同时都为 -1。
/// 单向拼接时第一帧的位置就是开始截图的位置，之后往上滚到它之前的内容不应出现在长图里；
/// 双向拼接时长图应覆盖滚到过的最上方到最下方
private func stitchMismatchRows(_ vp: ScrollTestViewport, offsets: [Int], scroller: Bool = false,
                                bidirectional: Bool = false, pauses: Set<Int> = []) -> (body: Int, zone: Int) {
    let single = ScrollStitcher(), both = BidirectionalScrollStitcher()
    for (i, offset) in offsets.enumerated() {
        let settled = i < 2 || i >= offsets.count - 3 || pauses.contains(i)   // 开始前、中途停顿和停住后滚动条已淡出
        let frame = vp.frame(offset, scrollerVisible: scroller && !settled)
        _ = bidirectional ? both.ingest(frame: frame) : single.ingest(frame: frame)
    }
    let from = bidirectional ? (offsets.min() ?? 0) : (offsets.first ?? 0)
    let expected = vp.expected(from: from, reachedOffset: offsets.max() ?? 0)
    let rendered = bidirectional ? both.finishAndRender() : single.finishAndRender()
    guard let out = rendered, out.width == vp.width, out.height == expected.height else { return (-1, -1) }
    let w = vp.width, rowBytes = w * 4, zoneBytes = (w - ScrollTestViewport.zoneWidth(w)) * 4
    let actual = ScrollTestRaster(width: w, height: out.height, background: CGColor(gray: 0, alpha: 1)) { ctx in
        ctx.scaleBy(x: 1, y: -1); ctx.translateBy(x: 0, y: -CGFloat(out.height))   // 撤销翻转，按原样画入
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: w, height: out.height))
    }
    var body = 0, zone = 0
    for y in 0..<out.height {
        let row = y * rowBytes
        if actual.pixels[row..<(row + zoneBytes)] != expected.pixels[row..<(row + zoneBytes)] { body += 1 }
        if actual.pixels[(row + zoneBytes)..<(row + rowBytes)] != expected.pixels[(row + zoneBytes)..<(row + rowBytes)] { zone += 1 }
    }
    return (body, zone)
}

/// 只隔着一片空白、没有任何一帧同时看到两边时，空白的确切长度无从得知。此时要求：从上往下、从下往上对齐后
/// 两头都逐像素一致，中间对不上的部分全是空白，总高度相差不超过 maxGap 行（不能重复或丢掉内容）
private func stitchAllowingBlankGap(_ vp: ScrollTestViewport, offsets: [Int], bidirectional: Bool, maxGap: Int) -> String? {
    let single = ScrollStitcher(), both = BidirectionalScrollStitcher()
    for offset in offsets { _ = bidirectional ? both.ingest(frame: vp.frame(offset)) : single.ingest(frame: vp.frame(offset)) }
    let expected = vp.expected(from: bidirectional ? offsets.min()! : offsets.first!, reachedOffset: offsets.max()!)
    guard let out = bidirectional ? both.finishAndRender() : single.finishAndRender(), out.width == vp.width else { return "没有输出" }
    if abs(out.height - expected.height) > maxGap { return "高度相差 \(out.height - expected.height) 行" }
    let w = vp.width, rowBytes = w * 4, bodyBytes = (w - ScrollTestViewport.zoneWidth(w)) * 4
    let actual = ScrollTestRaster(width: w, height: out.height, background: CGColor(gray: 0, alpha: 1)) { ctx in
        ctx.scaleBy(x: 1, y: -1); ctx.translateBy(x: 0, y: -CGFloat(out.height))
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: w, height: out.height))
    }
    func same(_ a: Int, _ e: Int) -> Bool { actual.pixels[(a * rowBytes)..<(a * rowBytes + bodyBytes)] == expected.pixels[(e * rowBytes)..<(e * rowBytes + bodyBytes)] }
    var top = 0
    while top < min(out.height, expected.height), same(top, top) { top += 1 }
    var fromBottom = 0
    while fromBottom < min(out.height, expected.height), same(out.height - 1 - fromBottom, expected.height - 1 - fromBottom) { fromBottom += 1 }
    let gapEnd = out.height - fromBottom
    guard top < gapEnd else { return nil }
    for y in top..<gapEnd {
        let row = actual.pixels[(y * rowBytes)..<(y * rowBytes + bodyBytes)]
        if row.contains(where: { $0 != row.first! }) { return "第 \(y) 行对不上且不是空白（对不上的范围 \(top)..<\(gapEnd)）" }
    }
    return nil
}

private func describe(_ r: (body: Int, zone: Int)) -> String {
    r.body < 0 ? "高度与标准答案不同" : "正文不一致 \(r.body) 行，右缘不一致 \(r.zone) 行"
}

private let lightBar = ScrollTestRaster(width: 320, height: 30, background: CGColor(gray: 0.95, alpha: 1)) { ctx in
    drawTextLine(ctx, x: 14, y: 10, chars: 9, seed: 901, color: CGColor(gray: 0.15, alpha: 1))
    ctx.setFillColor(CGColor(gray: 0.78, alpha: 1)); ctx.fill(CGRect(x: 0, y: 28, width: 320, height: 2))
}
private let darkBar = ScrollTestRaster(width: 320, height: 24, background: CGColor(srgbRed: 0.18, green: 0.18, blue: 0.19, alpha: 1)) { ctx in
    drawTextLine(ctx, x: 14, y: 7, chars: 12, seed: 902, color: CGColor(gray: 0.8, alpha: 1))
}

/// 设置列表：每 8 组完全重复，只有分组标题旁一个落在行特征采样缝隙里的小标记不同。
/// 往下滚出的新内容与很早的一屏几乎一模一样，不能被当成回看而停止拼接
private func testRepeatingSettingsList() {
    let rowH = 30, groupRows = 4, groupH = 24 + groupRows * rowH, groups = 10
    let page = ScrollTestRaster(width: 320, height: groups * groupH + 20, background: CGColor(gray: 0.93, alpha: 1)) { ctx in
        for g in 0..<groups {
            let top = g * groupH
            drawTextLine(ctx, x: 14, y: top + 8, chars: 4, seed: 7, color: CGColor(gray: 0.45, alpha: 1))
            // 区分各组的唯一标记：x = 7…9 正好落在两个采样列 6 与 11 之间
            ctx.setFillColor(CGColor(gray: 0.3, alpha: 1)); ctx.fill(CGRect(x: 7, y: top + 8 + g % 5 * 2, width: 3, height: 2))
            for k in 0..<groupRows {
                let y = top + 24 + k * rowH
                ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 4, y: y, width: 300, height: rowH - 2))
                drawTextLine(ctx, x: 16, y: y + 9, chars: 8, seed: (g + k) % 8, color: CGColor(gray: 0.12, alpha: 1))
                let on = (g * 3 + k) % 4 != 0
                ctx.setFillColor(on ? CGColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1) : CGColor(gray: 0.8, alpha: 1))
                ctx.fill(CGRect(x: 262, y: y + 8, width: 26, height: 12))
            }
        }
    }
    let vp = ScrollTestViewport(page: page, height: 240, topBar: lightBar)
    let offsets = trackpadOffsets(maxOffset: vp.maxOffset, firstSpeeds: [57, 71, 63, 81], decay: 0.78)
    let r = stitchMismatchRows(vp, offsets: offsets)
    check(r.body == 0 && r.zone == 0, "重复的设置列表应完整拼到底且逐像素一致：\(describe(r))")
}

/// 留白多的页面加固定栏：重叠区大多是空白，空白对空白的位移不能当作证据；奇数位移和快速甩动都不能重复拼接。
/// 行距小于两帧的重叠高度，重叠区里始终至少有一行字（整片空白时无从判断滚了多远）
private func sparsePage(gap: (Int) -> Int) -> ScrollTestRaster {
    var lines: [Int] = [], y = 60
    while y < 1400 { lines.append(y); y += gap(lines.count) }
    return ScrollTestRaster(width: 320, height: 1500, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, ly) in lines.enumerated() {
            drawTextLine(ctx, x: 20 + i * 13 % 50, y: ly, chars: 14 + i * 5 % 12, seed: 300 + i, color: CGColor(gray: 0.2, alpha: 1))
        }
    }
}

private func testSparsePageWithBars() {
    let gentle = ScrollTestViewport(page: sparsePage { 80 + $0 * 67 % 90 }, height: 240, topBar: lightBar, bottomBar: darkBar)
    let slow = stitchMismatchRows(gentle, offsets: trackpadOffsets(maxOffset: gentle.maxOffset, firstSpeeds: [41, 53, 37, 47], decay: 0.8))
    check(slow.body == 0 && slow.zone == 0, "留白页轻扫应逐像素一致：\(describe(slow))")
    let flicked = ScrollTestViewport(page: sparsePage { 36 + $0 * 23 % 35 }, height: 240, topBar: lightBar, bottomBar: darkBar)
    let fast = stitchMismatchRows(flicked, offsets: trackpadOffsets(maxOffset: flicked.maxOffset, firstSpeeds: [97, 111, 83], decay: 0.75))
    check(fast.body == 0 && fast.zone == 0, "留白页快速甩动应逐像素一致：\(describe(fast))")
}

/// 深色聊天正文贴着浅色顶栏：行特征经过平滑，栏边那一行容易被漏算进正文，位移就会偏 1px
private func testDarkChatUnderLightBar() {
    let top = ScrollTestRaster(width: 320, height: 44, background: CGColor(gray: 0.95, alpha: 1)) { ctx in
        drawTextLine(ctx, x: 14, y: 17, chars: 9, seed: 901, color: CGColor(gray: 0.15, alpha: 1))
        ctx.setFillColor(CGColor(gray: 0.78, alpha: 1)); ctx.fill(CGRect(x: 0, y: 42, width: 320, height: 2))
    }
    let bottom = ScrollTestRaster(width: 320, height: 32, background: CGColor(srgbRed: 0.18, green: 0.18, blue: 0.19, alpha: 1)) { ctx in
        drawTextLine(ctx, x: 14, y: 11, chars: 12, seed: 902, color: CGColor(gray: 0.8, alpha: 1))
    }
    let page = ScrollTestRaster(width: 320, height: 1500, background: CGColor(srgbRed: 0.13, green: 0.13, blue: 0.13, alpha: 1)) { ctx in
        var y = 12, i = 0
        while y < 1460 {
            let mine = i % 2 == 1, chars = 3 + i * 7 % 22, w = chars * 9 + 20
            let x = mine ? 300 - w : 16
            ctx.setFillColor(mine ? CGColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1) : CGColor(gray: 0.19, alpha: 1))
            ctx.fill(CGRect(x: x, y: y, width: w, height: 30))
            drawTextLine(ctx, x: x + 10, y: y + 10, chars: chars, seed: 500 + i, color: CGColor(gray: 0.93, alpha: 1))
            y += 42 + i * 11 % 20; i += 1
        }
    }
    let vp = ScrollTestViewport(page: page, height: 360, topBar: top, bottomBar: bottom)
    let r = stitchMismatchRows(vp, offsets: trackpadOffsets(maxOffset: vp.maxOffset, firstSpeeds: [37, 51, 43], decay: 0.85))
    check(r.body == 0 && r.zone == 0, "深色聊天贴浅色顶栏应逐像素一致：\(describe(r))")
}

/// 滚动时出现的浮层滚动条滑块不能被拼进长图；文字写到右边缘、压在滑块下面的行也要换成干净的那一份
private func testOverlayScrollerRemoved() {
    let page = ScrollTestRaster(width: 320, height: 1300, background: CGColor(gray: 0.99, alpha: 1)) { ctx in
        for (i, y) in stride(from: 14, to: 1280, by: 22).enumerated() {
            let chars = i % 4 == 0 ? 36 : 10 + i * 7 % 22   // 每 4 行有一行一直写到右边缘
            drawTextLine(ctx, x: 12, y: y, chars: chars, seed: 700 + i, color: CGColor(gray: 0.1, alpha: 1))
        }
    }
    let vp = ScrollTestViewport(page: page, height: 240, topBar: lightBar)
    let offsets = trackpadOffsets(maxOffset: vp.maxOffset, firstSpeeds: [51, 64, 58], decay: 0.8)
    let r = stitchMismatchRows(vp, offsets: offsets, scroller: true)
    check(r.body == 0, "带滚动条时正文仍应逐像素一致：\(describe(r))")
    // 两帧的滑块恰好盖住同一行时没有干净的那一份，允许零星几行；不处理时这里会残留几百行
    check(r.zone >= 0 && r.zone <= 4, "长图里不应残留滚动条滑块：\(describe(r))")
}

/// 1x 屏上的终端输出：深色底、18px 行高，夹着整行浅色底的代码改动块、只有两个字的短行和成段空行；
/// 后半段原样重复了前面的一段输出（终端里常见），与末端「对上」的远处内容不能当成新内容
private func terminalPage() -> ScrollTestRaster {
    let w = 480, lineH = 18
    let text = CGColor(gray: 0.85, alpha: 1), ink = CGColor(gray: 0.12, alpha: 1)
    let removed = CGColor(srgbRed: 1, green: 0.86, blue: 0.87, alpha: 1), added = CGColor(srgbRed: 0.86, green: 0.93, blue: 1, alpha: 1)
    // 每段：种类（0 空行，1 正文，2 短行，3 删除块，4 新增块）、行数与字形种子
    var script: [(kind: Int, lines: Int, seed: Int)] = []
    for i in 0..<10 {
        script.append((1, 1 + i % 3, i))
        script.append((0, 2 + i * 7 % 5, 0))
        if i % 3 == 0 { script += [(2, 1, i), (0, 3 + i % 4, 0)] }
        if i % 2 == 1 { script += [(3, 1 + i % 3, i), (4, 2 + i % 4, i), (0, 2, 0)] }
    }
    script += script[4..<18]
    let rows = script.reduce(0) { $0 + $1.lines }
    return ScrollTestRaster(width: w, height: rows * lineH + 40, background: CGColor(srgbRed: 0.157, green: 0.173, blue: 0.2, alpha: 1)) { ctx in
        var y = 20
        for part in script {
            for k in 0..<part.lines {
                switch part.kind {
                case 1: drawTextLine(ctx, x: 4, y: y + 4, chars: 18 + (part.seed * 7 + k * 11) % 30, seed: part.seed * 10 + k, color: text)
                case 2: drawTextLine(ctx, x: 4, y: y + 4, chars: 2, seed: part.seed, color: text)   // 落在同一个采样分区里
                case 3, 4:
                    ctx.setFillColor(part.kind == 3 ? removed : added); ctx.fill(CGRect(x: 0, y: y, width: w, height: lineH))
                    drawTextLine(ctx, x: 30, y: y + 4, chars: 10 + (part.seed * 5 + k * 3) % 35, seed: part.seed * 10 + k + part.kind, color: ink)
                default: break
                }
                y += lineH
            }
        }
    }
}

/// 从 from 惯性滑到 to（可以往上），每次轻扫的初速依次取自 speeds、逐帧衰减，扫完停一帧
private func glide(from: Int, to: Int, speeds: [Double], decay: Double) -> [Int] {
    var out: [Int] = [], pos = Double(from), i = 0
    let dir: Double = to >= from ? 1 : -1
    while (Double(to) - pos) * dir > 0.5 {
        var v = speeds[i % speeds.count]
        i += 1
        while v > 1.2, (Double(to) - pos) * dir > 0.5 {
            pos = dir > 0 ? min(Double(to), pos + v) : max(Double(to), pos - v); v *= decay
            out.append(Int(pos.rounded()))
        }
        out.append(Int(pos.rounded()))
    }
    return out
}

/// 终端长截图：短行不能被当成固定栏里闪烁的光标；从中间开始截图、中途往上滚过开始位置再滚回来，
/// 开始位置之前的内容不能被倒着接到末尾，长图须与从开始位置往下的整页逐像素一致
private func testTerminalOutput() {
    let vp = ScrollTestViewport(page: terminalPage(), height: 274)
    let down = stitchMismatchRows(vp, offsets: trackpadOffsets(maxOffset: vp.maxOffset, firstSpeeds: [103, 133, 82, 118], decay: 0.9))
    check(down.body == 0 && down.zone == 0, "终端输出往下滚应逐像素一致：\(describe(down))")
    let start = 1000
    var offsets = [start, start] + glide(from: start, to: start + 300, speeds: [61, 83], decay: 0.9)
    offsets += glide(from: offsets.last!, to: start - 800, speeds: [97, 131, 88], decay: 0.9)
    offsets += glide(from: offsets.last!, to: vp.maxOffset, speeds: [87, 113, 71], decay: 0.9) + [vp.maxOffset, vp.maxOffset]
    let back = stitchMismatchRows(vp, offsets: offsets)
    check(back.body == 0 && back.zone == 0, "往上滚过开始位置再滚回来，长图应与开始位置以下的整页逐像素一致：\(describe(back))")
}

/// 双向长截图：从中间开始，往上滚过开始位置的内容接在开头，再往下滚的内容接在末尾；
/// 固定顶栏只在最上面出现一次，长图须与滚到过的整段页面逐像素一致
private func testBidirectionalCapture() {
    let bars = ScrollTestViewport(page: sparsePage { 80 + $0 * 67 % 90 }, height: 240, topBar: lightBar, bottomBar: darkBar)
    let mid = bars.maxOffset / 2
    var offsets = [mid, mid] + glide(from: mid, to: 0, speeds: [37, 43, 31], decay: 0.8) + [0, 0]
    offsets += glide(from: 0, to: bars.maxOffset, speeds: [47, 59, 43], decay: 0.8) + [bars.maxOffset, bars.maxOffset]
    let r1 = stitchMismatchRows(bars, offsets: offsets, bidirectional: true)
    check(r1.body == 0 && r1.zone == 0, "带固定栏的页面从中间往上再往下，长图应与整页逐像素一致：\(describe(r1))")

    let term = ScrollTestViewport(page: terminalPage(), height: 274)
    var t = [1000, 1000] + glide(from: 1000, to: 200, speeds: [61, 83, 71], decay: 0.9)
    t += glide(from: t.last!, to: term.maxOffset, speeds: [87, 113, 71], decay: 0.9) + [term.maxOffset, term.maxOffset]
    let r2 = stitchMismatchRows(term, offsets: t, bidirectional: true)
    check(r2.body == 0 && r2.zone == 0, "终端输出往上滚过开始位置的内容应接在开头，长图逐像素一致：\(describe(r2))")

    let chat = ScrollTestViewport(page: sparsePage { 36 + $0 * 23 % 35 }, height: 240, topBar: lightBar, bottomBar: darkBar)
    let up = [chat.maxOffset, chat.maxOffset] + glide(from: chat.maxOffset, to: 0, speeds: [57, 69, 45], decay: 0.82) + [0, 0, 0]
    let r3 = stitchMismatchRows(chat, offsets: up, bidirectional: true)
    check(r3.body == 0 && r3.zone == 0, "从页面底部只往上滚，长图应与整页逐像素一致：\(describe(r3))")

    let scrolled = ScrollTestViewport(page: ScrollTestRaster(width: 320, height: 1300, background: CGColor(gray: 0.99, alpha: 1)) { ctx in
        for (i, y) in stride(from: 14, to: 1280, by: 22).enumerated() {
            drawTextLine(ctx, x: 12, y: y, chars: i % 4 == 0 ? 36 : 10 + i * 7 % 22, seed: 700 + i, color: CGColor(gray: 0.1, alpha: 1))
        }
    }, height: 240, topBar: lightBar)
    // 最顶上几行只在滚到顶时看得见，那时滑块也在顶上；在顶上停一下滑块淡出，开头才是干净的（往下滚到底同理）
    let m = scrolled.maxOffset / 2
    var s = [m, m] + glide(from: m, to: 0, speeds: [51, 64], decay: 0.8)
    let pause = Set(s.count..<(s.count + 3))
    s += [0, 0, 0]
    s += glide(from: 0, to: scrolled.maxOffset, speeds: [58, 51, 64], decay: 0.8) + [scrolled.maxOffset, scrolled.maxOffset, scrolled.maxOffset]
    let r4 = stitchMismatchRows(scrolled, offsets: s, scroller: true, bidirectional: true, pauses: pause)
    check(r4.body == 0 && r4.zone >= 0 && r4.zone <= 4, "双向拼接时浮层滚动条也不应残留：\(describe(r4))")

    // 单向内容（只往下）用双向拼接器时结果不变
    let down = stitchMismatchRows(bars, offsets: trackpadOffsets(maxOffset: bars.maxOffset, firstSpeeds: [41, 53, 37, 47], decay: 0.8),
                                  bidirectional: true)
    check(down.body == 0 && down.zone == 0, "只往下滚时双向拼接器应与单向结果一致：\(describe(down))")
}

/// 整张位图上下翻转：往上滚原页等于往下滚翻转后的页（固定顶栏、底栏对调）
private func mirrored(_ r: ScrollTestRaster) -> ScrollTestRaster {
    var out = r
    let rb = r.width * 4
    for y in 0..<r.height {
        out.pixels.replaceSubrange((y * rb)..<((y + 1) * rb), with: r.pixels[((r.height - 1 - y) * rb)..<((r.height - y) * rb)])
    }
    return out
}

/// 留白很多的页面上一帧滚过约四分之一屏：重叠区里只剩一两行字，不能跟丢后把同一段内容再拼一遍
private func testSparsePageFastStep() {
    let page = sparsePage { 80 + $0 * 67 % 90 }
    let bars = ScrollTestViewport(page: page, height: 240, topBar: lightBar, bottomBar: darkBar)
    let mid = bars.maxOffset / 2
    var offsets = [mid, mid] + glide(from: mid, to: 0, speeds: [41, 53, 37], decay: 0.8) + [0, 0]
    offsets += glide(from: 0, to: bars.maxOffset, speeds: [47, 59, 43], decay: 0.8) + [bars.maxOffset, bars.maxOffset]
    let both = stitchAllowingBlankGap(bars, offsets: offsets, bidirectional: true, maxGap: 3)
    check(both == nil, "留白页往上快滚一帧约四分之一屏，不能重复或丢掉内容：\(both ?? "")")
    // 同一条轨迹换成往下：翻转后的页面往下滚
    let flipped = ScrollTestViewport(page: mirrored(page), height: 240, topBar: mirrored(darkBar), bottomBar: mirrored(lightBar))
    let up = [mid, mid] + glide(from: mid, to: 0, speeds: [41, 53, 37], decay: 0.8) + [0, 0]
    let down = stitchAllowingBlankGap(flipped, offsets: up.map { flipped.maxOffset - $0 }, bidirectional: false, maxGap: 3)
    check(down == nil, "留白页往下快滚一帧约四分之一屏，不能重复或丢掉内容：\(down ?? "")")
}

func testScrollStitcherRealWorldPages() {
    testRepeatingSettingsList()
    testSparsePageWithBars()
    testDarkChatUnderLightBar()
    testOverlayScrollerRemoved()
    testTerminalOutput()
    testBidirectionalCapture()
    testSparsePageFastStep()
}
