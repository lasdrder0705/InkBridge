import UIKit
import PDFKit
import PencilKit
import Vision

/// PDF 单行中提取出的独立填空槽（页内点坐标系），精准区分「一行多空」中的每一个空格与印刷等号边界。
struct PDFFillBlankSlot: Sendable, Equatable {
    let lineText: String
    let slotIndexInLine: Int
    let rect: CGRect
    let baselineY: CGFloat
}

/// 文字选区只能给出等号和字框。横线常由 PDF 路径绘制，长度和高度都不在文字层里。
/// 在原页灰度图上只查候选空格附近的连续横线，避免把页眉分隔线或分数线误当成空格。
private struct PDFBlankRules {
    private let image: CGContext
    private let sx: CGFloat
    private let sy: CGFloat

    init?(page: PDFPage, size: CGSize) {
        guard let sheet = page.pageRef, size.width > 0, size.height > 0 else { return nil }
        let scale = 2048 / max(size.width, size.height)
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.concatenate(NotebookFind.transform(of: page, to: CGSize(width: w, height: h)))
        ctx.drawPDFPage(sheet)
        image = ctx
        sx = CGFloat(w) / size.width
        sy = CGFloat(h) / size.height
    }

    func measured(_ slot: PDFFillBlankSlot) -> PDFFillBlankSlot? {
        guard let pixels = image.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let start = max(1, Int((slot.rect.minX - 13) * sx))
        let limit = min(image.width, Int((slot.rect.minX + 16) * sx))
        let band = min(10, slot.rect.height * 0.3)
        let top = max(0, Int((slot.baselineY - band) * sy))
        let bottom = min(image.height, Int(ceil((slot.baselineY + band) * sy)))
        guard start < limit, top < bottom else { return nil }
        let minimum = Int(24 * sx)
        var best: (x: Int, y: Int, length: Int)?
        for y in top..<bottom {
            let row = pixels.advanced(by: y * image.bytesPerRow)
            var x = start
            while x < limit {
                if row[x] > 216 || row[x - 1] <= 216 { x += 1; continue }
                let left = x
                while x < image.width && row[x] <= 216 { x += 1 }
                let length = x - left
                if length >= minimum, length > (best?.length ?? 0) {
                    best = (left, y, length)
                }
            }
        }
        guard let best else { return nil }
        let base = (CGFloat(best.y) + 0.5) / sy
        let height = min(slot.rect.height, base)
        let box = CGRect(x: CGFloat(best.x) / sx, y: base - height, width: CGFloat(best.length) / sx, height: height)
        return PDFFillBlankSlot(lineText: slot.lineText, slotIndexInLine: slot.slotIndexInLine, rect: box, baselineY: base)
    }
}

/// What is selected of a PDF page's own text: the words, and a rectangle for each line of them, in page points.
struct TextSelection: Sendable, Equatable {
    let text: String
    let lines: [CGRect]
}

/// A PDF page's own text: what lies between two points, the word at a point, and the stretch of a line that a
/// highlighter was drawn along. Points and rectangles are in the page's points as it is shown.
enum PDFText {
    static var snapsHighlighter: Bool { UserDefaults.standard.bool(forKey: SettingsKey.snapsHighlighter, default: true) }

    /// The lines of text on a page, each as a rectangle.
    static func lines(on page: PDFPage, pageSize: CGSize) -> [CGRect] {
        page.selection(for: page.bounds(for: .cropBox)).map { rects(of: $0, on: page, pageSize: pageSize) } ?? []
    }

