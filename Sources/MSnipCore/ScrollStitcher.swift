import CoreGraphics
import Foundation

/// 滚动长截图拼接方向（纵向向下 / 横向向右）
public enum ScrollStitchAxis: String, CaseIterable, Codable, Sendable {
    case vertical
    case horizontal
}

/// 纯原生滚动长截图拼接状态机（零外部依赖）：
/// - 「洁净中缝提交 + 动态尾段替换」消除悬浮按钮（如 `↓` 置底键）与固定底栏反复重影；
/// - 「关键帧步长 + 橡皮筋回弹撤消」杜绝高帧率微切片漂移与触控板触底多余空白；
/// - 停滚后严格检验上区纹丝不动再静默刷新尾段，既吸收淡出图标又不误吞稀疏页微滚动。
public final class ScrollStitcher: @unchecked Sendable {
    public enum StepResult: Equatable, Sendable {
        case initialized(widthPx: Int, heightPx: Int)
        case unchanged
        case scrolledBackward
        case appended(addedPx: Int, totalHeightPx: Int)
        case mismatchLostOverlap
        /// 往回滚到了开始截图的位置之前，跟丢的帧不会接到末尾；滚回已截范围后自动继续
        case lostWhileScrollingBack
        case reachedHeightLimit
    }

    public static let defaultMaxHeightPx = 24_000
    public let maxHeightPx: Int
    public private(set) var axis: ScrollStitchAxis
    /// 反向拼接：每帧先上下翻转再拼，往上滚在它看来就是往下滚（双向长截图里负责开始位置之上的内容）
    let reversed: Bool
    public private(set) var widthPx: Int = 0
    public private(set) var frameHeightPx: Int = 0
    public private(set) var lockedTopFixed: Int = 0
    public private(set) var lockedBottomFixed: Int = 0

    private let lock = NSLock()
    private var firstFrame: CGImage?
    private var firstFramePreview: CGImage?
    private var anchorDigest: ScrollFrameDigest?
    private var pendingDigest: ScrollFrameDigest?
    private var pendingDy: Int = 0
    private var canReboundPendingTail = false
    private var resyncDigest: ScrollFrameDigest?
    private var seamY: Int = 0
    private var canvas = ScrollStripCanvas()
    private var undoStack: [ScrollUndoSnapshot] = []
    private let maxOutputPixels: Int
    private let undoByteBudget: Int
    private var exportFinished = false
    /// 视口在长图中的位置跟踪。回看与对齐都只认预测位置附近的结果：一帧之内不可能跳过几千像素，
    /// 重复的列表、表格和终端输出因此不会被误认成回看或末端的新内容
    private struct ViewTrack {
        /// 上一帧视口顶边在长图中的位置；跟丢后是按相邻帧位移推算的值，nil 为未知
        var top: Int?
        var step = 0
        /// 最近一次视口移动的方向（1 向下，-1 向上，0 未知）
        var moveSign = 0
        var lost = false
        /// 跟丢前最后认出的位置与移动方向：往上滚跟丢时（方向未知，如刚撤回，不算），不能把后面的帧直接接到末尾
        var lostAt: Int?
        var lostSign = 0
        /// 跟丢后相邻帧之间对得上的位移之和；中间有一帧对不上，这个和就不可信（nil）
        var lostTravel: Int? = 0
        /// 回看认出的位置离预测超过一屏时，跳之前的位置与方向。下一帧接不上就当这一跳不成立（多半是重复内容）
        var jumpedFrom: (top: Int?, sign: Int)?
        /// 跟丢前一帧的位移，用来估计跟丢那一下滚了多远
        var lostStep = 0
    }
    private var view = ViewTrack()

    public var totalHeightPx: Int { lock.lock(); defer { lock.unlock() }; return totalHeightPxUnlocked }
    private var totalHeightPxUnlocked: Int { canvas.isEmpty ? frameHeightPx : canvas.totalHeightPx }
    // 对已提交条带和最终 4 字节/像素位图按同一像素预算限长，首帧始终完整保留。
    private var lengthLimit: Int { max(frameHeightPx, min(maxHeightPx, maxOutputPixels / max(1, widthPx))) }
    public var outputSizePx: (width: Int, height: Int) {
        lock.lock(); defer { lock.unlock() }
        return axis == .horizontal ? (totalHeightPxUnlocked, widthPx) : (widthPx, totalHeightPxUnlocked)
    }
    public var hasScrolled: Bool { lock.lock(); defer { lock.unlock() }; return !canvas.isEmpty }
    /// 当前画面顶边在长图里的位置（拼接坐标）；跟丢时为 nil。第二项：跟丢前在往回滚（越过开始位置时就是这样）
    var viewTracking: (top: Int?, lostGoingBack: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (view.lost ? nil : view.top, view.lost && view.lostSign < 0)
    }
    public var canUndoAppend: Bool { lock.lock(); defer { lock.unlock() }; return !undoStack.isEmpty || pendingDy > 0 }

