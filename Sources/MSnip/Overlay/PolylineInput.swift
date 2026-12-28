import AppKit
import MSnipCore

/// 截图、贴图和内嵌编辑共用点击、预览和结束规则。拖拽仍走原有的单段绘制流程。
@MainActor
protocol PolylineCanvas: AnyObject {
    var polyline: PolylineDraft { get set }
    var draftAnnotation: Annotation? { get set }
    var style: AnnotationStyle { get }
    var doc: AnnotationDocument { get set }
    var drawingBounds: CGRect { get }
    func polylineDidChange(select index: Int?)
}

extension OverlayView: PolylineCanvas {
    var drawingBounds: CGRect { selection ?? bounds }
    func polylineDidChange(select index: Int?) {
        doubleClickCopyGuard.reset()
        if let index { selectedObjectIndex = index } else { updateToolbarLayout() }
        needsDisplay = true
    }
}

extension PinAnnotationCanvasView: PolylineCanvas {
    var drawingBounds: CGRect { CGRect(origin: .zero, size: baseSize) }
    func polylineDidChange(select index: Int?) {
        if let index { selectedIndex = index } else { onDocStateChanged?() }
        needsDisplay = true
    }
}

extension PolylineCanvas {
    func beginPolylineIfNeeded(tool: ToolKind, start: CGPoint) -> Bool {
        guard style.polyline, tool == .line || tool == .arrow, draftAnnotation?.isTrivial != false else { return false }
        polyline.begin(tool: tool, at: start)
        draftAnnotation = nil
        polylineDidChange(select: nil)
        return true
    }

    func previewPolyline(at point: CGPoint, shift: Bool) {
        draftAnnotation = polyline.annotation(style: style, preview: point, shift: shift, within: drawingBounds)
    }

    func clickPolyline(at point: CGPoint, event: NSEvent) {
        if event.clickCount >= 2 {
            finishPolyline(select: true)
        } else if drawingBounds.insetBy(dx: -0.5, dy: -0.5).contains(point) {
            polyline.add(point, shift: event.modifierFlags.contains(.shift), within: drawingBounds)
            draftAnnotation = polyline.annotation(style: style)
            polylineDidChange(select: nil)
        } else {
            finishPolyline()
        }
    }

    @discardableResult
    func undoPolylineVertex() -> Bool {
        guard polyline.isActive else { return false }
        polyline.undoVertex()
        draftAnnotation = polyline.annotation(style: style)
        polylineDidChange(select: nil)
        return true
    }

    /// 工具切换和导出只采纳点过的位置，不能把移向工具栏的鼠标轨迹画进图片。
    func finishPolyline(select: Bool = false, cancel: Bool = false) {
        guard polyline.isActive else { return }
        let item = cancel ? nil : polyline.annotation(style: style)
        polyline.cancel()
        draftAnnotation = nil
        if let item, !item.isTrivial {
            doc.append(item)
            polylineDidChange(select: select ? doc.objects.count - 1 : nil)
        } else {
            polylineDidChange(select: nil)
        }
    }

    func drawLastVertex(in ctx: CGContext, zoom: CGFloat = 1) {
        guard let p = polyline.lastVertex else { return }
        let radius = 3.5 / zoom
        let circle = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.setFillColor(style.color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.setLineWidth(1.5 / zoom)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.strokeEllipse(in: circle)
        ctx.restoreGState()
    }
}
