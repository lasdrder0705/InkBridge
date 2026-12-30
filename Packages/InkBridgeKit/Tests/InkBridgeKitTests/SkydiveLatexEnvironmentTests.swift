import CoreGraphics
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import XCTest
@testable import InkBridgeKit

final class SkydiveLatexEnvironmentTests: XCTestCase {

    // MARK: - 辅助工具：提取 AST 全部字符与校验零 LaTeX 源码残字泄漏

    private func flattenGlyphs(_ nodes: [MathInkNode]) -> String {
        var out = ""
        func visit(_ list: [MathInkNode]) {
            for node in list {
                switch node {
                case .glyph(let c):
                    out.append(c)
                case .fraction(let num, let den):
                    visit(num); visit(den)
                case .script(let base, let sup, let sub):
                    visit([base])
                    if let sup { visit(sup) }
                    if let sub { visit(sub) }
                case .sqrt(let inner):
                    visit(inner)
                case .nthRoot(let idx, let rad):
                    visit(idx); visit(rad)
                case .group(let inner):
                    visit(inner)
                case .matrix(let rows, _, _, _):
                    for row in rows {
                        for cell in row { visit(cell) }
                    }
                case .boxed(let inner):
                    visit(inner)
                case .accent(_, let body):
                    visit(body)
                }
            }
        }
        visit(nodes)
        return out
    }

    private func assertNoLatexSourceLeak(
        _ nodes: [MathInkNode],
        forbidden: [String] = [
            "begin", "end", "cases", "dcases", "rcases", "aligned", "align",
            "gather", "equation", "split", "array", "pmatrix", "bmatrix",
            "vmatrix", "matrix", "left", "right", "displaystyle", "textstyle",
            "text", "mathrm", "mathbf", "operatorname", "boxed", "quad", "qquad",
            "frac", "dfrac", "tfrac", "sqrt", "binom", "overline", "vec", "hat",
            "therefore", "because", "Rightarrow", "Leftarrow", "Leftrightarrow",
            "parallel", "perp", "angle", "triangle", "cdots", "ldots", "hline",
            "\\", "{", "}"
        ],
        allowBraces: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let flat = flattenGlyphs(nodes)
        let lower = flat.lowercased()
        for token in forbidden {
            if allowBraces && (token == "{" || token == "}") { continue }
            XCTAssertFalse(
                lower.contains(token.lowercased()),
                "解析结果不得泄漏 LaTeX 源码残字「\(token)」，实际平铺字符：\(flat)",
                file: file,
                line: line
            )
        }
    }

    private let testGlyphProvider: StrokeSynthesizer.ExternalGlyphProvider = { _, box in
        [
            [CGPoint(x: box.minX + 1, y: box.minY + 1), CGPoint(x: box.maxX - 1, y: box.maxY - 1)]
        ]
    }

    private func polylineBounds(_ polylines: [[CGPoint]]) -> CGRect {
        var rect = CGRect.null
        for line in polylines {
            for pt in line {
                rect = rect.union(CGRect(origin: pt, size: .zero))
            }
        }
        return rect
    }

    // MARK: - 1. 截图原例回归：含前后缀的 \begin{cases} 方程组零残字、带左大花括号、两行严格垂直分行且不重叠

    func testScreenshotQuadraticSystemRendersBraceAndStackedRowsWithoutLeak() {
        let line = #"\begin{cases} 16a - 4b + 4 = 0 \\ a + b + 4 = 0 \end{cases} 解得"#
        let nodes = MathInkParser.parse(line)
        assertNoLatexSourceLeak(nodes)

        // 1) AST 结构校验：必须生成左大花括号 `.brace` + 2 行方程组 + 后缀「解得」
        guard let matrixNode = nodes.first(where: {
            if case .matrix = $0 { return true }
            return false
        }), case .matrix(let rows, let leftDelim, let rightDelim, let style) = matrixNode else {
            return XCTFail("必须解析为 .matrix 方程组节点，实际：\(nodes)")
        }
        XCTAssertEqual(leftDelim, .brace, "cases 环境必须带有标准左侧大花括号")
        XCTAssertEqual(rightDelim, .none, "cases 环境右侧不得带括号")
        XCTAssertEqual(style, .cases)
        XCTAssertEqual(rows.count, 2, "必须准确拆分为 2 行方程")
        XCTAssertEqual(flattenGlyphs(rows[0][0]), "16a - 4b + 4 = 0")
        XCTAssertEqual(flattenGlyphs(rows[1][0]), "a + b + 4 = 0")
        XCTAssertTrue(flattenGlyphs(nodes).hasSuffix("解得"))

        // 2) 几何布局校验：大花括号在最左侧且跨两行高度，两行纵坐标严格分离零重叠，后缀「解得」垂直居中对齐
        let fontSize: CGFloat = 28
        let layout = MathInkLayoutEngine.layoutStyled(
            nodes: nodes,
            origin: CGPoint(x: 100, y: 200),
            fontSize: fontSize,
            maxWidth: 800,
            glyphProvider: testGlyphProvider
        )
        XCTAssertFalse(layout.bounds.isEmpty)
        // 两行方程组高度必须明显高于单行字高（至少 2.0 × fontSize）
        XCTAssertGreaterThan(layout.bounds.height, fontSize * 2.0, "两行方程组不得被挤成一行")

        // 第一笔为左侧大花括号，跨度覆盖上下两行
        guard let braceStroke = layout.polylines.first else {
            return XCTFail("应生成大花括号笔迹")
        }
        let braceRect = polylineBounds([braceStroke])
        XCTAssertGreaterThan(braceRect.height, fontSize * 1.9, "大花括号高度必须覆盖整个两行方程组")
        XCTAssertLessThan(braceRect.width, fontSize * 0.9, "大花括号宽度应紧凑自然")

        // 验证第一行与第二行各自独立渲染后在矩阵中垂直不重叠，且后缀「解得」位于大花括号中轴附近
        let row0Layout = MathInkLayoutEngine.layoutStyled(nodes: rows[0][0], origin: .zero, fontSize: fontSize * 0.94, maxWidth: 600, glyphProvider: testGlyphProvider)
        let row1Layout = MathInkLayoutEngine.layoutStyled(nodes: rows[1][0], origin: .zero, fontSize: fontSize * 0.94, maxWidth: 600, glyphProvider: testGlyphProvider)
        let row0Start = 1
        let row0End = row0Start + row0Layout.polylines.count
        let row1Start = row0End
        let row1End = row1Start + row1Layout.polylines.count
        XCTAssertLessThan(row1End, layout.polylines.count, "方程组之后必须还包含「解得」笔迹")

        let row0Rect = polylineBounds(Array(layout.polylines[row0Start..<row0End]))
        let row1Rect = polylineBounds(Array(layout.polylines[row1Start..<row1End]))
        let suffixRect = polylineBounds(Array(layout.polylines[row1End...]))

        XCTAssertLessThan(braceRect.maxX, row0Rect.minX, "大花括号必须位于首行方程左侧且留白不碰字")
        XCTAssertLessThan(braceRect.maxX, row1Rect.minX, "大花括号必须位于次行方程左侧且留白不碰字")
        XCTAssertLessThan(row0Rect.maxY + 4.0, row1Rect.minY, "第一行与第二行方程必须严格纵向分离且零重叠")
        XCTAssertGreaterThan(suffixRect.minX, max(row0Rect.maxX, row1Rect.maxX), "「解得」必须位于方程组右侧不重叠")
        XCTAssertEqual(suffixRect.midY, braceRect.midY, accuracy: fontSize * 0.35, "「解得」应与大花括号中轴自然垂直居中对齐")
    }