    public init(maxHeightPx: Int = ScrollStitcher.defaultMaxHeightPx, axis: ScrollStitchAxis = .vertical,
                undoByteBudget: Int = 64 * 1024 * 1024, maxOutputPixels: Int = 64 * 1024 * 1024, reversed: Bool = false) {
        self.reversed = reversed
        self.maxOutputPixels = max(1, maxOutputPixels)
        self.maxHeightPx = max(1200, maxHeightPx)
        self.axis = axis
        self.undoByteBudget = max(0, undoByteBudget)
    }

    public func reset(axis newAxis: ScrollStitchAxis) {
        lock.lock(); defer { lock.unlock() }
        exportFinished = false
        axis = newAxis
        widthPx = 0; frameHeightPx = 0; lockedTopFixed = 0; lockedBottomFixed = 0; seamY = 0
        firstFrame = nil; firstFramePreview = nil; anchorDigest = nil; pendingDigest = nil; pendingDy = 0; resyncDigest = nil
        canReboundPendingTail = false
        view = ViewTrack()
        canvas.removeAll(); undoStack.removeAll()
    }

    @discardableResult
    public func undoLastAppend() -> Bool {
        lock.lock(); defer { lock.unlock() }
        // 撤回后末端退回，用户的视口位置不再可知，交给全局回看重新定位
        view = ViewTrack()
        if pendingDy > 0, let anchor = anchorDigest {
            pendingDy = 0; pendingDigest = nil; resyncDigest = nil
            if canvas.strips.count <= 1 && undoStack.isEmpty { canvas.removeAll(); seamY = 0 }
            else { canvas.updateLiveTail(from: anchor.image, topY: seamY, width: widthPx, frameHeight: frameHeightPx) }
            return true
        }
        guard let snap = undoStack.popLast() else { return false }
        canvas.restore(snap)
        seamY = snap.seamY; lockedTopFixed = snap.lockedTopFixed; lockedBottomFixed = snap.lockedBottomFixed
        anchorDigest = ScrollFrameDigest(image: snap.anchorImage, sampler: PixelSampler(cgImage: snap.anchorImage), rows: snap.rows)
        pendingDy = 0; pendingDigest = nil; resyncDigest = nil
        return true
    }

    @discardableResult
    public func trimTail(pixels: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let ok = canvas.trimTail(pixels: pixels, width: widthPx, frameHeight: frameHeightPx, lockedBottomFixed: lockedBottomFixed)
        if ok { pendingDy = 0; pendingDigest = nil; undoStack.removeAll(); view = ViewTrack() }
        return ok
    }

