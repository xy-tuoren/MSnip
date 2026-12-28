import AppKit

/// 截图工具栏的线框图标。16 点画板，左上角为原点，所有路径均保留原始长宽比。
@MainActor
struct CaptureToolbarGlyph {
    let ctx: CGContext

    private func move(_ x: CGFloat, _ y: CGFloat) { ctx.move(to: CGPoint(x: x, y: y)) }
    private func line(_ x: CGFloat, _ y: CGFloat) { ctx.addLine(to: CGPoint(x: x, y: y)) }
    private func bend(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
        ctx.addQuadCurve(to: CGPoint(x: endX, y: endY), control: CGPoint(x: x, y: y))
    }
    private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) {
        ctx.addPath(
            CGPath(
                roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius,
                transform: nil))
    }
    private func ring(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
        ctx.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }

    /// 步骤序号和录屏专用图标继续使用系统字形。
    @inline(never) func draw(_ name: String, in rect: CGRect, side: CGFloat, tint: NSColor, alpha: CGFloat) -> Bool {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.midX - side / 2, y: rect.midY - side / 2)
        ctx.scaleBy(x: side / 16, y: side / 16)
        ctx.setLineWidth(1.45)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(tint.cgColor)
        ctx.setFillColor(tint.cgColor)
        ctx.setAlpha(alpha)
        switch name {
        case "rectangle": box(1.25, 2, 13.5, 12, 2)
        case "circle": ring(8, 8, 6.8)
        case "light.max":
            move(1, 13.5)
            line(15, 13.5)
            move(4, 10.5)
            bend(4, 6.7, 8, 6.7)
            bend(12, 6.7, 12, 10.5)
            move(8, 1.5)
            line(8, 3.6)
            move(1.75, 4.2)
            line(3.4, 5.7)
            move(14.25, 4.2)
            line(12.6, 5.7)
        case "pencil":
            move(1.3, 14.7)
            line(2.2, 10.8)
            line(11.2, 1.8)
            bend(12.3, 0.7, 13.3, 1.7)
            line(14.3, 2.7)
            bend(15.3, 3.7, 14.2, 4.8)
            line(5.2, 13.8)
            ctx.closePath()
            move(9.9, 3.1)
            line(12.9, 6.1)
        case "highlighter":
            move(6.1, 8)
            line(12.4, 1.6)
            line(14.7, 3.9)
            line(8.5, 10.4)
            line(7.4, 10.6)
            line(5.3, 12.6)
            line(3.9, 11.2)
            line(5.8, 9.1)
            ctx.closePath()
            move(6.1, 8)
            line(8.5, 10.4)
            move(1.4, 14.5)
            line(14.6, 14.5)
        case "line.diagonal":
            move(1.9, 14.1)
            line(14.1, 1.9)
        case "arrow.up.right":
            ctx.setLineWidth(1.65)
            move(2, 14)
            line(14, 2)
            move(5.35, 2)
            line(14, 2)
            line(14, 10.65)
        case "msnip.text":
            ctx.setLineWidth(1.55)
            move(1.85, 4.2)
            line(1.85, 1.65)
            line(14.15, 1.65)
            line(14.15, 4.2)
            move(8, 1.65)
            line(8, 14.35)
            move(5.5, 14.35)
            line(10.5, 14.35)
        case "checkerboard.rectangle":
            for row in 0..<3 {
                for col in 0..<3 {
                    ctx.setAlpha(alpha * ((col + row).isMultiple(of: 2) ? 1 : 0.35))
                    box(1.25 + CGFloat(col) * 5, 1.25 + CGFloat(row) * 5, 3.5, 3.5, 0.72)
                    ctx.fillPath()
                }
            }
            return true
        case "drop.circle":
            ring(8, 8, 6.8)
            ctx.setLineWidth(1.3)
            move(8, 4)
            bend(13.6, 11.2, 8, 11.6)
            bend(2.4, 11.2, 8, 4)
        case "eraser":
            move(5, 14.2)
            line(1.75, 11)
            bend(0.7, 10, 1.75, 8.95)
            line(9, 1.7)
            bend(10, 0.7, 11, 1.7)
            line(14.3, 5)
            bend(15.35, 6, 14.3, 7.05)
            line(7.15, 14.2)
            move(5, 14.2)
            line(14.5, 14.2)
            move(5.5, 5.4)
            line(10.6, 10.5)
        case "msnip.longshot":
            ctx.setLineWidth(1.3)
            move(1.65, 7.8)
            line(1.65, 3.3)
            bend(1.65, 1.5, 3.45, 1.5)
            line(12.55, 1.5)
            bend(14.35, 1.5, 14.35, 3.3)
            line(14.35, 7.8)
            ring(4.55, 12.6, 1.85)
            ring(11.45, 12.6, 1.85)
            move(5.85, 11.15)
            line(11.1, 5.25)
            move(10.15, 11.15)
            line(4.9, 5.25)
        case "video":
            box(1, 2.3, 9.25, 11.4, 1.9)
            move(10.25, 6.1)
            line(14.9, 3.6)
            line(14.9, 12.4)
            line(10.25, 9.9)
        case "msnip.ocr":
            for _ in 0..<4 {
                move(1.5, 5)
                line(1.5, 3.2)
                bend(1.5, 1.5, 3.2, 1.5)
                line(5, 1.5)
                ctx.translateBy(x: 16, y: 0)
                ctx.rotate(by: .pi / 2)
            }
            move(5, 11.4)
            line(8, 4.6)
            line(11, 11.4)
            move(6.1, 9.15)
            line(9.9, 9.15)
        case "function":
            ctx.setLineWidth(1.55)
            move(9.5, 1.8)
            bend(6.95, 0.8, 6.25, 4.15)
            line(4.4, 11.9)
            bend(3.6, 15.1, 1, 14.2)
            move(2.65, 6.15)
            line(8.1, 6.15)
            move(9.9, 7.3)
            line(14.65, 13.6)
            move(15.1, 7.3)
            line(9.45, 13.6)
        case "msnip.translate":
            move(1, 3.35)
            line(9.55, 3.35)
            move(5.2, 1.3)
            line(5.2, 3.35)
            move(8.05, 3.6)
            bend(6.85, 9.35, 1.6, 11)
            move(3.1, 5.9)
            bend(4.1, 8.3, 6.75, 9.5)
            move(7.5, 14.5)
            line(11.2, 5.9)
            line(14.9, 14.5)
            move(8.9, 11.75)
            line(13.5, 11.75)
        case "pin":
            move(3.6, 1.5)
            line(12.4, 1.5)
            move(5, 1.5)
            line(5, 6)
            bend(2.6, 7.2, 2.4, 10.2)
            line(13.6, 10.2)
            bend(13.4, 7.2, 11, 6)
            line(11, 1.5)
            move(8, 10.2)
            line(8, 14.75)
        case "bookmark":
            move(2.65, 14.8)
            line(2.65, 3)
            bend(2.65, 1.5, 4.15, 1.5)
            line(11.85, 1.5)
            bend(13.35, 1.5, 13.35, 3)
            line(13.35, 14.8)
            line(8, 11.2)
            ctx.closePath()
        case "square.and.arrow.down":
            move(1.35, 9.8)
            line(1.35, 12.6)
            bend(1.35, 14.4, 3.15, 14.4)
            line(12.85, 14.4)
            bend(14.65, 14.4, 14.65, 12.6)
            line(14.65, 9.8)
            move(8, 1.3)
            line(8, 10)
            move(4.5, 6.55)
            line(8, 10)
            line(11.5, 6.55)
        case "xmark":
            move(2.4, 2.4)
            line(13.6, 13.6)
            move(2.4, 13.6)
            line(13.6, 2.4)
        case "arrow.uturn.forward", "arrow.uturn.backward":
            if name.hasSuffix("forward") {
                ctx.translateBy(x: 16, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            move(5.35, 1.6)
            line(1.6, 5.35)
            line(5.35, 9.1)
            move(1.6, 5.35)
            line(10, 5.35)
            bend(14.5, 5.35, 14.5, 9.8)
            bend(14.5, 14.2, 10, 14.2)
            line(6.5, 14.2)
        default: return false
        }
        ctx.strokePath()
        return true
    }
}
