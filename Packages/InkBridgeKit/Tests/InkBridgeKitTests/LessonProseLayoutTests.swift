import Foundation
import Testing
@testable import InkBridgeKit

@Suite("拍题和历史的多行题干排版")
struct LessonProseLayoutTests {
    @Test("每一处硬换行都另起整行，中文分句不会在横排中上下堆叠")
    func lineBreaksSeparateRows() {
        let source = "练习 7：平行线与角平分线\n如图，已知直线 MN∥PQ，点 B 在 MN 上，\n点 C 在 PQ 上，点 A 在 MN 上方。\n（1）求 ∠E。"
        let rows = LessonMathTextFormatter.tokenizeProseRows(source)
        let displayed = rows.map { row in
            row.compactMap { piece -> String? in
                if case .text(let part) = piece { return part.text }
                return nil
            }.joined()
        }
        #expect(displayed == source.components(separatedBy: "\n"))
        #expect(rows.flatMap { $0 }.allSatisfy { piece in
            if case .text(let part) = piece { return !part.text.contains(where: \.isNewline) }
            return false
        })
    }

    @Test("换行后的分数和高亮延用题干全文的 UTF-16 下标")
    func fractionAndHighlightPositions() throws {
        let source = "📐 如图，点（0，-8）。\r\n已知 \\frac{AC}{DB}=3/5，\n求 ∠BAC 的度数。"
        let marks = ["DB", "∠BAC"].map { label in
            let range = (source as NSString).range(of: label)
            return LessonLineHighlightRange(
                range: .init(start: range.location, end: NSMaxRange(range)),
                colorHex: "#1565C0", referenceKey: label, label: label)
        }
        let rows = LessonMathTextFormatter.tokenizeProseRows(source, highlights: marks)
        try #require(rows.count == 3)
        let fractions = rows[1].compactMap { piece -> [LessonMathTextFormatter.Part]? in
            if case .fraction(let num, let den) = piece { return [num, den] }
            return nil
        }
        #expect(fractions.map { $0.map(\.text) } == [["AC", "DB"], ["3", "5"]])
        let denominator = try #require(fractions.first?.last)
        #expect(denominator.highlight == marks[0])
        #expect(denominator.utf16Start == marks[0].range.start)
        let highlighted = rows[2].compactMap { piece -> LessonMathTextFormatter.Part? in
            if case .text(let part) = piece, part.highlight != nil { return part }
            return nil
        }
        #expect(highlighted.map(\.text) == ["∠BAC"])
        #expect(highlighted.first?.tapOffset == marks[1].range.start)
        #expect(LessonMathTextFormatter.tokenizeProseRows("").isEmpty)
    }

    @Test("含度数后缀的斜杠分式解析为上下分式并保持原始 UTF-16 偏移")
    func degreeSlashFractionsPreserveUTF16Offsets() throws {
        let source = "∠E=36°+50°/5=46°"
        let ns = source as NSString
        let highlight = LessonLineHighlightRange(
            range: .init(start: ns.range(of: "50°").location, end: NSMaxRange(ns.range(of: "50°"))),
            colorHex: "#C44D05", referenceKey: "50°", label: "50°"
        )
        let segments = LessonMathTextFormatter.tokenizeLine(source, highlights: [highlight])
        try #require(segments.count == 3)
        guard case .text(let prefix) = segments[0],
              case .fraction(let num, let den) = segments[1],
              case .text(let suffix) = segments[2] else {
            Issue.record("50°/5 未解析为上下分式")
            return
        }
        #expect(prefix.text == "∠E=36°+")
        #expect(prefix.utf16Start == 0)
        #expect(num.text == "50°")
        #expect(num.utf16Start == ns.range(of: "50°").location)
        #expect(num.highlight == highlight)
        #expect(den.text == "5")
        #expect(den.utf16Start == ns.range(of: "/5").location + 1)
        #expect(suffix.text == "=46°")
        #expect(suffix.utf16Start == ns.range(of: "=46°").location)

        let variants: [(String, String, String)] = [
            ("180°/n", "180°", "n"),
            (#"50\degree/5"#, "50°", "5"),
            (#"50^\circ/5"#, "50°", "5"),
            (#"50^{\circ}/5"#, "50°", "5"),
            ("360°/30°", "360°", "30°"),
            ("α°/2", "α°", "2")
        ]
        for (expr, expectedNum, expectedDen) in variants {
            let parsed = LessonMathTextFormatter.tokenizeLine(expr)
            try #require(parsed.count == 1, "表达式 \(expr) 应整体解析为单个分式")
            guard case .fraction(let top, let bottom) = parsed[0] else {
                Issue.record("表达式 \(expr) 未解析为分式")
                continue
            }
            #expect(top.text == expectedNum)
            #expect(bottom.text == expectedDen)
            #expect(top.utf16Start == 0)
            #expect(bottom.utf16Start == (expr as NSString).range(of: "/").location + 1)
        }
    }

    @Test("大写几何直线名之间的双竖线转为标准平行号，保护代码逻辑或运算符")
    func geometricParallelBarNormalizationAndCodeProtection() {
        #expect(LessonMathTextFormatter.formatPlainMath("FG || MN || PQ") == "FG ∥ MN ∥ PQ")
        #expect(LessonMathTextFormatter.formatPlainMath("因为FG||MN||PQ，所以内错角相等") == "因为FG∥MN∥PQ，所以内错角相等")
        #expect(LessonMathTextFormatter.formatPlainMath("A₁B₁ || C₁D₁") == "A₁B₁ ∥ C₁D₁")
        #expect(LessonMathTextFormatter.formatPlainMath("a || b") == "a || b")
        #expect(LessonMathTextFormatter.formatPlainMath("flag || ready") == "flag || ready")
        #expect(LessonMathTextFormatter.formatPlainMath("TRUE || FALSE") == "TRUE || FALSE")
        #expect(LessonMathTextFormatter.formatPlainMath("A || B") == "A || B")

        let row = LessonMathTextFormatter.tokenizeLine("由 FG || MN || PQ 得 ∠E=36°+50°/5=46°")
        let texts = row.map { seg -> String in
            switch seg {
            case .text(let part): return part.text
            case .fraction(let n, let d): return "[\(n.text)/\(d.text)]"
            }
        }
        #expect(texts == ["由 FG ∥ MN ∥ PQ 得 ∠E=36°+", "[50°/5]", "=46°"])
    }
}
