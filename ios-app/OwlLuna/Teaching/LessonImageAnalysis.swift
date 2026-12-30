import CoreGraphics
import Foundation

/// 在原图坐标里配对题干和图示。只建议取景框，原图、OCR 行和锚点都不做裁剪或重映射。
struct LessonImageAnalysis: Sendable {
    var figureRectUV: CGRect?
    var problemRectUV: CGRect?
    var problemText = ""
    var isTextOnly = false

    private struct Word {
        var text: String
        var rect: CGRect
        var confidence: Double
    }

    private struct Block {
        var rect: CGRect
        var text: String
        var lines = 1
        var confidence: Double

        func score(near figure: CGRect, em: CGFloat) -> CGFloat {
            CGFloat(min(text.count, 100)) / (1 + rect.distance(to: figure) / (2 * em))
        }
    }

    private struct Component {
        var rect: CGRect
        var pixels: Int
        var interior: Bool
        var density: CGFloat { CGFloat(pixels) / (rect.width * rect.height) }
    }

    static func analyze(ink: [UInt8], width: Int, height: Int, textBoxes: [LessonOCRTextBox], lineSlope: CGFloat = 0) -> Self {
        guard width >= 32, height >= 32, width <= 4096, height <= 4096, ink.count == width * height else { return Self() }
        let image = CGRect(x: 0, y: 0, width: width, height: height)
        let pixels = CGAffineTransform(scaleX: image.width, y: image.height)
        let words = textBoxes.compactMap { box -> Word? in
            let text = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let rect = box.boundingBoxUV.applying(pixels).intersection(image)
            guard !text.isEmpty, !rect.isEmpty, box.confidence >= 0.25 else { return nil }
            return Word(text: text, rect: rect, confidence: box.confidence)
        }
        func typeHeight(_ rect: CGRect) -> CGFloat {
            max(rect.height * 0.25, rect.height - abs(lineSlope) * rect.width)
        }
        let heights = words.filter { $0.text.count >= 3 && $0.rect.width > 1.5 * $0.rect.height }
            .map { typeHeight($0.rect) }.sorted()
        guard !heights.isEmpty else { return Self() }
        let em = max(5, heights[heights.count / 2])
        let parts = components(ink, width: width, height: height, em: em)
        guard !parts.isEmpty else { return Self() }
        let backgrounds = parts.filter { $0.density > 0.52 && $0.rect.width > 3 * em }
        let shortSide = min(image.width, image.height)
        let figures = parts.filter { part in
            let r = part.rect
            let short = min(r.width, r.height), long = max(r.width, r.height)
            guard short >= max(1.7 * em, 0.055 * shortSide), long >= max(3 * em, 0.11 * shortSide),
                  long < 6 * short, part.interior, part.density < 0.32,
                  r.width < 0.95 * image.width || r.height < 0.85 * image.height else { return false }
            // 表格外框、整页边框、带大段文字的装饰框不单独当成图。
            return !words.contains { $0.text.count >= 7 && r.contains($0.rect.center) }
        }.sorted { $0.rect.area > $1.rect.area }
        let core = figures.first?.rect
        let body = words.filter { word in
            let r = word.rect
            guard typeHeight(r) >= 0.32 * em, typeHeight(r) <= 2.6 * em,
                  core?.insetBy(dx: -0.6 * em, dy: -0.6 * em).contains(r.center) != true else { return false }
            // 深底标题条和悬浮按钮反白文字不属于正文。
            return !backgrounds.contains { $0.rect.contains(r.center) }
        }
        let blocks = paragraphs(body, em: em, parts: parts, slope: lineSlope)
        guard !blocks.isEmpty else { return Self() }
        let uv = pixels.inverted()
        func padded(_ rect: CGRect, _ border: CGFloat) -> CGRect {
            rect.insetBy(dx: -border, dy: -border).intersection(image)
        }
        if let core {
            // 两个相近大小且独立的图可能来自不同题，不猜测应保留哪一个。
            guard !figures.dropFirst().contains(where: {
                $0.rect.area >= 0.35 * core.area && !$0.rect.intersects(core)
            }) else { return Self() }
            let possible = blocks.filter {
                ($0.lines > 1 || $0.confidence >= 0.45) && !$0.rect.intersects(core)
                    && $0.rect.distance(to: core) < max(5 * em, shortSide * 0.2)
            }
            guard let question = possible.max(by: { $0.score(near: core, em: em) < $1.score(near: core, em: em) }) else {
                return Self()
            }
            // 线图周围的箭头、顶点字母和图注可能未被 OCR 拾取，仍按原始墨迹留出空间。
            var figure = core
            let neighborhood = padded(core, 1.35 * em)
            for part in parts where part.rect.intersects(neighborhood) && part.pixels >= 3 {
                guard !part.rect.intersects(padded(question.rect, 0.35 * em)),
                      part.rect.width <= 3 * em, part.rect.height <= 2 * em else { continue }
                figure = figure.union(part.rect)
            }
            for word in words where word.rect.intersects(neighborhood) && word.text.count <= 6 {
                if !word.rect.intersects(question.rect) { figure = figure.union(word.rect) }
            }
            let gap = question.rect.distance(to: figure)
            guard gap > 0.32 * em else { return Self() }
            let illustration = padded(figure, min(0.55 * em, gap * 0.45))
            var statement = padded(question.rect, min(0.85 * em, gap * 0.45))
            // 分式和上标需要上下留白，但不要将临近的反白题号条或分隔线也带入题干。
            for bar in backgrounds where bar.rect.intersects(statement) && bar.rect.width > 4 * em {
                if bar.rect.maxY <= question.rect.minY {
                    let top = max(statement.minY, min(question.rect.minY - 0.35 * em, bar.rect.maxY + 1))
                    statement = CGRect(x: statement.minX, y: top, width: statement.width, height: statement.maxY - top)
                } else if bar.rect.minY >= question.rect.maxY {
                    statement.size.height = max(question.rect.maxY, bar.rect.minY - 1) - statement.minY
                }
            }
            guard !illustration.intersects(statement) else { return Self() }
            return Self(figureRectUV: illustration.applying(uv), problemRectUV: statement.applying(uv),
                        problemText: question.text)
        }

        // 没检测到图示不等于纯文字。只在有可信正文、墨迹几乎都能由文字解释时移走原图。
        guard let question = blocks.max(by: { $0.text.count < $1.text.count }) else { return Self() }
        let area = padded(question.rect, 0.7 * em)
        let textOnly = blocks.count == 1 && question.text.count >= 10 && question.confidence >= 0.45
            && !question.text.contains("图") && !question.text.localizedCaseInsensitiveContains("figure")
            && !parts.contains { part in
                if part.rect.height > 1.7 * em || part.rect.width > 3 * em { return true }
                return !area.intersects(part.rect) && part.rect.area > em * em * 0.3
            }
        return Self(problemRectUV: area.applying(uv), problemText: question.text, isTextOnly: textOnly)
    }