    func testScreenshotFullThreeLineWriteInkHasNoOverlapAcrossLines() {
        let fullText = """
        解：把 A(-4, 0)、B(1, 0) 代入 y = ax² + bx + 4，
        \\begin{cases} 16a - 4b + 4 = 0 \\\\ a + b + 4 = 0 \\end{cases} 解得
        \\therefore 二次函数的表达式为 y = -x² - 3x + 4
        """
        let lines = MathInkParser.splitLogicalLines(fullText)
        XCTAssertEqual(lines.count, 3)
        for l in lines {
            assertNoLatexSourceLeak(MathInkParser.parse(l))
        }
        XCTAssertTrue(flattenGlyphs(MathInkParser.parse(lines[2])).hasPrefix("∴"))

        let viewport = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let cmd = WriteInkCommand(
            text: fullText,
            anchor: RealtimeNormPoint(x: 0.12, y: 0.15),
            anchorMode: .viewport,
            fontSizePt: 26
        )
        let outcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(
            cmd,
            context: StrokeSynthesisAnchorContext(viewportBounds: viewport),
            externalGlyphProvider: testGlyphProvider
        )
        XCTAssertFalse(outcome.strokes.isEmpty)
        // 三行（含两行方程组）总高度至少应相当于 4 行以上字高
        XCTAssertGreaterThan(outcome.placedBounds.height, 26 * 4.2, "完整三段板书含两行方程组必须自然撑高不叠行")
    }

    func testPrefixAndSuffixAroundCasesAreVerticallyCentered() {
        let text = #"解：\begin{cases} x + y = 5 \\ x - y = 1 \end{cases} 解得"#
        let nodes = MathInkParser.parse(text)
        assertNoLatexSourceLeak(nodes)

        let fontSize: CGFloat = 28
        let layout = MathInkLayoutEngine.layoutStyled(
            nodes: nodes,
            origin: CGPoint(x: 50, y: 100),
            fontSize: fontSize,
            maxWidth: 900,
            glyphProvider: testGlyphProvider
        )
        // 前缀「解：」的笔迹在最左，大花括号紧随其后，后缀「解得」在最右
        let prefixCount = MathInkLayoutEngine.layoutStyled(nodes: MathInkParser.parse("解："), origin: .zero, fontSize: fontSize, maxWidth: 400, glyphProvider: testGlyphProvider).polylines.count
        let prefixRect = polylineBounds(Array(layout.polylines.prefix(prefixCount)))
        let braceRect = polylineBounds([layout.polylines[prefixCount]])
        let suffixCount = MathInkLayoutEngine.layoutStyled(nodes: MathInkParser.parse("解得"), origin: .zero, fontSize: fontSize, maxWidth: 400, glyphProvider: testGlyphProvider).polylines.count
        let suffixRect = polylineBounds(Array(layout.polylines.suffix(suffixCount)))

        XCTAssertLessThan(prefixRect.maxX, braceRect.minX, "前缀「解：」应位于大花括号左侧且不重叠")
        XCTAssertEqual(prefixRect.midY, braceRect.midY, accuracy: fontSize * 0.35, "前缀「解：」应与大花括号中轴垂直居中")
        XCTAssertEqual(suffixRect.midY, braceRect.midY, accuracy: fontSize * 0.35, "后缀「解得」应与大花括号中轴垂直居中")
    }

    // MARK: - 2. 三行方程组、嵌套分式/上下标/根式方程组、dcases / rcases / 分段条件

