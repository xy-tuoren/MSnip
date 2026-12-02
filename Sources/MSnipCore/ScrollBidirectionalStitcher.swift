import CoreGraphics
import Foundation

/// 单向拼接器结束时交出的条带（拼接坐标，从上到下，含尾段）
struct ScrollStripBundle {
    var strips: [CGImage]
    let width: Int
    let height: Int
    let frameHeight: Int
    let lockedTop: Int
    let lockedBottom: Int
    /// 还没滚动过，只有首帧
    let initialOnly: Bool
}

/// 单向拼接器的实时预览素材：缩小后的条带（附原图高度）与当前画面位置
struct ScrollPreviewLayout {
    let slices: [(tex: CGImage, height: Int)]
    let width: Int
    let height: Int
    let frameHeight: Int
    let lockedTop: Int
    let lockedBottom: Int
    let viewTop: Int?
    let isEmpty: Bool
}

/// 长截图实时预览：按固定宽度缩放的一段窗口（长图变长时不会越缩越窄），以及当前画面在长图里的位置
public struct ScrollStitchPreview: @unchecked Sendable {
    /// 窗口内容，已按输出方向摆正（横向长截图时为横图）
    public let image: CGImage
    public let axis: ScrollStitchAxis
    /// 预览像素 / 原图像素
    public let scale: CGFloat
    /// 以下沿拼接方向计量，单位为原图像素：长图总长、窗口起点与长度、当前画面起点（跟丢时为 nil）与长度
    public let totalLengthPx: Int
    public let windowStartPx: Int
    public let windowLengthPx: Int
    public let viewStartPx: Int?
    public let viewLengthPx: Int
}

/// 双向长截图：开始位置往下的内容由正向拼接器接在末尾，往上的内容由反向拼接器（每帧上下翻转后拼接）接在开头。
/// 两边共用同一套对齐、固定栏、浮层滚动条与回弹处理，结束时在开始那一帧处对接
public final class BidirectionalScrollStitcher: @unchecked Sendable {
    public typealias StepResult = ScrollStitcher.StepResult
    private enum Side { case main, head }

    private let lock = NSLock()
    private let main: ScrollStitcher
    private let head: ScrollStitcher
    private let maxHeightPx: Int
    private let maxOutputPixels: Int
    /// 最近的追加发生在哪一边（相邻相同的合并为一项），撤回时先撤最近的一边
    private var appendSides: [Side] = []
    private var limitReached = false
    private var lastWindowStart = 0

    public init(maxHeightPx: Int = ScrollStitcher.defaultMaxHeightPx, axis: ScrollStitchAxis = .vertical,
                undoByteBudget: Int = 64 * 1024 * 1024, maxOutputPixels: Int = 64 * 1024 * 1024) {
        self.maxHeightPx = max(1200, maxHeightPx)
        self.maxOutputPixels = max(1, maxOutputPixels)
        main = ScrollStitcher(maxHeightPx: maxHeightPx, axis: axis, undoByteBudget: undoByteBudget, maxOutputPixels: maxOutputPixels)
        // 往上截的内容通常较少，撤回快照预算减半
        head = ScrollStitcher(maxHeightPx: maxHeightPx, axis: axis, undoByteBudget: undoByteBudget / 2,
                              maxOutputPixels: maxOutputPixels, reversed: true)
    }

    public var axis: ScrollStitchAxis { lock.lock(); defer { lock.unlock() }; return main.axis }
    public var totalHeightPx: Int { lock.lock(); defer { lock.unlock() }; return combinedLength }
    public var outputSizePx: (width: Int, height: Int) {
        lock.lock(); defer { lock.unlock() }
        return main.axis == .horizontal ? (combinedLength, main.widthPx) : (main.widthPx, combinedLength)
    }
    public var canUndoAppend: Bool { lock.lock(); defer { lock.unlock() }; return main.canUndoAppend || head.canUndoAppend }
    /// 接在开始那一帧上方的长度（往上滚截到的部分）
    public var prependedLengthPx: Int { lock.lock(); defer { lock.unlock() }; return max(0, head.totalHeightPx - head.frameHeightPx) }

    /// 合并后的长度：反向长图比首帧多出的部分接在正向长图前面
    private var combinedLength: Int { max(0, head.totalHeightPx - head.frameHeightPx) + main.totalHeightPx }
    private var lengthLimit: Int { max(main.frameHeightPx, min(maxHeightPx, maxOutputPixels / max(1, main.widthPx))) }

    public func reset(axis: ScrollStitchAxis) {
        lock.lock(); defer { lock.unlock() }
        main.reset(axis: axis); head.reset(axis: axis)
        appendSides.removeAll(); limitReached = false; lastWindowStart = 0
    }