    public func ingest(frame rawFrame: CGImage) -> StepResult {
        lock.lock(); defer { lock.unlock() }
        guard !exportFinished else { return .unchanged }
        var frame = rawFrame
        if axis == .horizontal {
            guard let rotated = ImageTransform.rotateClockwise90(rawFrame) else { return .unchanged }
            frame = rotated
        }
        if reversed {
            guard let flipped = Self.flippedVertically(frame) else { return .unchanged }
            frame = flipped
        }
        let w = frame.width, h = frame.height
        guard w >= 24, h >= 32 else { return .unchanged }

        if anchorDigest == nil || (canvas.isEmpty && (w != widthPx || h != frameHeightPx)) {
            widthPx = w; frameHeightPx = h
            let detached = ScrollFrameDigest.build(for: frame, detach: true)
            firstFrame = detached.image; firstFramePreview = nil; anchorDigest = detached
            pendingDigest = nil; pendingDy = 0; resyncDigest = nil
            view = ViewTrack(top: 0, moveSign: 1)  // 长截图从开头往下滚
            let sz = axis == .horizontal ? (totalHeightPxUnlocked, widthPx) : (widthPx, totalHeightPxUnlocked)
            return .initialized(widthPx: sz.0, heightPx: sz.1)
        }
        guard let anchor = anchorDigest, w == widthPx, h == frameHeightPx else { return .unchanged }
        if totalHeightPxUnlocked >= lengthLimit { return .reachedHeightLimit }

        let digest = ScrollFrameDigest.build(for: frame, detach: false)
        let latest = pendingDigest ?? anchor
        let frontierOffset = totalHeightPxUnlocked - h
        var exactSame = true
        for y in 0..<h where latest.rows[y].fullDiff(to: digest.rows[y]) > 2 { exactSame = false; break }
        if exactSame {
            resyncDigest = nil
            // 行特征不看右缘，滚动条淡出前后的两帧会被当成完全相同；把尾段换成淡出后的干净帧
            if !canvas.isEmpty, ScrollFrameDigest.scrollerZoneDiffers(latest, digest) { refreshSettledTail(from: frame, digest: digest) }
            noteView(frontierOffset)
            return .unchanged
        }

        let anchorTop = frontierOffset - pendingDy
        let predicted = view.top.map { $0 + view.step }
        // 一帧之内视口移动有限：落点离预测位置超过一屏（再加一帧步长）的对齐只是内容碰巧相似，如终端里重复的输出、
        // 大片留白和同色代码块。跟丢后走了多远未知，只排除跟丢前移动方向反面、离跟丢处超过一屏的落点：
        // 越过开始截图的位置往上滚时，视口与末端的锚点也会这样「对上」；回到已截范围内会先由回看认出位置
        func plausible(_ top: Int) -> Bool {
            if view.lost {
                guard let lostAt = view.lostAt, view.lostSign != 0 else { return true }
                return (top - lostAt) * view.lostSign >= -h
            }
            guard let predicted else { return true }
            return abs(top - predicted) <= h + abs(view.step)
        }
        // 与锚点的局部位移只算一次，回看判断、尾段刷新与正向拼接共用
        var cachedMatch: ScrollOverlapVerifier.MatchResult??
        func localMatch() -> ScrollOverlapVerifier.MatchResult? {
            if let cached = cachedMatch { return cached }
            var m = ScrollOverlapVerifier.matchDisplacement(
                anchor: anchor, curr: digest, width: w, height: h, lockedTop: lockedTopFixed, lockedBottom: lockedBottomFixed
            )
            if let found = m, !plausible(anchorTop + found.dy) { m = nil }
            cachedMatch = .some(m)
            return m
        }
        func bridgeMatch(from pending: ScrollFrameDigest) -> ScrollOverlapVerifier.MatchResult? {
            guard let m = ScrollOverlapVerifier.matchDisplacement(
                anchor: pending, curr: digest, width: w, height: h, lockedTop: lockedTopFixed, lockedBottom: lockedBottomFixed
            ), plausible(frontierOffset + m.dy) else { return nil }
            return m
        }
        // 正在末端附近，或回看位置离预测位置偏远时，与局部位移比较：重复的列表和表格里，往下滚出的新内容
        // 也能在很早的已截正文里找到一模一样的一屏。局部位移须逐像素吻合且离预测位置更近才算数，
        // 一下跳回很远时附近的局部位移往往只是勉强对上
        func localMatchIsNearer(than past: Int) -> Bool {
            guard let predicted, predicted >= frontierOffset - 8 || abs(past - predicted) > 32,
                  let m = localMatch(), m.exactError <= 1.5 else { return false }
            return abs(anchorTop + m.dy - predicted) < abs(past - predicted)
        }
        // 回看核对时排除与最新帧逐行相同的上下边缘：开头是大片留白的页面，第一次滚动时认不出固定栏，
        // 锁定值为 0，帧里的工具栏和底栏会让整屏核对永远对不上已截正文
        let edges = ScrollFrameDigest.refineStaticMargins(
            ScrollFrameDigest.detectStaticMargins(a: latest.rows, b: digest.rows, height: h), a: latest, b: digest, height: h
        )
        let revisitTop = max(lockedTopFixed, edges.matchTop), revisitBottom = max(lockedBottomFixed, edges.matchBottom)
        // 重复表格和聊天气泡有时也能与末端局部对齐。整屏匹配已截正文时，以已知位置为准；
        // 一帧之内视口移动有限，只在预测位置附近找，避免整屏相同的远处内容被误认成回看
        if let past = canvas.revisitIndex.previousOffset(
            of: digest, frontier: latest, frontierOffset: frontierOffset, fixedTop: revisitTop, fixedBottom: revisitBottom,
            near: predicted, maxDistance: max(2 * h, 2400)
        ), !localMatchIsNearer(than: past) {
            resyncDigest = nil
            rollbackRubberBandIfBlank(matchDy: pendingDy + past - frontierOffset, frame: frame, digest: digest)
            noteRevisit(past, plausible: view.lost || plausible(past))
            return .scrolledBackward
        }
        // 上半屏静止的可能只是固定栏：局部位移也确认画面没动，才当作图标或滚动条淡出刷新尾段
        if !canvas.isEmpty, ScrollOverlapVerifier.isSettledTailRefresh(a: latest, b: digest, workTop: lockedTopFixed, seamY: seamY, height: h),
           localMatch().map({ $0.dy == pendingDy }) ?? true {
            resyncDigest = nil
            refreshSettledTail(from: frame, digest: digest)
            noteView(frontierOffset)
            return .unchanged
        }

        if let match = localMatch() {
            resyncDigest = nil
            if match.dy == pendingDy {
                if !canvas.isEmpty { refreshSettledTail(from: frame, digest: digest) }
                noteView(frontierOffset)
                return .unchanged
            }
            if match.dy < pendingDy {
                rollbackRubberBandIfBlank(matchDy: match.dy, frame: frame, digest: digest)
                noteView(anchorTop + match.dy)
                return .scrolledBackward
            }
            // 跟锚点只是勉强对上时，再跟最近的待定帧比一次，取更准的那个：
            // 快速甩动时与锚点的重叠区可能只剩一小段空白，而与待定帧还有大半屏可比
            if pendingDy > 0, match.exactError > 0.5 || match.score > 3, let pending = pendingDigest,
               let bridge = bridgeMatch(from: pending), bridge.dy > 0, bridge.isMoreAccurate(than: match) {
                commitPendingAsKeyframe()
                let result = processForwardMatch(frame: frame, digest: digest, dy: bridge.dy, margins: bridge.margins)
                noteView(totalHeightPxUnlocked - h)
                return result
            }
            let result = processForwardMatch(frame: frame, digest: digest, dy: match.dy, margins: match.margins)
            noteView(totalHeightPxUnlocked - h)
            return result
        }
        if let pending = pendingDigest, pendingDy > 0, let bridge = bridgeMatch(from: pending) {
            resyncDigest = nil
            if pendingDy + bridge.dy < 0 { canReboundPendingTail = false }
            if bridge.dy <= 0 { noteView(frontierOffset + bridge.dy); return bridge.dy == 0 ? .unchanged : .scrolledBackward }
            commitPendingAsKeyframe()
            let result = processForwardMatch(frame: frame, digest: digest, dy: bridge.dy, margins: bridge.margins)
            noteView(totalHeightPxUnlocked - h)
            return result
        }
        // 跟丢后按相邻两帧的位移继续推算视口位置；刚跟丢时沿用预测位置，相邻两帧也对不上时位置未知
        var lostEstimate = predicted
        if let resync = resyncDigest {
            var sameAsResync = 0
            for y in 0..<h where resync.rows[y].fullDiff(to: digest.rows[y]) <= 4 { sameAsResync += 1 }
            if sameAsResync * 100 >= h * 97 { return .unchanged }
            if let rec = ScrollOverlapVerifier.matchDisplacement(
                anchor: resync, curr: digest, width: w, height: h, lockedTop: lockedTopFixed, lockedBottom: lockedBottomFixed
            ) {
                if rec.dy == 0 { return .unchanged }
                lostEstimate = nil
                if let top = view.top { lostEstimate = top + rec.dy }
                if let travel = view.lostTravel { view.lostTravel = travel + rec.dy }
                // 跟丢前在往上滚（如越过了开始截图的位置）时，跟丢的帧在已截内容上方，不能当成新内容接到末尾；
                // 等视口回到已截范围内，由回看重新认出位置。逐帧都对得上、推算已越过末端半屏时（跟丢处是误认的），仍可接上
                var pastFrontier = false
                if let at = view.lostAt, let travel = view.lostTravel { pastFrontier = at + travel > frontierOffset + h / 2 }
                if rec.dy >= 24, view.lostSign >= 0 || pastFrontier {
                    resyncDigest = nil
                    // 跟丢那一帧和最新帧之间只隔着一片空白时，位移只能落在「重叠部分两边都没有文字」的范围里，
                    // 按惯性估一个最接近的接上；找不到才当作一下滚过了整屏、首尾直接相接（空白会被拉长）
                    let travelBefore = view.lostTravel.map { $0 - rec.dy }
                    let result: StepResult
                    if let travelBefore, let jump = inferredBlankJump(
                        from: latest, to: resync, estimate: estimatedLostStep(after: rec.dy) + travelBefore
                    ) {
                        result = applyInferredJump(base: resync, jump: jump, currFrame: frame, currDigest: digest,
                                                   currDy: rec.dy, margins: rec.margins)
                    } else {
                        result = applySelfResync(resyncBase: resync, currFrame: frame, currDigest: digest, dy: rec.dy)
                    }
                    noteView(totalHeightPxUnlocked - h)
                    // 刚接回时上一帧位置未知，速度却已量到：留给下一次跟丢时估计位移
                    view.step = max(-h, min(h, rec.dy)); view.moveSign = 1
                    return result
                }
            } else {
                lostEstimate = nil; view.lostTravel = nil
            }
        }
        // 局部位移和附近的回看都对不上时，可能是一下跳回了很远（如按 Home 键回到开头），在全部已截正文里再找一遍
        if predicted != nil, let past = canvas.revisitIndex.previousOffset(
            of: digest, frontier: latest, frontierOffset: frontierOffset, fixedTop: revisitTop, fixedBottom: revisitBottom,
            near: nil, maxDistance: .max
        ) {
            resyncDigest = nil
            rollbackRubberBandIfBlank(matchDy: pendingDy + past - frontierOffset, frame: frame, digest: digest)
            noteRevisit(past, plausible: view.lost || plausible(past))
            return .scrolledBackward
        }
        resyncDigest = ScrollFrameDigest.build(for: frame, detach: true)
        if !view.lost {
            let from = view.jumpedFrom ?? (view.top, view.moveSign)
            view.lost = true; view.lostAt = from.top; view.lostSign = from.sign; view.lostTravel = 0; view.lostStep = view.step
            if view.jumpedFrom != nil { lostEstimate = from.top }
        }
        view.top = lostEstimate; view.step = 0; view.jumpedFrom = nil
        return view.lostSign < 0 ? .lostWhileScrollingBack : .mismatchLostOverlap
    }

