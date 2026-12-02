import CoreGraphics
import Foundation
import MSnipCore

func testOCRLayoutRegressions() {
    // 同一组框在宽图和表格近裁中均要保留 3 列，页眉、页脚不进入 TSV。
    let geometry: [(String, CGRect)] = [
        ("header", CGRect(x: 32, y: 140, width: 400, height: 27)),
        ("Item", CGRect(x: 30, y: 285, width: 54, height: 24)), ("Qty", CGRect(x: 141, y: 284, width: 49, height: 27)), ("Total", CGRect(x: 245, y: 285, width: 62, height: 23)),
        ("Orchid", CGRect(x: 32, y: 332, width: 82, height: 23)), ("3", CGRect(x: 159, y: 332, width: 21, height: 22)), ("42", CGRect(x: 264, y: 332, width: 38, height: 23)),
        ("Maple", CGRect(x: 32, y: 378, width: 76, height: 25)), ("5", CGRect(x: 164, y: 378, width: 17, height: 22)), ("70", CGRect(x: 265, y: 378, width: 38, height: 22)),
        ("footer", CGRect(x: 32, y: 438, width: 150, height: 31))
    ]
    for frame in [CGRect(x: 0, y: 0, width: 840, height: 530), CGRect(x: 18, y: 269, width: 310, height: 144)] {
        let obs: [OCRLineObservation] = geometry.compactMap { text, rect in
            guard frame.contains(rect) else { return nil }
            let box = CGRect(x: (rect.minX-frame.minX)/frame.width, y: (frame.maxY-rect.maxY)/frame.height,
                             width: rect.width/frame.width, height: rect.height/frame.height)
            return OCRLineObservation(box: box, text: text)
        }
        let missing = obs.filter { $0.text != "3" }
        let layout = OCRTableLayout(observations: missing, imageSize: frame.size)
        let target = CGPoint(x: 170 - frame.minX, y: 343 - frame.minY)
        check(layout?.rows == [["Item","Qty","Total"],["Orchid","","42"],["Maple","5","70"]], "缺格须保留列位，排除整图上表格以外的文字")
        check(layout?.missingCellRects.count == 1 && layout?.missingCellRects.first?.contains(target) == true, "补识框应在原图左上坐标中精准覆盖缺失数量")
        let table = OCRTableFormatter.extractTable(from: obs, imageSize: frame.size)
        check(table?.tsv == "Item\tQty\tTotal\nOrchid\t3\t42\nMaple\t5\t70", "整图和宽幅近裁的 TSV 应完全相同")
        check(table?.markdown.contains("| Orchid | 3 | 42 |") == true, "Markdown 导出不能把 3 并入品名")
    }

    // 用确定性的墨迹检查几何和拼回次序，不让不同系统的 Vision 字典影响算法回归套件。
    func image(_ ink: [CGRect], dark: Bool = false) -> CGImage {
        let ctx = CGContext(data: nil, width: 150, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: dark ? 0 : 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 150, height: 64))
        ctx.setFillColor(gray: dark ? 1 : 0, alpha: 1)
        for r in ink { ctx.fill(CGRect(x: r.minX, y: 64-r.maxY, width: r.width, height: r.height)) }
        return ctx.makeImage()!
    }
    let base = CGRect(x: 10, y: 25, width: 15, height: 20)
    let upper = CGRect(x: 27, y: 17, width: 8, height: 12)
    let lower = CGRect(x: 27, y: 36, width: 8, height: 12)
    let fullDigit = CGRect(x: 27, y: 21, width: 15, height: 24)
    let cell = CGRect(x: 20, y: 10, width: 20, height: 22)
    check(!OCRTableLayout.containsInk(in: cell, sampler: PixelSampler(cgImage: image([]))), "真空格不应触发局部 OCR")
    check(OCRTableLayout.containsInk(in: cell, sampler: PixelSampler(cgImage: image([upper], dark: true))), "深底浅字应触发局部 OCR")
    check(OCRFormulaLayout(image: image([base, fullDigit])) == nil, "同基线 x2 不得变成指数")
    for dark in [true, false] {
        for (box, tex) in [(upper, "x^2"), (lower, "x_2")] {
            let input = image([base, box], dark: dark)
            guard let plan = OCRFormulaLayout(image: input) else { check(false, "应定位独立的上下标"); return }
            check(plan.applying(digits: ["2"], to: "x") == tex, "应按实际基线区分普通数字、上标和下标")
            check(plan.applying(digits: ["2"], to: "Z") == (box == upper ? "Z^2" : "Z_2"), "主体大小写须保留")
            check(plan.applying(digits: ["2"], to: "xy") == nil && plan.applying(digits: ["'"], to: "x") == nil, "残缺识字或撇号不得猜成平方")
            let masked = plan.stemImage(from: input)!
            let px = PixelSampler(cgImage: masked)
            check(px.sampleRGB(px: 29, py: Int(box.midY)).0 == (dark ? 0 : 255) && px.sampleRGB(px: 12, py: 30).0 == (dark ? 255 : 0), "复识主体只应遮去脚标，不可擦除字母")
        }
    }
    let pair = OCRFormulaLayout(image: image([base, upper, upper.offsetBy(dx: 10, dy: 0)]))
    check(pair?.scripts.count == 1 && pair?.applying(digits: ["12"], to: "x") == "x^{12}", "连续上标须一起挂到主体上")
    // 无大小写参照时不纠正孤立 Z；同排大写字母的高度也不能按小写处理。
    let other = base.offsetBy(dx: 48, dy: 0)
    let mixed = OCRFormulaLayout(image: image([base, upper, other, upper.offsetBy(dx: 48, dy: 0)]))
    check(mixed?.hasLowercaseReference(at: 1, in: ["x", "Z"]) == true, "同一 x 字高与基线支持局部识别给出的小写 z")
    check(pair?.hasLowercaseReference(at: 0, in: ["Z"]) == false, "孤立大写字母不能无依据改成小写")
    let cap = CGRect(x: other.minX, y: other.minY-6, width: 17, height: 26)
    let capitals = OCRFormulaLayout(image: image([base, upper, cap, upper.offsetBy(dx: 51, dy: 0)]))
    check(capitals?.hasLowercaseReference(at: 1, in: ["x", "Z"]) == false, "大写字高不同，应保留 Z")
    let hdr = VisionWorkerRequestHeader(op: .formula, width: 2, height: 2, payloadLength: 16)
    check(VisionWorkerRequestHeader.decode(hdr.encode())?.op == .formula, "公式专用请求须能通过 worker 协议往返")
}
