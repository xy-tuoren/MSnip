import CoreGraphics
import Foundation

// MARK: - 滚动重叠区二次精度校验器

/// 滚动长截图位移搜索与 2D 纹理像素精确验证引擎（抗暗色模式纯背景误配、重复表格干扰及局部悬浮按钮干扰）
enum ScrollOverlapVerifier {
    struct MatchResult {
        let dy: Int
        let margins: (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int)
        /// 纹理像素逐点核对的平均误差（每通道 0–255），0 表示重叠区逐像素吻合
        let exactError: Double
        /// 逐行特征的加权差异，越小越吻合
        let score: Double

        func isMoreAccurate(than other: MatchResult) -> Bool {
            exactError + 0.05 < other.exactError || (abs(exactError - other.exactError) <= 0.05 && score < other.score)
        }
    }

    static func matchDisplacement(
        anchor: ScrollFrameDigest,
        curr: ScrollFrameDigest,
        width w: Int,
        height h: Int,
        lockedTop: Int,
        lockedBottom: Int
    ) -> MatchResult? {
        let margins = ScrollFrameDigest.refineStaticMargins(
            ScrollFrameDigest.detectStaticMargins(a: anchor.rows, b: curr.rows, height: h), a: anchor, b: curr, height: h
        )
        let workTop = min(h * 32 / 100, max(lockedTop, margins.matchTop))
        let workBottom = h - min(h * 32 / 100, max(lockedBottom, margins.matchBottom))
        let workH = workBottom - workTop
        guard workH >= 32 else { return nil }

        let minOverlap = max(20, workH * 12 / 100)
        let maxForwardDy = workH - minOverlap
        let minBackwardDy = -min(workH / 2, 260)
        guard maxForwardDy >= 2 else { return nil }

        let activeBands = ScrollFrameDigest.detectActiveBands(
            a: anchor.rows, b: curr.rows, workTop: workTop, workBottom: workBottom
        )

        // 不内联：粗扫、精扫与核对三处调用各展开一份会多出 1KB 左右，函数调用开销相对逐行循环可以忽略
        @inline(never) func score1D(at dy: Int, rowStep: Int) -> Double {
            let ovS = max(workTop, workTop - dy), ovE = min(workBottom, workBottom - dy)
            if ovE - ovS < minOverlap { return .greatestFiniteMagnitude }
            var wDiff = 0.0, wSum = 0.0, textured = 0, cy = ovS
            while cy < ovE {
                let ra = anchor.rows[cy + dy], rc = curr.rows[cy]
                let d = Double(ra.maskedDiff(to: rc, activeMask: activeBands.mask, activeCount: activeBands.count))
                let isTex = ra.grad >= 3 || rc.grad >= 3
                let wgt = isTex ? 4.0 : 0.18
                if isTex { textured += 1 }
                wDiff += d * wgt
                wSum += wgt
                cy += rowStep
            }
            // 重叠区几乎没有文字和边缘时，任何位移都能对上，不能作为证据；
            // 否则留白多的页面会选中一个空白对空白的随意位移，把同一行文字拼两遍。隔 3 行粗扫时细线只采到一两行，门槛相应放低
            guard wSum > 0, textured >= (rowStep >= 3 ? 2 : 3) else { return .greatestFiniteMagnitude }
            return (wDiff / wSum) * (1.0 + Double(abs(dy)) / Double(workH * 10))
        }

        // 粗扫保留前 5 个候选波谷，避免重复表格分隔线干扰主峰。每个波谷只留一个代表（相距至少 8px）：
        // 留白多的页面上，一个错误的宽波谷能占满全部名额；真实位移为奇数时粗扫差 1px，细字错开得分偏高，会被挤出候选
        var coarse: [(dy: Int, sc: Double)] = []
        var cDy = minBackwardDy
        while cDy <= maxForwardDy {
            let sc = score1D(at: cDy, rowStep: 3)
            if sc < .greatestFiniteMagnitude { coarse.append((cDy, sc)) }
            cDy += 1
        }
        coarse.compactSort { $0.sc < $1.sc }
        var topCands: [(dy: Int, sc: Double)] = []
        for cand in coarse where !topCands.contains(where: { abs($0.dy - cand.dy) < 8 }) {
            topCands.append(cand)
            if topCands.count == 5 { break }
        }

        // 围绕候选峰进行逐像素 1D 精扫，保留前 2 个独立峰交由 2D 纹理验证最终裁决
        var fineCands: [(dy: Int, sc: Double)] = []
        for cand in topCands {
            var localBestDy = cand.dy, localBestSc = Double.greatestFiniteMagnitude
            for dy in max(minBackwardDy, cand.dy - 3)...min(maxForwardDy, cand.dy + 3) {
                let sc = score1D(at: dy, rowStep: 1)
                if sc < localBestSc { localBestSc = sc; localBestDy = dy }
            }
            if localBestSc <= 20.0 && !fineCands.contains(where: { abs($0.dy - localBestDy) <= 2 }) {
                fineCands.append((localBestDy, localBestSc))
            }
        }
        fineCands.compactSort { $0.sc < $1.sc }
        guard !fineCands.isEmpty else { return nil }

        // 2D 纹理像素精校：用 ±1px 亚像素容差做准入核验，再用无模糊精确误差 exactErr（辅以全行 1D 分数破平）锁定 0px 峰值
        var verifiedDy: Int?
        var verifiedExact = Double.greatestFiniteMagnitude
        var verified1D = Double.greatestFiniteMagnitude
        for cand in fineCands.prefix(3) {
            let lo = max(minBackwardDy, cand.dy - 1)
            let hi = min(maxForwardDy, cand.dy + 1)
            for dy in lo...hi {
                if let exactErr = verify2DTextured(
                    anchor: anchor, curr: curr, width: w, height: h,
                    workTop: workTop, workBottom: workBottom, dy: dy, activeMask: activeBands.mask
                ) {
                    let s1d = score1D(at: dy, rowStep: 1)
                    let isBetter = exactErr + 0.05 < verifiedExact
                        || (abs(exactErr - verifiedExact) <= 0.05 && s1d < verified1D)
                    if isBetter {
                        verifiedExact = exactErr
                        verified1D = s1d
                        verifiedDy = dy
                    }
                }
            }
        }
        guard let bestDy = verifiedDy else { return nil }
        return MatchResult(dy: bestDy, margins: margins, exactError: verifiedExact, score: verified1D)
    }