    /// 回看认出位置。一帧跳出一屏以外（如按 Home 键）先照认，记下跳之前的状态，下一帧接不上再作废
    private func noteRevisit(_ past: Int, plausible: Bool) {
        let from = (view.top, view.moveSign)
        noteView(past)
        if !plausible { view.jumpedFrom = from; view.step = 0 }
    }

    /// 记下本帧视口顶边在长图中的位置，并按与上一帧的差估计下一帧大致落点
    private func noteView(_ top: Int) {
        if let previous = view.top, !view.lost {
            view.step = max(-frameHeightPx, min(frameHeightPx, top - previous))
            if top != previous { view.moveSign = top > previous ? 1 : -1 }
        } else {
            view.step = 0
        }
        view.top = top; view.lost = false; view.lostAt = nil; view.lostSign = 0; view.jumpedFrom = nil
    }

    private func refreshSettledTail(from frame: CGImage, digest: ScrollFrameDigest) {
        canvas.updateLiveTail(from: frame, topY: max(lockedTopFixed, seamY - pendingDy), width: widthPx, frameHeight: frameHeightPx)
        if let det = digest.detachedCopy() {
            if pendingDigest != nil { pendingDigest = det } else { anchorDigest = det }
        }
    }

    /// 检测并撤消 macOS 触控板触底橡皮筋回弹：仅当多拉出的底段确为纯空白且随即自动弹回时回退 `pendingDy`
    private func rollbackRubberBandIfBlank(matchDy: Int, frame: CGImage, digest: ScrollFrameDigest) {
        // 已经回到旧关键帧之前，随后再接近末端属于回看，不能把正文里的留白当成触底回弹。
        if matchDy < 0 { canReboundPendingTail = false; return }
        guard canReboundPendingTail, let pending = pendingDigest else { return }
        let rebound = pendingDy - matchDy
        guard ScrollFrameDigest.isBlankRubberBand(rows: pending.rows, workBottom: frameHeightPx - lockedBottomFixed, depth: rebound) else { return }
        pendingDy = matchDy
        pendingDigest = matchDy > 0 ? digest.detachedCopy() : nil
        canvas.updateLiveTail(from: frame, topY: max(lockedTopFixed, seamY - matchDy), width: widthPx, frameHeight: frameHeightPx)
    }