    @discardableResult
    public func undoLastAppend() -> Bool {
        lock.lock(); defer { lock.unlock() }
        while let side = appendSides.last {
            if (side == .main ? main : head).undoLastAppend() { limitReached = false; return true }
            appendSides.removeLast()
        }
        guard main.undoLastAppend() || head.undoLastAppend() else { return false }
        limitReached = false
        return true
    }

    public func ingest(frame: CGImage) -> StepResult {
        lock.lock(); defer { lock.unlock() }
        if limitReached { return .reachedHeightLimit }
        let before = combinedLength
        let m = main.ingest(frame: frame)
        if case .initialized = m {
            // 首帧（或还没滚动时选区尺寸变了）：反向拼接器从同一帧开始
            head.reset(axis: main.axis)
            _ = head.ingest(frame: frame)
            appendSides.removeAll()
            return m
        }
        // 只在画面靠近开始位置、或越过它往上跟丢时喂给反向拼接器：远处的重复内容不会被它误接到开头，也省一半计算
        let track = main.viewTracking
        let nearStart = track.top.map { $0 < main.frameHeightPx } ?? false
        let h: StepResult? = (track.lostGoingBack || nearStart) ? head.ingest(frame: frame) : nil

        let mainAppended = Self.isAppend(m), headAppended = h.map(Self.isAppend) ?? false
        if mainAppended { noteAppend(.main) }
        if headAppended { noteAppend(.head) }
        let total = combinedLength
        if m == .reachedHeightLimit || h == .reachedHeightLimit || total >= lengthLimit {
            limitReached = true
            return .reachedHeightLimit
        }
        if mainAppended || headAppended { return .appended(addedPx: max(0, total - before), totalHeightPx: total) }
        switch m {
        case .lostWhileScrollingBack, .mismatchLostOverlap:
            // 越过开始位置往上滚时正向拼接器跟丢是正常的，反向拼接器认得出就继续；两边都对不上才是滚得太快
            if let h, h == .unchanged || h == .scrolledBackward { return h }
            return .mismatchLostOverlap
        default:
            return m
        }
    }

    private static func isAppend(_ r: StepResult) -> Bool {
        if case .appended = r { return true }
        return false
    }

    private func noteAppend(_ side: Side) {
        if appendSides.last != side { appendSides.append(side) }
        if appendSides.count > 256 { appendSides.removeFirst(appendSides.count - 256) }
    }

    /// 结束采样并合成最终长图：反向长图翻正后去掉与开始那一帧重叠的部分，接在正向长图前面
    public func finishAndRender() -> CGImage? {
        lock.lock()
        let axis = main.axis
        let mainBundle = main.finishAndTakeStrips(), headBundle = head.finishAndTakeStrips()
        appendSides.removeAll()
        lock.unlock()

        guard var mb = mainBundle else { return nil }
        guard var hb = headBundle, !hb.initialOnly, hb.width == mb.width, hb.frameHeight == mb.frameHeight else {
            if mb.initialOnly, let first = mb.strips.first {
                return axis == .horizontal ? ImageTransform.rotateCounterClockwise90(first) : first
            }
            return ScrollStripCanvas.consumeStrips(&mb.strips, width: mb.width, height: mb.height, axis: axis)
        }
        // 开始那一帧在两边都有：正向长图从第 t 行起、翻正后的反向长图到开始帧第 t 行止。
        // t 不小于两边认出的固定顶栏（反向拼接器里它是固定底栏），顶栏只留反向长图最上面那一份
        let h = mb.frameHeight
        let t = min(h - 1, max(hb.lockedBottom, mb.lockedTop))
        let headKeep = hb.height - h + t, mainKeep = mb.height - t
        Self.dropLeadingRows(&hb.strips, rows: h - t, width: hb.width)
        Self.dropLeadingRows(&mb.strips, rows: t, width: mb.width)
        var pieces: [(image: CGImage, flipped: Bool)] = hb.strips.reversed().map { ($0, true) } + mb.strips.map { ($0, false) }
        hb.strips.removeAll(); mb.strips.removeAll()
        return Self.consumePieces(&pieces, width: mb.width, height: headKeep + mainKeep, axis: axis)
    }

    private static func dropLeadingRows(_ strips: inout [CGImage], rows: Int, width: Int) {
        var remaining = rows
        while remaining > 0, let first = strips.first {
            if first.height <= remaining {
                strips.removeFirst(); remaining -= first.height
            } else {
                if let cropped = first.cropping(to: CGRect(x: 0, y: remaining, width: width, height: first.height - remaining)) {
                    strips[0] = cropped
                } else {
                    strips.removeFirst()
                }
                remaining = 0
            }
        }
    }