    /// 先按行拼回上下标、分子分母等碎框，再按行距和横向重叠组成段落，允许图在左、右、上或下。
    private static func paragraphs(_ words: [Word], em: CGFloat, parts: [Component], slope: CGFloat) -> [Block] {
        func baseline(_ rect: CGRect) -> CGFloat { rect.midY - rect.midX * slope }
        func sameLine(_ previous: CGRect, _ next: CGRect) -> Bool {
            let gap = next.minX - previous.maxX
            if gap < 2 * em { return true }
            // 上下分式常被 Vision 漏读。间隔中确有排印墨迹才连接两边的文字，避免跨越分栏留白。
            guard gap < 8 * em else { return false }
            let band = CGRect(x: previous.maxX, y: next.midY - em, width: gap, height: 2 * em)
            return parts.contains { $0.pixels > 5 && band.contains($0.rect.center) && $0.rect.height < 2 * em }
        }
        var rows: [[Word]] = []
        for word in words.sorted(by: { $0.rect.width > $1.rect.width }) {
            let distance: ([Word]) -> CGFloat = { abs(baseline($0[0].rect) - baseline(word.rect)) }
            if let nearest = rows.indices.min(by: { distance(rows[$0]) < distance(rows[$1]) }),
               distance(rows[nearest]) <= 0.95 * em {
                rows[nearest].append(word)
            } else {
                rows.append([word])
            }
        }
        var lines: [Block] = []
        for row in rows {
            var last: Block?
            for word in row.sorted(by: { $0.rect.minX < $1.rect.minX }) {
                if var previous = last, sameLine(previous.rect, word.rect) {
                    if word.rect.minX - previous.rect.maxX > 2 * em { previous.text += "…" }
                    previous.text += word.text
                    previous.rect = previous.rect.union(word.rect)
                    let n = Double(previous.text.count), m = Double(word.text.count)
                    previous.confidence += (word.confidence - previous.confidence) * m / n
                    last = previous
                } else {
                    if let last { lines.append(last) }
                    last = Block(rect: word.rect, text: word.text, confidence: word.confidence)
                }
            }
            if let last { lines.append(last) }
        }
        var blocks: [Block] = []
        for line in lines.sorted(by: { $0.rect.minY < $1.rect.minY }) where line.text.count >= 2 {
            let r = line.rect
            if let i = blocks.lastIndex(where: {
                let overlap = min($0.rect.maxX, r.maxX) - max($0.rect.minX, r.minX)
                return overlap > 0.35 * min($0.rect.width, r.width) && r.minY - $0.rect.maxY < 1.45 * em
            }) {
                var block = blocks[i]
                block.rect = block.rect.union(r)
                block.text += "\n" + line.text
                block.confidence = (block.confidence * Double(block.lines) + line.confidence) / Double(block.lines + 1)
                block.lines += 1
                blocks[i] = block
            } else {
                blocks.append(line)
            }
        }
        return blocks.filter { $0.text.count >= 6 && $0.rect.width > 2 * em }
    }