    private func processForwardMatch(
        frame: CGImage, digest: ScrollFrameDigest, dy: Int,
        margins: (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int)
    ) -> StepResult {
        guard let anchor = anchorDigest else { return .unchanged }
        let w = widthPx, h = frameHeightPx
        let previousHeight = totalHeightPxUnlocked
        let delta = dy - pendingDy
        guard delta > 0 else { return .unchanged }
        canReboundPendingTail = true

        let isFirstScroll = canvas.isEmpty
        if isFirstScroll {
            lockedTopFixed = margins.stickyTop; lockedBottomFixed = margins.stickyBottom
            seamY = ScrollFrameDigest.pickCleanSeamY(
                anchor: anchor.rows, curr: digest.rows, dy: dy,
                workTop: lockedTopFixed, workBottom: h - lockedBottomFixed
            )
            canvas.appendBodyStrip(from: anchor, y: 0, height: seamY, width: w, alternate: digest, alternateShift: -dy,
                                   alternateBody: lockedTopFixed..<(h - lockedBottomFixed))
        } else if margins.matchTop < lockedTopFixed {
            lockedTopFixed = min(lockedTopFixed, margins.stickyTop)
        }

        let workBottom = h - lockedBottomFixed
        let workH = max(32, workBottom - lockedTopFixed)
        // 有浮层滚动条时步长要超过滑块高度，前后两帧的滑块才不会盖住同一批正文行
        let minCommitDy = max(24, min(workH * 22 / 100, 160), min(canvas.scrollerThumbHeight + 8, workH / 2))

        // 若此前已挂起真实正文、而本次新增恰好是纯空白橡皮筋拉出且跨过步长，先固化真实正文，将空白留在 pending 等待回弹
        if dy >= minCommitDy, pendingDy > 0,
           ScrollFrameDigest.isBlankRubberBand(rows: digest.rows, workBottom: workBottom, depth: delta),
           delta <= max(1, seamY - lockedTopFixed) {
            commitPendingAsKeyframe()
            pendingDy = delta; pendingDigest = digest.detachedCopy()
            canvas.updateLiveTail(from: frame, topY: seamY - pendingDy, width: w, frameHeight: h)
            return finishAppend(previousHeight: previousHeight)
        }

        if dy < minCommitDy && dy <= max(1, seamY - lockedTopFixed) {
            pendingDy = dy; pendingDigest = digest.detachedCopy()
            canvas.updateLiveTail(from: frame, topY: seamY - pendingDy, width: w, frameHeight: h)
            return finishAppend(previousHeight: previousHeight)
        }

        pushUndoSnapshot(baseIsInitial: isFirstScroll)
        commitInteriorDelta(anchor: anchor, current: digest, dy: dy, currentMatchTop: margins.matchTop)
        if let det = digest.detachedCopy() { anchorDigest = det }
        pendingDy = 0; pendingDigest = nil
        canvas.updateLiveTail(from: frame, topY: seamY, width: w, frameHeight: h)
        return finishAppend(previousHeight: previousHeight)
    }