    /// 按从上到下的顺序把条带画进最终画布（自底向上取出，画完即释放）；翻转的条带上下颠倒着画
    private static func consumePieces(_ pieces: inout [(image: CGImage, flipped: Bool)], width: Int, height: Int,
                                      axis: ScrollStitchAxis) -> CGImage? {
        guard !pieces.isEmpty, width > 0, height > 0 else { return nil }
        let horizontal = axis == .horizontal
        let space = pieces.first?.image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: horizontal ? height : width, height: horizontal ? width : height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        if horizontal { ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)) }
        var bottom = 0
        while let piece = pieces.popLast() {
            let ph = piece.image.height
            if piece.flipped {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(bottom + ph)); ctx.scaleBy(x: 1, y: -1)
                ctx.draw(piece.image, in: CGRect(x: 0, y: 0, width: width, height: ph))
                ctx.restoreGState()
            } else {
                ctx.draw(piece.image, in: CGRect(x: 0, y: bottom, width: width, height: ph))
            }
            bottom += ph
        }
        return ctx.makeImage()
    }

    /// 实时预览：长图按 `crossPx` 宽度缩放（垂直于拼接方向），沿拼接方向只取 `longPx` 能放下的一段，
    /// 让当前画面处在这段中间；长图放得下时整张显示
    public func renderPreview(crossPx: Int, longPx: Int) -> ScrollStitchPreview? {
        lock.lock(); defer { lock.unlock() }
        guard crossPx > 8, longPx > 8, let ml = main.previewLayout() else { return nil }
        let width = ml.width, h = ml.frameHeight
        let hl = head.previewLayout().flatMap { !$0.isEmpty && $0.width == width && $0.frameHeight == h ? $0 : nil }
        let prepend = hl.map { $0.height - h } ?? 0
        let t = hl.map { min(h - 1, max($0.lockedBottom, ml.lockedTop)) } ?? 0
        let total = prepend + ml.height

        // 当前画面：正向拼接器认得出就用它，否则用反向拼接器的位置（翻正后换算）
        var viewStart: Int?
        if let top = ml.viewTop { viewStart = top + prepend } else if let hl, let top = hl.viewTop { viewStart = prepend - top }
        viewStart = viewStart.map { min(max(0, $0), max(0, total - h)) }

        let scale = CGFloat(crossPx) / CGFloat(max(1, width))
        let windowLen = max(1, Int(CGFloat(longPx) / scale))
        var start = 0
        if total > windowLen {
            start = viewStart.map { $0 + h / 2 - windowLen / 2 } ?? lastWindowStart
            start = min(max(0, start), total - windowLen)
        }
        lastWindowStart = start
        let shown = min(windowLen, total)
        let outH = max(1, Int((CGFloat(shown) * scale).rounded()))
        let space = ml.slices.first?.tex.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: crossPx, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium

        // 合并坐标（从长图顶部往下）里的一段，换成画布矩形（左下角原点）
        func rect(top: Int, length: Int) -> CGRect {
            CGRect(x: 0, y: CGFloat(start + shown - top - length) * scale, width: CGFloat(crossPx), height: CGFloat(length) * scale)
        }
        func draw(_ tex: CGImage, top: Int, length: Int, flipped: Bool) {
            guard top + length > start, top < start + shown else { return }
            let r = rect(top: top, length: length)
            if flipped {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
                ctx.draw(tex, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
                ctx.restoreGState()
            } else {
                ctx.draw(tex, in: r)
            }
        }
        // 正向部分从 prepend 开始；有反向内容时它的前 t 行（固定顶栏）由翻正后的反向长图提供
        ctx.saveGState()
        if hl != nil { ctx.clip(to: rect(top: prepend + t, length: total - prepend - t)) }
        var cursor = prepend
        for s in ml.slices { draw(s.tex, top: cursor, length: s.height, flipped: false); cursor += s.height }
        ctx.restoreGState()
        if let hl {
            ctx.saveGState()
            ctx.clip(to: rect(top: 0, length: prepend + t))
            // 反向长图第 c 行起的条带，翻正后位于 Hh - c - 条带高 处
            var c = 0
            for s in hl.slices { draw(s.tex, top: hl.height - c - s.height, length: s.height, flipped: true); c += s.height }
            ctx.restoreGState()
        }
        guard let rendered = ctx.makeImage() else { return nil }
        let image = main.axis == .horizontal ? (ImageTransform.rotateCounterClockwise90(rendered) ?? rendered) : rendered
        return ScrollStitchPreview(image: image, axis: main.axis, scale: scale, totalLengthPx: total, windowStartPx: start,
                                   windowLengthPx: shown, viewStartPx: viewStart, viewLengthPx: h)
    }
}
