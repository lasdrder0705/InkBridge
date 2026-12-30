import XCTest
import UIKit
import InkBridgeKit
@testable import OwlLuna

@MainActor
final class LiveVoiceTextBoxTests: XCTestCase {
    func testToolEquationsDrawLikeNativeTeXAndEditAsOriginalText() throws {
        let samples = [
            ("x²/9 + y²/4 = 1", #"\frac{x^{2}}{9} + \frac{y^{2}}{4} = 1"#),
            ("x^2/2.25 - y^2/1.44=1", #"\frac{x^{2}}{2.25} - \frac{y^{2}}{1.44}=1"#),
            ("x²=3y", "x^{2}=3y")
        ]
        let size = CGSize(width: 440, height: 100)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        func pixels(_ box: TextBox) throws -> Data {
            let image = renderer.image { ctx in
                box.draw(in: ctx.cgContext, rect: CGRect(origin: .zero, size: size), onDark: false)
            }
            return try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data
        }
        for (raw, tex) in samples {
            let box = TextBox(string: raw, fontSize: 24, automaticMath: true)
            let native = TextBox(string: "$$\(tex)$$", fontSize: 24)
            let plain = TextBox(string: raw, fontSize: 24)
            XCTAssertFalse(plain.hasFormulas)
            XCTAssertEqual(box.mathRuns(in: raw).map(\.source), [tex])
            XCTAssertEqual(box.height(width: size.width), native.height(width: size.width))
            if raw.contains("/") {
                XCTAssertGreaterThan(box.height(width: size.width), plain.height(width: size.width))
            }
            let rendered = try pixels(box)
            XCTAssertTrue(try rendered == pixels(native))
            XCTAssertTrue(try rendered != pixels(plain))
            let editor = box.editingText(scale: 1.5, onDark: true)
            XCTAssertEqual(editor.string, raw)
            XCTAssertNil(editor.attribute(.attachment, at: 0, effectiveRange: nil))
            let item = PageItem(content: .text(box), center: .zero, size: size).fittedToText()
            let restored = try XCTUnwrap(PageItem(json: item.json))
            XCTAssertEqual(restored.text, box)
            XCTAssertEqual(restored.size, item.size)
        }
    }

    func testToolMathKeepsLabelsExplicitTeXAndNonMathSlashes() {
        let raw = "🔎 椭圆：x²/9 + y²/4 = 1。\n" + #"$\frac{1}{2}$"# + "\n第1/3页，A/B测试，m/s，2026/12/29\nhttps://example.com/a/b"
        let box = TextBox(string: raw, automaticMath: true)
        let runs = box.mathRuns(in: raw)
        XCTAssertEqual(runs.map { (raw as NSString).substring(with: $0.range) }, ["x²/9 + y²/4 = 1", #"$\frac{1}{2}$"#])
        XCTAssertEqual(runs.map(\.display), [true, false])
        XCTAssertEqual(box.editingText(scale: 1, onDark: false).string, raw)
    }

    func testToolUsesScreenFontSizeAndRequestedCenterOnZoomedOutBoardAndZoomedInPaper() async throws {
        let defaults = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter)
        for page in [NotebookPage.board(template: .blank, color: .white), defaults.newPage()] {
            let root = temporaryRoot(self)
            let manifest = NotebookManifest(title: "SkyDive", defaults: defaults, pages: [page])
            try await NotebookPackage(root: root, id: manifest.id).create(manifest)
            let document = try await NotebookDocument.open(manifest.id, root: root)
            let session = EditorSession(document: document)
            let stack = PageStackController(session: session)
            session.canvas = stack
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1024, height: 1366)
            window.rootViewController = stack
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            stack.view.layoutIfNeeded()
            if page.isBoard { session.go(to: 0, animated: false) }
            stack.zoomPreservingViewportCenter(page.isBoard ? 0.18 : 1.5)
            stack.view.layoutIfNeeded()

            let viewport = stack.canvasViewportBounds
            let frame = try XCTUnwrap(stack.convertPageRectToViewport(CGRect(origin: .zero, size: page.size), pageIndex: 0))
            let scale = frame.width / page.size.width
            let bounds = RealtimeNormRect(x: 0.48, y: 0.5, width: 0.04, height: 0.02)
            let command = ToolboxActionCommand(op: .addTextBox, bounds: bounds, text: "x²/9 + y²/4 = 1", fontSizePt: 22)
            let result = await stack.performLiveVoiceToolboxAction(command, session: session, brushStyleHandler: nil)
            XCTAssertTrue(result.ok, result.detail)
            let item = try XCTUnwrap(document.pages[0].items.first)
            let box = try XCTUnwrap(item.text)
            let projected = try XCTUnwrap(stack.convertPageRectToViewport(item.boundingBox, pageIndex: 0))
            XCTAssertEqual(projected.midX, bounds.toRect(in: viewport).midX, accuracy: 0.5)
            XCTAssertEqual(projected.midY, bounds.toRect(in: viewport).midY, accuracy: 0.5)
            XCTAssertEqual(box.fontSize * scale, 22, accuracy: 0.1)
            XCTAssertEqual(box.alignment, .center)
            XCTAssertTrue(box.hasFormulas)
            XCTAssertGreaterThan(projected.height, 32)
            XCTAssertGreaterThan(projected.width, bounds.toRect(in: viewport).width)
        }
    }
}