    /// A picture of a page, such as a scan or slides saved as images, has next to no text of its own. A page of text
    /// is told by its first lines.
    static func isPicture(withText text: String?) -> Bool {
        var letters = 0
        for scalar in (text ?? "").unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            letters += 1
            if letters == 40 { return false }
        }
        return true
    }

    /// The page drawn on white with what was written on it, its long side 2,400 px like a scan's, for the recogniser to read.
    static func picture(of page: PDFPage) -> UIImage? {
        guard let sheet = page.pageRef else { return nil }
        let shown = PageRenderer.displaySize(of: sheet)
        guard shown.width > 0, shown.height > 0 else { return nil }
        let factor = 2400 / max(shown.width, shown.height)
        let size = CGSize(width: (shown.width * factor).rounded(), height: (shown.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat(scale: 1, opaque: true)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            PageRenderer.drawPDFPage(sheet, in: context.cgContext, size: size, marks: PDFMarks.has(sheet) ? .page(page) : nil)
        }
    }

    /// Where a touch is taken to be in the text: on the line it is on or nearest to, and never past that line's ends.
    /// Given a point off the text, PDFKit picks a letter that can be lines away, or none.
    static func settled(_ point: CGPoint, among lines: [CGRect]) -> (point: CGPoint, line: CGRect)? {
        let sideways = lines.count(where: { $0.width >= $0.height }) * 2 >= lines.count
        func away(_ line: CGRect) -> (CGFloat, CGFloat) {
            let across = max(line.minY - point.y, 0, point.y - line.maxY), along = max(line.minX - point.x, 0, point.x - line.maxX)
            return sideways ? (across, along) : (along, across)
        }
        guard let line = lines.min(by: { away($0) < away($1) }) else { return nil }
        let inside = inner(line)
        let held = CGPoint(x: min(max(point.x, inside.minX), inside.maxX), y: min(max(point.y, inside.minY), inside.maxY))
        return (line.width >= line.height ? CGPoint(x: held.x, y: line.midY) : CGPoint(x: line.midX, y: held.y), line)
    }

    private static func inner(_ line: CGRect) -> CGRect {
        line.insetBy(dx: min(0.5, line.width / 4), dy: min(0.5, line.height / 4))
    }

    /// The text from the letter under one point to the letter under the other, the way text is selected anywhere.
    static func selection(on page: PDFPage, from start: CGPoint, to end: CGPoint, pageSize: CGSize, lines: [CGRect]? = nil) -> TextSelection? {
        let lines = lines ?? Self.lines(on: page, pageSize: pageSize)
        guard let start = settled(start, among: lines)?.point, let end = settled(end, among: lines)?.point else { return nil }
        let toPDF = NotebookFind.transform(of: page, to: pageSize).inverted()
        return page.selection(from: start.applying(toPDF), to: end.applying(toPDF)).flatMap { made(of: $0, on: page, pageSize: pageSize) }
    }

    /// The word under a point, or nil when the point isn't on the text. PDFKit's own `selectionForWord(at:)` needs
    /// a PDFView behind the page and ends the app without one. Here the line is read from its start to the point and
    /// from the point to its end: the letter under the point is where the two meet.
    static func word(on page: PDFPage, at point: CGPoint, pageSize: CGSize, lines: [CGRect]? = nil) -> TextSelection? {
        let lines = lines ?? Self.lines(on: page, pageSize: pageSize)
        guard lines.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(point) }), let (held, line) = settled(point, among: lines),
              let text = page.string as NSString? else { return nil }
        let toPDF = NotebookFind.transform(of: page, to: pageSize).inverted(), inside = inner(line), sideways = line.width >= line.height
        func range(from start: CGPoint, to end: CGPoint) -> NSRange? {
            guard let run = page.selection(from: start.applying(toPDF), to: end.applying(toPDF)), run.numberOfTextRanges(on: page) > 0 else { return nil }
            let range = run.range(at: 0, on: page)
            return range.length > 0 ? range : nil
        }
        let before = range(from: sideways ? CGPoint(x: inside.minX, y: line.midY) : CGPoint(x: line.midX, y: inside.minY), to: held)
        let after = range(from: held, to: sideways ? CGPoint(x: inside.maxX, y: line.midY) : CGPoint(x: line.midX, y: inside.maxY))
        let place: Int
        switch (before, after) {
        case let (before?, after?): place = max(before.location, after.location)
        case let (nil, after?): place = after.location
        case let (before?, nil): place = before.upperBound - 1
        case (nil, nil): return nil
        }
        guard place < text.length else { return nil }
        // A touch on the last half of a word's last letter meets the space after it.
        var word: NSRange?
        text.enumerateSubstrings(in: text.paragraphRange(for: NSRange(location: place, length: 0)), options: [.byWords, .substringNotRequired]) { _, found, _, stop in
            guard NSLocationInRange(place, found) || found.upperBound == place else { return }
            word = found
            stop.pointee = true
        }
        return word.flatMap { page.selection(for: $0) }.flatMap { made(of: $0, on: page, pageSize: pageSize) }
    }

    static func everything(on page: PDFPage, pageSize: CGSize) -> TextSelection? {
        page.selection(for: page.bounds(for: .cropBox)).flatMap { made(of: $0, on: page, pageSize: pageSize) }
    }

    private static func made(of selection: PDFSelection, on page: PDFPage, pageSize: CGSize) -> TextSelection? {
        let lines = rects(of: selection, on: page, pageSize: pageSize)
        let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return lines.isEmpty || text.isEmpty ? nil : TextSelection(text: text, lines: lines)
    }

    private static func rects(of selection: PDFSelection, on page: PDFPage, pageSize: CGSize) -> [CGRect] {
        let toPage = NotebookFind.transform(of: page, to: pageSize)
        return selection.selectionsByLine().map { $0.bounds(for: page).applying(toPage).standardized }.filter { $0.width > 0.5 && $0.height > 0.5 }
    }

    /// Whether a stroke runs the way a highlighter is drawn along a line of text: sideways, without much wander.
    static func runsAlongALine(_ points: [CGPoint]) -> Bool {
        guard let first = points.first, let last = points.last, points.count >= 2 else { return false }
        let span = hypot(last.x - first.x, last.y - first.y)
        guard abs(last.x - first.x) >= 12, abs(last.y - first.y) <= 0.3 * abs(last.x - first.x) else { return false }
        return points.allSatisfy { ShapeRecognizer.distance($0, toSegment: first, last) <= max(0.12 * span, 9) }
    }

    /// The characters of one line of text that a stroke drawn along it passes over, as one rectangle the height of
    /// the line. Nil when the stroke isn't drawn along a line, or there is no text under it.
    static func line(on page: PDFPage, under points: [CGPoint], pageSize: CGSize) -> CGRect? {
        guard runsAlongALine(points) else { return nil }
        let box = ShapeRecognizer.bounds(of: points)
        let middle = points.map(\.y).reduce(0, +) / CGFloat(points.count)
        let reach = max(box.height / 4, 2)
        let band = CGRect(x: box.minX, y: middle - reach, width: box.width, height: reach * 2)
        let toPDF = NotebookFind.transform(of: page, to: pageSize).inverted()
        guard let touched = page.selection(for: band.applying(toPDF).standardized) else { return nil }
        let lines = rects(of: touched, on: page, pageSize: pageSize).filter { $0.width >= 3 && $0.width > $0.height / 2 }
        // Of the lines the band touches, the one the stroke's middle runs through.
        return lines.filter { $0.minY - 1 <= middle && middle <= $0.maxY + 1 }.min { abs($0.midY - middle) < abs($1.midY - middle) }
    }
}