    /// 对已有灰度蒙版降采样后做八邻域连通域分析。闭合曲线、倾斜三角形和坐标轴均可识别。
    private static func components(_ ink: [UInt8], width: Int, height: Int, em: CGFloat) -> [Component] {
        let step = max(1, max(width, height) / 600)
        let columns = (width + step - 1) / step, rows = (height + step - 1) / step
        var grid = [UInt8](repeating: 0, count: columns * rows)
        for y in 0..<height {
            let row = y / step * columns
            for x in 0..<width where ink[y * width + x] != 0 { grid[row + x / step] += 1 }
        }
        var result: [Component] = [], queue: [Int] = []
        for seed in grid.indices where grid[seed] != 0 {
            queue.removeAll(keepingCapacity: true)
            queue.append(seed)
            var count = Int(grid[seed]), cursor = 0
            grid[seed] = 0
            var left = columns, right = 0, top = rows, bottom = 0
            while cursor < queue.count {
                let k = queue[cursor], x = k % columns, y = k / columns
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                cursor += 1
                for j in max(y - 1, 0)...min(y + 1, rows - 1) {
                    for i in max(x - 1, 0)...min(x + 1, columns - 1) {
                        let neighbor = j * columns + i
                        guard grid[neighbor] != 0 else { continue }
                        count += Int(grid[neighbor])
                        grid[neighbor] = 0
                        queue.append(neighbor)
                    }
                }
            }
            guard count >= 3 else { continue }
            let r = CGRect(x: left * step, y: top * step, width: (right - left + 1) * step, height: (bottom - top + 1) * step)
            let middle = r.insetBy(dx: r.width * 0.12, dy: r.height * 0.12)
            let interior = min(r.width, r.height) >= 1.7 * em &&
                queue.contains { middle.contains(CGPoint(x: ($0 % columns) * step, y: ($0 / columns) * step)) }
            result.append(Component(rect: r, pixels: count, interior: interior))
        }
        return result
    }
}

private extension CGRect {
    var area: CGFloat { width * height }
    var center: CGPoint { CGPoint(x: midX, y: midY) }
    func distance(to r: CGRect) -> CGFloat {
        hypot(max(0, minX - r.maxX, r.minX - maxX), max(0, minY - r.maxY, r.minY - maxY))
    }
}