    private func commitPendingAsKeyframe() {
        guard pendingDy > 0, let anchor = anchorDigest, let pending = pendingDigest else { return }
        pushUndoSnapshot(baseIsInitial: false)
        commitInteriorDelta(anchor: anchor, current: pending, dy: pendingDy, currentMatchTop: lockedTopFixed)
        anchorDigest = pending; pendingDy = 0; pendingDigest = nil
        canvas.updateLiveTail(from: pending.image, topY: seamY, width: widthPx, frameHeight: frameHeightPx)
    }

    private func commitInteriorDelta(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, currentMatchTop: Int) {
        let w = widthPx, workBottom = frameHeightPx - lockedBottomFixed
        // 新正文在两帧里都有：当前帧第 y 行就是锚点第 y + dy 行。条带右缘被滚动条滑块盖住的行改取另一帧
        let body = lockedTopFixed..<workBottom
        let workH = max(32, workBottom - lockedTopFixed)
        let topFloor = max(lockedTopFixed, min(seamY - 24, currentMatchTop))
        let topPad = (workH >= 220) ? min(48, workH / 12) : 0
        let safeTop = max(topFloor, min(seamY - 8, min(topFloor + topPad, workBottom - dy)))

        if seamY - dy >= safeTop {
            canvas.appendBodyStrip(from: current, y: seamY - dy, height: dy, width: w, alternate: anchor, alternateShift: dy, alternateBody: body)
        } else {
            let currSpan = max(0, seamY - safeTop), anchorSpan = dy - currSpan
            if anchorSpan > 0 {
                canvas.appendBodyStrip(from: anchor, y: seamY, height: min(anchorSpan, max(0, workBottom - seamY)), width: w,
                                       alternate: current, alternateShift: -dy, alternateBody: body)
            }
            if currSpan > 0 {
                canvas.appendBodyStrip(from: current, y: safeTop, height: currSpan, width: w, alternate: anchor, alternateShift: dy, alternateBody: body)
            }
        }
    }

    /// 跟丢那一下的位移估计：前后都在滚时取前后两帧位移的几何平均；跟丢那一帧才开始甩动时，
    /// 惯性逐帧减速，按下一帧位移的约 1.2 倍倒推
    private func estimatedLostStep(after post: Int) -> Int {
        let prior = view.lostStep
        if prior > 0, prior * 2 >= post { return Int((Double(prior) * Double(post)).squareRoot().rounded()) }
        return Int((Double(post) * 1.2).rounded())
    }