/// What the recogniser read off a picture of a page: its lines in reading order, and each word's box shared out along its
/// letters, a space taking the gap. Boxes are fractions of the page, measured from the top, until `on(_:)`.
struct PictureText: Sendable {
    struct Line: Sendable {
        let letters: [Character]
        /// One for each letter, each as tall as the line.
        let boxes: [CGRect]
        let rect: CGRect

        func span(_ range: ClosedRange<Int>) -> CGRect {
            let first = boxes[range.lowerBound], last = boxes[range.upperBound]
            return CGRect(x: first.minX, y: rect.minY, width: last.maxX - first.minX, height: rect.height)
        }
    }

    let lines: [Line]

    init(_ read: [RecognizedLine]) {
        lines = NotebookFind.inReadingOrder(read.compactMap(Self.line), by: \.rect)
    }

    private init(lines: [Line]) {
        self.lines = lines
    }

    private static func line(_ read: RecognizedLine) -> Line? {
        let string = read.text.string
        var boxes: [CGRect?] = string.indices.map { index in
            guard !string[index].isWhitespace, let box = try? read.text.boundingBox(for: index..<string.index(after: index))?.boundingBox,
                  box.width > 0, box.height > 0 else { return nil }
            return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        var start = 0
        while start < boxes.count {
            var end = start + 1
            while end < boxes.count, boxes[end] != nil, boxes[end] == boxes[start] { end += 1 }
            if let box = boxes[start], end - start > 1 {
                let share = box.width / CGFloat(end - start)
                for index in start..<end { boxes[index] = CGRect(x: box.minX + share * CGFloat(index - start), y: box.minY, width: share, height: box.height) }
            }
            start = end
        }
        let found = boxes.compactMap { $0 }
        guard let first = found.first else { return nil }
        let rect = found.reduce(first) { $0.union($1) }
        var lead = rect.minX
        let filled = boxes.indices.map { index -> CGRect in
            if let box = boxes[index] {
                lead = box.maxX
                return CGRect(x: box.minX, y: rect.minY, width: box.width, height: rect.height)
            }
            let next = boxes[(index + 1)...].lazy.compactMap { $0 }.first?.minX ?? lead
            return CGRect(x: lead, y: rect.minY, width: max(next - lead, 0), height: rect.height)
        }
        return Line(letters: Array(string), boxes: filled, rect: rect)
    }

    /// In the points of a page this size. The picture that was read filled the page.
    func on(_ size: CGSize) -> PictureText {
        let scale = CGAffineTransform(scaleX: size.width, y: size.height)
        return PictureText(lines: lines.map { Line(letters: $0.letters, boxes: $0.boxes.map { $0.applying(scale) }, rect: $0.rect.applying(scale)) })
    }

    /// The line a point is on or nearest to, and the letter of it the point is at.
    private func place(_ point: CGPoint) -> (line: Int, letter: Int)? {
        let rects = lines.map(\.rect)
        guard let (held, rect) = PDFText.settled(point, among: rects), let line = rects.firstIndex(of: rect) else { return nil }
        let boxes = lines[line].boxes
        return (line, boxes.firstIndex { $0.maxX >= held.x } ?? boxes.count - 1)
    }

    func selection(from start: CGPoint, to end: CGPoint) -> TextSelection? {
        guard let start = place(start), let end = place(end) else { return nil }
        return start <= end ? made(from: start, through: end) : made(from: end, through: start)
    }

    func word(at point: CGPoint) -> TextSelection? {
        guard lines.contains(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(point) }), let place = place(point) else { return nil }
        let text = String(lines[place.line].letters)
        var word: Range<Int>?
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, found, _, stop in
            let range = text.distance(from: text.startIndex, to: found.lowerBound)..<text.distance(from: text.startIndex, to: found.upperBound)
            guard range.contains(place.letter) || range.upperBound == place.letter else { return }
            word = range
            stop = true
        }
        return word.flatMap { made(from: (place.line, $0.lowerBound), through: (place.line, $0.upperBound - 1)) }
    }

    var everything: TextSelection? {
        guard let last = lines.last else { return nil }
        return made(from: (0, 0), through: (lines.count - 1, last.letters.count - 1))
    }

    /// A rectangle for each line, leaving out the spaces at either end of it.
    private func made(from first: (line: Int, letter: Int), through last: (line: Int, letter: Int)) -> TextSelection? {
        var text: [String] = [], rects: [CGRect] = []
        for index in first.line...last.line {
            let line = lines[index]
            let taken = (index == first.line ? first.letter : 0)...(index == last.line ? last.letter : line.letters.count - 1)
            guard let low = taken.first(where: { !line.letters[$0].isWhitespace }), let high = taken.last(where: { !line.letters[$0].isWhitespace }) else { continue }
            text.append(String(line.letters[low...high]))
            rects.append(line.span(low...high))
        }
        return text.isEmpty ? nil : TextSelection(text: text.joined(separator: "\n"), lines: rects)
    }

    /// The letters of one line that a highlighter stroke drawn along it passes over, as one rectangle the height of the line.
    func line(under points: [CGPoint]) -> CGRect? {
        guard PDFText.runsAlongALine(points) else { return nil }
        let box = ShapeRecognizer.bounds(of: points)
        let middle = points.map(\.y).reduce(0, +) / CGFloat(points.count)
        let along = lines.filter { $0.rect.minY - 1 <= middle && middle <= $0.rect.maxY + 1 && $0.rect.minX <= box.maxX && box.minX <= $0.rect.maxX }
        guard let line = along.min(by: { abs($0.rect.midY - middle) < abs($1.rect.midY - middle) }) else { return nil }
        // A letter is passed over when the stroke reaches its middle.
        let passed = line.boxes.indices.filter { !line.letters[$0].isWhitespace && box.minX <= line.boxes[$0].midX && line.boxes[$0].midX <= box.maxX }
        guard let low = passed.first, let high = passed.last else { return nil }
        let rect = line.span(low...high)
        return rect.width >= 3 && rect.width > rect.height / 2 ? rect : nil
    }
}

