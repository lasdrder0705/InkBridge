import XCTest
import CoreGraphics
@testable import OwlLuna

/// 固定文字框以排除 Vision 在不同系统版本上的识别差异，图示使用真实位图墨迹。
final class LessonImageAnalysisTests: XCTestCase {
    private let size = CGSize(width: 1000, height: 700)

    private func word(_ text: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int = 26, confidence: Double = 0.86) -> LessonOCRTextBox {
        let rect = CGRect(x: x, y: y, width: w, height: h)
        return LessonOCRTextBox(text: text,
            boundingBoxUV: rect.applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height)),
            confidence: confidence)
    }

    private func analyze(_ words: [LessonOCRTextBox], draw: (CGContext) -> Void = { _ in }) throws -> LessonImageAnalysis {
        let w = Int(size.width), h = Int(size.height)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setShouldAntialias(false)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.setStrokeColor(gray: 1, alpha: 1)
        ctx.setLineWidth(2)
        for line in words {
            let r = pixels(line.boundingBoxUV)
            for x in stride(from: r.minX, to: r.maxX - 5, by: 12) {
                ctx.fill(CGRect(x: x, y: r.minY, width: 5, height: r.height))
            }
        }
        draw(ctx)
        let bytes = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
        let ink = Array(UnsafeBufferPointer(start: bytes, count: w * h))
        return LessonImageAnalysis.analyze(ink: ink, width: w, height: h, textBoxes: words)
    }

    private func pixels(_ rect: CGRect) -> CGRect {
        rect.applying(CGAffineTransform(scaleX: size.width, y: size.height))
    }

    private func axes(_ ctx: CGContext, x: CGFloat, y: CGFloat) {
        ctx.strokeEllipse(in: CGRect(x: x + 38, y: y + 31, width: 186, height: 108))
        ctx.strokeLineSegments(between: [
            CGPoint(x: x, y: y + 85), CGPoint(x: x + 260, y: y + 85),
            CGPoint(x: x + 130, y: y), CGPoint(x: x + 130, y: y + 170)
        ])
        // 模拟 Vision 漏识的轴端文字，仍应包含在图内。
        ctx.fill(CGRect(x: x + 265, y: y + 92, width: 9, height: 13))
    }

    func testSideBySideQuestionExcludesHeaderControlsAndNextQuestion() throws {
        let words = [
            word("章节标题与工具栏", 45, 28, 829, 45), word("例题 12", 55, 125, 156),
            word("如图所示，已知曲线", 55, 210, 240), word("的焦点分别为", 415, 210, 190),
            word("两个定点，作直线与曲线相交于两点", 55, 266, 553),
            word("求三角形的周长。", 55, 322, 315),
            word("A", 754, 220, 13, 16), word("图 2-4", 782, 398, 64, 18),
            word("查看提示", 58, 458, 117), word("例题 13", 55, 565, 156),
            word("下一个问题的文字很长，但与图无关。", 52, 627, 883)
        ]
        let result = try analyze(words) { ctx in
            ctx.fill(CGRect(x: 20, y: 21, width: 935, height: 63))
            ctx.fill(CGRect(x: 45, y: 117, width: 212, height: 42))
            ctx.fill(CGRect(x: 45, y: 557, width: 212, height: 42))
            // 分子与分母未被 OCR 返回时，不能将公式两侧分成两题。
            ctx.fill(CGRect(x: 325, y: 221, width: 53, height: 2))
            ctx.fill(CGRect(x: 335, y: 196, width: 22, height: 18))
            axes(ctx, x: 665, y: 198)
        }
        let figure = pixels(try XCTUnwrap(result.figureRectUV))
        let body = pixels(try XCTUnwrap(result.problemRectUV))
        XCTAssertTrue(figure.contains(CGRect(x: 665, y: 198, width: 274, height: 170)))
        XCTAssertTrue(body.contains(CGRect(x: 55, y: 196, width: 552, height: 152)))
        XCTAssertFalse(figure.intersects(body))
        XCTAssertGreaterThan(body.minY, 159)
        XCTAssertLessThan(body.maxY, 458)
        XCTAssertTrue(result.problemText.contains("已知曲线"))
        XCTAssertTrue(result.problemText.contains("的焦点分别为"))
        XCTAssertTrue(result.problemText.contains("周长"))
        for excluded in ["标题", "工具栏", "例题", "提示", "下一个问题"] {
            XCTAssertFalse(result.problemText.contains(excluded))
        }
        XCTAssertFalse(result.isTextOnly)
    }

    func testGraphCanBeOnLeftOrBelowBody() throws {
        let words = [word("已知下列曲线的方程", 407, 118, 488), word("请计算这一封闭图形的面积", 407, 162, 485)]
        for location in [CGPoint(x: 42, y: 90), CGPoint(x: 450, y: 265)] {
            let result = try analyze(words) { axes($0, x: location.x, y: location.y) }
            let figure = pixels(try XCTUnwrap(result.figureRectUV))
            XCTAssertTrue(figure.contains(CGRect(origin: location, size: CGSize(width: 274, height: 170))))
            XCTAssertFalse(figure.intersects(pixels(try XCTUnwrap(result.problemRectUV))))
        }
    }

    func testAmbiguousOrUnaccompaniedFigureKeepsWholePhoto() throws {
        let words = [word("比较以下两个图形的差异", 110, 118, 660)]
        let result = try analyze(words) { ctx in
            axes(ctx, x: 95, y: 238)
            axes(ctx, x: 604, y: 240)
        }
        XCTAssertNil(result.figureRectUV)
        XCTAssertFalse(result.isTextOnly)
        let photo = try analyze([]) { axes($0, x: 344, y: 225) }
        XCTAssertNil(photo.figureRectUV)
        XCTAssertFalse(photo.isTextOnly)
        let uncertain = try analyze([word("文字有不确定的部分", 110, 118, 660, confidence: 0.3)]) {
            axes($0, x: 250, y: 246)
        }
        XCTAssertNil(uncertain.figureRectUV)
        XCTAssertFalse(uncertain.isTextOnly)
    }

    func testOnlyConfidentTextWithoutUnexplainedInkIsTextOnly() throws {
        let words = [word("设两个正整数的和为十", 95, 140, 400), word("求它们乘积的最大值。", 95, 187, 420)]
        let text = try analyze(words)
        XCTAssertNil(text.figureRectUV)
        XCTAssertTrue(text.isTextOnly)
        XCTAssertTrue(text.problemText.contains("最大值"))
        let weak = try analyze([word("文字未达到识别置信度要求", 51, 143, 480, confidence: 0.2)])
        XCTAssertFalse(weak.isTextOnly)
        let unknown = try analyze(words) { $0.fill(CGRect(x: 399, y: 344, width: 218, height: 133)) }
        XCTAssertFalse(unknown.isTextOnly)
        XCTAssertNil(unknown.figureRectUV)
    }
}