    func testThreeRowSystemAndNestedFractionsScriptsHaveZeroRowOverlap() {
        let threeRow = #"\begin{cases} x + y + z = 6 \\ 2x - y + z = 3 \\ x + 2y - z = 2 \end{cases}"#
        let nodes3 = MathInkParser.parse(threeRow)
        assertNoLatexSourceLeak(nodes3)
        guard case .matrix(let rows3, .brace, .none, .cases) = nodes3.first else {
            return XCTFail("3 行方程组必须解析为带左大花括号的 3 行 .matrix")
        }
        XCTAssertEqual(rows3.count, 3)

        let fontSize: CGFloat = 26
        let layout3 = MathInkLayoutEngine.layoutStyled(nodes: nodes3, origin: .zero, fontSize: fontSize, maxWidth: 800, glyphProvider: testGlyphProvider)
        let brace3 = polylineBounds([layout3.polylines[0]])
        XCTAssertGreaterThan(brace3.height, fontSize * 3.1, "3 行方程组的大花括号必须覆盖全部 3 行")

        // 含嵌套上下分式、上下标与根式的方程组
        let nested = #"\begin{dcases} \frac{x^2}{4} + y_1 = \frac{5}{2} \\ \sqrt{x_1 + 1} - \frac{y}{3} = 0 \end{dcases}"#
        let nodesNested = MathInkParser.parse(nested)
        assertNoLatexSourceLeak(nodesNested)
        guard case .matrix(let nestedRows, .brace, .none, .cases) = nodesNested.first else {
            return XCTFail("dcases 必须解析为左大花括号 .matrix")
        }
        XCTAssertEqual(nestedRows.count, 2)
        XCTAssertTrue(nestedRows[0][0].contains(where: { if case .fraction = $0 { return true }; return false }))
        XCTAssertTrue(nestedRows[1][0].contains(where: { if case .sqrt = $0 { return true }; return false }))

        let layoutNested = MathInkLayoutEngine.layoutStyled(nodes: nodesNested, origin: .zero, fontSize: fontSize, maxWidth: 800, glyphProvider: testGlyphProvider)
        let r0Count = MathInkLayoutEngine.layoutStyled(nodes: nestedRows[0][0], origin: .zero, fontSize: fontSize * 0.94, maxWidth: 600, glyphProvider: testGlyphProvider).polylines.count
        let r1Count = MathInkLayoutEngine.layoutStyled(nodes: nestedRows[1][0], origin: .zero, fontSize: fontSize * 0.94, maxWidth: 600, glyphProvider: testGlyphProvider).polylines.count
        let r0Rect = polylineBounds(Array(layoutNested.polylines[1..<(1 + r0Count)]))
        let r1Rect = polylineBounds(Array(layoutNested.polylines[(1 + r0Count)..<(1 + r0Count + r1Count)]))
        XCTAssertLessThan(r0Rect.maxY + 4.0, r1Rect.minY, "含嵌套上下分式与根式的两行方程必须零重叠")

        // 分段函数（含 & 与 \text{...}）
        let piecewise = #"f(x) = \begin{cases} x^2, & \text{if } x \ge 0 \\ -x, & \text{if } x < 0 \end{cases}"#
        let pwNodes = MathInkParser.parse(piecewise)
        assertNoLatexSourceLeak(pwNodes)
        let pwFlat = flattenGlyphs(pwNodes)
        XCTAssertTrue(pwFlat.contains("if x ≥ 0"))
        XCTAssertTrue(pwFlat.contains("if x < 0"))
        XCTAssertFalse(pwFlat.contains("&"), "分段函数对齐符 & 不得泄漏到画布")
    }

    // MARK: - 3. \left\{\begin{aligned}...\end{aligned}\right. 与 \left\{\begin{array}{...}...\end{array}\right.

    func testLeftBraceAlignedAndArrayEnvironmentsSingleAndMultiline() {
        let alignedSystem = #"\left\{\begin{aligned} 16a - 4b + 4 &= 0 \\ a + b + 4 &= 0 \end{aligned}\right."#
        let alignedNodes = MathInkParser.parse(alignedSystem)
        assertNoLatexSourceLeak(alignedNodes)
        XCTAssertFalse(flattenGlyphs(alignedNodes).contains("."), "\\right. 的占位点不得残留为句点")
        guard case .matrix(let aRows, .brace, .none, .aligned) = alignedNodes.first else {
            return XCTFail("\\left\\{\\begin{aligned}...\\end{aligned}\\right. 应生成带左大花括号的 .aligned 矩阵，实际：\(alignedNodes)")
        }
        XCTAssertEqual(aRows.count, 2)
        XCTAssertEqual(aRows[0].count, 2)
        XCTAssertEqual(flattenGlyphs(aRows[0][0]), "16a - 4b + 4")
        XCTAssertEqual(flattenGlyphs(aRows[0][1]), "= 0")
        XCTAssertEqual(flattenGlyphs(aRows[1][0]), "a + b + 4")
        XCTAssertEqual(flattenGlyphs(aRows[1][1]), "= 0")

        // 多行换行书写版 \left\{\n\begin{aligned}\n...\n\end{aligned}\n\right.
        let multilineAligned = """
        解得：
        \\left\\{
        \\begin{aligned}
        x + y &= 5 \\\\
        x - y &= 1
        \\end{aligned}
        \\right.
        """
        let logical = MathInkParser.splitLogicalLines(multilineAligned)
        XCTAssertEqual(logical.count, 2, "多行 \\left\\{...\\begin{aligned}...\\end{aligned}\\right. 必须合并为单个逻辑行而不被 \\n 撕裂")
        let multiNodes = MathInkParser.parse(logical[1])
        assertNoLatexSourceLeak(multiNodes)
        guard case .matrix(let mRows, .brace, .none, .aligned) = multiNodes.first else {
            return XCTFail("多行 \\left\\{\\begin{aligned}...\\end{aligned}\\right. 应正确组装为大括号方程组")
        }
        XCTAssertEqual(mRows.count, 2)

        // \left\{\begin{array}{l}...\end{array}\right. 与带分式的 \left(\begin{array}{cc}...\end{array}\right)
        let arraySystem = #"\left\{\begin{array}{l} 2x + y = 7 \\ x - y = 2 \end{array}\right."#
        let arrNodes = MathInkParser.parse(arraySystem)
        assertNoLatexSourceLeak(arrNodes)
        XCTAssertFalse(flattenGlyphs(arrNodes).contains("l"), "array 列格式 {l} 不得泄漏字母 l")
        guard case .matrix(let arrRows, .brace, .none, .cases) = arrNodes.first else {
            return XCTFail("\\left\\{\\begin{array}{l}...\\end{array}\\right. 必须渲染为左大花括号方程组")
        }
        XCTAssertEqual(arrRows.count, 2)

        let arrayMatrix = #"\left(\begin{array}{cc} x^2 / 2.25 & 0 \\ 0 & 1/3 \end{array}\right)"#
        let arrMatNodes = MathInkParser.parse(arrayMatrix)
        assertNoLatexSourceLeak(arrMatNodes)
        XCTAssertFalse(flattenGlyphs(arrMatNodes).contains("cc"), "array 列格式 {cc} 不得泄漏")
        guard case .matrix(let matRows, .paren, .paren, .matrix) = arrMatNodes.first else {
            return XCTFail("\\left(\\begin{array}{cc}...\\end{array}\\right) 必须带大圆括号")
        }
        XCTAssertEqual(matRows.count, 2)
        XCTAssertTrue(matRows[0][0].contains(where: { if case .fraction = $0 { return true }; return false }), "array 单元格内斜杠小数分式 x^2 / 2.25 仍须转为上下分式")
        XCTAssertTrue(matRows[1][1].contains(where: { if case .fraction = $0 { return true }; return false }))
    }