    /// 严格逐行校验上洁净区 `[workTop ..< seamY]` 是否纹丝不动、且仅下尾段发生局部渐隐变化：
    /// - 只要上区存在任何纹理行移动（即便是极稀疏页面上仅 2 行文字微滚 4px），立即返回 false，绝不误吞滚动；
    /// - 仅当上区静止且下区有局部变化（如 ChatGPT `↓` 按钮或系统滚动条淡出）时返回 true。
    static func isSettledTailRefresh(
        a: ScrollFrameDigest,
        b: ScrollFrameDigest,
        workTop: Int,
        seamY: Int,
        height: Int
    ) -> Bool {
        guard seamY - workTop >= 16, height > seamY else { return false }
        var upperChanged = 0, hasStationaryDetail = false
        for y in workTop..<seamY {
            let d = a.rows[y].fullDiff(to: b.rows[y])
            if d > 3 {
                upperChanged += 1
                if a.rows[y].grad >= 3 || b.rows[y].grad >= 3 || upperChanged > 1 { return false }
            } else if a.rows[y].grad >= 3 {
                hasStationaryDetail = true
            }
        }
        guard hasStationaryDetail else { return false }
        let tailSpan = height - seamY
        var lowerChanged = 0
        for y in seamY..<height where a.rows[y].fullDiff(to: b.rows[y]) > 3 {
            lowerChanged += 1
        }
        return lowerChanged > 0 && lowerChanged * 100 <= tailSpan * 48
    }