    /// 两帧重叠部分一片空白时对不上，但位移并非任意：只能是让重叠部分在两边都没有文字和边缘的值。
    /// 在这些值里取离估计最近的一个；一个也没有（真的跳过了一整屏，或重叠处有对不上的内容）时返回 nil
    private func inferredBlankJump(from latest: ScrollFrameDigest, to lost: ScrollFrameDigest, estimate: Int) -> Int? {
        let top = lockedTopFixed, bottom = frameHeightPx - lockedBottomFixed, workH = bottom - top
        guard workH >= 32, estimate > 0 else { return nil }
        let maxDy = workH - max(20, workH * 12 / 100)
        // 估计已超出能重叠的范围时，多半真的一下滚过了整屏，中间内容没截到，照旧首尾相接
        guard maxDy >= 1, estimate <= maxDy else { return nil }
        var best: Int?
        for dy in 1...maxDy {
            var blank = true
            for y in top..<(bottom - dy) where latest.rows[y + dy].grad >= 3 || lost.rows[y].grad >= 3 { blank = false; break }
            if blank, best.map({ abs(dy - estimate) < abs($0 - estimate) }) ?? true { best = dy }
        }
        guard let found = best, abs(found - estimate) <= max(16, estimate / 4) else { return nil }
        return found
    }

    /// 按推算的位移先接上跟丢的那一帧，再按实测位移接上当前帧
    private func applyInferredJump(base: ScrollFrameDigest, jump: Int, currFrame: CGImage, currDigest: ScrollFrameDigest,
                                   currDy: Int, margins: (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int)) -> StepResult {
        let previousHeight = totalHeightPxUnlocked
        if pendingDy > 0 { commitPendingAsKeyframe() }
        let locked = (matchTop: lockedTopFixed, matchBottom: lockedBottomFixed, stickyTop: lockedTopFixed, stickyBottom: lockedBottomFixed)
        if processForwardMatch(frame: base.image, digest: base, dy: jump, margins: locked) == .reachedHeightLimit { return .reachedHeightLimit }
        _ = processForwardMatch(frame: currFrame, digest: currDigest, dy: pendingDy + currDy, margins: margins)
        return finishAppend(previousHeight: previousHeight)
    }

    private func applySelfResync(resyncBase: ScrollFrameDigest, currFrame: CGImage, currDigest: ScrollFrameDigest, dy: Int) -> StepResult {
        if pendingDy > 0 { commitPendingAsKeyframe() }
        guard let oldAnchor = anchorDigest else { return .unchanged }
        let w = widthPx, h = frameHeightPx, workBottom = h - lockedBottomFixed
        let previousHeight = totalHeightPxUnlocked, isFirst = canvas.isEmpty
        if isFirst {
            seamY = max(lockedTopFixed + 16, lockedTopFixed + (workBottom - lockedTopFixed) * 43 / 100)
            canvas.appendBodyStrip(from: oldAnchor, y: 0, height: seamY, width: w)
        }
        pushUndoSnapshot(baseIsInitial: isFirst)
        canvas.appendBodyStrip(from: oldAnchor, y: seamY, height: workBottom - seamY, width: w)
        canvas.appendBodyStrip(from: resyncBase, y: lockedTopFixed, height: seamY - lockedTopFixed, width: w)
        commitInteriorDelta(anchor: resyncBase, current: currDigest, dy: dy, currentMatchTop: lockedTopFixed)
        if let det = currDigest.detachedCopy() { anchorDigest = det }
        canvas.updateLiveTail(from: currFrame, topY: seamY, width: w, frameHeight: h)
        return finishAppend(previousHeight: previousHeight)
    }

    private func finishAppend(previousHeight: Int) -> StepResult {
        let height = totalHeightPxUnlocked, limit = lengthLimit
        // 必须先按匹配到的真实位移拼接，再从正文末端裁掉超出的行，否则中缝会跳过内容。
        if height > limit {
            _ = canvas.trimTail(pixels: height - limit, width: widthPx, frameHeight: frameHeightPx, lockedBottomFixed: lockedBottomFixed)
        }
        return height >= limit ? .reachedHeightLimit : .appended(addedPx: max(0, height - previousHeight), totalHeightPx: height)
    }

    private func pushUndoSnapshot(baseIsInitial: Bool) {
        guard let anchor = anchorDigest else { return }
        let snapshotBytes = anchor.image.bytesPerRow * anchor.image.height + anchor.rows.count * MemoryLayout<ScrollRowSig>.stride
        // 同一会话的锚点尺寸固定。大选区仍保留最近一次撤回，小选区最多保留 12 次。
        let capacity = max(1, min(12, undoByteBudget / max(1, snapshotBytes)))
        if undoStack.count >= capacity { undoStack.removeFirst(undoStack.count - capacity + 1) }
        undoStack.append(ScrollUndoSnapshot(
            stripCount: baseIsInitial ? 0 : canvas.strips.count, bodyHeightPx: baseIsInitial ? 0 : canvas.bodyHeightPx,
            seamY: baseIsInitial ? 0 : seamY, lockedTopFixed: baseIsInitial ? 0 : lockedTopFixed,
            lockedBottomFixed: baseIsInitial ? 0 : lockedBottomFixed, anchorImage: anchor.image, rows: anchor.rows
        ))
    }