    // MARK: - 4. 全量 LaTeX 环境与命令零泄漏覆盖

    func testAllMatrixAlignGatherAndLatexCommandsNeverLeak() {
        let envInputs: [(String, MathInkDelimiter, MathInkDelimiter)] = [
            (#"\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}"#, .paren, .paren),
            (#"\begin{bmatrix} a & b \\ c & d \end{bmatrix}"#, .bracket, .bracket),
            (#"\begin{Bmatrix} 1 & 0 \\ 0 & 1 \end{Bmatrix}"#, .brace, .brace),
            (#"\begin{vmatrix} 2 & 1 \\ 5 & 3 \end{vmatrix}"#, .pipe, .pipe),
            (#"\begin{Vmatrix} u & v \\ w & z \end{Vmatrix}"#, .doublePipe, .doublePipe),
            (#"\begin{matrix} 1 & 2 \\ 3 & 4 \end{matrix}"#, .none, .none),
            (#"\begin{align*} y &= x^2 + 1 \\ &= (x+1)^2 - 2x \end{align*}"#, .none, .none),
            (#"\begin{gather} a + b = 3 \\ a - b = 1 \end{gather}"#, .none, .none),
            (#"\begin{split} S &= \frac{1}{2}bh \\ &= 6 \end{split}"#, .none, .none)
        ]

        for (src, expLeft, expRight) in envInputs {
            let nodes = MathInkParser.parse(src)
            assertNoLatexSourceLeak(nodes)
            guard case .matrix(let rows, let left, let right, _) = nodes.first else {
                XCTFail("环境应解析为 .matrix：\(src)")
                continue
            }
            XCTAssertEqual(left, expLeft, "左定界符不匹配：\(src)")
            XCTAssertEqual(right, expRight, "右定界符不匹配：\(src)")
            XCTAssertEqual(rows.count, 2, "行数不匹配：\(src)")

            let layout = MathInkLayoutEngine.layoutStyled(nodes: nodes, origin: .zero, fontSize: 24, maxWidth: 600, glyphProvider: testGlyphProvider)
            XCTAssertFalse(layout.polylines.isEmpty, "环境应产出非空笔迹：\(src)")
            XCTAssertGreaterThan(layout.bounds.height, 24 * 1.9, "两行环境不得压成单行：\(src)")
        }

        // \begin{equation}...\end{equation} 单行公式与行距 \\[6pt] / 区间 [a, b] 保护
        let eqNodes = MathInkParser.parse(#"\begin{equation*} \displaystyle E = mc^2 \end{equation*}"#)
        assertNoLatexSourceLeak(eqNodes)
        XCTAssertEqual(flattenGlyphs(eqNodes), "E = mc2")

        let spacingBreak = #"\begin{cases} x \in [0, 1] \\[6pt] [a, b] \subset \mathbb{R} \\ \end{cases}"#
        let spacingNodes = MathInkParser.parse(spacingBreak)
        assertNoLatexSourceLeak(spacingNodes)
        guard case .matrix(let spRows, .brace, .none, .cases) = spacingNodes.first else {
            return XCTFail("带 \\[6pt] 与末尾 \\\\ 的 cases 应产出 2 行非空方程")
        }
        XCTAssertEqual(spRows.count, 2, "末尾多余 \\\\ 不得产生空行")
        if spRows.count >= 2 {
            XCTAssertFalse(flattenGlyphs(spRows[1][0]).contains("6pt"), "行距参数 [6pt] 不得泄漏")
            XCTAssertTrue(flattenGlyphs(spRows[1][0]).contains("[a, b]"), "第二行开头的真实区间 [a, b] 不得被误吞")
        }

        // 常见命令全覆盖：\text / \mathrm / \mathbf / \operatorname / \boxed / \quad / \qquad / \, \; \: \! / \sqrt[3] / \binom / \overline / \vec / \not= / 希腊字母 / 函数名 / 未知命令
        let richLatex = #"\displaystyle \text{当 } x \neq 0 \text{ 时，} \mathrm{d}y = \mathbf{A}\vec{v} + \overline{AB} + \sqrt[3]{8} + \binom{n}{k} + \boxed{\dfrac{\sin x}{\log_2 x}} \quad \qquad \, \; \: \! \operatorname{sgn}(x) \not= 0 \allowbreak \unknownmacro"#
        let richNodes = MathInkParser.parse(richLatex)
        assertNoLatexSourceLeak(richNodes, forbidden: [
            "displaystyle", "text", "mathrm", "mathbf", "vec", "overline", "sqrt",
            "binom", "boxed", "dfrac", "quad", "qquad", "operatorname", "not",
            "allowbreak", "unknownmacro", "\\", "{", "}"
        ])
        let richFlat = flattenGlyphs(richNodes)
        XCTAssertTrue(richFlat.contains("当 x ≠ 0 时，"))
        XCTAssertTrue(richFlat.contains("sin x"))
        XCTAssertTrue(richFlat.contains("log2 x"))
        XCTAssertTrue(richFlat.contains("sgn(x)"))
        XCTAssertTrue(richNodes.contains(where: { if case .nthRoot = $0 { return true }; return false }))
        XCTAssertTrue(richNodes.contains(where: { if case .boxed = $0 { return true }; return false }))
        XCTAssertTrue(richNodes.contains(where: { if case .accent(.vec, _) = $0 { return true }; return false }))
        XCTAssertTrue(richNodes.contains(where: { if case .accent(.overline, _) = $0 { return true }; return false }))
    }

    // MARK: - 5. JSON 单反斜杠 / 少打双反斜杠 / 控制字符污染 / 半残缺环境 / Markdown 围栏与定界符兜底

    func testMalformedJSONSingleBackslashAndTruncatedCasesAndDelimiters() {
        // 5.1) 标准双反斜杠 JSON（注意 \\\\ -> \\）
        var parser1 = RealtimeNDJSONActionParser()
        let properJSON = #"{"tool":"write_ink","text":"\\begin{cases} 16a - 4b + 4 = 0 \\\\ a + b + 4 = 0 \\end{cases} 解得"}"#
        let items1 = parser1.feed(properJSON)
        guard case .writeInk(let cmd1)? = items1.first?.action else {
            return XCTFail("标准双反斜杠 JSON 应解析为 write_ink")
        }
        let nodes1 = MathInkParser.parse(cmd1.text)
        assertNoLatexSourceLeak(nodes1)
        guard case .matrix(let rows1, .brace, .none, .cases) = nodes1.first else {
            return XCTFail("标准 JSON 方程组应产出左大花括号 2 行")
        }
        XCTAssertEqual(rows1.count, 2)

        // 5.2) 模型漏双写单反斜杠 JSON（\begin 触发 \b、\end 非法转义触发 sanitizeMalformedJSONString、\\ 解码为单反斜杠）
        var parser2 = RealtimeNDJSONActionParser()
        let singleSlashJSON = #"{"tool":"write_ink","text":"\begin{cases} 16a - 4b + 4 = 0 \\ a + b + 4 = 0 \end{cases} 解得"}"#
        let items2 = parser2.feed(singleSlashJSON)
        guard case .writeInk(let cmd2)? = items2.first?.action else {
            return XCTFail("单反斜杠 \\begin{cases} JSON 应被宽松修复并解析为 write_ink")
        }
        let nodes2 = MathInkParser.parse(cmd2.text)
        assertNoLatexSourceLeak(nodes2)
        guard case .matrix(let rows2, .brace, .none, .cases) = nodes2.first else {
            return XCTFail("单反斜杠 JSON 方程组也必须还原为左大花括号 2 行，实际 text=\(cmd2.text.debugDescription)")
        }
        XCTAssertEqual(rows2.count, 2)

        // 5.3) 控制字符直接污染（JSONSerialization 已将 \begin 解码成 \u{0008}egin，且 \\ 解码成单反斜杠空格）
        let controlCorrupted = "\u{0008}egin{cases} 16a - 4b + 4 = 0 \\ a + b + 4 = 0 \\end{cases} 解得"
        let nodes3 = MathInkParser.parse(controlCorrupted)
        assertNoLatexSourceLeak(nodes3)
        guard case .matrix(let rows3, .brace, .none, .cases) = nodes3.first else {
            return XCTFail("控制字符 \\u{0008}egin 污染必须自动还原为左大花括号 2 行")
        }
        XCTAssertEqual(rows3.count, 2)

        // 5.4) 半残缺未闭合 \begin{cases}、孤立 \end{cases}、空 \begin{cases}\end{cases}
        let unclosed = #"\begin{cases} 16a - 4b + 4 = 0 \\ a + b + 4 = 0"#
        let unclosedNodes = MathInkParser.parse(unclosed)
        assertNoLatexSourceLeak(unclosedNodes)
        guard case .matrix(let uRows, .brace, .none, .cases) = unclosedNodes.first else {
            return XCTFail("未闭合的半残缺 \\begin{cases} 仍应优雅渲染为大括号 2 行方程组")
        }
        XCTAssertEqual(uRows.count, 2)

        let strayEnd = #"a + b + 4 = 0 \end{cases} 解得"#
        let strayNodes = MathInkParser.parse(strayEnd)
        assertNoLatexSourceLeak(strayNodes)
        XCTAssertEqual(flattenGlyphs(strayNodes), "a + b + 4 = 0  解得")

        let emptyCases = #"\begin{cases} \end{cases}"#
        XCTAssertTrue(MathInkParser.parse(emptyCases).isEmpty)

        // 5.5) Markdown 数学定界符 $$...$$、$...$、\[...\]、\(...\) 与代码围栏
        let fenced = """
        ```latex
        $$
        \\begin{cases}
        x = 1 \\\\
        y = 2
        \\end{cases}
        $$
        ```
        """
        let cleanFenced = RealtimeFallbackActionSynthesizer.sanitizeCanvasInkText(fenced)
        let fencedLines = MathInkParser.splitLogicalLines(cleanFenced)
        XCTAssertEqual(fencedLines.count, 1)
        let fencedNodes = MathInkParser.parse(fencedLines[0])
        assertNoLatexSourceLeak(fencedNodes)
        guard case .matrix(let fRows, .brace, .none, .cases) = fencedNodes.first else {
            return XCTFail("代码围栏 + $$ 包裹的 cases 必须优雅渲染为大括号 2 行")
        }
        XCTAssertEqual(fRows.count, 2)

        let inlineDelims = #"\( x^2 + 1 \) 和 \[ \frac{a}{b} \]"#
        let delimNodes = MathInkParser.parse(inlineDelims)
        assertNoLatexSourceLeak(delimNodes)
        XCTAssertFalse(flattenGlyphs(delimNodes).contains("["))
        XCTAssertFalse(flattenGlyphs(delimNodes).contains("]"))
        XCTAssertFalse(flattenGlyphs(delimNodes).contains("("))
        XCTAssertFalse(flattenGlyphs(delimNodes).contains(")"))

        // 5.6) 便签多行 \begin{cases} 合成（验证 synthesizeStickyNoteInk 也接入了 splitLogicalLines）
        let stickyText = "解：代入得\n\\begin{cases}\n16a - 4b + 4 = 0 \\\\\na + b + 4 = 0\n\\end{cases}\n解得 a = -1, b = -3"
        let stickySynth = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: stickyText,
            noteRect: CGRect(x: 0, y: 0, width: 340, height: 220),
            externalGlyphProvider: testGlyphProvider
        )
        XCTAssertFalse(stickySynth.strokes.isEmpty)
        XCTAssertGreaterThan(stickySynth.inkBounds.height, 80)

        // 5.7) OpenAI Realtime function_call_arguments.done 带未双写单反斜杠 \begin{cases} 也能宽松还原
        var oaiNames: [String: String] = [:]
        var oaiBuffers: [String: String] = [:]
        let oaiRaw = ##"{"type":"response.function_call_arguments.done","call_id":"fc_cases","name":"write_ink","arguments":"{\"text\":\"\\begin{cases} 16a - 4b + 4 = 0 \\\\ a + b + 4 = 0 \\end{cases}\"}"}"##
        let oaiEvents = OpenAIRealtimeTransport.parseServerEvent(
            oaiRaw,
            partialNames: &oaiNames,
            partialBuffers: &oaiBuffers
        )
        if case .actionCommitted(_, .writeInk(let oaiCmd))? = oaiEvents.first {
            let oaiNodes = MathInkParser.parse(oaiCmd.text)
            assertNoLatexSourceLeak(oaiNodes)
            guard case .matrix(let oaiRows, .brace, .none, .cases) = oaiNodes.first else {
                return XCTFail("OpenAI Realtime 通道收到的 cases 也应还原为大括号 2 行方程组")
            }
            XCTAssertEqual(oaiRows.count, 2)
        } else {
            XCTFail("OpenAI Realtime function_call_arguments.done 应成功解析为 write_ink")
        }

        // 5.8) 口语 TTS 清洗也不得读出 begin / end / cases
        let spoken = SpokenMathTextNormalizer.normalizeForSpeech(#"列方程组 \begin{cases} 16a - 4b + 4 = 0 \\ a + b + 4 = 0 \end{cases} \therefore a = -1"#)
        XCTAssertFalse(spoken.lowercased().contains("begin"))
        XCTAssertFalse(spoken.lowercased().contains("end"))
        XCTAssertFalse(spoken.lowercased().contains("cases"))
        XCTAssertTrue(spoken.contains("所以"))
    }

    // MARK: - 5B. 验收官发现的 5 类边界缺陷全回归（\u 命令、\r/\t/\n 误伤防护、货币 $/转义 \$、/ 与长命令前缀碰撞、TTS 箭头与贪婪正则）

    func testVerifierEdgeCasesUnicodeEscapeControlCharsCurrencyPrefixCollisionAndTTS() {
        // 1) 单反斜杠 \u 类 LaTeX 命令（\underline / \uparrow / \underbrace / \upsilon）不再被 JSON 丢弃，同时合法 \u4e2d 仍保留
        for (rawJSON, expectedCheck): (String, ([MathInkNode]) -> Bool) in [
            (#"{"tool":"write_ink","text":"\underline{AB} = 5"}"#, { nodes in
                nodes.contains(where: { if case .accent(.underline, _) = $0 { return true }; return false })
            }),
            (#"{"tool":"write_ink","text":"y \uparrow \infty"}"#, { nodes in
                self.flattenGlyphs(nodes).contains("↑") && self.flattenGlyphs(nodes).contains("∞")
            }),
            (#"{"tool":"write_ink","text":"\underbrace{a+b} = c"}"#, { nodes in
                let f = self.flattenGlyphs(nodes); return f.contains("a+b = c") && !f.contains("underbrace")
            }),
            (#"{"tool":"write_ink","text":"\upsilon = 1"}"#, { nodes in
                self.flattenGlyphs(nodes).contains("υ = 1")
            }),
            (#"{"tool":"write_ink","text":"\u4e2d\u6587 = 1"}"#, { nodes in
                self.flattenGlyphs(nodes) == "中文 = 1"
            })
        ] {
            var parser = RealtimeNDJSONActionParser()
            let items = parser.feed(rawJSON)
            guard case .writeInk(let cmd)? = items.first?.action else {
                XCTFail("NDJSON 应成功解析：\(rawJSON)")
                continue
            }
            let nodes = MathInkParser.parse(cmd.text)
            assertNoLatexSourceLeak(nodes, forbidden: ["underline", "uparrow", "underbrace", "upsilon", "\\", "{", "}"])
            XCTAssertTrue(expectedCheck(nodes), "解析结果不符预期：\(rawJSON) -> \(self.flattenGlyphs(nodes))")
        }
        // OpenAI Realtime 单反斜杠 \underline 也不得静默丢弃
        var oaiNames: [String: String] = [:]
        var oaiBuffers: [String: String] = [:]
        let oaiUnderline = #"{"type":"response.function_call_arguments.done","call_id":"fc_u","name":"write_ink","arguments":"{\"text\":\"\\underline{AB} = 5\"}"}"#
        let oaiUnderlineEvents = OpenAIRealtimeTransport.parseServerEvent(oaiUnderline, partialNames: &oaiNames, partialBuffers: &oaiBuffers)
        if case .actionCommitted(_, .writeInk(let cmd))? = oaiUnderlineEvents.first {
            let nodes = MathInkParser.parse(cmd.text)
            XCTAssertTrue(nodes.contains(where: { if case .accent(.underline, _) = $0 { return true }; return false }))
        } else {
            XCTFail("OpenAI Realtime 带单反斜杠 \\underline{AB} 不得被丢弃")
        }

        // 2a) JSON 单反斜杠 \ne / \nu / \nexists / \newline / \to 正确还原
        var neParser = RealtimeNDJSONActionParser()
        let neItems = neParser.feed(#"{"tool":"write_ink","text":"\begin{cases} x \ne 0 \\ y = 1 \end{cases}"}"#)
        guard case .writeInk(let neCmd)? = neItems.first?.action else {
            return XCTFail("\\ne 单反斜杠 cases 应解析成功")
        }
        let neNodes = MathInkParser.parse(neCmd.text)
        assertNoLatexSourceLeak(neNodes)
        guard case .matrix(let neRows, .brace, .none, .cases) = neNodes.first else {
            return XCTFail("应生成左大花括号 2 行方程组")
        }
        XCTAssertEqual(neRows.count, 2)
        XCTAssertEqual(flattenGlyphs(neRows[0][0]), "x ≠ 0")
        XCTAssertEqual(flattenGlyphs(neRows[1][0]), "y = 1")

        var nuParser = RealtimeNDJSONActionParser()
        let nuItems = nuParser.feed(#"{"tool":"write_ink","text":"\nu = 2"}"#)
        guard case .writeInk(let nuCmd)? = nuItems.first?.action else {
            return XCTFail("\\nu 单反斜杠 JSON 应解析成功")
        }
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse(nuCmd.text)), "ν = 2")

        // 2b) 普通 \r / \t / \n 正文绝不被误改写成数学符号或吞字
        let crLines = MathInkParser.splitLogicalLines("Step 1\rSolve x = 1")
        XCTAssertEqual(crLines, ["Step 1", "Solve x = 1"], "裸 \\r 后的普通英文词 Solve 必须保留为换行而非被吞掉")
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse("Col1\tan example")), "Col1 an example", "真实制表符 \\t + an example 不得误改为 tan")
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse("Point\to origin")), "Point o origin", "真实制表符 \\t + o origin 不得误改为 →")
        let midLines = MathInkParser.splitLogicalLines("Step 1\nmid point")
        XCTAssertEqual(midLines, ["Step 1", "mid point"])
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse(midLines[1])), "mid point", "普通换行行首 mid point 不得误改为 ∤")
        let egLines = MathInkParser.splitLogicalLines("Example\neg. x = 1")
        XCTAssertEqual(egLines, ["Example", "eg. x = 1"])
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse(egLines[1])), "eg. x = 1", "普通换行行首 eg. 不得误改为 ¬.")

        // 3) 货币 $ 与转义 \$ 保护，同时成对数学定界符 $...$ 仍正常剥离
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse(#"\$100"#)), "$100")
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse(#"\$x"#)), "$x")
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse("价格 $100")), "价格 $100")
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse("从 $100 到 $200")), "从 $100 到 $200")
        XCTAssertEqual(flattenGlyphs(MathInkParser.parse("面积 $S = x^2$，共 $50")), "面积 S = x2，共 $50")

        // 4a) 同行含 `/` 与长 LaTeX 命令时不发生 formatPlainMath 前缀碰撞
        let cdotsFlat = flattenGlyphs(MathInkParser.parse(#"1/2 + 1/4 + \cdots + 1/8"#))
        XCTAssertTrue(cdotsFlat.contains("…") && !cdotsFlat.contains("s"), "1/2 + \\cdots 不得泄漏 ·s，实际：\(cdotsFlat)")
        let leqslantFlat = flattenGlyphs(MathInkParser.parse(#"y = 1/2 x, x \leqslant 4"#))
        XCTAssertTrue(leqslantFlat.contains("≤") && !leqslantFlat.contains("slant"), "\\leqslant 不得泄漏 ≤slant，实际：\(leqslantFlat)")
        let geqslantFlat = flattenGlyphs(MathInkParser.parse(#"y = 1/2 x, x \geqslant 0"#))
        XCTAssertTrue(geqslantFlat.contains("≥") && !geqslantFlat.contains("slant"), "\\geqslant 不得泄漏 ≥slant，实际：\(geqslantFlat)")
        let simeqFlat = flattenGlyphs(MathInkParser.parse(#"1/2 + x \simeq y"#))
        XCTAssertTrue(simeqFlat.contains("≃") && !simeqFlat.contains("eq"), "\\simeq 不得泄漏 ∽eq，实际：\(simeqFlat)")

        // 4b) \overleftrightarrow 与 \overleftarrow 均支持矢量箭头渲染
        let arrowsNodes = MathInkParser.parse(#"\overleftrightarrow{AB} + \overleftarrow{CD}"#)
        assertNoLatexSourceLeak(arrowsNodes, forbidden: ["overleftrightarrow", "overleftarrow", "\\", "{", "}"])
        XCTAssertTrue(arrowsNodes.contains(where: { if case .accent(.overleftrightarrow, _) = $0 { return true }; return false }))
        XCTAssertTrue(arrowsNodes.contains(where: { if case .accent(.overleftarrow, _) = $0 { return true }; return false }))
        let arrowsLayout = MathInkLayoutEngine.layoutStyled(nodes: arrowsNodes, origin: .zero, fontSize: 26, maxWidth: 400, glyphProvider: testGlyphProvider)
        XCTAssertFalse(arrowsLayout.polylines.isEmpty)

        // 5) TTS 口语清洗：不截断箭头、覆盖常见 LaTeX 命令、不误吞 {x+1} 与区间 [a, b]、单反斜杠环境行间补逗号停顿
        let arrowSpeech = SpokenMathTextNormalizer.normalizeForSpeech(#"当 x \rightarrow 0 时，y \leftarrow 1，x \leftrightarrow y"#)
        XCTAssertFalse(arrowSpeech.lowercased().contains("arrow"), "箭头不得被 \\left/\\right 截断成英文：\(arrowSpeech)")
        XCTAssertTrue(arrowSpeech.contains("到"))
        XCTAssertTrue(arrowSpeech.contains("来自"))
        XCTAssertTrue(arrowSpeech.contains("等价于"))

        let richSpeech = SpokenMathTextNormalizer.normalizeForSpeech(#"\textbf{x} \in \mathbb{R} \Rightarrow \sqrt[3]{8} = 2，\angle A = 90^\circ，\triangle ABC 中 AB \perp CD \parallel EF"#)
        for bad in ["textbf", "mathbb", "Rightarrow", "sqrt", "angle", "circ", "triangle", "perp", "parallel"] {
            XCTAssertFalse(richSpeech.contains(bad), "TTS 不得裸读英文 \(bad)，实际：\(richSpeech)")
        }
        XCTAssertTrue(richSpeech.contains("属于"))
        XCTAssertTrue(richSpeech.contains("推出"))
        XCTAssertTrue(richSpeech.contains("3次根号8"))
        XCTAssertTrue(richSpeech.contains("90度"))
        XCTAssertTrue(richSpeech.contains("垂直于"))
        XCTAssertTrue(richSpeech.contains("平行于"))

        let braceBodySpeech = SpokenMathTextNormalizer.normalizeForSpeech(#"\begin{cases}{x+1}=0 \\ y=2 \end{cases}"#)
        XCTAssertTrue(braceBodySpeech.contains("x加1等于0"), "不得误吞 \\begin{cases} 后的正文 {x+1}：\(braceBodySpeech)")

        let intervalSpeech = SpokenMathTextNormalizer.normalizeForSpeech(#"\begin{cases} x \in [0, 1] \\[a, b] \subset \mathbb{R} \end{cases}"#)
        XCTAssertTrue(intervalSpeech.contains("[a, b]"), "不得把非长度方括号 [a, b] 当 \\\\ 行距误吞：\(intervalSpeech)")

        let singleSlashSpeech = SpokenMathTextNormalizer.normalizeForSpeech("\u{0008}egin{cases} 16a - 4b + 4 = 0 \\ 16a + 4b = 0 \\end{cases}")
        XCTAssertTrue(singleSlashSpeech.contains("0，16a") || singleSlashSpeech.contains("0， 16a"), "单反斜杠退化换行也须补逗号停顿防粘连：\(singleSlashSpeech)")
    }

    // MARK: - 6. 真实 CJK 骨架 + 矢量数学排版视觉自检（按需导出 PNG 验收，默认不落盘）

    func testVisualRenderPreviewWhenRequested() throws {
        let viewport = CGRect(x: 0, y: 0, width: 1120, height: 860)
        let samples: [(String, CGFloat, String)] = [
            (
                """
                解：把 A(-4, 0)、B(1, 0) 代入 y = ax² + bx + 4，
                \\begin{cases} 16a - 4b + 4 = 0 \\\\ a + b + 4 = 0 \\end{cases} 解得
                \\therefore 二次函数的表达式为 y = -x² - 3x + 4
                """,
                0.06,
                "#1C1E22"
            ),
            (
                #"解：\left\{\begin{aligned} 16a - 4b + 4 &= 0 \\ a + b + 4 &= 0 \end{aligned}\right. \Rightarrow a = -1, b = -3"#,
                0.34,
                "#1E4FB8"
            ),
            (
                #"f(x) = \begin{dcases} \frac{x^2}{4} + y_1, & \text{if } x \ge 0 \\ \sqrt[3]{x - 1}, & \text{if } x < 0 \end{dcases}"#,
                0.55,
                "#1F6B4E"
            ),
            (
                #"A = \begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}, \quad \boxed{y = -x^2 - 3x + 4}"#,
                0.78,
                "#C83E37"
            )
        ]

        var allStrokes: [SynthesizedStroke] = []
        for (text, yNorm, color) in samples {
            var cmd = WriteInkCommand(
                text: text,
                anchor: RealtimeNormPoint(x: 0.05, y: yNorm),
                anchorMode: .viewport,
                colorHex: color,
                fontSizePt: 26
            )
            cmd.exactPlacement = true
            let out = StrokeSynthesizer.synthesizeWriteInkWithOutcome(
                cmd,
                context: StrokeSynthesisAnchorContext(viewportBounds: viewport)
            )
            XCTAssertFalse(out.strokes.isEmpty)
            allStrokes.append(contentsOf: out.strokes)
        }

        #if canImport(ImageIO)
        if let outPath = ProcessInfo.processInfo.environment["SKYDIVE_LATEX_PREVIEW_PATH"], !outPath.isEmpty {
            let scale: CGFloat = 2.0
            let w = Int(viewport.width * scale)
            let h = Int(viewport.height * scale)
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.setFillColor(red: 0.99, green: 0.985, blue: 0.97, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            // 翻转 Y 轴以匹配屏幕左上为原点的笔迹坐标
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: scale, y: -scale)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for stroke in allStrokes where !stroke.points.isEmpty {
                let cleaned = stroke.colorHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                let val = UInt32(cleaned.prefix(6), radix: 16) ?? 0x1C1E22
                let r = CGFloat((val >> 16) & 0xFF) / 255.0
                let g = CGFloat((val >> 8) & 0xFF) / 255.0
                let b = CGFloat(val & 0xFF) / 255.0
                ctx.setStrokeColor(red: r, green: g, blue: b, alpha: stroke.opacity)
                ctx.setLineWidth(stroke.lineWidth)
                ctx.beginPath()
                ctx.move(to: stroke.points[0].location)
                if stroke.points.count == 1 {
                    ctx.addLine(to: CGPoint(x: stroke.points[0].location.x + 0.5, y: stroke.points[0].location.y + 0.5))
                } else {
                    for pt in stroke.points.dropFirst() {
                        ctx.addLine(to: pt.location)
                    }
                }
                ctx.strokePath()
            }
            if let cgImage = ctx.makeImage() {
                let url = URL(fileURLWithPath: outPath)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, cgImage, nil)
                    CGImageDestinationFinalize(dest)
                }
            }
        }
        #endif
    }
}