    /// 二维纹理像素鲁棒验证（直方图 85% 截断均值）：
    /// - 重点考核具备局部边缘/对比度的纹理像素，杜绝暗色模式 88% 纯黑底稀释误差导致的错行误配；
    /// - 截断最差 15% 离群点，天然吸收 ChatGPT 悬浮 `↓` 按钮、闪烁光标或动图引起的局部差异。
    private static func verify2DTextured(
        anchor: ScrollFrameDigest,
        curr: ScrollFrameDigest,
        width: Int,
        height: Int,
        workTop: Int,
        workBottom: Int,
        dy: Int,
        activeMask: UInt16
    ) -> Double? {
        let startY = max(workTop, workTop - dy)
        let endY = min(workBottom, workBottom - dy)
        guard endY - startY >= 16 else { return nil }

        let rightMargin = ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        let x0 = min(4, width / 16)
        let span = max(16, max(x0 + 16, width - rightMargin) - x0)

        var xs: [Int] = []
        xs.reserveCapacity(32)
        for b in 0..<16 where (activeMask & (1 << b)) != 0 {
            let cx = min(width - 2, x0 + (span * (b * 2 + 1)) / 32)
            xs.append(cx)
            if activeMask.nonzeroBitCount <= 8 {
                xs.append(min(width - 2, cx + max(2, span / 48)))
            }
        }
        if xs.isEmpty { xs = [width * 30 / 100, width * 50 / 100, width * 70 / 100] }

        // 优先采样真实包含文字/边缘的纹理行（绝不被固定步长跳过 5px 细字行），不足时再用均匀网格补足
        var sampleYs: [Int] = []
        sampleYs.reserveCapacity(52)
        var texRows: [Int] = []
        for y in startY..<endY where curr.rows[y].grad >= 2 || anchor.rows[y + dy].grad >= 2 {
            texRows.append(y)
        }
        if !texRows.isEmpty {
            let tStep = max(1, texRows.count / 44)
            var idx = 0
            while idx < texRows.count { sampleYs.append(texRows[idx]); idx += tStep }
        }
        if sampleYs.count < 24 {
            let stepY = max(1, (endY - startY) / 32)
            var y = startY
            while y < endY { sampleYs.append(y); y += stepY }
        }

        // 三张 256 档直方图首尾相接：纹理点 ±1px 误差（texBase）、纹理点逐像素误差（exactBase）、全部点 ±1px 误差（allBase）
        let texBase = 0, exactBase = 256, allBase = 512
        typealias Tally = (hist: [Int], exactAllSum: Int, texTotal: Int, texAgreed: Int, allTotal: Int)
        let dxProbe = max(1, min(3, span / 64))
        func tally(xs: [Int], ys: [Int]) -> Tally {
            var t: Tally = ([Int](repeating: 0, count: 768), 0, 0, 0, 0)
            for cy in ys {
                let ay = cy + dy
                let ayPrev = max(0, ay - 1)
                let ayNext = min(height - 1, ay + 1)
                for x in xs {
                    let pc = samplePixel(curr.sampler, x, cy)
                    let p0 = samplePixel(anchor.sampler, x, ay)
                    let e0 = rgbDistance(p0, pc)

                    let err3: Int
                    if e0 <= 9 {
                        err3 = e0
                    } else {
                        let pPrev = samplePixel(anchor.sampler, x, ayPrev)
                        let pNext = samplePixel(anchor.sampler, x, ayNext)
                        let ePrev = rgbDistance(pPrev, pc) + 3
                        let eNext = rgbDistance(pNext, pc) + 3
                        let eMid = abs(((p0.0 + pNext.0) >> 1) - pc.0)
                            + abs(((p0.1 + pNext.1) >> 1) - pc.1)
                            + abs(((p0.2 + pNext.2) >> 1) - pc.2) + 2
                        err3 = min(min(e0, eMid), min(ePrev, eNext))
                    }
                    let perCh = min(255, err3 / 3)
                    let exactCh = min(255, e0 / 3)
                    t.hist[allBase + perCh] += 1
                    t.exactAllSum += exactCh
                    t.allTotal += 1

                    let pcR = samplePixel(curr.sampler, min(width - 1, x + dxProbe), cy)
                    let p0R = samplePixel(anchor.sampler, min(width - 1, x + dxProbe), ay)
                    let cGrad = rgbDistance(pc, pcR)
                    let aGrad = rgbDistance(p0, p0R)
                    let p0D = samplePixel(anchor.sampler, x, ayNext)
                    let vGrad = rgbDistance(p0, p0D)
                    if cGrad >= 24 || aGrad >= 24 || vGrad >= 24 {
                        t.hist[texBase + perCh] += 1
                        t.hist[exactBase + exactCh] += 1
                        t.texTotal += 1
                        if perCh <= 22 { t.texAgreed += 1 }
                    }
                }
            }
            return t
        }

        func trimmedMean(_ hist: [Int], base: Int, total: Int, keepPercent: Int) -> Double {
            let keep = max(1, total * keepPercent / 100)
            var rem = keep, acc = 0
            for v in 0..<256 where hist[base + v] > 0 {
                let take = min(rem, hist[base + v])
                acc += take * v
                rem -= take
                if rem == 0 { break }
            }
            return Double(acc) / Double(keep)
        }

        var t = tally(xs: xs, ys: sampleYs)
        guard t.allTotal > 0 else { return nil }
        var minTextured = 20
        // 文字很少时（如 1x 屏上只有一两个字的短行），每个分区只抽一两列几乎碰不到笔画，错开几像素也会「通过」：
        // 在有文字的行上按列加密再核对一次，笔画对不上就否决
        if t.texTotal < minTextured, !texRows.isEmpty {
            var denseXs: [Int] = [], denseYs: [Int] = []
            var x = x0, i = 0
            while x < x0 + span { denseXs.append(x); x += max(2, span / 320) }
            while i < texRows.count { denseYs.append(texRows[i]); i += max(1, texRows.count / 48) }
            let dense = tally(xs: denseXs, ys: denseYs)
            if dense.texTotal >= 8 { t = dense; minTextured = 8 }
        }
        let allTrim = trimmedMean(t.hist, base: allBase, total: t.allTotal, keepPercent: 85)
        if t.texTotal >= minTextured {
            let texTrim = trimmedMean(t.hist, base: texBase, total: t.texTotal, keepPercent: 85)
            let agreeRatio = Double(t.texAgreed) / Double(t.texTotal)
            let exactShare = Double(t.hist[exactBase] + t.hist[exactBase + 1] + t.hist[exactBase + 2] + t.hist[exactBase + 3]) / Double(t.texTotal)
            guard texTrim <= 18.0 && agreeRatio >= 0.66 && allTrim <= 16.0 else { return nil }
            // 逐像素吻合的纹理点不到六成时，只有误差都在 ±1px 以内（亚像素渲染差异）才算数，
            // 否则多半是横向色块边缘碰巧对上；真实位移超出搜索范围时，范围边上的位移常这样蒙混过关
            guard exactShare >= 0.6 || (texTrim <= 6 && agreeRatio >= 0.9) else { return nil }
            let exact = trimmedMean(t.hist, base: exactBase, total: t.texTotal, keepPercent: 95)
            // 只有零星几行文字或边时，±1px 的容差会让色块横边错开一行也「对上」：这时须逐像素吻合
            if (minTextured < 20 || texRows.count < 6) && exact > 6 { return nil }
            return exact
        }
        guard allTrim <= 12.0 else { return nil }
        return Double(t.exactAllSum) / Double(t.allTotal)
    }
}