    /// 结束采样后消费最终图像。先释放撤回、预览和匹配状态，再在锁外合成；迟到帧直接忽略。
    public func finishAndRender() -> CGImage? {
        lock.lock()
        guard !exportFinished else { lock.unlock(); return nil }
        exportFinished = true
        let direction = axis, width = widthPx, height = totalHeightPxUnlocked
        let initial = canvas.isEmpty ? firstFrame : nil
        var strips: [CGImage] = []
        swap(&strips, &canvas.strips)
        if let tail = canvas.liveTailStrip { strips.append(tail) }
        canvas.removeAll(); undoStack.removeAll()
        firstFrame = nil; anchorDigest = nil; pendingDigest = nil; resyncDigest = nil; pendingDy = 0
        widthPx = 0; frameHeightPx = 0
        lock.unlock()

        if let initial { return direction == .horizontal ? ImageTransform.rotateCounterClockwise90(initial) : initial }
        return ScrollStripCanvas.consumeStrips(&strips, width: width, height: height, axis: direction)
    }

    /// 结束采样并按从上到下交出条带（拼接坐标，含尾段；还没滚动时只有首帧），供双向长截图合并
    func finishAndTakeStrips() -> ScrollStripBundle? {
        lock.lock(); defer { lock.unlock() }
        guard !exportFinished, widthPx > 0 else { return nil }
        exportFinished = true
        var strips: [CGImage] = []
        let initialOnly = canvas.isEmpty, height = totalHeightPxUnlocked   // 取走条带前先记下长度
        if initialOnly { if let first = firstFrame { strips = [first] } }
        else { swap(&strips, &canvas.strips); if let tail = canvas.liveTailStrip { strips.append(tail) } }
        let bundle = ScrollStripBundle(strips: strips, width: widthPx, height: height, frameHeight: frameHeightPx,
                                       lockedTop: lockedTopFixed, lockedBottom: lockedBottomFixed, initialOnly: initialOnly)
        canvas.removeAll(); undoStack.removeAll()
        firstFrame = nil; firstFramePreview = nil; anchorDigest = nil; pendingDigest = nil; resyncDigest = nil; pendingDy = 0
        return strips.isEmpty ? nil : bundle
    }

    /// 实时预览用的缩小条带（从上到下，附原图高度）与布局信息
    func previewLayout() -> ScrollPreviewLayout? {
        lock.lock(); defer { lock.unlock() }
        guard widthPx > 0, !exportFinished else { return nil }
        var slices: [(tex: CGImage, height: Int)] = []
        if canvas.isEmpty {
            if firstFramePreview == nil, let first = firstFrame { firstFramePreview = ScrollStripCanvas.makePreviewSlice(first) }
            if let tex = firstFramePreview { slices = [(tex, frameHeightPx)] }
        } else {
            for i in canvas.strips.indices {
                slices.append((canvas.previewStrips.indices.contains(i) ? canvas.previewStrips[i] : canvas.strips[i], canvas.strips[i].height))
            }
            if let tail = canvas.liveTailStrip { slices.append((canvas.previewTailStrip ?? tail, tail.height)) }
        }
        return ScrollPreviewLayout(slices: slices, width: widthPx, height: totalHeightPxUnlocked, frameHeight: frameHeightPx,
                                   lockedTop: lockedTopFixed, lockedBottom: lockedBottomFixed, viewTop: view.lost ? nil : view.top,
                                   isEmpty: canvas.isEmpty)
    }

    static func flippedVertically(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    public func renderFinalImage() -> CGImage? { renderImage(previewMaxSide: nil) }
    public func renderPreviewImage(maxSidePx: Int = 680) -> CGImage? { renderImage(previewMaxSide: maxSidePx) }

    private func renderImage(previewMaxSide: Int?) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        let composed: CGImage?
        if canvas.isEmpty { composed = firstFrame }
        else if let maxSide = previewMaxSide { composed = canvas.composeTailPreview(widthPx: widthPx, maxSidePx: maxSide) }
        else { composed = canvas.compose(widthPx: widthPx, scaleDownToMaxSide: nil, usePreviewSlices: false) }
        guard let img = composed else { return nil }
        return axis == .horizontal ? ImageTransform.rotateCounterClockwise90(img) : img
    }
}
