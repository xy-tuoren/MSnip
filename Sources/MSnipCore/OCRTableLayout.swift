import CoreGraphics
import Foundation

/// 用同一组行、列确定表格导出和需要补识的位置。内部统一为左上原点的原图像素。
public struct OCRTableLayout {
    public let rows: [[String]]
    public let missingCellRects: [CGRect]

    private struct Cell {
        var box: CGRect
        var text: String
    }

    public init?(observations: [OCRLineObservation], imageSize: CGSize) {
        guard imageSize.width > 0, imageSize.height > 0 else { return nil }
        let visualRows = OCRTextFormatter.groupIntoVisualRows(observations)
        guard visualRows.count >= 2 else { return nil }
        let w = imageSize.width, h = imageSize.height
        var band: [[Cell]] = [], best: [[Cell]] = []
        var sparseRow: [Cell] = []
        var previous: CGRect?
        // 标题、页脚不进入表格。表格中间有一行只认出一格时保留该行。
        func finishBand() {
            if band.count >= 2 && band.count > best.count { best = band }
            band.removeAll(keepingCapacity: true)
            sparseRow.removeAll(keepingCapacity: true)
        }
        for row in visualRows {
            var cells: [Cell] = []
            var line = CGRect.null
            for obs in row {
                let r = CGRect(x: obs.box.minX * w, y: (1 - obs.box.maxY) * h, width: obs.box.width * w, height: obs.box.height * h)
                line = line.union(r)
                if let last = cells.last, r.minX - last.box.maxX < max(2, min(last.box.height, r.height) * 1.15) {
                    cells[cells.count - 1] = Cell(box: last.box.union(r), text: last.text + OCRTextFormatter.smartInlineJoiner(left: last.text, right: obs.text) + obs.text)
                } else {
                    cells.append(Cell(box: r, text: obs.text))
                }
            }
            if let prev = previous, line.minY - prev.maxY > 3 * max(prev.height, line.height) { finishBand() }
            previous = line
            if cells.count >= 2 {
                if !sparseRow.isEmpty { band.append(sparseRow); sparseRow = [] }
                band.append(cells)
            } else if !band.isEmpty && sparseRow.isEmpty {
                sparseRow = cells
            } else { finishBand() }
        }
        finishBand()
        guard best.count >= 2 else { return nil }

        let cells = best.flatMap { $0 }
        let heights = cells.map(\.box.height).compactSorted()
        let glyphHeight = heights[heights.count / 2]
        let tolerance = max(3, glyphHeight * 1.55)
        var anchors: [CGFloat] = [], counts: [Int] = []
        for x in cells.map(\.box.minX).compactSorted() {
            if let last = anchors.last, x - last <= tolerance {
                let i = anchors.count - 1
                counts[i] += 1
                anchors[i] += (x - last) / CGFloat(counts[i])
            } else {
                anchors.append(x)
                counts.append(1)
            }
        }
        guard (2...12).contains(anchors.count) else { return nil }
        let n = anchors.count
        var grid: [[Cell?]] = [], bounds = Array(repeating: CGRect.null, count: n)
        var support = Array(repeating: 0, count: n)
        for row in best {
            var slots = [Cell?](repeating: nil, count: n)
            for cell in row {
                let col = anchors.indices.min { abs(anchors[$0] - cell.box.minX) < abs(anchors[$1] - cell.box.minX) }!
                if let prev = slots[col] {
                    slots[col] = Cell(box: prev.box.union(cell.box), text: prev.text + OCRTextFormatter.smartInlineJoiner(left: prev.text, right: cell.text) + cell.text)
                } else { slots[col] = cell; support[col] += 1 }
                bounds[col] = bounds[col].union(cell.box)
            }
            grid.append(slots)
        }
        guard support.filter({ $0 >= 2 }).count >= 2 else { return nil }
        rows = grid.map { $0.map { $0?.text ?? "" } }

        var holes: [CGRect] = []
        for (i, row) in grid.enumerated() where row.contains(where: { $0 == nil }) {
            let rowBox = best[i].reduce(CGRect.null) { $0.union($1.box) }
            for col in 0..<n where row[col] == nil && support[col] >= 2 {
                // 候选范围取自这一列已识别的字，并与左右列、上下行留出边界。跨列长文字、合并单元格不重读。
                let column = bounds[col]
                var left = column.minX - 0.65 * glyphHeight, right = column.maxX + 0.65 * glyphHeight
                if col > 0 { left = max(left, (bounds[col-1].maxX + column.minX) / 2) }
                if col+1 < n { right = min(right, (column.maxX + bounds[col+1].minX) / 2) }
                let top = i > 0 ? (best[i-1].map(\.box.maxY).max()! + rowBox.minY) / 2 : 0
                let bottom = i+1 < grid.count ? (rowBox.maxY + best[i+1].map(\.box.minY).min()!) / 2 : h
                let y0 = max(top, rowBox.minY - rowBox.height * 0.25), y1 = min(bottom, rowBox.maxY + rowBox.height * 0.25)
                guard right - left >= 4, y1 - y0 >= 4 else { continue }
                let rect = CGRect(x: left, y: y0, width: right-left, height: y1-y0).integral.intersection(CGRect(origin: .zero, size: imageSize))
                if rect.width >= 4, rect.height >= 4, !best[i].contains(where: { $0.box.intersects(rect) }) {
                    holes.append(rect)
                    if holes.count >= 48 { break }
                }
            }
            if holes.count >= 48 { break }
        }
        missingCellRects = holes
    }

    /// 对比四边底色，忽略边缘表格线；空白格不唤起 Vision。大图上限制每格采样量。
    public static func containsInk(in rect: CGRect, sampler: PixelSampler) -> Bool {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: sampler.width, height: sampler.height))
        guard r.width >= 4, r.height >= 4 else { return false }
        let x0 = Int(r.minX), x1 = Int(r.maxX) - 1, y0 = Int(r.minY), y1 = Int(r.maxY) - 1
        func luma(_ x: Int, _ y: Int) -> Int {
            let (r, g, b) = sampler.sampleRGB(px: x, py: y)
            return (r * 3 + g * 6 + b) / 10
        }
        let mx = (x0+x1)/2, my = (y0+y1)/2
        let bg = [luma(x0,y0), luma(x1,y0), luma(x0,y1), luma(x1,y1), luma(mx,y0), luma(mx,y1), luma(x0,my), luma(x1,my)].compactSorted()[4]
        var hits = 0, firstY = -1
        for y in stride(from: y0 + 1, to: y1, by: max(1, (y1-y0)/96)) {
            for x in stride(from: x0 + 1, to: x1, by: max(1, (x1-x0)/192)) where abs(luma(x,y) - bg) > 48 {
                if firstY < 0 { firstY = y }
                hits += 1
                if hits >= 5 && y > firstY { return true }
            }
        }
        return false
    }
}