/// Reads PDF text off the main thread, keeping the documents it has opened and what the recogniser read off pages
/// that are pictures of pages. PDFKit's objects never leave it.
actor PDFTextReader {
    enum Request: Sendable {
        case range(from: CGPoint, to: CGPoint)
        case word(at: CGPoint)
        case everything
    }

    private var documents: [String: PDFDocument] = [:]
    private var opened: [String] = []
    /// The lines of the page last selected in, so a drag reads them once.
    private var lines: (key: String, rects: [CGRect])?
    private var pictures: [String: PictureText] = [:]
    private var printed: Set<String> = []
    private var blankPages: [(file: URL, index: Int, size: CGSize, slots: [PDFFillBlankSlot])] = []

    private func lines(of page: PDFPage, file: URL, index: Int, pageSize: CGSize) -> [CGRect] {
        let key = "\(file.lastPathComponent)#\(index)|\(pageSize)"
        if lines?.key != key { lines = (key, PDFText.lines(on: page, pageSize: pageSize)) }
        return lines?.rects ?? []
    }

    private func page(_ file: URL, _ index: Int) -> PDFPage? {
        let key = file.path(percentEncoded: false)
        if documents[key] == nil {
            documents[key] = PDFDocument(url: file)
            opened.append(key)
            if opened.count > 3 { documents[opened.removeFirst()] = nil }
        }
        return documents[key]?.page(at: index)
    }

    /// What the recogniser reads off a page that is a picture of a page, read once. Nil for a page with text of its own.
    private func picture(_ page: PDFPage, file: URL, index: Int) async -> PictureText? {
        let key = "\(file.path(percentEncoded: false))#\(index)"
        if let read = pictures[key] { return read }
        guard !printed.contains(key) else { return nil }
        guard PDFText.isPicture(withText: page.string) else {
            printed.insert(key)
            return nil
        }
        guard let image = PDFText.picture(of: page), let read = await NotebookFind.readInBackground(image) else { return nil }
        if pictures.count > 12 { pictures.removeAll() }
        let text = PictureText(read)
        pictures[key] = text
        return text
    }

    /// Reads a page that is a picture of a page ahead of the first touch on it.
    /// 只读取 PDF 的文字层。扫描版继续使用画面和激光定位，不在语音轮次里等待 OCR。
    func textLandmarks(file: URL, index: Int, pageSize: CGSize) -> [(String, CGRect)] {
        guard let page = page(file, index),
              let selection = page.selection(for: page.bounds(for: .cropBox)) else { return [] }
        let transform = NotebookFind.transform(of: page, to: pageSize)
        return selection.selectionsByLine().compactMap { line in
            guard let text = line.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return (String(text.prefix(80)), line.bounds(for: page).applying(transform).standardized)
        }
    }

    /// 提取 PDF 页内全部独立填空槽（页内点坐标系）：
    /// - 支持显式下划线字符段（`__{2,}` / `＿{2,}` / `—{2,}`）；
    /// - 支持「一行多空」等号分段（如 `5. cos 2α = ___ = ___ = ___` 即使横线是矢量路径而非文字，也能按每个 `=` 后的真实空白间隙切分出 3 个独立空格，并向右留安全边距彻底避免压住 `=` 号！）；
    /// - 支持空括号 `（    ）` / `(    )`。
    func fillBlankLandmarks(file: URL, index: Int, pageSize: CGSize) -> [PDFFillBlankSlot] {
        if let hit = blankPages.first(where: { $0.file == file && $0.index == index && $0.size == pageSize }) {
            return hit.slots
        }
        guard let page = page(file, index),
              let fullSelection = page.selection(for: page.bounds(for: .cropBox)) else { return [] }
        let transform = NotebookFind.transform(of: page, to: pageSize)
        let fullPageNS = page.string as NSString?
        let markers = CharacterSet(charactersIn: "=＝_＿—―(（")
        lazy var rules = PDFBlankRules(page: page, size: pageSize)
        var slots: [PDFFillBlankSlot] = []

        for line in fullSelection.selectionsByLine() {
            guard let rawString = line.string else { continue }
            let trimmedLine = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmedLine.rangeOfCharacter(from: markers) != nil else { continue }
            let lineRect = line.bounds(for: page).applying(transform).standardized
            guard lineRect.width > 0, lineRect.height >= 6 else { continue }

            // NSRange 包含 PDFKit 插入的空格和换行，不能作为 characterBounds 的字形索引。
            // 必须用同一套文本选区取几何，否则后面的等号甚至可能读到下一题。
            var charEntries: [(char: Character, rect: CGRect)] = []
            let rangeCount = line.numberOfTextRanges(on: page)
            if let fullPageNS, rangeCount > 0 {
                for rIdx in 0..<rangeCount {
                    let nsRange = line.range(at: rIdx, on: page)
                    guard nsRange.location != NSNotFound, nsRange.length > 0,
                          nsRange.location + nsRange.length <= fullPageNS.length else { continue }
                    for offset in 0..<nsRange.length {
                        let idx = nsRange.location + offset
                        let unit = fullPageNS.character(at: idx)
                        guard let scalar = UnicodeScalar(unit) else { continue }
                        let ch = Character(scalar)
                        guard !ch.isWhitespace,
                              let glyph = page.selection(for: NSRange(location: idx, length: 1)) else { continue }
                        let cb = glyph.bounds(for: page).applying(transform).standardized
                        guard !cb.isEmpty, cb.intersects(lineRect) else { continue }
                        charEntries.append((ch, cb))
                    }
                }
            }

            let detected = Self.extractBlankSlotsFromLine(
                lineText: trimmedLine,
                lineRect: lineRect,
                charEntries: charEntries,
                pageSize: pageSize
            )
            for slot in detected {
                if let measured = rules?.measured(slot) {
                    slots.append(measured)
                } else if lineRect.width >= 16 {
                    slots.append(slot)
                }
            }
        }
        // 同一题的多个等号可能各自是一个 PDFSelection。按印刷行排序并统一编号。
        let sorted = slots.sorted { $0.baselineY < $1.baselineY }
        var ordered: [PDFFillBlankSlot] = []
        var start = 0
        while start < sorted.count {
            let first = sorted[start]
            var end = start + 1
            while end < sorted.count, sorted[end].baselineY - first.baselineY <= 2 { end += 1 }
            let row = sorted[start..<end].sorted { $0.rect.minX < $1.rect.minX }
            let lineText = row.map(\.lineText).max { $0.count < $1.count } ?? first.lineText
            for (i, slot) in row.enumerated() {
                ordered.append(PDFFillBlankSlot(lineText: lineText, slotIndexInLine: i + 1,
                                                rect: slot.rect, baselineY: slot.baselineY))
            }
            start = end
        }
        // 只缓存页内几何，缩放或滚动时按新视口投影，灰度图随本次读取释放。
        if blankPages.count >= 4 { blankPages.removeFirst() }
        blankPages.append((file, index, pageSize, ordered))
        return ordered
    }

    /// 纯算法行内填空槽切分器（不依赖 PDFKit 渲染环境，便于精确复用与回归测试）。
    nonisolated static func extractBlankSlotsFromLine(
        lineText: String,
        lineRect: CGRect,
        charEntries: [(char: Character, rect: CGRect)],
        pageSize: CGSize
    ) -> [PDFFillBlankSlot] {
        guard !lineText.isEmpty, lineRect.width > 0, lineRect.height >= 6 else { return [] }
        let baselineY = lineRect.maxY
        let slotHeight = max(lineRect.height * 1.45, 22.0)
        let slotTopY = max(4.0, baselineY - slotHeight)
        let rightPageMargin = max(lineRect.maxX, pageSize.width - max(36.0, pageSize.width * 0.06))
        let equalPad: CGFloat = 8.0
        var out: [PDFFillBlankSlot] = []

        func appendSlot(minX: CGFloat, maxX: CGFloat) {
            let clampedMin = max(4.0, minX)
            let clampedMax = min(pageSize.width - 8.0, maxX)
            guard clampedMax - clampedMin >= 36.0 else { return }
            out.append(PDFFillBlankSlot(
                lineText: String(lineText.prefix(80)),
                slotIndexInLine: out.count + 1,
                rect: CGRect(x: clampedMin, y: slotTopY, width: clampedMax - clampedMin, height: slotHeight),
                baselineY: baselineY
            ))
        }

        // 1) 优先从字符级几何提取显式连续下划线 `__{2,}` / `＿{2,}` / `—{2,}`
        if !charEntries.isEmpty {
            let underlineChars = Set<Character>(["_", "＿", "—", "―"])
            var runStart: Int?
            for i in 0...charEntries.count {
                let isUnderline = i < charEntries.count && underlineChars.contains(charEntries[i].char)
                if isUnderline {
                    if runStart == nil { runStart = i }
                } else if let start = runStart {
                    let count = i - start
                    if count >= 2 {
                        let firstRect = charEntries[start].rect
                        let lastRect = charEntries[i - 1].rect
                        appendSlot(minX: firstRect.minX + 2.0, maxX: lastRect.maxX - 2.0)
                    }
                    runStart = nil
                }
            }
            if !out.isEmpty {
                return out
            }

            // 2) 无字符下划线（矢量横线 PDF，如典型数学默写卷）→ 按行内所有 `=` 号精确切分空白槽！
            let visibleEntries = charEntries.filter { !$0.char.isWhitespace }
            let equalIndices = visibleEntries.indices.filter { visibleEntries[$0].char == "=" || visibleEntries[$0].char == "＝" }
            if !equalIndices.isEmpty {
                for (eqOrder, visIdx) in equalIndices.enumerated() {
                    let eqRect = visibleEntries[visIdx].rect
                    let startX = eqRect.maxX + equalPad
                    let nextVisibleX: CGFloat? = (visIdx + 1 < visibleEntries.count)
                        ? visibleEntries[visIdx + 1].rect.minX
                        : nil
                    if let nextX = nextVisibleX {
                        let gap = nextX - startX
                        // 两个等号之间或等号与下一个非空字符间存在真实空格（>= 42pt）
                        if gap >= 42.0 {
                            appendSlot(minX: startX, maxX: nextX - 6.0)
                        }
                    } else {
                        // 本行最后一个 `=` 之后到右侧页边距（留出右侧空白横线区）
                        let endX: CGFloat
                        if eqOrder > 0, let prevSlot = out.last {
                            endX = min(rightPageMargin, startX + max(prevSlot.rect.width, 110.0))
                        } else {
                            endX = rightPageMargin
                        }
                        if endX - startX >= 48.0 {
                            appendSlot(minX: startX, maxX: endX)
                        }
                    }
                }
                if !out.isEmpty {
                    return out
                }
            }

            // 3) 空括号 `(    )` / `（    ）` 检测
            let openParens = Set<Character>(["(", "（"])
            let closeParens = Set<Character>([")", "）"])
            for i in 0..<visibleEntries.count {
                guard openParens.contains(visibleEntries[i].char), i + 1 < visibleEntries.count,
                      closeParens.contains(visibleEntries[i + 1].char) else { continue }
                let gap = visibleEntries[i + 1].rect.minX - visibleEntries[i].rect.maxX
                if gap >= 28.0 {
                    appendSlot(minX: visibleEntries[i].rect.maxX + 4.0, maxX: visibleEntries[i + 1].rect.minX - 4.0)
                }
            }
            if !out.isEmpty {
                return out
            }
        }

        // 4) 兜底：若字符级几何不可用但文本行以 `=` 或连续下划线结尾，利用行右端至页右缘构造单槽
        if lineText.hasSuffix("=") || lineText.hasSuffix("＝") || lineText.contains("___") {
            let startX = lineRect.maxX + equalPad
            if rightPageMargin - startX >= 48.0 {
                appendSlot(minX: startX, maxX: rightPageMargin)
            }
        }
        return out
    }

    func prepare(file: URL, index: Int) async {
        if let page = page(file, index) { _ = await picture(page, file: file, index: index) }
    }

    func select(_ request: Request, file: URL, index: Int, pageSize: CGSize) async -> TextSelection? {
        guard let page = page(file, index) else { return nil }
        if let picture = await picture(page, file: file, index: index)?.on(pageSize) {
            switch request {
            case .range(let start, let end): return picture.selection(from: start, to: end)
            case .word(let point): return picture.word(at: point)
            case .everything: return picture.everything
            }
        }
        switch request {
        case .range(let start, let end):
            return PDFText.selection(on: page, from: start, to: end, pageSize: pageSize, lines: lines(of: page, file: file, index: index, pageSize: pageSize))
        case .word(let point):
            return PDFText.word(on: page, at: point, pageSize: pageSize, lines: lines(of: page, file: file, index: index, pageSize: pageSize))
        case .everything: return PDFText.everything(on: page, pageSize: pageSize)
        }
    }

    func line(under points: [CGPoint], file: URL, index: Int, pageSize: CGSize) async -> CGRect? {
        guard let page = page(file, index) else { return nil }
        if let picture = await picture(page, file: file, index: index) { return picture.on(pageSize).line(under: points) }
        return PDFText.line(on: page, under: points, pageSize: pageSize)
    }
}

