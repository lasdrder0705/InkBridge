import Foundation
import XCTest
@testable import InkBridgeKit

final class LessonDiagramMeasurementsTests: XCTestCase {
    private func labels(_ text: String) -> [String] {
        LessonDiagramMeasurements.facts(in: text).map { $0.target + "→" + $0.value }
    }

    private func lastIndex(of fragment: String, in text: String) -> Int {
        let range = (text as NSString).range(of: fragment)
        XCTAssertNotEqual(range.location, NSNotFound)
        return NSMaxRange(range) - 1
    }

    func testTwoSetSquaresShareOnlyStatedLengthsAndDoNotRevealRequestedAnswer() {
        let text = "已知 Rt△ABC 中 ∠ACB=90°，CA=CB=4，另一个等腰直角三角板 CP=CQ=2 … （2）如图2当 A、P、Q 共线时求 AP 长。"
        let items = LessonDiagramMeasurements.facts(in: text)
        XCTAssertEqual(items.map(\.target), ["∠ACB", "CA", "CB", "CP", "CQ"])
        XCTAssertEqual(items.map(\.value), ["90°", "4", "4", "2", "2"])
        XCTAssertEqual(items.map(\.utf16Offset), ["90", "CB=4", "CB=4", "CQ=2", "CQ=2"].map { lastIndex(of: $0, in: text) })
        XCTAssertEqual(labels("CA和CB都等于4厘米，CP与CQ均为二。"), ["CA→4厘米", "CB→4厘米", "CP→2", "CQ→2"])
    }

    func testSpokenAndWrittenAlgebraUseSameShortLabelsAndOriginalSpeechOffsets() {
        let speech = "👋设 A P 等于 x，由第一问 B Q 也是 x，P Q 等于二倍根号二，所以 A Q 等于 x 加二倍根号二。"
        let facts = LessonDiagramMeasurements.facts(in: speech)
        XCTAssertEqual(facts.map(\.target), ["AP", "BQ", "PQ", "AQ"])
        XCTAssertEqual(facts.map(\.value), ["x", "x", "2√2", "x+2√2"])
        XCTAssertEqual(facts.map(\.utf16Offset), ["等于 x", "也是 x", "等于二倍根号二", "加二倍根号二"].map {
            lastIndex(of: $0, in: speech)
        })
        XCTAssertEqual(labels("BQ = x, PQ = 2√2, AQ = x + 2√2"), ["BQ→x", "PQ→2√2", "AQ→x+2√2"])
        XCTAssertEqual(labels("A2P2=x，P₂Q₂=2√2，A_2Q_{2}=x+2√2"), ["A2P2→x", "P2Q2→2√2", "A2Q2→x+2√2"])
    }

    func testSquaredLengthsAndCompoundLeftSidesDoNotLabelTheirLastOperand() {
        for expression in [
            "AB²=4²+4²=32", #"AB^{2}=4^2+4^2=32"#, "AB的平方等于三十二。",
            "(x+2√2)²+x²=32", "AF₁+AF₂=10", "AF一加上AF二等于十",
            "AF1+AF2=2a=10", "AC/BC=3/4", "2AC=8", "AB×BC=12", "AB=5加3。",
            "a²=25，x²/25+y²/9=1", "求AP的长度是多少？", "AP=x+…", "CA=CB。"
        ] {
            XCTAssertEqual(labels(expression), [], expression)
        }
        XCTAssertEqual(labels("(x+2√2)²+x²=32，AP=x=√14−√2。"), ["AP→√14−√2"])
        XCTAssertEqual(labels(#"AP=x=\sqrt{14}-\sqrt{2}"#), ["AP→√14−√2"])
    }

    func testAnglesAndAreasKeepTheirOwnTargetAndType() {
        XCTAssertEqual(labels("∠F₁PF₂ = θ，S△PF₁F₂ = b²·tan(θ/2)，S=πab。"),
                       ["∠F1PF2→θ", "△PF1F2→S=b²·tan(θ/2)", "椭圆→S=πab"])
        XCTAssertEqual(labels(#"\angle F_{1}PF_2=\theta，S_{\triangle PF_1F_2}=b^2\tan\left(\frac{\theta}{2}\right)"#),
                       ["∠F1PF2→θ", "△PF1F2→S=b²·tan(θ/2)"])
        XCTAssertEqual(labels("三角形ABC的面积为12平方厘米，椭圆面积等于πab，S=12。"),
                       ["△ABC→S=12平方厘米", "椭圆→S=πab"])
        XCTAssertEqual(labels("焦点三角形PF一F二的面积是六平方厘米，S=πab=15π。"),
                       ["△PF1F2→S=6平方厘米", "椭圆→S=15π"])
        XCTAssertEqual(labels("所以三角形 A B F2 的周长是二十，并且与这条弦的方向无关。"), ["△ABF2→周长=20"])
        XCTAssertEqual(labels("△ABF₂ 的周长 = 20，△ABF₂ 的面积为6平方厘米。"),
                       ["△ABF2→周长=20", "△ABF2→S=6平方厘米"])
        XCTAssertTrue(labels("周长=AB+AF₂+BF₂，△ABF₂ 的周长=20平方厘米").isEmpty)
        XCTAssertEqual(labels("角 A B C 等于四十五度。∠ABC=∠DEF=60°。"), ["∠ABC→45°", "∠ABC→60°", "∠DEF→60°"])
    }

    func testAxesFocalDistanceAndFractionsRetainUnitsAndValueBoundary() {
        XCTAssertEqual(labels("a²=25，半长轴a等于五，b是3，半焦距为四，焦距2c=8。"),
                       ["a→a=5", "b→b=3", "c→c=4", "F1F2→8"])
        XCTAssertEqual(labels("F一F二等于2c等于八，PF一加上PF二等于十。"), ["F1F2→8"])
        XCTAssertEqual(labels(#"\overline{AB}=\dfrac{3}{4}\text{cm}"#), ["AB→3/4cm"])
        let text = #"🎯 \angle ACB = 90^\circ，PQ=\frac{3\sqrt{2}}{2}cm，AB等于三分之一，BC是二点五厘米。"#
        let facts = LessonDiagramMeasurements.facts(in: text)
        XCTAssertEqual(facts.map(\.value), ["90°", "3√2/2cm", "1/3", "2.5厘米"])
        XCTAssertEqual(facts.map(\.utf16Offset), ["90", "}{2", "三分之一", "二点五"].map { lastIndex(of: $0, in: text) })
    }
}
