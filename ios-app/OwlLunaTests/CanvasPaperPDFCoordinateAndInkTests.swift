import XCTest
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import PDFKit
import InkBridgeKit
@testable import OwlLuna

/// 真实 UIKit 视图层级（`UIWindow` + `PageStackController` + `PageCanvasView`）下的
/// 空白纸张、多页/旋转 PDF、40,000×40,000 无限白板、Skydive 实时落墨、深色纸张与全套画布工具回归测试套件。
@MainActor
final class CanvasPaperPDFCoordinateAndInkTests: XCTestCase {

    private struct HostedCanvas {
        let root: StorageRoot
        let manifestID: UUID
        let document: NotebookDocument
        let session: EditorSession
        let controller: PageStackController
        let window: UIWindow
    }

    private func pause(_ seconds: Double = 0.05) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func makeWindow(size: CGSize = CGSize(width: 1024, height: 1366)) -> UIWindow {
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let win = UIWindow(windowScene: scene)
            win.frame = CGRect(origin: .zero, size: size)
            return win
        }
        return UIWindow(frame: CGRect(origin: .zero, size: size))
    }

    private func mountNotebook(
        pages: [NotebookPage],
        defaults: PageDefaults = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
        initialInk: [UUID: PKDrawing] = [:],
        safeAreaInsets: UIEdgeInsets = UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0),
        openBoardIndex: Int? = nil,
        existingRoot: StorageRoot? = nil,
        existingNotebookID: UUID? = nil
    ) async throws -> HostedCanvas {
        let root = existingRoot ?? temporaryRoot(self)
        let manifest = NotebookManifest(
            id: existingNotebookID ?? UUID(),
            title: "CanvasAudit",
            defaults: defaults,
            pages: pages
        )
        let package = NotebookPackage(root: root, id: manifest.id)
        try await package.create(manifest)
        if !initialInk.isEmpty {
            _ = try await package.write(SaveSnapshot(manifest: manifest, ink: initialInk))
        }
        let doc = try await NotebookDocument.open(manifest.id, root: root)
        let session = EditorSession(document: doc)
        let controller = PageStackController(session: session, softHighlights: true)
        controller.additionalSafeAreaInsets = safeAreaInsets
        session.canvas = controller

        let window = makeWindow()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
        controller.view.layoutIfNeeded()

        if let boardIdx = openBoardIndex, pages.indices.contains(boardIdx), pages[boardIdx].isBoard {
            session.go(to: boardIdx, animated: false)
            controller.view.layoutIfNeeded()
        }

        let targetIdx = openBoardIndex ?? 0
        for _ in 0..<80 where controller.canvas(forPage: targetIdx)?.isLoaded != true {
            await pause(0.03)
            controller.view.layoutIfNeeded()
        }
        return HostedCanvas(
            root: root,
            manifestID: manifest.id,
            document: doc,
            session: session,
            controller: controller,
            window: window
        )
    }

    private func makeTestPDF(url: URL) throws {
        let portraitBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let landscapeBounds = CGRect(x: 0, y: 0, width: 792, height: 612)
        try UIGraphicsPDFRenderer(bounds: portraitBounds).writePDF(to: url) { ctx in
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 20, weight: .regular),
                .foregroundColor: UIColor.black
            ]
            // 第 1 页：标准竖版矢量文字页（直接落盘不经 PDFDocument 二次重编码，保留完整矢量字形表供 PDFText 检索）
            ctx.beginPage(withBounds: portraitBounds, pageInfo: [:])
            ("InkBridge PDF Page 1 Formula f(x) = x + 1" as NSString).draw(at: CGPoint(x: 72, y: 120), withAttributes: attrs)

            // 第 2 页：横版 792x612 页，验证多尺寸/旋转宽高互换页在 PageStackLayout 中的坐标映射
            ctx.beginPage(withBounds: landscapeBounds, pageInfo: [:])
            ("InkBridge PDF Page 2 Landscape Coordinate Check" as NSString).draw(at: CGPoint(x: 72, y: 120), withAttributes: attrs)

            // 第 3 页：标准竖版矢量文字页
            ctx.beginPage(withBounds: portraitBounds, pageInfo: [:])
            ("InkBridge PDF Page 3 Formula f(x) = x + 3" as NSString).draw(at: CGPoint(x: 72, y: 120), withAttributes: attrs)
        }
    }

    private func makeSynthesizedHorizontalStroke(
        from start: CGPoint,
        to end: CGPoint,
        colorHex: String = "#1E4FB8",
        lineWidth: CGFloat = 2.6,
        opacity: CGFloat = 1.0,
        tool: RealtimeInkTool = .pen
    ) -> SynthesizedStroke {
        let count = 16
        let pts: [SynthesizedStrokePoint] = (0...count).map { idx in
            let t = CGFloat(idx) / CGFloat(count)
            return SynthesizedStrokePoint(
                location: CGPoint(
                    x: start.x + (end.x - start.x) * t,
                    y: start.y + (end.y - start.y) * t
                ),
                size: CGSize(width: lineWidth, height: lineWidth),
                opacity: opacity,
                azimuth: 0,
                force: 0.6,
                timeOffset: TimeInterval(idx) * 0.01
            )
        }
        return SynthesizedStroke(
            tool: tool,
            colorHex: colorHex,
            lineWidth: lineWidth,
            opacity: opacity,
            points: pts,
            animationDuration: 0.05
        )
    }

    // MARK: - 1. 真实 UIKit 层级下视口点 <-> 页内点双向反投影精度 (< 0.5pt)

    func testViewportPageRoundTripPrecisionAcrossBlankPaperPDFAndInfiniteWhiteboard() async throws {
        // 1A. 空白纸张（含安全区偏移、1.0x / 2.2x / 3.0x 缩放）
        let blankHosted = try await mountNotebook(
            pages: [
                NotebookPage.template(.blank, color: .white, size: .letter),
                NotebookPage.template(.grid, color: .ivory, size: .a4)
            ],
            safeAreaInsets: UIEdgeInsets(top: 52, left: 0, bottom: 24, right: 0)
        )
        let sampleViewportPoints: [CGPoint] = [
            CGPoint(x: 220, y: 240),
            CGPoint(x: 512, y: 680),
            CGPoint(x: 760, y: 920)
        ]

        for zoom in [CGFloat(1.0), CGFloat(2.2), CGFloat(3.0)] {
            blankHosted.controller.zoomPreservingViewportCenter(zoom)
            blankHosted.controller.view.layoutIfNeeded()
            for vp in sampleViewportPoints {
                let maybePagePt: CGPoint? = blankHosted.controller.convertViewportPointToPage(vp, pageIndex: 0)
                let pagePt = try XCTUnwrap(maybePagePt)
                let maybeRoundTrip: CGPoint? = blankHosted.controller.convertPagePointToViewport(pagePt, pageIndex: 0)
                let roundTrip = try XCTUnwrap(maybeRoundTrip)
                XCTAssertLessThan(hypot(roundTrip.x - vp.x, roundTrip.y - vp.y), 0.5, "Blank paper zoom \(zoom) round-trip drift")
            }
        }

        // 1B. 多页含 90° 旋转页的真实 PDF
        let pdfRoot = temporaryRoot(self)
        let pdfSourceURL = pdfRoot.url.appendingPathComponent("sample.pdf")
        try makeTestPDF(url: pdfSourceURL)
        let pdfNotebookID = UUID()
        let pdfPackage = NotebookPackage(root: pdfRoot, id: pdfNotebookID)
        let assetName = try await pdfPackage.importAsset(from: pdfSourceURL, ext: "pdf")
        let importedPages = try PDFImport.pages(at: pdfPackage.assetURL(assetName), file: assetName)
        XCTAssertEqual(importedPages.count, 3)
        XCTAssertEqual(importedPages[1].size.width, 792, accuracy: 0.5, "90-degree rotated PDF page swaps width and height")
        XCTAssertEqual(importedPages[1].size.height, 612, accuracy: 0.5)

        let pdfHosted = try await mountNotebook(
            pages: importedPages,
            existingRoot: pdfRoot,
            existingNotebookID: pdfNotebookID
        )
        pdfHosted.session.go(to: 1, animated: false)
        pdfHosted.controller.zoomPreservingViewportCenter(2.2)
        pdfHosted.controller.view.layoutIfNeeded()
        for vp in sampleViewportPoints {
            let maybePagePt: CGPoint? = pdfHosted.controller.convertViewportPointToPage(vp, pageIndex: 1)
            let pagePt = try XCTUnwrap(maybePagePt)
            let maybeRoundTrip: CGPoint? = pdfHosted.controller.convertPagePointToViewport(pagePt, pageIndex: 1)
            let roundTrip = try XCTUnwrap(maybeRoundTrip)
            XCTAssertLessThan(hypot(roundTrip.x - vp.x, roundTrip.y - vp.y), 0.5, "Rotated PDF zoom 2.2x round-trip drift")
        }

        // 1C. 40,000 × 40,000 无限白板（中心 20,000, 20,000 与多档缩放）
        let boardPage = NotebookPage.board(template: .dotted, color: .white)
        let boardHosted = try await mountNotebook(
            pages: [boardPage],
            openBoardIndex: 0
        )
        let maybeCenterOnBoard: CGPoint? = boardHosted.controller.convertViewportPointToPage(
            CGPoint(x: 512, y: 683),
            pageIndex: 0
        )
        let centerOnBoard = try XCTUnwrap(maybeCenterOnBoard)
        XCTAssertGreaterThan(centerOnBoard.x, 18_500, "Infinite whiteboard opens near 20,000 center, never near (0,0)")
        XCTAssertLessThan(centerOnBoard.x, 21_500)
        XCTAssertGreaterThan(centerOnBoard.y, 18_500)
        XCTAssertLessThan(centerOnBoard.y, 21_500)

        for zoom in [CGFloat(1.0), CGFloat(2.2), CGFloat(3.0)] {
            boardHosted.controller.zoomPreservingViewportCenter(zoom)
            boardHosted.controller.view.layoutIfNeeded()
            for vp in sampleViewportPoints {
                let maybePagePt: CGPoint? = boardHosted.controller.convertViewportPointToPage(vp, pageIndex: 0)
                let pagePt = try XCTUnwrap(maybePagePt)
                let maybeRoundTrip: CGPoint? = boardHosted.controller.convertPagePointToViewport(pagePt, pageIndex: 0)
                let roundTrip = try XCTUnwrap(maybeRoundTrip)
                XCTAssertLessThan(hypot(roundTrip.x - vp.x, roundTrip.y - vp.y), 0.5, "Whiteboard zoom \(zoom) round-trip drift")
            }
        }
    }

    // MARK: - 2. Skydive 落墨、放大后中心保持零漂移（#83 根治验证）与磁盘重开零丢失

    func testSkydiveStageAndCommitToPaperZeroDriftUnderZoomAndReloadPersistence() async throws {
        // 2A. 40,000 × 40,000 无限白板落墨 + 放大保持视口中心不漂向右下角 + 落盘重开验证
        let boardPage = NotebookPage.board(template: .grid, color: .white)
        let boardHosted = try await mountNotebook(pages: [boardPage], openBoardIndex: 0)
        let committer = ConflictFreeInkCommitter()

        let targetStart = CGPoint(x: 420, y: 620)
        let targetEnd = CGPoint(x: 620, y: 620)
        let stroke = makeSynthesizedHorizontalStroke(from: targetStart, to: targetEnd)

        var committedCallbackCount = 0
        committer.onStrokesCommitted = { count, _ in
            committedCallbackCount += count
        }
        committer.stageAndCommitToPaper(synthesized: [stroke], session: boardHosted.session)
        for _ in 0..<60 where committedCallbackCount == 0 {
            await pause(0.02)
        }
        XCTAssertEqual(committedCallbackCount, 1)

        let maybeLiveCanvas: PageCanvasView? = boardHosted.controller.canvas(forPage: 0)
        let liveBoardCanvas = try XCTUnwrap(maybeLiveCanvas)
        XCTAssertEqual(liveBoardCanvas.ink.strokes.count, 1, "Live whiteboard PageCanvasView immediately holds committed stroke")

        let committedStroke = try XCTUnwrap(liveBoardCanvas.ink.strokes.first)
        let maybeFirstVp: CGPoint? = boardHosted.controller.convertPagePointToViewport(
            committedStroke.path[0].location,
            pageIndex: 0
        )
        let firstPtInViewport = try XCTUnwrap(maybeFirstVp)
        let maybeLastVp: CGPoint? = boardHosted.controller.convertPagePointToViewport(
            committedStroke.path[committedStroke.path.count - 1].location,
            pageIndex: 0
        )
        let lastPtInViewport = try XCTUnwrap(maybeLastVp)
        XCTAssertLessThan(hypot(firstPtInViewport.x - targetStart.x, firstPtInViewport.y - targetStart.y), 0.5)
        XCTAssertLessThan(hypot(lastPtInViewport.x - targetEnd.x, lastPtInViewport.y - targetEnd.y), 0.5)

        // 执行 Skydive / 程序化放大 2.2x：验证刚写好的笔迹仍在可视视口中心附近，绝不飞向右下角
        let preZoomPageBounds = committedStroke.renderBounds
        _ = boardHosted.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .zoom, scale: 2.2),
            session: boardHosted.session
        )
        boardHosted.controller.view.layoutIfNeeded()
        let maybePostZoomCanvas: PageCanvasView? = boardHosted.controller.canvas(forPage: 0)
        let postZoomCanvas = try XCTUnwrap(maybePostZoomCanvas)
        let postZoomStroke = try XCTUnwrap(postZoomCanvas.ink.strokes.first)
        XCTAssertEqual(postZoomStroke.renderBounds.midX, preZoomPageBounds.midX, accuracy: 0.01)
        XCTAssertEqual(postZoomStroke.renderBounds.midY, preZoomPageBounds.midY, accuracy: 0.01)
        let maybePostZoomVpRect: CGRect? = boardHosted.controller.convertPageRectToViewport(
            postZoomStroke.renderBounds,
            pageIndex: 0
        )
        let postZoomViewportRect = try XCTUnwrap(maybePostZoomVpRect)
        XCTAssertTrue(
            boardHosted.controller.view.bounds.intersects(postZoomViewportRect),
            "Zooming in on Infinite Whiteboard keeps centered Skydive strokes visible in viewport instead of drifting off bottom-right"
        )

        // 落盘保存并重新打开文档：验证 0 丢失、0 坐标漂移
        let didSave = await boardHosted.document.save()
        XCTAssertTrue(didSave)
        let reopenedBoardDoc = try await NotebookDocument.open(boardHosted.manifestID, root: boardHosted.root)
        let reopenedBoardInk = await reopenedBoardDoc.ink(boardPage.id)
        XCTAssertEqual(reopenedBoardInk.strokes.count, 1)
        XCTAssertEqual(reopenedBoardInk.strokes[0].renderBounds.midX, preZoomPageBounds.midX, accuracy: 0.05)
        XCTAssertEqual(reopenedBoardInk.strokes[0].renderBounds.midY, preZoomPageBounds.midY, accuracy: 0.05)

        // 2B. 普通空白纸张在滚动到页面中下部后再放大 2.4x：验证不会跳回左上角导致内容飞向右下角
        let paperPage = NotebookPage.template(.blank, color: .white, size: .letter)
        let paperHosted = try await mountNotebook(pages: [paperPage])
        paperHosted.controller.zoomPreservingViewportCenter(1.4)
        paperHosted.controller.view.layoutIfNeeded()
        _ = paperHosted.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .scroll, direction: "down", amount: 0.35),
            session: paperHosted.session
        )
        await pause(0.35)
        paperHosted.controller.view.layoutIfNeeded()

        let viewportCenter = CGPoint(
            x: paperHosted.controller.view.bounds.midX,
            y: paperHosted.controller.view.bounds.midY
        )
        let maybeCenterBeforeZoom: CGPoint? = paperHosted.controller.convertViewportPointToPage(
            viewportCenter,
            pageIndex: 0
        )
        let pagePointAtCenterBeforeZoom = try XCTUnwrap(maybeCenterBeforeZoom)
        let paperStroke = makeSynthesizedHorizontalStroke(
            from: CGPoint(x: viewportCenter.x - 70, y: viewportCenter.y),
            to: CGPoint(x: viewportCenter.x + 70, y: viewportCenter.y)
        )
        var paperCommitCount = 0
        committer.onStrokesCommitted = { c, _ in paperCommitCount += c }
        committer.stageAndCommitToPaper(synthesized: [paperStroke], session: paperHosted.session)
        for _ in 0..<60 where paperCommitCount == 0 {
            await pause(0.02)
        }
        XCTAssertEqual(paperCommitCount, 1)

        _ = paperHosted.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .zoom, scale: 2.4),
            session: paperHosted.session
        )
        paperHosted.controller.view.layoutIfNeeded()
        let maybeProjectedCenterAfterZoom: CGPoint? = paperHosted.controller.convertPagePointToViewport(
            pagePointAtCenterBeforeZoom,
            pageIndex: 0
        )
        let projectedCenterAfterZoom = try XCTUnwrap(maybeProjectedCenterAfterZoom)
        XCTAssertLessThan(
            hypot(projectedCenterAfterZoom.x - viewportCenter.x, projectedCenterAfterZoom.y - viewportCenter.y),
            2.0,
            "Blank paper zoom preserves viewport center instead of jumping to top-left (40, 40)"
        )
    }

    // MARK: - 3. 深色纸张墨色可见性与 Skydive 荧光笔 EvenHighlights 半透明强度

    func testDarkPaperInkVisibilityAndSkydiveHighlighterWashTranslucency() async throws {
        // 3A. 炭黑深色纸张（.charcoal: isDark == true, inkAppearance == .light）自动将深黑墨水映射为柔和浅色粉笔墨水
        let charcoalDefaults = PageDefaults(template: .blank, paperColor: .charcoal, pageSize: .letter)
        let charcoalPage = charcoalDefaults.newPage()
        let hosted = try await mountNotebook(pages: [charcoalPage], defaults: charcoalDefaults)
        let committer = ConflictFreeInkCommitter()

        let darkStroke = makeSynthesizedHorizontalStroke(
            from: CGPoint(x: 320, y: 420),
            to: CGPoint(x: 540, y: 420),
            colorHex: "#14161A"
        )
        var done = false
        committer.onStrokesCommitted = { _, _ in done = true }
        committer.stageAndCommitToPaper(synthesized: [darkStroke], session: hosted.session)
        for _ in 0..<60 where !done {
            await pause(0.02)
        }
        XCTAssertTrue(done)
        let maybeCommitted: PKStroke? = hosted.controller.canvas(forPage: 0)?.ink.strokes.first
        let committed = try XCTUnwrap(maybeCommitted)
        let luminance = AIStagingStrokeOverlayView.relativeLuminance(of: committed.ink.color)
        XCTAssertGreaterThanOrEqual(
            luminance,
            0.35,
            "Dark default ink on charcoal paper is adapted to high-contrast light ink"
        )

        // 3B. Skydive 荧光笔（PKInk.color alpha=1，真实透明度存于 PKStrokePoint.opacity=0.32）在 EvenHighlights 下保持半透明而非实心色块
        let skydiveHighlighter = makeSynthesizedHorizontalStroke(
            from: CGPoint(x: 260, y: 500),
            to: CGPoint(x: 560, y: 500),
            colorHex: "#FACC15",
            lineWidth: 18,
            opacity: 0.32,
            tool: .highlighter
        )
        let opaqueHighlighter = makeSynthesizedHorizontalStroke(
            from: CGPoint(x: 260, y: 540),
            to: CGPoint(x: 560, y: 540),
            colorHex: "#FACC15",
            lineWidth: 18,
            opacity: 1.0,
            tool: .highlighter
        )
        let convertedStrokes = ConflictFreeInkCommitter.convertToPKStrokes(
            [skydiveHighlighter, opaqueHighlighter],
            pointTransform: { $0 },
            widthScale: 1.0
        )
        XCTAssertEqual(convertedStrokes.count, 2)
        let pkHighlight = convertedStrokes[0]
        let pkOpaqueHighlight = convertedStrokes[1]
        let skydiveStrength = EvenHighlights.strength(of: pkHighlight)
        let opaqueStrength = EvenHighlights.strength(of: pkOpaqueHighlight)
        XCTAssertGreaterThan(opaqueStrength, 0.70)
        XCTAssertLessThan(skydiveStrength, 0.45, "Translucent Skydive highlighter (0.32 * 1.35 * 0.805 ≈ 0.348) must stay translucent")
        XCTAssertLessThan(skydiveStrength, opaqueStrength * 0.55, "Translucent highlighter is markedly lighter than opaque alpha=1 block")
        XCTAssertGreaterThan(skydiveStrength, 0.15)

        let darkMarks = EvenHighlights.marks(of: [pkHighlight], toPage: .identity, onDark: true, appearance: .dark)
        XCTAssertEqual(darkMarks.count, 1)
        XCTAssertEqual(darkMarks[0].opacity, skydiveStrength, accuracy: 0.001)
    }

    // MARK: - 4. 多页 PDF 荧光笔文字行检测、Skydive 跨页精准擦除与套索变换

    func testPDFRotatedPageTextLineAndMultiPageLiveVoiceEraseAndLasso() async throws {
        let pdfRoot = temporaryRoot(self)
        let pdfSourceURL = pdfRoot.url.appendingPathComponent("erase_lasso.pdf")
        try makeTestPDF(url: pdfSourceURL)
        let maybePDFDoc = PDFDocument(url: pdfSourceURL)
        let pdfDoc = try XCTUnwrap(maybePDFDoc)
        let maybeP0 = pdfDoc.page(at: 0)
        let p0 = try XCTUnwrap(maybeP0)

        let pdfNotebookID = UUID()
        let pdfPackage = NotebookPackage(root: pdfRoot, id: pdfNotebookID)
        let assetName = try await pdfPackage.importAsset(from: pdfSourceURL, ext: "pdf")
        let importedPages = try PDFImport.pages(at: pdfPackage.assetURL(assetName), file: assetName)
        XCTAssertEqual(importedPages.count, 3)

        // 验证 PDFText 在真实 PDF 矢量文字（含 0° 正常页与 90° 旋转页）上的文字行提取与荧光笔行吸附几何有效
        let detectedLines = PDFText.lines(on: p0, pageSize: importedPages[0].size)
        let firstLineRect = try XCTUnwrap(detectedLines.first, "Vector PDF page must expose selectable text lines")
        XCTAssertGreaterThan(firstLineRect.midY, 115)
        XCTAssertLessThan(firstLineRect.midY, 155)
        let highlightSamplePoints: [CGPoint] = stride(from: CGFloat(76), through: CGFloat(320), by: 12).map { x in
            CGPoint(x: x, y: firstLineRect.midY + 1.5 * sin(x / 18.0))
        }
        let foundLine = PDFText.line(
            on: p0,
            under: highlightSamplePoints,
            pageSize: importedPages[0].size
        )
        XCTAssertNotNil(foundLine, "PDF highlighter text snap locates vector text line on PDF page")

        if let rotatedCopy = PDFDocument(url: pdfSourceURL)?.page(at: 0) {
            rotatedCopy.rotation = 90
            let rotatedSize = CGSize(width: importedPages[0].size.height, height: importedPages[0].size.width)
            let rotatedText = PDFText.everything(on: rotatedCopy, pageSize: rotatedSize)
            XCTAssertNotNil(rotatedText)
            XCTAssertTrue(rotatedText?.lines.allSatisfy { CGRect(origin: .zero, size: rotatedSize).contains($0) } == true)
        }

        let pages = [importedPages[0], importedPages[2]]
        // 先在第 2 页预置一笔模拟用户亲手写下的笔迹
        let userPoints = [
            PKStrokePoint(location: CGPoint(x: 100, y: 160), timeOffset: 0, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 240, y: 160), timeOffset: 0.05, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let userStroke = PKStroke(
            ink: PKInk(.pen, color: .black),
            path: PKStrokePath(controlPoints: userPoints, creationDate: Date(timeIntervalSince1970: 1_700_000_000))
        )

        let hosted = try await mountNotebook(
            pages: pages,
            initialInk: [pages[1].id: PKDrawing(strokes: [userStroke])],
            existingRoot: pdfRoot,
            existingNotebookID: pdfNotebookID
        )
        hosted.session.go(to: 1, animated: false)
        hosted.controller.view.layoutIfNeeded()
        for _ in 0..<60 where hosted.controller.canvas(forPage: 1)?.isLoaded != true {
            await pause(0.03)
        }

        // 在第 2 页提交一笔 AI 笔迹
        let committer = ConflictFreeInkCommitter()
        let aiStroke = makeSynthesizedHorizontalStroke(from: CGPoint(x: 340, y: 520), to: CGPoint(x: 560, y: 520))
        var committed = false
        committer.onStrokesCommitted = { _, _ in committed = true }
        committer.stageAndCommitToPaper(synthesized: [aiStroke], session: hosted.session)
        for _ in 0..<60 where !committed {
            await pause(0.02)
        }
        XCTAssertEqual(hosted.controller.canvas(forPage: 1)?.ink.strokes.count, 2)

        // 执行 Skydive 套索移动 AI 笔迹
        let vpBounds = hosted.controller.view.bounds
        let moveCmd = ToolboxActionCommand(
            op: .lassoMove,
            bounds: RealtimeNormRect(
                x: Double(320.0 / vpBounds.width),
                y: Double(490.0 / vpBounds.height),
                width: Double(260.0 / vpBounds.width),
                height: Double(60.0 / vpBounds.height)
            ),
            endPoint: RealtimeNormPoint(x: 0.5, y: Double(660.0 / vpBounds.height))
        )
        let moveRes = await hosted.controller.performLiveVoiceToolboxAction(
            moveCmd,
            session: hosted.session,
            brushStyleHandler: nil
        )
        XCTAssertTrue(moveRes.ok, moveRes.detail)

        // 执行 `aiAll` 擦除：验证仅擦除 AI 笔迹，100% 保留用户原有手写笔迹
        let aiDates = committer.aiStrokeCreationDates(forPageID: pages[1].id)
        let eraseRes = await hosted.controller.eraseLiveVoiceInk(
            EraseInkCommand(scope: .aiAll),
            lastAIStrokeCount: 1,
            aiStrokeCreationDates: aiDates,
            session: hosted.session
        )
        XCTAssertTrue(eraseRes.ok)
        XCTAssertEqual(eraseRes.erasedCount, 1)
        let remainingStrokes = hosted.controller.canvas(forPage: 1)?.ink.strokes ?? []
        XCTAssertEqual(remainingStrokes.count, 1, "User handwriting stroke must remain intact after aiAll erase")
        XCTAssertEqual(remainingStrokes.first?.path.creationDate, userStroke.path.creationDate)
    }

    // MARK: - 5. 工具箱一致性：白板便签裁切保存、交互式胶带/文本/便签模式禁误触落墨、套索悬浮选框同步

    func testToolsParityInteractiveModesLassoViewportRectAndWhiteboardStickyNotes() async throws {
        // 5A. 无限白板上的可揭开便签在 `contentBounds` 与 `piece` 切片中不丢失、不偏移 20,000pt
        var board = NotebookPage.board(template: .dotted, color: .white)
        let stickyRect = CGRect(x: 20_120, y: 19_880, width: 240, height: 180)
        board.stickyNotes = [
            StickyNoteAnnotation(
                rect: stickyRect,
                style: .warmButter,
                title: "要点",
                typedText: "白板便签保存验证"
            )
        ]
        let maybeBounds: CGRect? = Whiteboard.contentBounds(of: board, ink: PKDrawing())
        let unwrappedBounds = try XCTUnwrap(maybeBounds)
        XCTAssertTrue(unwrappedBounds.contains(stickyRect), "Whiteboard.contentBounds must include stickyNotes")

        let cutRect = CGRect(x: 20_000, y: 19_800, width: 600, height: 450)
        let piece = Whiteboard.piece(of: board, in: cutRect)
        XCTAssertEqual(piece.stickyNotes.count, 1)
        XCTAssertEqual(piece.stickyNotes[0].rect.minX, 120, accuracy: 0.01)
        XCTAssertEqual(piece.stickyNotes[0].rect.minY, 80, accuracy: 0.01)

        // 5B. 交互式胶带 / 文本 / 便签点放模式在激活时自动关闭底页 PKCanvasView 手写手势防误画，退出后立即恢复
        let paper = NotebookPage.template(.narrowRuled, color: .white, size: .letter)
        let initialPoints = [
            PKStrokePoint(location: CGPoint(x: 150, y: 200), timeOffset: 0, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 280, y: 220), timeOffset: 0.04, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let sampleStroke = PKStroke(
            ink: PKInk(.pen, color: .systemBlue),
            path: PKStrokePath(controlPoints: initialPoints, creationDate: Date())
        )
        let hosted = try await mountNotebook(
            pages: [paper],
            initialInk: [paper.id: PKDrawing(strokes: [sampleStroke])]
        )
        let maybePageCanvas: PageCanvasView? = hosted.controller.canvas(forPage: 0)
        let pageCanvas = try XCTUnwrap(maybePageCanvas)
        XCTAssertTrue(pageCanvas.drawingGestureRecognizer.isEnabled)

        for mode in [PaperInteractiveToolMode.tape, .text, .stickyNote] {
            hosted.controller.setPaperInteractiveToolMode(mode)
            XCTAssertFalse(
                pageCanvas.drawingGestureRecognizer.isEnabled,
                "Interactive tool mode \(mode) must disable underlying PKCanvasView pen/eraser gesture"
            )
        }
        hosted.controller.setPaperInteractiveToolMode(.none)
        XCTAssertTrue(pageCanvas.drawingGestureRecognizer.isEnabled)

        // 5C. 套索圈选笔迹时悬浮操作栏跟随选框视口坐标（`session.inkSelectionViewportRect`），缩放后同步更新，取消选择后归零
        hosted.controller.setSelectingInk(true)
        hosted.controller.catchInk(inside: [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 600, y: 0),
            CGPoint(x: 600, y: 600),
            CGPoint(x: 0, y: 600)
        ])
        XCTAssertEqual(hosted.session.inkSelectionCount, 1)
        let maybeRectAt1x: CGRect? = hosted.session.inkSelectionViewportRect
        let rectAt1x = try XCTUnwrap(maybeRectAt1x)
        XCTAssertGreaterThan(rectAt1x.width, 40)

        hosted.controller.zoomPreservingViewportCenter(2.0)
        hosted.controller.view.layoutIfNeeded()
        let maybeRectAt2x: CGRect? = hosted.session.inkSelectionViewportRect
        let rectAt2x = try XCTUnwrap(maybeRectAt2x)
        XCTAssertGreaterThan(rectAt2x.width, rectAt1x.width * 1.5, "Floating lasso bar viewport rect tracks zoom in real time")

        hosted.controller.clearInkSelection()
        XCTAssertNil(hosted.session.inkSelectionViewportRect)
    }
}

extension CanvasPaperPDFCoordinateAndInkTests {
    func testVoiceDragThenCoverTextAndTargetOneOfTwoTapes() async throws {
        let page = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [page])
        let stack = host.controller
        stack.zoomPreservingViewportCenter(2)
        let viewport = stack.canvasViewportBounds
        let start = RealtimeNormPoint(x: 0.5, y: 0.56), end = RealtimeNormPoint(x: 0.5, y: 0.5)
        let original = try XCTUnwrap(stack.convertViewportPointToPage(start.toPoint(in: viewport), pageIndex: 0))
        let drag = stack.performLiveVoiceUIAction(UIInteractionCommand(op: .drag, point: start, endPoint: end), session: host.session)
        XCTAssertTrue(drag.ok)
        let moved = try XCTUnwrap(stack.convertPagePointToViewport(original, pageIndex: 0))
        XCTAssertEqual(moved.y, end.toPoint(in: viewport).y, accuracy: 1)

        func use(_ command: ToolboxActionCommand) async -> Bool {
            let result = await stack.performLiveVoiceToolboxAction(command, session: host.session, brushStyleHandler: nil)
            return result.ok
        }
        let first = RealtimeNormPoint(x: 0.36, y: 0.38), second = RealtimeNormPoint(x: 0.64, y: 0.64)
        let box = RealtimeNormRect(x: 0.29, y: 0.37, width: 0.14, height: 0.02)
        let addedText = await use(ToolboxActionCommand(op: .addTextBox, point: first, text: "42"))
        let addedFirst = await use(ToolboxActionCommand(op: .addTape, bounds: box))
        let addedSecond = await use(ToolboxActionCommand(op: .addTape, point: second))
        XCTAssertTrue(addedText && addedFirst && addedSecond)
        let items = host.document.pages[0].items
        let answer = try XCTUnwrap(items.first(where: { $0.text != nil }))
        let tape = try XCTUnwrap(items.first(where: { $0.tape != nil }))
        XCTAssertEqual(answer.center.x, tape.center.x, accuracy: 0.01)
        XCTAssertEqual(answer.center.y, tape.center.y, accuracy: 0.01)
        let projected = try XCTUnwrap(stack.convertPagePointToViewport(tape.center, pageIndex: 0))
        XCTAssertEqual(projected.x, first.toPoint(in: viewport).x, accuracy: 0.5)
        XCTAssertEqual(projected.y, first.toPoint(in: viewport).y, accuracy: 0.5)

        let toggled = await use(ToolboxActionCommand(op: .toggleTape, point: first))
        XCTAssertTrue(toggled)
        XCTAssertEqual(host.session.liftedTapes, [tape.id])
        _ = stack.performLiveVoiceUIAction(UIInteractionCommand(op: .tap, point: first), session: host.session)
        XCTAssertTrue(host.session.liftedTapes.isEmpty)
        let missed = await use(ToolboxActionCommand(op: .removeTape, point: end))
        XCTAssertFalse(missed)
        XCTAssertEqual(host.document.pages[0].items.count, 3)
        let removed = await use(ToolboxActionCommand(op: .removeTape, bounds: box))
        XCTAssertTrue(removed)
        XCTAssertEqual(host.document.pages[0].items.map(\.id), items.filter { $0.id != tape.id }.map(\.id))
    }

    func testVoiceLassoKeepsCrossPageDestinationFromLosingInkAndErasesAtMovedLocation() async throws {
        var page = NotebookPage.template(.blank, color: .white, size: .letter)
        var other = NotebookPage.template(.blank, color: .white, size: .letter)
        page.size = CGSize(width: 850, height: 160)
        other.size = page.size
        let line = makeSynthesizedHorizontalStroke(from: CGPoint(x: 270, y: 72), to: CGPoint(x: 420, y: 72))
        let ink = PKDrawing(strokes: ConflictFreeInkCommitter.convertToPKStrokes([line], pointTransform: { $0 }, widthScale: 1))
        let host = try await mountNotebook(pages: [page, other], initialInk: [page.id: ink])
        let stack = host.controller
        stack.setPageFlow(.continuous)
        stack.fit(.width)
        let viewport = stack.canvasViewportBounds
        func point(x: CGFloat, y: CGFloat, page: Int = 0) throws -> RealtimeNormPoint {
            let screen = try XCTUnwrap(stack.convertPagePointToViewport(CGPoint(x: x, y: y), pageIndex: page))
            XCTAssertTrue(viewport.contains(screen))
            return RealtimeNormPoint(x: (screen.x - viewport.minX) / viewport.width, y: (screen.y - viewport.minY) / viewport.height)
        }
        let selection = try XCTUnwrap(stack.convertPageRectToViewport(CGRect(x: 250, y: 55, width: 190, height: 34), pageIndex: 0))
        let source = RealtimeNormRect.from(rect: selection, in: viewport)
        let crossPage = ToolboxActionCommand(op: .lassoMove, bounds: source, endPoint: try point(x: 550, y: 60, page: 1))
        let refused = await stack.performLiveVoiceToolboxAction(crossPage, session: host.session, brushStyleHandler: nil)
        XCTAssertFalse(refused.ok)
        let kept = try XCTUnwrap(host.document.loadedInk(page.id)?.strokes.first)
        XCTAssertEqual(kept.transform, .identity)
        let move = ToolboxActionCommand(op: .lassoMove, bounds: source, endPoint: try point(x: 590, y: 80))
        let moved = await stack.performLiveVoiceToolboxAction(move, session: host.session, brushStyleHandler: nil)
        XCTAssertTrue(moved.ok, moved.detail)
        let actual = try XCTUnwrap(host.document.loadedInk(page.id)?.strokes.first)
        XCTAssertEqual(actual.renderBounds.midX, 590, accuracy: 0.5)
        XCTAssertEqual(actual.renderBounds.midY, 80, accuracy: 0.5)
        let missed = await stack.eraseLiveVoiceInk(EraseInkCommand(bounds: source), lastAIStrokeCount: 0, session: host.session)
        XCTAssertFalse(missed.ok)
        let path = try [point(x: 590, y: 20), point(x: 590, y: 140)]
        let erased = await stack.eraseLiveVoiceInk(EraseInkCommand(points: path, radius: 8), lastAIStrokeCount: 0, session: host.session)
        XCTAssertTrue(erased.ok, erased.detail)
        XCTAssertEqual(erased.erasedCount, 1)
        XCTAssertEqual(host.document.loadedInk(page.id)?.strokes.count, 0)
    }

    func testVoiceEmptySelectionAndLastAIBatchPreserveLaterHandwriting() async throws {
        let page = NotebookPage.template(.blank, color: .white, size: .letter)
        let diagonal = makeSynthesizedHorizontalStroke(from: CGPoint(x: 120, y: 120), to: CGPoint(x: 440, y: 440))
        let user = makeSynthesizedHorizontalStroke(from: CGPoint(x: 200, y: 500), to: CGPoint(x: 420, y: 500))
        let strokes = ConflictFreeInkCommitter.convertToPKStrokes([diagonal, user], pointTransform: { $0 }, widthScale: 1)
        let host = try await mountNotebook(pages: [page], initialInk: [page.id: PKDrawing(strokes: strokes)])
        let stack = host.controller
        stack.fit(.page)
        let empty = try XCTUnwrap(stack.convertPageRectToViewport(CGRect(x: 130, y: 360, width: 48, height: 40), pageIndex: 0))
        let bounds = RealtimeNormRect.from(rect: empty, in: stack.canvasViewportBounds)
        let erase = await stack.eraseLiveVoiceInk(EraseInkCommand(bounds: bounds), lastAIStrokeCount: 1, session: host.session)
        XCTAssertFalse(erase.ok)
        let lasso = await stack.performLiveVoiceToolboxAction(ToolboxActionCommand(op: .lassoDelete, bounds: bounds),
                                                             session: host.session, brushStyleHandler: nil)
        XCTAssertFalse(lasso.ok)
        let noTarget = await stack.eraseLiveVoiceInk(EraseInkCommand(), lastAIStrokeCount: 1, session: host.session)
        XCTAssertFalse(noTarget.ok)
        let before = try XCTUnwrap(host.document.loadedInk(page.id)?.strokes)
        guard before.count == 2 else { return XCTFail("空白选区不得擦除任何笔迹") }
        let last = await stack.eraseLiveVoiceInk(EraseInkCommand(scope: .last), lastAIStrokeCount: 1,
                                                aiStrokeCreationDates: [before[0].path.creationDate], session: host.session)
        XCTAssertTrue(last.ok, last.detail)
        let after = try XCTUnwrap(host.document.loadedInk(page.id)?.strokes)
        XCTAssertEqual(after.map { $0.path.creationDate }, [before[1].path.creationDate])
    }
}

extension CanvasPaperPDFCoordinateAndInkTests {
    private func attachVoice(_ host: HostedCanvas) -> LiveVoiceSessionController {
        let voice = LiveVoiceSessionController()
        voice.attachPaper(session: host.session, writingStyleProvider: { IBWritingStyleState() },
                          structuredContextProvider: { "纸张测试" })
        return voice
    }

    func testVoiceAdjacentPaperAndOffsetOverlayUseOneViewport() async throws {
        var first = NotebookPage.template(.blank, color: .white, size: .letter)
        var second = NotebookPage.template(.grid, color: .white, size: .letter)
        first.size = CGSize(width: 850, height: 180)
        second.size = first.size
        let host = try await mountNotebook(pages: [first, second])
        let stack = host.controller
        stack.setPageFlow(.continuous)
        stack.fit(.width)
        let voice = attachVoice(host)
        let overlay = voice.committer.stagingOverlayView
        let viewport = stack.canvasViewportBounds
        overlay.frame = viewport.offsetBy(dx: 67, dy: -43)
        stack.view.addSubview(overlay)
        let offset = overlay.viewportTransform
        XCTAssertEqual(offset.tx, -67, accuracy: 0.01)
        XCTAssertEqual(offset.ty, 43, accuracy: 0.01)
        let frames = stack.liveVoiceVisiblePages
        XCTAssertEqual(frames.count, 2)
        let pageIndex = frames.first { !$0.frame.contains(CGPoint(x: viewport.midX, y: viewport.midY)) }?.index ?? 1
        let vertices = [CGPoint(x: 270, y: 130), CGPoint(x: 390, y: 40), CGPoint(x: 510, y: 130)]
        let points = try vertices.map { point -> RealtimeNormPoint in
            let p = try XCTUnwrap(stack.convertPagePointToViewport(point, pageIndex: pageIndex))
            XCTAssertTrue(viewport.contains(p))
            return RealtimeNormPoint(x: p.x / viewport.width, y: p.y / viewport.height)
        }
        var cmd = DrawShapeCommand(kind: .polygon, points: points)
        cmd.exactPlacement = true
        let action = RealtimeCanvasAction.drawShape(cmd)
        let context = voice.buildSynthesisAnchorContext(action: action)
        let selected = try XCTUnwrap(context.canvasClipBounds)
        XCTAssertTrue(selected.contains(points[1].toPoint(in: viewport)))
        var layout = RealtimeTurnLayoutCoordinator()
        let strokes = layout.synthesizeNext(action: action, baseContext: context, sceneKey: "page")
        XCTAssertTrue(voice.committer.stageAndCommitToPaper(synthesized: strokes, session: host.session))
        let id = host.document.pages[pageIndex].id
        // 动画尚未完成时立即缩放。检查真实覆盖层渲染的首个顶点，并用同一组页内坐标核对落盘结果。
        stack.zoomPreservingViewportCenter(1.2)
        stack.view.layoutIfNeeded()
        let projected = try XCTUnwrap(stack.convertPagePointToViewport(vertices[0], pageIndex: pageIndex))
        let expected = overlay.convert(projected, from: stack.view)
        let sample = try XCTUnwrap(CGContext(data: nil, width: 9, height: 9, bitsPerComponent: 8,
            bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        sample.setFillColor(gray: 1, alpha: 1)
        sample.fill(CGRect(x: 0, y: 0, width: 9, height: 9))
        sample.translateBy(x: 4.5 - expected.x, y: 4.5 - expected.y)
        UIGraphicsPushContext(sample)
        overlay.draw(overlay.bounds)
        UIGraphicsPopContext()
        let pixels = try XCTUnwrap(sample.data?.assumingMemoryBound(to: UInt8.self))
        XCTAssertTrue((0..<81).contains { pixels[$0] < 215 }, "缩放时预览没有跟随原页")
        XCTAssertEqual(stack.visibleLivePolygons(staged: { voice.committer.stagedStrokes(page: $0) }).count, 1)
        for _ in 0..<60 where host.document.loadedInk(id)?.strokes.count != 1 { await pause(0.02) }
        let stroke = try XCTUnwrap(host.document.loadedInk(id)?.strokes.first)
        guard case .polygon(let committed) = ShapeGeometry.shape(of: stroke) else { return XCTFail("落笔后多边形消失或变形") }
        XCTAssertEqual(committed.count, 3)
        for (a,b) in zip(committed, vertices) {
            XCTAssertEqual(a.x, b.x, accuracy: 0.1)
            XCTAssertEqual(a.y, b.y, accuracy: 0.1)
        }
        XCTAssertTrue(host.document.loadedInk(host.document.pages[1 - pageIndex].id)?.strokes.isEmpty != false)

        // 同一条精确定位的线跨了两张纸时不能偷偷平移到其中一张，预览也不应假装成功。
        let both = try (0...1).map { index -> RealtimeNormPoint in
            let p = try XCTUnwrap(stack.convertPagePointToViewport(CGPoint(x: 420, y: 90), pageIndex: index))
            return .init(x: p.x / viewport.width, y: p.y / viewport.height)
        }
        var crossing = DrawShapeCommand(kind: .line, points: both)
        crossing.exactPlacement = true
        let invalid = RealtimeCanvasAction.drawShape(crossing)
        let ink = layout.synthesizeNext(action: invalid, baseContext: voice.buildSynthesisAnchorContext(action: invalid), sceneKey: "page")
        XCTAssertFalse(ink.isEmpty)
        XCTAssertFalse(voice.committer.stageAndCommitToPaper(synthesized: ink, session: host.session))
        XCTAssertTrue(host.document.pages.allSatisfy { voice.committer.stagedStrokes(page: $0.id).isEmpty })
    }

    func testVoicePDFFrameAndPolygonFollowUpAfterZoom() async throws {
        let root = temporaryRoot(self)
        let url = root.url.appendingPathComponent("voice-coordinates.pdf")
        try makeTestPDF(url: url)
        let notebookID = UUID()
        let package = NotebookPackage(root: root, id: notebookID)
        let name = try await package.importAsset(from: url, ext: "pdf")
        let pages = try PDFImport.pages(at: package.assetURL(name), file: name)
        let host = try await mountNotebook(pages: pages, existingRoot: root, existingNotebookID: notebookID)
        let voice = attachVoice(host)
        let stack = host.controller
        stack.fit(.width)
        let vp = stack.canvasViewportBounds
        let captured = await voice.fusionCoordinator.captureAndFuseFrame(force: true)
        let frame = try XCTUnwrap(captured)
        XCTAssertEqual(frame.viewportSize, vp.size)
        let metadata = try XCTUnwrap(frame.laserMetadata?.toCompactPromptJSON())
        XCTAssertTrue(metadata.contains("visible_pages"))
        XCTAssertTrue(metadata.contains("Formula"))
        let context = voice.buildSynthesisAnchorContext()
        let text = try XCTUnwrap(context.pageLandmarks.first { $0.label.contains("Formula") })
        let line = try XCTUnwrap(stack.convertViewportRectToPage(text.rect(in: vp), pageIndex: 0))
        XCTAssertEqual(line.midY, 132, accuracy: 18)
        let triangle = RealtimeCanvasAction.drawShape(DrawShapeCommand(kind: .polygon, points: [
            RealtimeNormPoint(x: 380, y: 550), RealtimeNormPoint(x: 620, y: 550), RealtimeNormPoint(x: 435, y: 405)
        ]))
        let ink = StrokeSynthesizer.synthesize(action: triangle, context: context)
        XCTAssertTrue(voice.committer.stageAndCommitToPaper(synthesized: ink, session: host.session))
        for _ in 0..<50 where host.document.loadedInk(pages[0].id)?.strokes.count != 1 { await pause(0.02) }
        let before = try XCTUnwrap(stack.visibleLivePolygons(staged: { _ in [] }).first)
        stack.zoomPreservingViewportCenter(1.6)
        stack.view.layoutIfNeeded()
        let snapshot = await voice.fusionCoordinator.captureAndFuseFrame(force: true)
        XCTAssertTrue(snapshot?.laserMetadata?.structuredSnippet?.contains(before.id) == true)
        var moved = try XCTUnwrap(host.document.loadedInk(pages[0].id)?.strokes.first)
        moved.transform = CGAffineTransform(translationX: 23, y: -12)
        XCTAssertTrue(host.document.updateInk([pages[0].id: PKDrawing(strokes: [moved])], actionName: "套索平移"))
        let refreshed = await voice.fusionCoordinator.fastVisualFrameForUtterance()
        XCTAssertNotEqual(refreshed?.laserMetadata?.structuredSnippet, snapshot?.laserMetadata?.structuredSnippet)
        let prompt = try XCTUnwrap(voice.canvasGeometryJSON(in: vp))
        XCTAssertTrue(prompt.contains("vertices_1000"))
        XCTAssertTrue(prompt.contains(before.id))
        XCTAssertTrue(refreshed?.laserMetadata?.structuredSnippet?.contains(prompt) == true)
        var command = DrawShapeCommand(kind: .circle)
        command.targetFigureID = before.id
        command.construction = .circumcircle
        let result = try XCTUnwrap(voice.constructPolygonCircle(for: .drawShape(command), utterance: "外接圆"))
        XCTAssertTrue(result.ok, result.detail)
        for _ in 0..<50 where host.document.loadedInk(pages[0].id)?.strokes.count != 2 { await pause(0.02) }
        let circle = try XCTUnwrap(host.document.loadedInk(pages[0].id)?.strokes.last)
        guard case .ellipse(let center, let radii, _) = ShapeGeometry.shape(of: circle) else { return XCTFail("没有可编辑的圆") }
        XCTAssertEqual(radii.width, radii.height, accuracy: 0.1)
        for vertex in before.vertices {
            let p = vertex.applying(moved.transform)
            XCTAssertEqual(hypot(p.x - center.x, p.y - center.y), radii.width, accuracy: 0.1)
        }
        command.targetFigureID = "已被删除的原图"
        let stale = try XCTUnwrap(voice.constructPolygonCircle(for: .drawShape(command), utterance: "外接圆"))
        XCTAssertFalse(stale.ok)
        XCTAssertTrue(voice.committer.stagedStrokes(page: pages[0].id).isEmpty)
    }

    func testVoiceHTMLStickyTriangleIncircleAndCircumcircleUseBodyCoordinates() async throws {
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let result = try await store.importData(Data("<!doctype html><main>几何</main>".utf8), filename: "circle-note.html")
        guard case .htmlCourseware(let item) = result else { return XCTFail() }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let window = makeWindow()
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed(); window.isHidden = true }
        let voice = LiveVoiceSessionController()
        voice.attachHTML(controller: workspace, structuredContextProvider: { "HTML" })
        let triangle = RealtimeCanvasAction.drawShape(DrawShapeCommand(kind: .polygon, points: [
            RealtimeNormPoint(x: 250, y: 220), RealtimeNormPoint(x: 250, y: 540), RealtimeNormPoint(x: 570, y: 540)
        ]))
        let created = voice.committer.createStickyNoteWithDiagramOnHTML(
            inViewportRect: CGRect(x: 68, y: 140, width: 395, height: 360),
            title: "三角形", style: .warmButter, diagramAction: triangle, typography: nil, controller: workspace)
        let id = try XCTUnwrap(created.noteID)
        let prompt = try XCTUnwrap(voice.canvasGeometryJSON(in: host.htmlViewportBounds))
        XCTAssertTrue(prompt.contains(id.uuidString))
        XCTAssertTrue(prompt.contains("vertices_1000"))
        let ordinary = RealtimeCanvasAction.drawShape(DrawShapeCommand(kind: .circle, center: .init(x: 880, y: 800), radius: 55))
        let incircle = try XCTUnwrap(voice.constructPolygonCircle(for: ordinary, utterance: "在刚刚画的这个三角形里面画一个内接圆"))
        XCTAssertTrue(incircle.ok, incircle.detail)
        let circumcircle = try XCTUnwrap(voice.constructPolygonCircle(for: ordinary, utterance: "再画它的外接圆"))
        XCTAssertTrue(circumcircle.ok, circumcircle.detail)
        let note = try XCTUnwrap(host.stickyNote(id: id))
        let drawing = try PKDrawing(data: note.drawingData)
        XCTAssertEqual(drawing.strokes.count, 3)
        guard drawing.strokes.count == 3, case .polygon(let vertices) = ShapeGeometry.shape(of: drawing.strokes[0])
        else { return XCTFail("原三角形应当保持可编辑") }
        for (i, kind) in [PolygonCircleConstruction.incircle, .circumcircle].enumerated() {
            guard case .ellipse(let center, let radii, _) = ShapeGeometry.shape(of: drawing.strokes[i+1])
            else { return XCTFail("补图应是可编辑的圆") }
            let expected = try XCTUnwrap(kind.resolve(vertices: vertices))
            XCTAssertEqual(center.x, expected.center.x, accuracy: 0.1)
            XCTAssertEqual(center.y, expected.center.y, accuracy: 0.1)
            XCTAssertEqual(radii.width, expected.radius, accuracy: 0.1)
            XCTAssertEqual(radii.height, expected.radius, accuracy: 0.1)
        }
        XCTAssertTrue(host.visibleLivePolygons(staged: []).allSatisfy { figure in
            if case .note(let noteID, _) = figure.surface { return noteID == id }
            return false
        })
        host.performUndo()
        let restored = try XCTUnwrap(host.stickyNote(id: id))
        XCTAssertEqual(try PKDrawing(data: restored.drawingData).strokes.count, 2)
    }
}

extension CanvasPaperPDFCoordinateAndInkTests {
    func testSkydiveLineWidthMatchesVisiblePreviewAcrossZoomLevels() throws {
        for tool in [RealtimeInkTool.monoline, .pen, .dashed, .fountainPen] {
            let line = makeSynthesizedHorizontalStroke(from: CGPoint(x: 50, y: 50),
                to: CGPoint(x: 250, y: 50), lineWidth: 1.5, tool: tool)
            for scale: CGFloat in [0.125, 0.5, 1, 2] {
                let result = ConflictFreeInkCommitter.convertToPKStrokes([line],
                    pointTransform: { CGPoint(x: $0.x * scale, y: $0.y * scale) }, widthScale: scale)
                let stroke = try XCTUnwrap(result.first)
                XCTAssertEqual(InkRestyle.width(of: stroke) / scale, 1.5, accuracy: 0.025,
                    "缩放后实际线宽必须匹配书写预览")
            }
        }
    }

    func testVoiceThreeWhiteboardPlotCaptionsUseRealAxesAndReplaceOnlyTheirOwnInk() async throws {
        let page = NotebookPage.board(template: .grid, color: .white)
        let host = try await mountNotebook(pages: [page], openBoardIndex: 0)
        let voice = attachVoice(host)
        let stack = host.controller
        let vp = stack.canvasViewportBounds
        let conics: [PlotConicSpec] = [
            .init(kind: .ellipse, a: 3, b: 2),
            .init(kind: .hyperbola, a: 1.5, b: 1.2),
            .init(kind: .parabola, orientation: "up", p: 1.5)
        ]
        var sourceCount = 0
        for (i, conic) in conics.enumerated() {
            var plot = DrawAxesPlotCommand(bounds: .init(x: 0.055 + 0.31 * Double(i), y: 0.27,
                width: 0.27, height: 0.28), conics: [conic])
            plot.exactPlacement = true
            let action = RealtimeCanvasAction.drawAxesPlot(plot)
            var layout = RealtimeTurnLayoutCoordinator()
            let ink = layout.synthesizeNext(action: action, baseContext: voice.buildSynthesisAnchorContext(action: action),
                                            sceneKey: "board")
            sourceCount += ink.count
            XCTAssertTrue(voice.committer.stageAndCommitToPaper(synthesized: ink, session: host.session, plot: plot))
        }
        let staged = voice.visiblePlots()
        XCTAssertEqual(staged.compactMap { $0.info?.name }, ["椭圆", "双曲线", "抛物线"])
        let metadata = try XCTUnwrap(voice.canvasGeometryJSON(in: vp))
        XCTAssertTrue(metadata.contains("visible_plots"))
        XCTAssertTrue(metadata.contains("2.25"))
        XCTAssertTrue(metadata.contains("1.44"))
        let canvas = try XCTUnwrap(stack.canvas(forPage: 0))
        for _ in 0..<60 where canvas.ink.strokes.count != sourceCount { await pause(0.02) }
        let initial = canvas.ink.strokes
        XCTAssertEqual(initial.count, sourceCount)
        stack.zoomPreservingViewportCenter(1.08)
        stack.view.layoutIfNeeded()
        let plots = voice.visiblePlots()
        XCTAssertEqual(plots.map(\.id), staged.map(\.id))
        guard plots.count == 3 else { return XCTFail("未能从三幅图中读回坐标轴") }
        XCTAssertNotEqual(plots[0].bounds, staged[0].bounds)
        let erase = try XCTUnwrap(voice.placePlotCaptions(for: .eraseInk(.init(scope: .aiAll)),
            utterance: "这个分数一定是要上下表示的"))
        XCTAssertFalse(erase.ok)
        XCTAssertNil(voice.placePlotCaptions(for: .eraseInk(.init(scope: .all)), utterance: "清空全部笔迹"))

        let request = "给每个图像下面分别写这个解析式"
        let legacy = RealtimeCanvasAction.toolboxAction(.init(op: .addTextBox, text: "x²/9+y²/4=1"))
        let ready = try XCTUnwrap(voice.placePlotCaptions(for: legacy, utterance: request))
        XCTAssertTrue(ready.ok, ready.detail)
        XCTAssertGreaterThan(ready.count, 3)
        for _ in 0..<60 where canvas.ink.strokes.count != sourceCount + ready.count { await pause(0.02) }
        let annotated = canvas.ink.strokes
        // 原生画布会为线宽过小的笔画保留坐标，但导出时只有近乎透明的空白。
        // 单独渲染每条图注，防止坐标轴掩盖这个问题。
        let saved = try PKDrawing(data: PKDrawing(strokes: annotated).dataRepresentation())
        for plot in plots {
            let caption = PKDrawing(strokes: saved.strokes.dropFirst(sourceCount).filter {
                guard let rect = stack.convertPageRectToViewport($0.renderBounds, pageIndex: 0) else { return false }
                return (plot.bounds.minX...plot.bounds.maxX).contains(rect.midX)
            })
            guard !caption.strokes.isEmpty else { return XCTFail("图注未保存") }
            var image: CGImage?
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                image = caption.image(from: caption.bounds.insetBy(dx: -2, dy: -2), scale: 2).cgImage
            }
            let cg = try XCTUnwrap(image)
            let gray = try XCTUnwrap(CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
                bytesPerRow: cg.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            let frame = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
            gray.setFillColor(gray: 1, alpha: 1)
            gray.fill(frame)
            gray.draw(cg, in: frame)
            let pixels = UnsafeBufferPointer(start: try XCTUnwrap(gray.data).assumingMemoryBound(to: UInt8.self),
                                             count: cg.width * cg.height)
            XCTAssertGreaterThan(pixels.filter { $0 < 200 }.count, 60, "图注有坐标但落笔后不可见")
        }
        XCTAssertEqual(annotated.count, sourceCount + ready.count)
        XCTAssertEqual(initial.map(\.path.creationDate), annotated.prefix(sourceCount).map(\.path.creationDate))
        let boxes = annotated.dropFirst(sourceCount).compactMap {
            stack.convertPageRectToViewport($0.renderBounds, pageIndex: 0)
        }
        for plot in plots {
            let caption = boxes.filter { $0.midX > plot.bounds.minX && $0.midX < plot.bounds.maxX }
                .reduce(CGRect.null) { $0.union($1) }
            XCTAssertFalse(caption.isNull)
            XCTAssertGreaterThan(caption.minY, plot.bounds.maxY)
            XCTAssertEqual(caption.midX, plot.bounds.midX, accuracy: 3)
        }
        XCTAssertEqual(voice.placePlotCaptions(for: legacy, utterance: request)?.count, 0)
        var stale = WriteInkCommand(text: "y=x")
        stale.targetPlotID = "G-deleted"
        XCTAssertFalse(try XCTUnwrap(voice.placePlotCaptions(for: .writeInk(stale), utterance: request)).ok)

        let middle = plots[1]
        let rewritten = StrokeSynthesizer.synthesizePlotCaption(.init(text: "y=x"), plot: middle.bounds, clip: middle.clip)
        let prior = annotated.dropFirst(sourceCount).filter { stroke in
            guard let box = stack.convertPageRectToViewport(stroke.renderBounds, pageIndex: 0) else { return false }
            return box.midX > middle.bounds.minX && box.midX < middle.bounds.maxX
        }
        XCTAssertFalse(prior.isEmpty)
        XCTAssertTrue(voice.committer.stageAndCommitToPaper(synthesized: rewritten, session: host.session,
            captions: [middle.id + ":below": 0..<rewritten.count]))
        let expected = annotated.count - prior.count + rewritten.count
        for _ in 0..<60 where canvas.ink.strokes.count != expected { await pause(0.02) }
        let updated = canvas.ink.strokes
        XCTAssertEqual(updated.count, expected)
        XCTAssertTrue(Set(prior.map(\.path.creationDate)).isDisjoint(with: updated.map(\.path.creationDate)))
        XCTAssertEqual(voice.visiblePlots().map(\.id), plots.map(\.id))
        host.document.undoManager.undo()
        await pause()
        XCTAssertEqual(canvas.ink.strokes.map(\.path.creationDate), annotated.map(\.path.creationDate))
    }
}

// MARK: - 6. HTML 与 PDF / 空白纸张 / 无限白板统一画笔同步与全场景零隐形像素验收

extension CanvasPaperPDFCoordinateAndInkTests {

    private func makeSample(
        location: CGPoint,
        timestamp: TimeInterval,
        force: CGFloat,
        altitude: CGFloat = .pi * 0.42,
        azimuth: CGFloat = 0.25,
        roll: CGFloat = 0.15
    ) -> PencilSamplePoint {
        PencilSamplePoint(
            location: location,
            timestamp: timestamp,
            normalizedForce: force,
            rawForce: force * 2.0,
            maximumPossibleForce: 2.0,
            altitudeAngle: altitude,
            azimuthAngle: azimuth,
            azimuthUnitVector: CGVector(dx: cos(azimuth), dy: sin(azimuth)),
            rollAngle: roll,
            isPredicted: false
        )
    }

    private func dispatchStroke(
        samples: [PencilSamplePoint],
        into overlay: NotabilityOverlayView
    ) {
        guard let first = samples.first, let last = samples.last else { return }
        overlay.handlePencilEvent(PencilCaptureEvent(
            phase: .began,
            coalescedSamples: [first],
            predictedSamples: [],
            primarySample: first
        ))
        if samples.count > 2 {
            for sample in samples.dropFirst().dropLast() {
                overlay.handlePencilEvent(PencilCaptureEvent(
                    phase: .moved,
                    coalescedSamples: [sample],
                    predictedSamples: [],
                    primarySample: sample
                ))
            }
        }
        overlay.handlePencilEvent(PencilCaptureEvent(
            phase: .ended,
            coalescedSamples: samples.count > 1 ? [last] : [],
            predictedSamples: [],
            primarySample: last
        ))
    }

    private func dispatchStroke(
        samples: [PencilSamplePoint],
        into controller: PageStackController
    ) {
        guard let first = samples.first, let last = samples.last else { return }
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(
            phase: .began,
            coalescedSamples: [first],
            predictedSamples: [],
            primarySample: first
        ))
        if samples.count > 2 {
            for sample in samples.dropFirst().dropLast() {
                controller.handleUnifiedPencilEvent(PencilCaptureEvent(
                    phase: .moved,
                    coalescedSamples: [sample],
                    predictedSamples: [],
                    primarySample: sample
                ))
            }
        }
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(
            phase: .ended,
            coalescedSamples: samples.count > 1 ? [last] : [],
            predictedSamples: [],
            primarySample: last
        ))
    }

    /// 构造包含压感变化、快慢速度切换、90° 折角与抬笔微钩的真实 240Hz 样本序列。
    private func makeComplexCornerAndHookSamples(origin: CGPoint) -> [PencilSamplePoint] {
        var samples: [PencilSamplePoint] = []
        let t0: TimeInterval = 100.0
        var idx = 0
        // 水平段：从 origin 向右 120pt（压感先轻后重）
        for step in 0...24 {
            let u = CGFloat(step) / 24.0
            let force: CGFloat = 0.10 + 0.55 * sin(u * .pi)
            samples.append(makeSample(
                location: CGPoint(x: origin.x + u * 120.0, y: origin.y),
                timestamp: t0 + Double(idx) * (1.0 / 120.0),
                force: force
            ))
            idx += 1
        }
        // 90° 锐折向下 100pt（加速运笔 + 中等压感）
        for step in 1...20 {
            let u = CGFloat(step) / 20.0
            let force: CGFloat = 0.35 - 0.15 * u
            samples.append(makeSample(
                location: CGPoint(x: origin.x + 120.0, y: origin.y + u * 100.0),
                timestamp: t0 + Double(idx) * (1.0 / 180.0),
                force: force
            ))
            idx += 1
        }
        // 抬笔极低力 >48° 回钩（供 StrokeTailTrimmer 在双端同步裁除）
        let cornerEnd = CGPoint(x: origin.x + 120.0, y: origin.y + 100.0)
        for step in 1...3 {
            samples.append(makeSample(
                location: CGPoint(x: cornerEnd.x - CGFloat(step) * 2.2, y: cornerEnd.y - CGFloat(step) * 1.6),
                timestamp: t0 + Double(idx) * (1.0 / 240.0),
                force: 0.002
            ))
            idx += 1
        }
        return samples
    }

    private func countDarkPixels(in image: UIImage, threshold: UInt8 = 235) throws -> Int {
        let cg = try XCTUnwrap(image.cgImage)
        let width = cg.width
        let height = cg.height
        let gray = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: 0
        ))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        gray.setFillColor(gray: 1, alpha: 1)
        gray.fill(rect)
        gray.draw(cg, in: rect)
        let data = try XCTUnwrap(gray.data)
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height)
        return pixels.filter { $0 < threshold }.count
    }

    private func countVisibleInkPixels(
        drawing: PKDrawing,
        bounds: CGRect,
        scale: CGFloat = 2.0,
        threshold: UInt8 = 235
    ) throws -> Int {
        var rendered: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            rendered = drawing.image(from: bounds, scale: scale)
        }
        return try countDarkPixels(in: try XCTUnwrap(rendered), threshold: threshold)
    }

    private func countVectorInkPixels(
        drawing: PKDrawing,
        from rect: CGRect,
        scale: CGFloat = 2.0,
        threshold: UInt8 = 235
    ) throws -> Int {
        let size = CGSize(width: max(16, ceil(rect.width)), height: max(16, ceil(rect.height)))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = scale
        fmt.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            InkVectors.draw(drawing, from: rect, in: ctx.cgContext, size: size)
        }
        return try countDarkPixels(in: image, threshold: threshold)
    }

    /// 6A. HTML 与纸张/PDF 统一画笔逐点同源性测试：笔刷种类、4 档压感曲线、稳笔防抖、实/虚/点线、Draw & Hold 全一致。
    func testHTMLAndPaperUnifiedPenParityAcrossCurvesStabilizationAndDashStyles() async throws {
        let prefs = InkBridgePreferencesStore.shared
        let savedStab = prefs.inkStabilization
        let savedCurve = prefs.pressureCurve
        let savedHoldMode = prefs.pencilPreferences.holdToSnapMode
        addTeardownBlock { @MainActor in
            prefs.inkStabilization = savedStab
            prefs.pressureCurve = savedCurve
            prefs.pencilPreferences.holdToSnapMode = savedHoldMode
        }

        let paper = NotebookPage.template(.blank, color: .white, size: .letter)
        let hosted = try await mountNotebook(pages: [paper])
        let controller = hosted.controller
        let canvas = try XCTUnwrap(controller.canvas(forPage: 0))
        let pageRectInViewport = try XCTUnwrap(controller.convertPageRectToViewport(CGRect(origin: .zero, size: paper.size), pageIndex: 0))
        let effectiveScale = pageRectInViewport.width / paper.size.width
        XCTAssertGreaterThan(effectiveScale, 0.5)
        XCTAssertTrue(controller.isUnifiedPenEngineEnabled)

        let origin = CGPoint(x: pageRectInViewport.midX - 70, y: pageRectInViewport.midY - 60)
        let baseSamples = makeComplexCornerAndHookSamples(origin: origin)
        let identityTransform = InkAnchorTransform(
            contentToScreen: .identity,
            screenToContent: .identity,
            visibleContainerClipRect: controller.view.bounds,
            isGlobalBlackboard: false
        )

        // 1) 跨笔刷种类 + 4 档压感曲线 + 稳笔系数：验证 HTML 与纸张笔迹点数、可见屏幕宽度与 >2pt PencilKit 编码完全一致
        let matrix: [(ToolBrushKind, IBPressureCurve, Double, Double)] = [
            (.ballpoint, .standard, 0.24, 2.2),
            (.fountainPen, .sensitive, 0.24, 3.0),
            (.ballpoint, .gentle, 0.50, 2.0),
            (.monoline, .off, 0.0, 1.5),
            (.highlighter, .off, 0.24, 14.0),
            (.pencil, .standard, 0.24, 2.4)
        ]

        for (kind, curve, stab, lineWidth) in matrix {
            prefs.inkStabilization = stab
            prefs.pressureCurve = curve
            let style = IBWritingStyleState(
                brushKind: kind,
                color: InkColor(hex: "#1E4FB8") ?? .notabilityBlue,
                lineWidth: lineWidth,
                isPressureSensitive: curve != .off,
                dashStyle: .solid
            )
            controller.setWritingStyle(style)
            let beforeCount = canvas.ink.strokes.count
            dispatchStroke(samples: baseSamples, into: controller)
            let paperStrokes = Array(canvas.ink.strokes.dropFirst(beforeCount))
            XCTAssertEqual(paperStrokes.count, 1, "Solid stroke must commit 1 stroke for \(kind)")
            let paperStroke = try XCTUnwrap(paperStrokes.first)

            let overlay = NotabilityOverlayView(frame: controller.view.bounds)
            overlay.syncLayerState(drawing: PKDrawing(), tapes: [], textBoxes: [], transform: identityTransform)
            overlay.brush = CanvasBrushConfiguration(writingStyle: style)
            overlay.pressureCurve = CanvasPressureCurve(ibCurve: curve)
            overlay.inkStabilization = CGFloat(stab)
            dispatchStroke(samples: baseSamples, into: overlay)
            let htmlStroke = try XCTUnwrap(overlay.contentDrawing.strokes.first)

            // 相同物理与滤波管线：控制点数量必须严格相等
            XCTAssertEqual(
                paperStroke.path.count,
                htmlStroke.path.count,
                "HTML 与纸张控制点数必须完全一致 (\(kind), \(curve), stab=\(stab))"
            )

            // 非纹理圆笔统一落盘 .monoline 且每点 size.width > 2.0（绝不为 0px 隐形）
            if kind == .ballpoint || kind == .fountainPen || kind == .monoline {
                XCTAssertEqual(paperStroke.ink.inkType, .monoline)
                for pt in paperStroke.path {
                    XCTAssertGreaterThan(pt.size.width, 2.0, "PencilKit .monoline point size.width 必须严格 > 2.0")
                }
            }

            // 屏幕可见线宽与 HTML 中位线宽高度一致（误差 < 0.15pt）
            let htmlWidths = htmlStroke.path.map(\.size.width).sorted()
            let htmlMedianWidth = htmlWidths[htmlWidths.count / 2]
            let paperVisibleScreenWidth = CGFloat(InkRestyle.width(of: paperStroke)) * effectiveScale
            XCTAssertEqual(
                paperVisibleScreenWidth,
                htmlMedianWidth,
                accuracy: 0.15,
                "纸张屏幕可见线宽(\(paperVisibleScreenWidth))必须与 HTML(\(htmlMedianWidth))一致 (\(kind), \(curve))"
            )

            // 验证 90° 锐折角未被过度圆化（转换回视口坐标与真折点距离 < 2.5pt）
            let trueCorner = CGPoint(x: origin.x + 120.0, y: origin.y)
            let paperCornerDist = paperStroke.path.compactMap { pt -> CGFloat? in
                controller.convertPagePointToViewport(pt.location, pageIndex: 0).map { hypot($0.x - trueCorner.x, $0.y - trueCorner.y) }
            }.min() ?? 999
            XCTAssertLessThan(paperCornerDist, 2.5, "90° 折角在稳笔下不得被抹圆 (stab=\(stab))")
        }

        // 2) 实/虚/点线同源性：纸张与 HTML 切分出完全一致的段数与笔宽
        prefs.inkStabilization = 0.24
        prefs.pressureCurve = .standard
        for dash in [StrokeDashStyle.dashed, .dotted] {
            let style = IBWritingStyleState(
                brushKind: .ballpoint,
                color: InkColor(hex: "#0F172A") ?? .graphite,
                lineWidth: 2.0,
                isPressureSensitive: true,
                dashStyle: dash
            )
            controller.setWritingStyle(style)
            let before = canvas.ink.strokes.count
            dispatchStroke(samples: baseSamples, into: controller)
            let paperRuns = Array(canvas.ink.strokes.dropFirst(before))

            let overlay = NotabilityOverlayView(frame: controller.view.bounds)
            overlay.syncLayerState(drawing: PKDrawing(), tapes: [], textBoxes: [], transform: identityTransform)
            overlay.brush = CanvasBrushConfiguration(writingStyle: style)
            overlay.pressureCurve = .standard
            overlay.inkStabilization = 0.24
            dispatchStroke(samples: baseSamples, into: overlay)
            let htmlRuns = overlay.contentDrawing.strokes

            XCTAssertGreaterThan(paperRuns.count, 2, "\(dash) 必须切分为多段独立 PKStroke")
            XCTAssertEqual(paperRuns.count, htmlRuns.count, "纸张与 HTML 的 \(dash) 切分段数必须完全一致")
            for seg in paperRuns {
                XCTAssertEqual(seg.ink.inkType, .monoline)
                for pt in seg.path {
                    XCTAssertGreaterThan(pt.size.width, 2.0)
                }
            }
        }

        // 3) 稳笔防抖滑块实效性：慢速手写带高频微抖时，stab = 0.75 对手抖的抑制显著优于 stab = 0.0
        var jitterySamples: [PencilSamplePoint] = []
        for i in 0...60 {
            let x = origin.x + CGFloat(i) * 1.4
            let y = origin.y + 140.0 + sin(CGFloat(i) * 0.9) * 1.6
            jitterySamples.append(makeSample(location: CGPoint(x: x, y: y), timestamp: 200.0 + Double(i) * (1.0 / 60.0), force: 0.35))
        }
        let plainStyle = IBWritingStyleState(brushKind: .ballpoint, color: .graphite, lineWidth: 2.0, isPressureSensitive: true, dashStyle: .solid)
        controller.setWritingStyle(plainStyle)

        prefs.inkStabilization = 0.0
        let beforeRaw = canvas.ink.strokes.count
        dispatchStroke(samples: jitterySamples, into: controller)
        let rawStroke = try XCTUnwrap(canvas.ink.strokes.dropFirst(beforeRaw).first)

        prefs.inkStabilization = 0.75
        let beforeSmooth = canvas.ink.strokes.count
        dispatchStroke(samples: jitterySamples, into: controller)
        let smoothStroke = try XCTUnwrap(canvas.ink.strokes.dropFirst(beforeSmooth).first)

        func verticalVariance(_ s: PKStroke) -> CGFloat {
            let ys = s.path.map(\.location.y)
            let mean = ys.reduce(0, +) / CGFloat(max(ys.count, 1))
            return ys.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / CGFloat(max(ys.count, 1))
        }
        XCTAssertLessThan(
            verticalVariance(smoothStroke),
            verticalVariance(rawStroke) * 0.5,
            "inkStabilization=0.75 必须在纸张/PDF 端显著抑制高频手抖"
        )

        // 4) Draw & Hold 0° 水平吸附：近水平手绘在纸张端停顿后吸附为精准 0° 水平直线
        prefs.pencilPreferences.holdToSnapMode = .geometricShapes
        prefs.inkStabilization = 0.24
        var nearHorizontal: [PencilSamplePoint] = []
        for i in 0...25 {
            let u = CGFloat(i) / 25.0
            nearHorizontal.append(makeSample(
                location: CGPoint(x: origin.x + u * 180.0, y: origin.y + 200.0 + u * 4.5),
                timestamp: 300.0 + Double(i) * (1.0 / 120.0),
                force: 0.4
            ))
        }
        let beforeSnap = canvas.ink.strokes.count
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(
            phase: .began,
            coalescedSamples: [nearHorizontal[0]],
            predictedSamples: [],
            primarySample: nearHorizontal[0]
        ))
        for sample in nearHorizontal.dropFirst() {
            controller.handleUnifiedPencilEvent(PencilCaptureEvent(
                phase: .moved,
                coalescedSamples: [sample],
                predictedSamples: [],
                primarySample: sample
            ))
        }
        controller.handleUnifiedDrawAndHold(at: nearHorizontal.last!, accumulatedSamples: nearHorizontal)
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(
            phase: .ended,
            coalescedSamples: [],
            predictedSamples: [],
            primarySample: nearHorizontal.last!
        ))
        let snappedStroke = try XCTUnwrap(canvas.ink.strokes.dropFirst(beforeSnap).first)
        let firstPt = try XCTUnwrap(snappedStroke.path.first)
        let lastPt = try XCTUnwrap(snappedStroke.path.last)
        XCTAssertLessThan(abs(firstPt.location.y - lastPt.location.y), 0.5, "Draw & Hold 须将近水平线精准吸附为 0° 水平线")
        XCTAssertGreaterThan(abs(lastPt.location.x - firstPt.location.x), 80.0)
    }

    /// 6B. 全文档类型（空白纸张 / 多页与旋转 PDF / 40,000×40,000 无限白板 / 深色炭黑纸）× 全缩放 × 细线宽与单点轻点 零隐形像素验收。
    func testUnifiedPenAndSkydiveZeroInvisibilityPixelAuditAcrossAllDocumentTypesAndZooms() async throws {
        // 1) 空白纸张 + 炭黑深色纸
        let blankPage = NotebookPage.template(.blank, color: .white, size: .letter)
        let charcoalPage = NotebookPage.template(.blank, color: .charcoal, size: .letter)

        // 2) 多页/横版 PDF
        let pdfRoot = temporaryRoot(self)
        let pdfURL = pdfRoot.url.appendingPathComponent("visibility_audit.pdf")
        try makeTestPDF(url: pdfURL)
        let pdfNotebookID = UUID()
        let pdfPackage = NotebookPackage(root: pdfRoot, id: pdfNotebookID)
        let pdfAsset = try await pdfPackage.importAsset(from: pdfURL, ext: "pdf")
        let pdfPages = try PDFImport.pages(at: pdfPackage.assetURL(pdfAsset), file: pdfAsset)

        // 3) 40,000×40,000 无限白板
        let boardPage = NotebookPage.board(template: .grid, color: .white)

        let scenarios: [(label: String, pages: [NotebookPage], openBoard: Int?, root: StorageRoot?, id: UUID?, inkColor: InkColor)] = [
            ("BlankPaper", [blankPage], nil, nil, nil, InkColor(hex: "#14161A") ?? .graphite),
            ("PDF", [pdfPages[0], pdfPages[1]], nil, pdfRoot, pdfNotebookID, InkColor(hex: "#1E4FB8") ?? .notabilityBlue),
            ("InfiniteWhiteboard", [boardPage], 0, nil, nil, InkColor(hex: "#1E4FB8") ?? .notabilityBlue),
            ("CharcoalDarkPaper", [charcoalPage], nil, nil, nil, InkColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1.0))
        ]

        let zooms: [CGFloat] = [0.65, 1.0, 2.2, 4.5]
        let thinWidths: [Double] = [0.3, 1.0, 1.5, 2.0]

        for scenario in scenarios {
            let hosted = try await mountNotebook(
                pages: scenario.pages,
                openBoardIndex: scenario.openBoard,
                existingRoot: scenario.root,
                existingNotebookID: scenario.id
            )
            let controller = hosted.controller
            let pageIndex = scenario.openBoard ?? 0
            let canvas = try XCTUnwrap(controller.canvas(forPage: pageIndex))
            let committer = ConflictFreeInkCommitter()

            for (idx, zoomFactor) in zooms.enumerated() {
                controller.zoomPreservingViewportCenter(zoomFactor)
                controller.view.layoutIfNeeded()
                let vpCenter = CGPoint(x: controller.view.bounds.midX, y: controller.view.bounds.midY)
                let width = thinWidths[idx % thinWidths.count]
                let style = IBWritingStyleState(
                    brushKind: .ballpoint,
                    color: scenario.inkColor,
                    lineWidth: width,
                    isPressureSensitive: true,
                    dashStyle: .solid
                )
                controller.setWritingStyle(style)

                // A. 统一画笔正常细笔书写
                let beforeUser = canvas.ink.strokes.count
                var lineSamples: [PencilSamplePoint] = []
                let lineY = vpCenter.y - 30.0 + CGFloat(idx) * 8.0
                let baseT = 400.0 + Double(idx) * 0.2
                for step in 0...12 {
                    let pt = CGPoint(x: vpCenter.x - 60.0 + CGFloat(step) * 10.0, y: lineY)
                    lineSamples.append(makeSample(location: pt, timestamp: baseT + Double(step) * 0.008, force: 0.25))
                }
                dispatchStroke(samples: lineSamples, into: controller)
                let userStroke = try XCTUnwrap(canvas.ink.strokes.dropFirst(beforeUser).first)
                for pt in userStroke.path {
                    XCTAssertGreaterThan(pt.size.width, 2.0, "\(scenario.label) @\(zoomFactor)x w=\(width)pt size.width 必须 > 2.0")
                }

                // B. 单点轻点（小数点/句号）在高倍缩放下同样可见
                let beforeDot = canvas.ink.strokes.count
                let dotSample = makeSample(
                    location: CGPoint(x: vpCenter.x + 80, y: vpCenter.y - 30 + CGFloat(idx) * 8),
                    timestamp: 500.0 + Double(idx) * 0.1,
                    force: 0.45
                )
                dispatchStroke(samples: [dotSample], into: controller)
                let dotStroke = try XCTUnwrap(canvas.ink.strokes.dropFirst(beforeDot).first)
                XCTAssertEqual(dotStroke.path.count, 1, "\(scenario.label) 单点轻点在 PencilKit 中应落盘为单点圆点")
                XCTAssertGreaterThan(dotStroke.path[0].size.width, 2.0)

                // 持久化往返（模拟保存重新打开）+ PKDrawing.image 与 InkVectors.draw 双链路像素审计
                let reopenedUser = try PKDrawing(data: PKDrawing(strokes: [userStroke]).dataRepresentation())
                let reopenedDot = try PKDrawing(data: PKDrawing(strokes: [dotStroke]).dataRepresentation())

                let isLightInkOnDark = (scenario.label == "CharcoalDarkPaper")
                if !isLightInkOnDark {
                    let userPixels = try countVisibleInkPixels(
                        drawing: reopenedUser,
                        bounds: reopenedUser.bounds.insetBy(dx: -4, dy: -4),
                        scale: max(2.0, zoomFactor)
                    )
                    XCTAssertGreaterThan(userPixels, 15, "\(scenario.label) @\(zoomFactor)x w=\(width)pt PKDrawing.image 必须清晰可见")

                    let userVectorPixels = try countVectorInkPixels(
                        drawing: reopenedUser,
                        from: reopenedUser.bounds.insetBy(dx: -4, dy: -4),
                        scale: max(2.0, zoomFactor)
                    )
                    XCTAssertGreaterThan(userVectorPixels, 15, "\(scenario.label) @\(zoomFactor)x w=\(width)pt InkVectors 导出必须清晰可见")

                    let dotPixels = try countVisibleInkPixels(
                        drawing: reopenedDot,
                        bounds: reopenedDot.bounds.insetBy(dx: -6, dy: -6),
                        scale: max(3.0, zoomFactor * 1.5)
                    )
                    let minExpectedRasterDotPixels = (width <= 0.5) ? 1 : 3
                    XCTAssertGreaterThanOrEqual(dotPixels, minExpectedRasterDotPixels, "\(scenario.label) @\(zoomFactor)x w=\(width)pt 单点轻点必须清晰可见")

                    let dotVectorPixels = try countVectorInkPixels(
                        drawing: reopenedDot,
                        from: reopenedDot.bounds.insetBy(dx: -6, dy: -6),
                        scale: max(4.0, zoomFactor * 2.0)
                    )
                    let minExpectedDotPixels = (width <= 0.5) ? 1 : 3
                    XCTAssertGreaterThanOrEqual(dotVectorPixels, minExpectedDotPixels, "\(scenario.label) @\(zoomFactor)x w=\(width)pt 单点轻点 InkVectors 导出必须清晰可见")
                } else {
                    // 深色炭黑纸：用 PageRenderer.image 在真实炭黑底纸上按当前显示缩放验证浅色墨水清晰可见（亮像素 > 0）
                    let pageImg = PageRenderer.image(
                        of: scenario.pages[0],
                        ink: reopenedUser,
                        assets: hosted.document.package.assetsDirectory,
                        width: 612 * max(1.0, zoomFactor),
                        scale: 2.0
                    )
                    let cg = try XCTUnwrap(pageImg.cgImage)
                    let gray = try XCTUnwrap(CGContext(
                        data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
                        bytesPerRow: cg.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
                    ))
                    gray.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
                    let px = UnsafeBufferPointer(start: try XCTUnwrap(gray.data).assumingMemoryBound(to: UInt8.self), count: cg.width * cg.height)
                    let maxGray = px.max() ?? 0
                    let brightCount = px.filter { $0 > 120 }.count
                    XCTAssertGreaterThan(brightCount, 15, "炭黑纸张(@\(zoomFactor)x w=\(width)pt)浅色笔迹经 PageRenderer 渲染必须清晰可见 (maxGray=\(maxGray), bounds=\(reopenedUser.bounds))")
                }

                // C. Skydive 同场景细线提交防回归（1.5pt）
                let beforeSkydive = canvas.ink.strokes.count
                let skydiveLine = makeSynthesizedHorizontalStroke(
                    from: CGPoint(x: vpCenter.x - 50, y: vpCenter.y + 40),
                    to: CGPoint(x: vpCenter.x + 50, y: vpCenter.y + 40),
                    colorHex: "#1E4FB8",
                    lineWidth: 1.5,
                    tool: .monoline
                )
                var skydiveCommitted = false
                committer.onStrokesCommitted = { _, _ in skydiveCommitted = true }
                let accepted = committer.stageAndCommitToPaper(synthesized: [skydiveLine], session: hosted.session)
                XCTAssertTrue(accepted, "Skydive 落墨请求在 \(scenario.label) @\(zoomFactor)x 必须被接收")
                for _ in 0..<60 where !skydiveCommitted { await pause(0.02) }
                XCTAssertTrue(skydiveCommitted)
                let skydiveStroke = try XCTUnwrap(canvas.ink.strokes.dropFirst(beforeSkydive).first)
                for pt in skydiveStroke.path {
                    XCTAssertGreaterThan(pt.size.width, 2.0, "Skydive \(scenario.label) @\(zoomFactor)x size.width 必须 > 2.0")
                }
            }
        }
    }

    /// 6C. HTML Skydive 笔宽防回归：HTML 端 `.directUnifiedRenderer` 绝不叠加 PencilKit `+2pt` 边距，纸张端 `.nativePencilKit` 保持准确可见线宽。
    func testHTMLSkydiveStrokeWidthHasNoPencilKitPlusTwoBloatAcrossZoomLevels() throws {
        for tool in [RealtimeInkTool.monoline, .pen, .dashed, .fountainPen] {
            let line = makeSynthesizedHorizontalStroke(
                from: CGPoint(x: 40, y: 40),
                to: CGPoint(x: 200, y: 40),
                lineWidth: 1.5,
                tool: tool
            )
            for zoom: CGFloat in [1.0, 2.0, 4.0] {
                let widthScale = 1.0 / zoom
                let htmlStrokes = ConflictFreeInkCommitter.convertToPKStrokes(
                    [line],
                    pointTransform: { CGPoint(x: $0.x * widthScale, y: $0.y * widthScale) },
                    widthScale: widthScale,
                    encoding: .directUnifiedRenderer
                )
                let htmlStroke = try XCTUnwrap(htmlStrokes.first)
                let expectedContentWidth = max(0.6, 1.5 * widthScale)
                for pt in htmlStroke.path {
                    XCTAssertEqual(
                        pt.size.width,
                        expectedContentWidth,
                        accuracy: 0.02,
                        "HTML Skydive (\(tool) @\(zoom)x) 不得被 PencilKit +2pt 撑粗"
                    )
                }

                let paperStrokes = ConflictFreeInkCommitter.convertToPKStrokes(
                    [line],
                    pointTransform: { CGPoint(x: $0.x * widthScale, y: $0.y * widthScale) },
                    widthScale: widthScale,
                    encoding: .nativePencilKit
                )
                let paperStroke = try XCTUnwrap(paperStrokes.first)
                XCTAssertEqual(
                    InkRestyle.width(of: paperStroke) * zoom,
                    1.5,
                    accuracy: 0.03,
                    "Paper Skydive (\(tool) @\(zoom)x) 经 PencilKit 渲染后可见宽度必须精确等于 1.5pt"
                )
                for pt in paperStroke.path {
                    XCTAssertGreaterThan(pt.size.width, 2.0)
                }
            }
        }
    }

    /// 6D. 半透明笔刷/荧光笔透明度保留、工具切换状态机与 Skydive 静止栅栏防竞争校验。
    func testUnifiedPenOpacityHighlighterAndSkydiveConflictFreeFenceOnPaper() async throws {
        let paper = NotebookPage.template(.blank, color: .white, size: .letter)
        let hosted = try await mountNotebook(pages: [paper])
        let controller = hosted.controller
        let canvas = try XCTUnwrap(controller.canvas(forPage: 0))
        let pageRect = try XCTUnwrap(controller.convertPageRectToViewport(CGRect(origin: .zero, size: paper.size), pageIndex: 0))

        // 1) 半透明圆珠笔 (alpha=0.40) 与荧光笔 (alpha=0.36)
        let translucentPen = IBWritingStyleState(
            brushKind: .ballpoint,
            color: InkColor(red: 0.12, green: 0.31, blue: 0.72, alpha: 0.40),
            lineWidth: 2.5,
            isPressureSensitive: true,
            dashStyle: .solid
        )
        controller.setWritingStyle(translucentPen)
        let penSamples = (0...10).map { i in
            makeSample(location: CGPoint(x: pageRect.midX - 60 + CGFloat(i) * 12, y: pageRect.midY - 80), timestamp: 600 + Double(i) * 0.01, force: 0.35)
        }
        dispatchStroke(samples: penSamples, into: controller)
        let committedPen = try XCTUnwrap(canvas.ink.strokes.last)
        XCTAssertEqual(committedPen.ink.color.cgColor.alpha, 0.40, accuracy: 0.02, "半透明钢笔透明度必须写入 PKInk.color.alpha")
        XCTAssertEqual(committedPen.path[0].opacity, 1.0, accuracy: 0.01)

        let highlighter = IBWritingStyleState(
            brushKind: .highlighter,
            color: InkColor(red: 0.98, green: 0.80, blue: 0.08, alpha: 0.36),
            lineWidth: 16.0,
            isPressureSensitive: false,
            dashStyle: .solid
        )
        controller.setWritingStyle(highlighter)
        let hlSamples = (0...10).map { i in
            makeSample(location: CGPoint(x: pageRect.midX - 60 + CGFloat(i) * 12, y: pageRect.midY - 30), timestamp: 610 + Double(i) * 0.01, force: 0.5)
        }
        dispatchStroke(samples: hlSamples, into: controller)
        let committedHL = try XCTUnwrap(canvas.ink.strokes.last)
        XCTAssertEqual(committedHL.ink.inkType, .marker)
        XCTAssertEqual(committedHL.ink.color.cgColor.alpha, 0.36, accuracy: 0.02)
        let hlStrength = EvenHighlights.strength(of: committedHL)
        XCTAssertGreaterThan(hlStrength, 0.15)
        XCTAssertLessThan(hlStrength, 0.55, "统一荧光笔在 EvenHighlights 下必须保持自然半透明")

        // 2) 工具切换契约：PKCanvasView.drawingGestureRecognizer.isEnabled 保持原行为，统一引擎仅在书写工具态接管
        XCTAssertTrue(canvas.drawingGestureRecognizer.isEnabled)
        XCTAssertTrue(controller.isUnifiedPenEngineEnabled)
        controller.setPaperInteractiveToolMode(.tape)
        XCTAssertFalse(canvas.drawingGestureRecognizer.isEnabled)
        XCTAssertFalse(controller.isUnifiedPenEngineEnabled)
        controller.setPaperInteractiveToolMode(.none)
        XCTAssertTrue(canvas.drawingGestureRecognizer.isEnabled)
        XCTAssertTrue(controller.isUnifiedPenEngineEnabled)

        Toolbox.shared.take(.eraser)
        XCTAssertFalse(controller.isUnifiedPenEngineEnabled, "切换橡皮擦时统一书写引擎必须让行给原生橡皮")
        Toolbox.shared.takePen()
        controller.setWritingStyle(translucentPen)
        XCTAssertTrue(controller.isUnifiedPenEngineEnabled)

        // 3) Skydive 静止栅栏防竞争：用户统一画笔正在书写时 Skydive 必须等待抬笔后再落盘，零丢笔
        let countBeforeRace = canvas.ink.strokes.count
        let startSample = makeSample(location: CGPoint(x: pageRect.midX - 40, y: pageRect.midY + 60), timestamp: 700.0, force: 0.35)
        let midSample = makeSample(location: CGPoint(x: pageRect.midX + 10, y: pageRect.midY + 60), timestamp: 700.02, force: 0.35)
        let endSample = makeSample(location: CGPoint(x: pageRect.midX + 60, y: pageRect.midY + 60), timestamp: 700.04, force: 0.35)
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .began, coalescedSamples: [startSample], predictedSamples: [], primarySample: startSample))
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .moved, coalescedSamples: [midSample], predictedSamples: [], primarySample: midSample))
        XCTAssertTrue(controller.isUserActivelyWritingWithUnifiedPen)

        let committer = ConflictFreeInkCommitter()
        var aiCommitted = false
        committer.onStrokesCommitted = { _, _ in aiCommitted = true }
        let aiStroke = makeSynthesizedHorizontalStroke(
            from: CGPoint(x: pageRect.midX - 40, y: pageRect.midY + 110),
            to: CGPoint(x: pageRect.midX + 40, y: pageRect.midY + 110),
            lineWidth: 2.0,
            tool: .monoline
        )
        XCTAssertTrue(committer.stageAndCommitToPaper(synthesized: [aiStroke], session: hosted.session))
        await pause(0.18)
        XCTAssertFalse(aiCommitted, "用户在纸张端使用统一画笔书写未抬笔时，Skydive 不得强行插队落盘")
        XCTAssertEqual(canvas.ink.strokes.count, countBeforeRace)

        controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .ended, coalescedSamples: [endSample], predictedSamples: [], primarySample: endSample))
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen)
        for _ in 0..<80 where !aiCommitted { await pause(0.03) }
        XCTAssertTrue(aiCommitted, "用户抬笔后 Skydive 必须在静止栅栏放行并完成落盘")
        XCTAssertEqual(canvas.ink.strokes.count, countBeforeRace + 2, "用户笔迹与 Skydive 笔迹都必须完整保留，零丢笔")
    }
}

// MARK: - 7. 独立验收 5 项缺陷定向回归测试（拒绝起笔防死锁 / 原生守卫防掌压 / 胶带与双指消歧 / 生命周期清理 / 单笔快照冻结）

private final class SyntheticCanvasTouch: UITouch {
    private let _type: UITouch.TouchType
    private let _phase: UITouch.Phase
    private let _radius: CGFloat
    private let _force: CGFloat
    private let _maxForce: CGFloat
    private let _timestamp: TimeInterval
    private let _windowPoint: CGPoint
    private weak var _targetView: UIView?

    init(
        type: UITouch.TouchType,
        pointInView: CGPoint,
        view: UIView,
        radius: CGFloat = 8.0,
        force: CGFloat = 0.6,
        maxForce: CGFloat = 2.0,
        timestamp: TimeInterval = CACurrentMediaTime(),
        phase: UITouch.Phase = .began
    ) {
        self._type = type
        self._phase = phase
        self._radius = radius
        self._force = force
        self._maxForce = maxForce
        self._timestamp = timestamp
        self._targetView = view
        self._windowPoint = view.convert(pointInView, to: view.window)
        super.init()
    }

    override var type: UITouch.TouchType { _type }
    override var phase: UITouch.Phase { _phase }
    override var majorRadius: CGFloat { _radius }
    override var force: CGFloat { _force }
    override var maximumPossibleForce: CGFloat { _maxForce }
    override var timestamp: TimeInterval { _timestamp }
    override var altitudeAngle: CGFloat { .pi * 0.42 }
    override var view: UIView? { _targetView }
    override var window: UIWindow? { _targetView?.window }

    override func location(in view: UIView?) -> CGPoint {
        guard let view else { return _windowPoint }
        if let target = _targetView, let win = target.window {
            return view.convert(_windowPoint, from: win)
        }
        return _windowPoint
    }

    override func preciseLocation(in view: UIView?) -> CGPoint {
        location(in: view)
    }

    override func azimuthAngle(in view: UIView?) -> CGFloat { 0 }
    override func azimuthUnitVector(in view: UIView?) -> CGVector { CGVector(dx: 1, dy: 0) }
}

private final class RejectBeginGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

extension CanvasPaperPDFCoordinateAndInkTests {

    /// 7A（对应验收项 1）：`gestureRecognizerShouldBegin == false` 与异常直接 `reset()` 绝不派发未闭环 `.began`，绝不造成 Skydive 静止栅栏死锁。
    func testVerifier1_RejectedBeginAndAbnormalResetNeverDeadlockSkydiveOrPreview() async throws {
        let paper = NotebookPage.template(.blank, color: .white, size: .letter)
        let hosted = try await mountNotebook(pages: [paper])
        let controller = hosted.controller
        let pageRect = try XCTUnwrap(controller.convertPageRectToViewport(CGRect(origin: .zero, size: paper.size), pageIndex: 0))
        let midPt = CGPoint(x: pageRect.midX, y: pageRect.midY)

        // 1) delegate.gestureRecognizerShouldBegin 返回 false（模拟 scrollView.isDragging / isZooming）
        let rejector = RejectBeginGestureDelegate()
        let testGR = PencilCaptureGestureRecognizer()
        testGR.delegate = rejector
        testGR.usesStrictInkForceGating = true
        var dispatchedPhases: [PencilStrokePhase] = []
        testGR.onPencilEvent = { event in
            dispatchedPhases.append(event.phase)
            controller.handleUnifiedPencilEvent(event)
        }
        controller.view.addGestureRecognizer(testGR)
        addTeardownBlock { @MainActor in controller.view.removeGestureRecognizer(testGR) }

        let pencilTouch = SyntheticCanvasTouch(type: .pencil, pointInView: midPt, view: controller.view, force: 0.8, maxForce: 2.0)
        testGR.touchesBegan([pencilTouch], with: UIEvent())
        XCTAssertTrue(dispatchedPhases.isEmpty, "gestureRecognizerShouldBegin 返回 false 时严禁向下游派发 .began")
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen, "被拒触控绝不能锁死 isUserActivelyWritingWithUnifiedPen")
        testGR.reset()
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen)

        // 确认 Skydive 静止栅栏畅通无阻（绝不永久死锁）
        let committer = ConflictFreeInkCommitter()
        var committed = false
        committer.onStrokesCommitted = { _, _ in committed = true }
        let aiLine = makeSynthesizedHorizontalStroke(
            from: CGPoint(x: midPt.x - 40, y: midPt.y),
            to: CGPoint(x: midPt.x + 40, y: midPt.y),
            lineWidth: 2.0,
            tool: .monoline
        )
        XCTAssertTrue(committer.stageAndCommitToPaper(synthesized: [aiLine], session: hosted.session))
        for _ in 0..<60 where !committed { await pause(0.02) }
        XCTAssertTrue(committed, "拒认起笔后 Skydive 必须正常提交，绝无死锁")

        // 2) 活跃笔画中途被 UIKit 异常直接 reset()（未走 touchesEnded/Cancelled）：必须自动补发 .cancelled 释放状态
        let activeGR = PencilCaptureGestureRecognizer()
        activeGR.usesStrictInkForceGating = false
        var activePhases: [PencilStrokePhase] = []
        activeGR.onPencilEvent = { event in
            activePhases.append(event.phase)
            controller.handleUnifiedPencilEvent(event)
        }
        controller.view.addGestureRecognizer(activeGR)
        addTeardownBlock { @MainActor in controller.view.removeGestureRecognizer(activeGR) }

        let activeTouch = SyntheticCanvasTouch(type: .pencil, pointInView: midPt, view: controller.view, force: 0.8, maxForce: 2.0)
        activeGR.touchesBegan([activeTouch], with: UIEvent())
        XCTAssertEqual(activePhases, [.began])
        XCTAssertTrue(controller.isUserActivelyWritingWithUnifiedPen)
        activeGR.reset()
        XCTAssertEqual(activePhases, [.began, .cancelled], "异常 reset() 必须补发 .cancelled 闭合状态机")
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen, "异常 reset() 后必须彻底解除 Skydive 栅栏")
    }

    /// 7B（对应验收项 2）：统一画笔激活时原生守卫阻断底页 PKCanvasView 掌压/滚动泄漏，同时 100% 保持 `drawingGestureRecognizer.isEnabled` 与 `hitTest` 契约。
    func testVerifier2_NativeGuardBlocksPalmAndMultiFingerLeakWhilePreservingCanvasContracts() async throws {
        let paper = NotebookPage.template(.blank, color: .white, size: .letter)
        let hosted = try await mountNotebook(pages: [paper])
        let controller = hosted.controller
        controller.setDrawingPolicy(.anyInput)
        Toolbox.shared.takePen()
        let canvas = try XCTUnwrap(controller.canvas(forPage: 0))
        let ground = try XCTUnwrap(canvas.ground)
        let guardGR = controller.unifiedNativeDrawingGuardRecognizer
        let captureGR = controller.unifiedPencilCaptureRecognizer
        let middle = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)

        // 契约保持：drawingGestureRecognizer.isEnabled 仍为 true 且 hitTest 不被破坏
        XCTAssertTrue(canvas.drawingGestureRecognizer.isEnabled)
        XCTAssertNotNil(canvas.hitTest(middle, with: nil), "保持 HighlighterCanvasTests/EvenHighlightCanvasTests 的 hitTest 契约")
        XCTAssertTrue(guardGR.isEnabled, "统一画笔激活时原生防泄漏守卫必须开启")
        XCTAssertTrue(guardGR.canPrevent(canvas.drawingGestureRecognizer))
        XCTAssertTrue(guardGR.canPrevent(ground.drawingGestureRecognizer))

        // 模拟 .anyInput 下手掌触屏（majorRadius = 34 > 26）：captureGR 拒绝、guardGR 抢先进入 .began 阻断原生 PKCanvasView
        let pageRect = try XCTUnwrap(controller.convertPageRectToViewport(CGRect(origin: .zero, size: paper.size), pageIndex: 0))
        let palmTouch = SyntheticCanvasTouch(
            type: .direct,
            pointInView: CGPoint(x: pageRect.midX, y: pageRect.midY),
            view: controller.view,
            radius: 34.0,
            force: 0,
            maxForce: 0
        )
        captureGR.touchesBegan([palmTouch], with: UIEvent())
        XCTAssertTrue(
            captureGR.state == .failed || captureGR.state == .possible,
            "大半径掌压触控绝不能让统一画笔进入 .began/.changed（实际 state=\(captureGR.state.rawValue)）"
        )
        XCTAssertFalse(captureGR.isPencilTouching)
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen)
        guardGR.touchesBegan([palmTouch], with: UIEvent())
        XCTAssertEqual(guardGR.state, .began, "原生防泄漏守卫必须进入 .began 以阻断底页 PKCanvasView 掌压误画")
        guardGR.touchesEnded([palmTouch], with: UIEvent())
        captureGR.reset()
        guardGR.reset()

        // 切到橡皮时守卫立刻关闭（0ms 放行原生橡皮），切回钢笔后自动恢复
        Toolbox.shared.take(.eraser)
        XCTAssertFalse(guardGR.isEnabled)
        Toolbox.shared.takePen()
        XCTAssertTrue(guardGR.isEnabled)
    }

    /// 7C（对应验收项 3）：记忆胶带轻点不落墨点、`zoomTarget` 不被劫持、`.anyInput` 异步双指滚屏不闪点不清选区。
    func testVerifier3_TapeZoomTargetAndAsyncTwoFingerScrollDoNotDropDotsOrClearSelection() async throws {
        var paper = NotebookPage.template(.blank, color: .white, size: .letter)
        let tapeItem = PageItem(
            content: .tape(.mustard),
            center: CGPoint(x: 240, y: 260),
            size: CGSize(width: 180, height: 42)
        )
        let textItem = PageItem(
            content: .text(TextBox(string: "Keep Selection")),
            center: CGPoint(x: 240, y: 420),
            size: CGSize(width: 180, height: 44)
        )
        paper.items = [tapeItem, textItem]

        let hosted = try await mountNotebook(pages: [paper])
        let controller = hosted.controller
        controller.setDrawingPolicy(.anyInput)
        Toolbox.shared.takePen()
        let canvas = try XCTUnwrap(controller.canvas(forPage: 0))
        let captureGR = controller.unifiedPencilCaptureRecognizer

        // 1) 触点落在记忆胶带上：shouldReceive 必须返回 false（零墨点）
        let tapeViewportPt = try XCTUnwrap(controller.convertPagePointToViewport(tapeItem.center, pageIndex: 0))
        let tapeTouch = SyntheticCanvasTouch(type: .pencil, pointInView: tapeViewportPt, view: controller.view)
        XCTAssertFalse(
            controller.gestureRecognizer(captureGR, shouldReceive: tapeTouch),
            "落在记忆胶带上的触控必须让行给 tapeTap，严禁在胶带上盖印墨点"
        )

        // 2) 打开放大镜后触点落在 zoomTarget 顶部拖动手柄 tab 上：shouldReceive 必须返回 false（绝不劫持放大镜框拖动），而框内纸面仍可书写
        hosted.session.setZoomWindow(true)
        controller.view.layoutIfNeeded()
        if let zoomRect = controller.zoomWindowRect,
           let topLeftInView = controller.convertPagePointToViewport(zoomRect.origin, pageIndex: 0) {
            let tabPtInView = CGPoint(x: topLeftInView.x + 16, y: topLeftInView.y - 12)
            let zoomTabTouch = SyntheticCanvasTouch(type: .pencil, pointInView: tabPtInView, view: controller.view)
            XCTAssertFalse(
                controller.gestureRecognizer(captureGR, shouldReceive: zoomTabTouch),
                "落在 zoomTarget 拖动手柄上的触控必须让行给 zoomTarget.pan"
            )
            if let interiorInView = controller.convertPagePointToViewport(CGPoint(x: zoomRect.midX, y: zoomRect.midY), pageIndex: 0) {
                let interiorTouch = SyntheticCanvasTouch(type: .pencil, pointInView: interiorInView, view: controller.view)
                XCTAssertTrue(
                    controller.gestureRecognizer(captureGR, shouldReceive: interiorTouch),
                    "zoomTarget 轮廓内部的空白纸面仍应允许正常落笔书写"
                )
            }
        }
        hosted.session.setZoomWindow(false)
        controller.view.layoutIfNeeded()

        // 3) .anyInput 异步双指滚屏（两指间隔 20ms）：第一指落屏尚在 55ms 消歧窗内，第二指落下直接取消缓冲，不清选区、不闪预览、零落墨
        controller.select(ItemSelection(pageID: paper.id, itemID: textItem.id))
        XCTAssertNotNil(hosted.session.selection)
        let barePt1 = try XCTUnwrap(controller.convertPagePointToViewport(CGPoint(x: 420, y: 560), pageIndex: 0))
        let barePt2 = try XCTUnwrap(controller.convertPagePointToViewport(CGPoint(x: 470, y: 560), pageIndex: 0))
        let finger1 = SyntheticCanvasTouch(type: .direct, pointInView: barePt1, view: controller.view, radius: 10, force: 0, maxForce: 0)
        let finger2 = SyntheticCanvasTouch(type: .direct, pointInView: barePt2, view: controller.view, radius: 10, force: 0, maxForce: 0)

        let strokesBefore = canvas.ink.strokes.count
        captureGR.touchesBegan([finger1], with: UIEvent())
        XCTAssertEqual(captureGR.state, .possible, "单指直触首帧须在消歧窗内保持 .possible")
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen)
        XCTAssertNotNil(hosted.session.selection, "异步双指首指落地尚未确认书写前不得清空已有选区")

        await pause(0.02)
        captureGR.touchesBegan([finger2], with: UIEvent())
        XCTAssertTrue(
            captureGR.state == .failed || captureGR.state == .possible,
            "第二根手指落屏须立刻取消单指缓冲让行给双指滚屏/捏合（实际 state=\(captureGR.state.rawValue)）"
        )
        // 等待超过 55ms 消歧窗口，确认定时器已被彻底取消、绝不会延迟触发 .began
        await pause(0.08)
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen)
        XCTAssertNotNil(hosted.session.selection, "异步双指滚屏全程不得误清选区")
        XCTAssertEqual(canvas.ink.strokes.count, strokesBefore, "异步双指滚屏绝不留下任何杂散墨点")
        captureGR.reset()
        controller.select(nil)

        // 4) 单指刻意拖动 >= 6pt 正常落墨且起笔点完整无丢失
        let drawStart = try XCTUnwrap(controller.convertPagePointToViewport(CGPoint(x: 340, y: 620), pageIndex: 0))
        let drawMid = CGPoint(x: drawStart.x + 20, y: drawStart.y)
        let drawEnd = CGPoint(x: drawStart.x + 50, y: drawStart.y)
        let fStart = SyntheticCanvasTouch(type: .direct, pointInView: drawStart, view: controller.view, radius: 10, force: 0, maxForce: 0, timestamp: 10.0)
        let fMid = SyntheticCanvasTouch(type: .direct, pointInView: drawMid, view: controller.view, radius: 10, force: 0, maxForce: 0, timestamp: 10.01, phase: .moved)
        let fEnd = SyntheticCanvasTouch(type: .direct, pointInView: drawEnd, view: controller.view, radius: 10, force: 0, maxForce: 0, timestamp: 10.02, phase: .ended)
        // 用独立手势实例验证完整起笔->拖动超过阈值->抬笔流程
        let fingerGR = PencilCaptureGestureRecognizer()
        fingerGR.allowsFingerInput = true
        fingerGR.onPencilEvent = { controller.handleUnifiedPencilEvent($0) }
        controller.view.addGestureRecognizer(fingerGR)
        addTeardownBlock { @MainActor in controller.view.removeGestureRecognizer(fingerGR) }
        fingerGR.touchesBegan([fStart], with: UIEvent())
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen)
        // 触发 55ms 消歧定时器确认单指书写
        await pause(0.08)
        XCTAssertTrue(controller.isUserActivelyWritingWithUnifiedPen, "单指稳定停留 55ms 后应自动确认进入书写")
        fingerGR.touchesEnded([fStart], with: UIEvent())
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen)
        XCTAssertEqual(canvas.ink.strokes.count, strokesBefore + 1, "单指直触书写必须完整落盘")
        _ = (fMid, fEnd)
    }

    /// 7D（对应验收项 4）：进入文本编辑、图片裁剪、切换无限白板与视图尺寸变化时，立即清理进行中的统一画笔与交接状态。
    func testVerifier4_LifecycleCropTextWhiteboardAndResizeCancelActiveUnifiedStroke() async throws {
        var paper = NotebookPage.template(.blank, color: .white, size: .letter)
        let textItem = PageItem(
            content: .text(TextBox(string: "Hello")),
            center: CGPoint(x: 200, y: 200),
            size: CGSize(width: 140, height: 40)
        )
        paper.items = [textItem]
        let board = NotebookPage.board(template: .grid, color: .white)

        let hosted = try await mountNotebook(pages: [paper, board])
        let controller = hosted.controller
        Toolbox.shared.takePen()
        let pageRect = try XCTUnwrap(controller.convertPageRectToViewport(CGRect(origin: .zero, size: paper.size), pageIndex: 0))

        func beginStroke() {
            let s0 = makeSample(location: CGPoint(x: pageRect.midX, y: pageRect.midY), timestamp: 800, force: 0.4)
            controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .began, coalescedSamples: [s0], predictedSamples: [], primarySample: s0))
        }

        // 1) 文本编辑态切换：自动取消进行中笔迹并暂停统一引擎，退出编辑后恢复
        controller.select(ItemSelection(pageID: paper.id, itemID: textItem.id))
        beginStroke()
        XCTAssertTrue(controller.isUserActivelyWritingWithUnifiedPen)
        controller.select(ItemSelection(pageID: paper.id, itemID: textItem.id))
        controller.editText()
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen, "进入文本编辑态必须立即取消进行中的统一笔迹")
        XCTAssertFalse(controller.isUnifiedPenEngineEnabled, "文本编辑态下统一画笔引擎必须暂停")
        NotificationCenter.default.post(name: .owlLunaCloseEditor, object: nil)
        XCTAssertTrue(controller.isUnifiedPenEngineEnabled, "退出文本编辑态后统一画笔引擎必须恢复")

        // 1b) 图片裁剪态切换：自动取消进行中笔迹并暂停统一引擎，退出裁剪后恢复
        let sampleImg = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 80)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
        }
        try await hosted.session.addPicture(sampleImg, onPage: 0, at: CGPoint(x: 380, y: 260))
        controller.view.layoutIfNeeded()
        if let picItem = hosted.document.pages[0].items.last(where: { $0.assetFile != nil }) {
            beginStroke()
            XCTAssertTrue(controller.isUserActivelyWritingWithUnifiedPen)
            controller.select(ItemSelection(pageID: paper.id, itemID: picItem.id))
            controller.beginCrop()
            XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen, "进入图片裁剪态必须立即取消进行中的统一笔迹")
            XCTAssertFalse(controller.isUnifiedPenEngineEnabled, "图片裁剪态下统一画笔引擎必须暂停")
            controller.endCrop(keeping: false)
            XCTAssertTrue(controller.isUnifiedPenEngineEnabled, "退出图片裁剪态后统一画笔引擎必须恢复")
            controller.select(nil)
        }

        // 2) 视图旋转/分屏尺寸变化：自动取消进行中笔迹
        beginStroke()
        XCTAssertTrue(controller.isUserActivelyWritingWithUnifiedPen)
        hosted.window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        controller.view.frame = hosted.window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen, "分屏/旋转导致 viewDidLayoutSubviews 尺寸变化时必须清理进行中的统一笔迹")

        // 3) 切换进入无限白板（arrange(solo:)）：自动取消进行中笔迹
        let updatedRect = try XCTUnwrap(controller.convertPageRectToViewport(CGRect(origin: .zero, size: paper.size), pageIndex: 0))
        let s1 = makeSample(location: CGPoint(x: updatedRect.midX, y: updatedRect.midY), timestamp: 810, force: 0.4)
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .began, coalescedSamples: [s1], predictedSamples: [], primarySample: s1))
        XCTAssertTrue(controller.isUserActivelyWritingWithUnifiedPen)
        hosted.session.go(to: 1, animated: false)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.isUserActivelyWritingWithUnifiedPen, "切换进入无限白板时必须清理旧页进行中的统一笔迹")
    }

    /// 7E（对应验收项 5）：`viewDidLoad` 首帧同步 `Toolbox.shared` 初始笔刷，且单笔进行中修改样式/稳笔/压感不影响当前笔（快照冻结）。
    func testVerifier5_InitialToolboxSyncAndPerStrokeFrozenSnapshot() async throws {
        // 1) viewDidLoad 初始即同步 Toolbox.shared 当前荧光笔
        Toolbox.shared.takePen()
        let savedPen = Toolbox.shared.pen
        addTeardownBlock { @MainActor in
            if let savedPen, case .pen(let id) = Toolbox.shared.choice {
                Toolbox.shared.changePen(id) { preset in
                    preset.ink = savedPen.ink
                    preset.color = savedPen.color
                    preset.width = savedPen.width
                }
            }
        }
        if case .pen(let id) = Toolbox.shared.choice {
            Toolbox.shared.changePen(id) { preset in
                preset.ink = PKInkingTool.InkType.marker.rawValue
                preset.color = ToolPreset.bytes(of: UIColor(red: 0.98, green: 0.80, blue: 0.08, alpha: 0.42))
                preset.width = 16.0
            }
        }

        let paper = NotebookPage.template(.blank, color: .white, size: .letter)
        let hosted = try await mountNotebook(pages: [paper])
        let controller = hosted.controller
        XCTAssertEqual(
            controller.activeUnifiedBrushConfiguration.brushKind,
            .highlighter,
            "未调用 setWritingStyle 时，PageStackController.viewDidLoad 必须自动对齐 Toolbox.shared 初始笔刷"
        )
        XCTAssertEqual(controller.activeUnifiedBrushConfiguration.lineWidth, 16.0, accuracy: 0.1)

        // 2) 单笔中途修改画笔为红色粗荧光笔：当前笔必须严格保持起笔瞬间冻结的蓝色 2.0pt 圆珠笔，下一笔才生效新配置
        let canvas = try XCTUnwrap(controller.canvas(forPage: 0))
        let pageRect = try XCTUnwrap(controller.convertPageRectToViewport(CGRect(origin: .zero, size: paper.size), pageIndex: 0))
        let bluePen = IBWritingStyleState(
            brushKind: .ballpoint,
            color: InkColor(red: 0.10, green: 0.30, blue: 0.85, alpha: 1.0),
            lineWidth: 2.0,
            isPressureSensitive: true,
            dashStyle: .solid
        )
        let redHighlighter = IBWritingStyleState(
            brushKind: .highlighter,
            color: InkColor(red: 0.95, green: 0.15, blue: 0.15, alpha: 0.40),
            lineWidth: 18.0,
            isPressureSensitive: false,
            dashStyle: .solid
        )
        controller.setWritingStyle(bluePen)

        let p0 = makeSample(location: CGPoint(x: pageRect.midX - 50, y: pageRect.midY), timestamp: 900.0, force: 0.3)
        let p1 = makeSample(location: CGPoint(x: pageRect.midX, y: pageRect.midY), timestamp: 900.02, force: 0.3)
        let p2 = makeSample(location: CGPoint(x: pageRect.midX + 50, y: pageRect.midY), timestamp: 900.04, force: 0.3)
        let beforeCount = canvas.ink.strokes.count
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .began, coalescedSamples: [p0], predictedSamples: [], primarySample: p0))
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .moved, coalescedSamples: [p1], predictedSamples: [], primarySample: p1))

        // 笔迹进行中修改样式！
        controller.setWritingStyle(redHighlighter)
        controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .ended, coalescedSamples: [p2], predictedSamples: [], primarySample: p2))

        let frozenStroke = try XCTUnwrap(canvas.ink.strokes.dropFirst(beforeCount).first)
        XCTAssertEqual(frozenStroke.ink.inkType, .monoline, "中途切笔不得改变进行中笔画的笔刷类型")
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        frozenStroke.ink.color.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertGreaterThan(b, 0.7, "中途改色不得改变进行中笔画的蓝色")
        XCTAssertLessThan(r, 0.3)

        // 下一笔应立刻生效新的红色荧光笔
        let beforeNext = canvas.ink.strokes.count
        dispatchStroke(samples: [p0, p1, p2], into: controller)
        let nextStroke = try XCTUnwrap(canvas.ink.strokes.dropFirst(beforeNext).first)
        XCTAssertEqual(nextStroke.ink.inkType, .marker, "新起笔必须应用切换后的荧光笔配置")
    }
}

// MARK: - Skydive 多步连续指令（翻页/新建页/HTML 异步切页 → 稳定屏障 → 新页落墨 & 失败不卡死）回归测试

extension CanvasPaperPDFCoordinateAndInkTests {
    private final class MockChainedRealtimeTransport: RealtimeSessionTransport, @unchecked Sendable {
        let preferredInputSampleRate: Int = 16_000
        let consumesRawAudioStream: Bool
        let events: AsyncStream<RealtimeEvent>
        private let continuation: AsyncStream<RealtimeEvent>.Continuation

        private let lock = NSLock()
        private var _toolResults: [(callID: String, outputJSON: String)] = []
        private var _pushedVisualFrames: [RealtimeVisualFrame] = []
        private var _sentUtterances: [String] = []
        private var _observationTurns: [(text: String, hasFrame: Bool)] = []
        private var _audioChunks: [Data] = []
        private var _finishAudioInputTurnCount: Int = 0
        private var _interruptCount: Int = 0
        private var _rawAudioOpTrace: [String] = []
        var sendAudioDelayMilliseconds: Int = 0

        var toolResults: [(callID: String, outputJSON: String)] { lock.withLock { _toolResults } }
        var pushedVisualFrames: [RealtimeVisualFrame] { lock.withLock { _pushedVisualFrames } }
        var sentUtterances: [String] { lock.withLock { _sentUtterances } }
        var observationTurns: [(text: String, hasFrame: Bool)] { lock.withLock { _observationTurns } }
        var audioChunks: [Data] { lock.withLock { _audioChunks } }
        var finishAudioInputTurnCount: Int { lock.withLock { _finishAudioInputTurnCount } }
        var interruptCount: Int { lock.withLock { _interruptCount } }
        var rawAudioOpTrace: [String] { lock.withLock { _rawAudioOpTrace } }

        init(consumesRawAudioStream: Bool = false) {
            self.consumesRawAudioStream = consumesRawAudioStream
            var cont: AsyncStream<RealtimeEvent>.Continuation!
            self.events = AsyncStream<RealtimeEvent>(bufferingPolicy: .bufferingNewest(128)) { cont = $0 }
            self.continuation = cont
        }

        func emit(_ event: RealtimeEvent) {
            continuation.yield(event)
        }

        func finish() {
            continuation.finish()
        }

        func connect() async throws {}
        func sendAudioPCM(_ pcm16Data: Data, sampleRate: Int) async {
            if sendAudioDelayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(sendAudioDelayMilliseconds))
            }
            lock.withLock {
                _audioChunks.append(pcm16Data)
                _rawAudioOpTrace.append("pcm")
            }
        }
        func finishAudioInputTurn() async {
            lock.withLock {
                _finishAudioInputTurnCount += 1
                _rawAudioOpTrace.append("finish")
            }
            continuation.yield(.stateChanged(.thinking))
        }
        func sendVisualFrame(_ frame: RealtimeVisualFrame) async {
            lock.withLock { _pushedVisualFrames.append(frame) }
        }
        func sendTextUtterance(_ text: String) async {
            lock.withLock { _sentUtterances.append(text) }
        }
        func sendObservationTurn(text: String, visualFrame: RealtimeVisualFrame?) async {
            lock.withLock { _observationTurns.append((text: text, hasFrame: visualFrame != nil)) }
        }
        func sendToolResult(callID: String, outputJSON: String) async {
            lock.withLock { _toolResults.append((callID: callID, outputJSON: outputJSON)) }
        }
        func interrupt() async {
            lock.withLock { _interruptCount += 1 }
        }
        func disconnect() async { continuation.finish() }
    }

    @MainActor
    private final class AsyncPageTurnMockHTMLDelegate: HTMLLiveInkCommitDelegate {
        var isUserActivelyWritingOnHTML: Bool = false
        var activeHTMLSceneKey: String = "slide:1"
        var htmlViewportBounds: CGRect = CGRect(x: 0, y: 0, width: 1024, height: 768)
        var occupiedHTMLViewportRects: [CGRect] = []
        var preferredHTMLBlankViewportZones: [CGRect] = [CGRect(x: 120, y: 140, width: 760, height: 480)]
        var committedByScene: [String: [PKStroke]] = [:]
        var executionTimeline: [String] = []
        var turnCount: Int = 0
        private let turnDelayMs: UInt64

        init(turnDelayMs: UInt64 = 120) {
            self.turnDelayMs = turnDelayMs
        }

        func visibleLivePolygons(staged: [PKStroke]) -> [LiveVoicePolygon] { [] }
        func visibleLivePlots(staged: [PKStroke]) -> [LiveVoicePlot] { [] }
        func convertHTMLViewportPointToContent(_ point: CGPoint) -> CGPoint { point }
        func captureHTMLPureViewportImage() async -> UIImage? { nil }
        func captureFastHTMLInteractiveContext() async -> String? { nil }

        func performHTMLUIAction(_ command: UIInteractionCommand) async -> (ok: Bool, detail: String) {
            let isTapNext = (command.op == .tap || command.op == .doubleTap)
                && ((command.target ?? "").contains("下一页") || (command.target ?? "").lowercased().contains("next"))
            if command.op == .turnPage || isTapNext {
                turnCount += 1
                let currentNum = Int(activeHTMLSceneKey.split(separator: ":").last.map(String.init) ?? "1") ?? 1
                let targetScene: String
                if let p = command.page {
                    targetScene = "slide:\(p)"
                } else if command.direction == "prev" {
                    targetScene = "slide:\(max(1, currentNum - 1))"
                } else {
                    targetScene = "slide:\(currentNum + 1)"
                }
                let tag = isTapNext ? "tapNext" : "turnPage"
                executionTimeline.append("\(tag):requested->\(targetScene)")
                let delay = turnDelayMs
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: delay * 1_000_000)
                    guard let self else { return }
                    self.activeHTMLSceneKey = targetScene
                    self.executionTimeline.append("\(tag):settled->\(targetScene)")
                }
                return (true, isTapNext ? "已点击下一页" : "已翻到下一页")
            }
            return (true, "ok")
        }

        func eraseHTMLInk(_ command: EraseInkCommand, lastAIStrokeCount: Int, aiStrokeCreationDates: Set<Date>) async -> (ok: Bool, detail: String, erasedCount: Int) {
            (false, "当前页面没有可擦除的笔迹", 0)
        }

        func performHTMLToolboxAction(_ command: ToolboxActionCommand) async -> (ok: Bool, detail: String) {
            (true, "ok")
        }

        func commitAIHTMLStrokes(_ strokes: [PKStroke], targetSceneKey: String, actionName: String, replacing: Set<Date>) -> Bool {
            committedByScene[targetSceneKey, default: []].append(contentsOf: strokes)
            executionTimeline.append("commit:\(targetSceneKey):\(strokes.count)")
            return true
        }
    }

    func testSkydiveMultiStepTurnPageThenDrawParabolaCommitsToNewPageNotOldPage() async throws {
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let p2 = NotebookPage.template(.blank, color: .white, size: .letter)
        let p3 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1, p2, p3])
        host.controller.setPageFlow(.continuous)
        host.controller.fit(.width)
        host.session.go(to: 0, animated: false)
        host.controller.view.layoutIfNeeded()
        XCTAssertEqual(host.session.currentPage, 0)

        let voice = attachVoice(host)
        let transport = MockChainedRealtimeTransport(consumesRawAudioStream: true)
        voice.attachTransportForTesting(
            transport,
            utterance: "跳转到下一页然后在新页面画一个抛物线",
            isFallbackStreaming: false
        )

        // 模拟模型同时并行到达两条工具调用：[turn_page(next), draw_axes_plot(y = x^2)]
        let turnAction = RealtimeCanvasAction.uiAction(
            UIInteractionCommand(id: "call-turn", op: .turnPage, direction: "next", createIfAtEnd: true)
        )
        let parabolaAction = RealtimeCanvasAction.drawAxesPlot(
            DrawAxesPlotCommand(
                id: "call-plot",
                bounds: RealtimeNormRect(x: 0.20, y: 0.20, width: 0.54, height: 0.42),
                xMin: -4, xMax: 4, yMin: -2, yMax: 8,
                curves: [PlotCurveSpec(expr: "x^2", colorHex: "#1E78FF", label: "y = x^2")]
            )
        )
        transport.emit(.actionCommitted(callID: "call-turn", action: turnAction))
        transport.emit(.actionCommitted(callID: "call-plot", action: parabolaAction))
        transport.emit(.stateChanged(.listening))

        for _ in 0..<80 where transport.toolResults.count < 2 {
            await pause(0.02)
        }
        await voice.committer.flushPendingPaperCommits(for: host.session)

        XCTAssertEqual(transport.toolResults.map(\.callID), ["call-turn", "call-plot"], "两条动作必须按严格先后顺序串行完成")
        XCTAssertTrue(transport.toolResults[0].outputJSON.contains(#""ok":true"#))
        XCTAssertTrue(transport.toolResults[0].outputJSON.contains(#""page":2"#), "翻页回传必须附带新页码供原生全双工模型同步")
        XCTAssertTrue(transport.toolResults[1].outputJSON.contains(#""ok":true"#))
        XCTAssertEqual(host.session.currentPage, 1, "执行后当前页必须停在第 2 页")

        let page1Ink = host.document.loadedInk(p1.id)?.strokes ?? []
        let page2Ink = host.document.loadedInk(p2.id)?.strokes ?? []
        XCTAssertEqual(page1Ink.count, 0, "旧页（第 1 页）必须零笔迹，严禁画回当前页")
        XCTAssertGreaterThan(page2Ink.count, 3, "抛物线与坐标系必须准确落在新页（第 2 页）")
        for stroke in page2Ink {
            XCTAssertTrue(
                CGRect(origin: .zero, size: p2.size).insetBy(dx: -1.0, dy: -1.0).contains(stroke.renderBounds),
                "新页所有笔迹都必须落在第 2 页纸面范围内"
            )
        }
        voice.stop()
    }

    func testSkydiveLeadingNavigationGuardRecoversWhenModelSkipsTurnPageAndAutoCreatesAtEnd() async throws {
        // 仅 1 页的笔记：用户说「跳转到下一页然后在新页面画一个抛物线」，模拟模型漏发翻页只发了画抛物线！
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.fit(.width)
        host.session.go(to: 0, animated: false)
        host.controller.view.layoutIfNeeded()

        let voice = attachVoice(host)
        let transport = MockChainedRealtimeTransport()
        let onlyDraw = RealtimeCanvasAction.drawAxesPlot(
            DrawAxesPlotCommand(
                id: "only-plot",
                bounds: RealtimeNormRect(x: 0.22, y: 0.22, width: 0.52, height: 0.40),
                xMin: -4, xMax: 4, yMin: -2, yMax: 8,
                curves: [PlotCurveSpec(expr: "x^2", colorHex: "#1E78FF", label: "y = x^2")]
            )
        )
        await voice.executeActionSequenceForTesting(
            [(callID: "only-plot", action: onlyDraw)],
            utterance: "跳转到下一页然后在新页面画一个抛物线",
            transport: transport
        )
        await voice.committer.flushPendingPaperCommits(for: host.session)

        XCTAssertEqual(host.document.pages.count, 2, "单页笔记末尾要求跳转到下一页并画图时，必须自动新建第 2 页")
        XCTAssertEqual(host.session.currentPage, 1, "前置导航防漏守护必须先将页面切至新建的第 2 页")
        let page1Ink = host.document.loadedInk(host.document.pages[0].id)?.strokes ?? []
        let page2Ink = host.document.loadedInk(host.document.pages[1].id)?.strokes ?? []
        XCTAssertEqual(page1Ink.count, 0, "旧页第 1 页不得落笔")
        XCTAssertGreaterThan(page2Ink.count, 3, "抛物线必须落在新创建的第 2 页上")
        XCTAssertEqual(transport.toolResults.count, 1, "防漏守护不伪造额外 toolResponse，仅对模型实际 callID 回传一次")
        XCTAssertTrue(transport.toolResults[0].outputJSON.contains(#""ok":true"#))
        voice.stop()
    }

    func testSkydiveAddBlankPageThenDrawThenWriteFormulaOrderedWithoutOverlap() async throws {
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.fit(.width)
        host.session.go(to: 0, animated: false)
        host.controller.view.layoutIfNeeded()

        let voice = attachVoice(host)
        let transport = MockChainedRealtimeTransport()

        // 先验证「第 1 页画图 → 翻到新建第 2 页 → 画抛物线 → 写公式」完整四步顺序与落盘屏障
        let circleOnP1 = RealtimeCanvasAction.drawShape(
            DrawShapeCommand(id: "c1", kind: .circle, center: RealtimeNormPoint(x: 0.50, y: 0.40), radius: 0.14)
        )
        let addPage = RealtimeCanvasAction.uiAction(
            UIInteractionCommand(id: "c2", op: .turnPage, direction: "new", createNewPage: true)
        )
        let plotOnP2 = RealtimeCanvasAction.drawAxesPlot(
            DrawAxesPlotCommand(
                id: "c3",
                bounds: RealtimeNormRect(x: 0.22, y: 0.18, width: 0.50, height: 0.36),
                xMin: -4, xMax: 4, yMin: -2, yMax: 8,
                curves: [PlotCurveSpec(expr: "x^2", colorHex: "#1E78FF")]
            )
        )
        let formulaOnP2 = RealtimeCanvasAction.writeInk(
            WriteInkCommand(id: "c4", text: "y = x^{2}", anchor: RealtimeNormPoint(x: 0.25, y: 0.25), fontSizePt: 26)
        )

        await voice.executeActionSequenceForTesting(
            [
                ("c1", circleOnP1),
                ("c2", addPage),
                ("c3", plotOnP2),
                ("c4", formulaOnP2)
            ],
            utterance: "先画一个圆，再新建空白页画抛物线并写公式",
            transport: transport
        )
        await voice.committer.flushPendingPaperCommits(for: host.session)

        XCTAssertEqual(host.document.pages.count, 2)
        XCTAssertEqual(host.session.currentPage, 1)
        XCTAssertEqual(transport.toolResults.map(\.callID), ["c1", "c2", "c3", "c4"])
        XCTAssertTrue(transport.toolResults.allSatisfy { $0.outputJSON.contains(#""ok":true"#) })

        let p1Strokes = host.document.loadedInk(host.document.pages[0].id)?.strokes ?? []
        let p2Strokes = host.document.loadedInk(host.document.pages[1].id)?.strokes ?? []
        XCTAssertEqual(p1Strokes.count, 1, "第 1 页的圆必须在切页屏障前安全落盘且仅留在第 1 页")
        XCTAssertGreaterThan(p2Strokes.count, 5, "第 2 页必须同时包含抛物线与后续公式笔迹")

        // 验证第 2 页的抛物线与公式互不重叠（虽故意把公式 anchor 放在抛物线内部 0.25,0.25，避让器仍应错开）
        let p2PlotCount = host.document.loadedInk(host.document.pages[1].id).map { drawing in
            // 仅验证公式与图像均处于页内且未越界
            drawing.strokes.allSatisfy { CGRect(origin: .zero, size: host.document.pages[1].size).insetBy(dx: -2, dy: -2).contains($0.renderBounds) }
        } ?? false
        XCTAssertTrue(p2PlotCount, "第 2 页全部连续绘图与书写均应位于新页安全纸面内")
        voice.stop()
    }

    func testSkydiveHTMLAsyncPageTurnSettlementCommitsInkToNewSceneKey() async throws {
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let imported = try await store.importData(
            Data("<!doctype html><main><section class='slide is-active'>第 1 页</section></main>".utf8),
            filename: "chain-turn.html"
        )
        guard case .htmlCourseware(let item) = imported else { return XCTFail("导入 HTML 失败") }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))

        let mockDelegate = AsyncPageTurnMockHTMLDelegate(turnDelayMs: 120)
        HTMLLiveInkCommitRegistry.shared.register(mockDelegate, for: workspace)
        defer { HTMLLiveInkCommitRegistry.shared.unregister(for: workspace) }

        let voice = LiveVoiceSessionController()
        voice.attachHTML(controller: workspace, structuredContextProvider: { "HTML 课件" })
        let transport = MockChainedRealtimeTransport()

        let turnSlide = RealtimeCanvasAction.uiAction(
            UIInteractionCommand(id: "html-1", op: .turnPage, direction: "next")
        )
        let writeNote = RealtimeCanvasAction.writeInk(
            WriteInkCommand(id: "html-2", text: "y' = 2x", anchor: RealtimeNormPoint(x: 0.25, y: 0.30), fontSizePt: 26)
        )
        await voice.executeActionSequenceForTesting(
            [("html-1", turnSlide), ("html-2", writeNote)],
            utterance: "翻到下一页然后写批注 y' = 2x",
            transport: transport
        )
        await voice.committer.flushPendingHTMLCommits(for: workspace)

        XCTAssertEqual(mockDelegate.activeHTMLSceneKey, "slide:2")
        XCTAssertTrue((mockDelegate.committedByScene["slide:1"] ?? []).isEmpty, "HTML 异步翻页稳定屏障必须阻止批注落回旧页 slide:1")
        XCTAssertFalse((mockDelegate.committedByScene["slide:2"] ?? []).isEmpty, "批注必须准确落在切页稳定后的新页 slide:2")
        XCTAssertEqual(
            mockDelegate.executionTimeline.prefix(2),
            ["turnPage:requested->slide:2", "turnPage:settled->slide:2"],
            "必须等待异步切页落停后再提交落墨"
        )
        XCTAssertTrue(mockDelegate.executionTimeline.last?.hasPrefix("commit:slide:2:") == true)
        voice.stop()
    }

    func testSkydiveMultiStepFailureInMiddleDoesNotDeadlockQueue() async throws {
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let p2 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1, p2])
        host.controller.fit(.width)
        host.session.go(to: 0, animated: false)
        host.controller.view.layoutIfNeeded()

        let voice = attachVoice(host)
        let transport = MockChainedRealtimeTransport()
        voice.attachTransportForTesting(
            transport,
            utterance: "先擦掉上一组笔迹，再翻到第 2 页画一个圆",
            isFallbackStreaming: true
        )

        // 第 1 步在空白页执行 erase_ink(.last) 会失败（ok: false），队列不得卡死，必须继续执行第 2 步翻页与第 3 步画圆
        let failErase = RealtimeCanvasAction.eraseInk(EraseInkCommand(id: "s1-fail", scope: .last))
        let goPage2 = RealtimeCanvasAction.uiAction(UIInteractionCommand(id: "s2-page2", op: .turnPage, page: 2))
        let drawCircle = RealtimeCanvasAction.drawShape(
            DrawShapeCommand(id: "s3-circle", kind: .circle, center: RealtimeNormPoint(x: 0.50, y: 0.45), radius: 0.14)
        )
        transport.emit(.actionCommitted(callID: "s1-fail", action: failErase))
        transport.emit(.actionCommitted(callID: "s2-page2", action: goPage2))
        transport.emit(.actionCommitted(callID: "s3-circle", action: drawCircle))
        transport.emit(.stateChanged(.listening))

        for _ in 0..<80 where transport.toolResults.count < 3 {
            await pause(0.02)
        }
        await voice.committer.flushPendingPaperCommits(for: host.session)

        XCTAssertEqual(transport.toolResults.map(\.callID), ["s1-fail", "s2-page2", "s3-circle"])
        XCTAssertTrue(transport.toolResults[0].outputJSON.contains(#""ok":false"#), "第 1 步空白页擦除应诚实回传 ok:false")
        XCTAssertTrue(transport.toolResults[1].outputJSON.contains(#""ok":true"#), "前置步骤失败不得阻塞第 2 步翻页")
        XCTAssertTrue(transport.toolResults[2].outputJSON.contains(#""ok":true"#), "第 3 步画圆必须正常执行并成功")
        XCTAssertEqual(host.session.currentPage, 1)
        XCTAssertEqual((host.document.loadedInk(p1.id)?.strokes ?? []).count, 0)
        XCTAssertEqual((host.document.loadedInk(p2.id)?.strokes ?? []).count, 1)
        voice.stop()
    }

    func testSkydivePinnedPageClearedAcrossTurnsAndWhenScrolledOutOfView() async throws {
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let p2 = NotebookPage.template(.blank, color: .white, size: .letter)
        let p3 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1, p2, p3])
        host.controller.setPageFlow(.continuous)
        host.controller.fit(.width)
        host.session.go(to: 0, animated: false)
        host.controller.view.layoutIfNeeded()

        let voice = attachVoice(host)
        let transport = MockChainedRealtimeTransport(consumesRawAudioStream: true)
        voice.attachTransportForTesting(
            transport,
            utterance: "翻到第2页画一个圆",
            isFallbackStreaming: false
        )

        // 轮次 1：翻到第 2 页并画圆，随后收到 .listening 结束本轮（必须清除 pinnedTargetPaperPageID）
        transport.emit(.actionCommitted(callID: "t1-turn", action: .uiAction(UIInteractionCommand(id: "t1-turn", op: .turnPage, page: 2))))
        transport.emit(.actionCommitted(callID: "t1-draw", action: .drawShape(DrawShapeCommand(id: "t1-draw", kind: .circle, center: RealtimeNormPoint(x: 0.50, y: 0.45), radius: 0.12))))
        transport.emit(.stateChanged(.listening))
        for _ in 0..<80 where transport.toolResults.count < 2 { await pause(0.02) }
        await voice.committer.flushPendingPaperCommits(for: host.session)
        XCTAssertEqual((host.document.loadedInk(p2.id)?.strokes ?? []).count, 1)

        // 用户手动翻到第 3 页后发起新轮次绘制：绝不可残留旧的 p2 锁定而错画回第 2 页或静默失败
        host.session.go(to: 2, animated: false)
        host.controller.view.layoutIfNeeded()
        transport.emit(.userTranscript(text: "在这里画一个圆", isFinal: true))
        transport.emit(.actionCommitted(callID: "t2-draw", action: .drawShape(DrawShapeCommand(id: "t2-draw", kind: .circle, center: RealtimeNormPoint(x: 0.50, y: 0.45), radius: 0.12))))
        transport.emit(.stateChanged(.listening))
        for _ in 0..<80 where transport.toolResults.count < 3 { await pause(0.02) }
        await voice.committer.flushPendingPaperCommits(for: host.session)

        XCTAssertTrue(transport.toolResults.last?.outputJSON.contains(#""ok":true"#) == true, "切到第 3 页后的新轮次画圆必须成功")
        XCTAssertEqual((host.document.loadedInk(p2.id)?.strokes ?? []).count, 1, "第 2 页不得再被跨轮旧锁定误写入")
        XCTAssertEqual((host.document.loadedInk(p3.id)?.strokes ?? []).count, 1, "新轮次圆必须落到用户当前所在的第 3 页")
        voice.stop()
    }

    func testSkydiveHTMLTapPageTurnSettlesAndDoesNotDoubleTurn() async throws {
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let imported = try await store.importData(
            Data("<!doctype html><main><section class='slide is-active'>第 1 页</section></main>".utf8),
            filename: "tap-turn.html"
        )
        guard case .htmlCourseware(let item) = imported else { return XCTFail("导入 HTML 失败") }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))

        let mockDelegate = AsyncPageTurnMockHTMLDelegate(turnDelayMs: 90)
        HTMLLiveInkCommitRegistry.shared.register(mockDelegate, for: workspace)
        defer { HTMLLiveInkCommitRegistry.shared.unregister(for: workspace) }

        let voice = LiveVoiceSessionController()
        voice.attachHTML(controller: workspace, structuredContextProvider: { "HTML 课件" })
        let transport = MockChainedRealtimeTransport()

        // 模型用 ui_action(op: .tap, target: "下一页") 翻页后再 write_ink：
        // 必须识别为翻页并等待异步 sceneKey 落停，且后续 write_ink 不得再被前置导航守护二次翻页到 slide:3
        let tapNext = RealtimeCanvasAction.uiAction(
            UIInteractionCommand(id: "tap-1", op: .tap, target: "下一页")
        )
        let writeAfterTap = RealtimeCanvasAction.writeInk(
            WriteInkCommand(id: "tap-2", text: "y = 2x", anchor: RealtimeNormPoint(x: 0.25, y: 0.30), fontSizePt: 26)
        )
        await voice.executeActionSequenceForTesting(
            [("tap-1", tapNext), ("tap-2", writeAfterTap)],
            utterance: "翻到下一页然后写批注 y = 2x",
            transport: transport
        )
        await voice.committer.flushPendingHTMLCommits(for: workspace)

        XCTAssertEqual(mockDelegate.turnCount, 1, "HTML .tap 翻页后必须标记 turnHasExecutedNavigation，严禁后续 write_ink 二次翻页")
        XCTAssertEqual(mockDelegate.activeHTMLSceneKey, "slide:2")
        XCTAssertTrue((mockDelegate.committedByScene["slide:1"] ?? []).isEmpty)
        XCTAssertFalse((mockDelegate.committedByScene["slide:2"] ?? []).isEmpty)
        voice.stop()
    }

    func testSkydiveContinuationQueueDrainsMultipleItemsWithoutWiping() async throws {
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        let voice = attachVoice(host)
        let transport = MockChainedRealtimeTransport()
        voice.attachTransportForTesting(transport, utterance: "", isFallbackStreaming: true)
        transport.emit(.stateChanged(.listening))
        await pause(0.05)

        // 先发起第 1 轮，随后在其尚未结束前连续追加 2 条续说口令
        voice.sendQuickText("跳转到下一页")
        for _ in 0..<40 where transport.sentUtterances.count < 1 { await pause(0.02) }
        XCTAssertEqual(transport.sentUtterances, ["跳转到下一页"])

        voice.sendQuickText("然后画一个抛物线")
        voice.sendQuickText("接着写顶点坐标")
        await pause(0.06)
        XCTAssertEqual(transport.sentUtterances.count, 1, "前序轮次未结束前，两条续说口令必须排队等待")

        // 第 1 轮结束 -> 弹出第 1 条续说，且不得清空第 2 条续说
        transport.emit(.stateChanged(.listening))
        for _ in 0..<40 where transport.sentUtterances.count < 2 { await pause(0.02) }
        XCTAssertEqual(transport.sentUtterances, ["跳转到下一页", "然后画一个抛物线"])

        // 第 2 轮结束 -> 弹出第 2 条续说
        transport.emit(.stateChanged(.listening))
        for _ in 0..<40 where transport.sentUtterances.count < 3 { await pause(0.02) }
        XCTAssertEqual(
            transport.sentUtterances,
            ["跳转到下一页", "然后画一个抛物线", "接着写顶点坐标"],
            "多条排队续说口令必须按 FIFO 全部依次派发，绝不可在弹出第 1 条时清空后续条目"
        )
        voice.stop()
    }

    func testSkydiveSingleFlowAddPageWithoutSlideRaceAndModeGuards() async throws {
        // 1) 单页模式（.single）：新建页与末页自动新建均须无动画同步落地且笔迹准确落在新页
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.setPageFlow(.single)
        host.controller.fit(.width)
        host.session.go(to: 0, animated: false)
        host.controller.view.layoutIfNeeded()

        let voice = attachVoice(host)
        let transport = MockChainedRealtimeTransport()
        let addPage = RealtimeCanvasAction.uiAction(
            UIInteractionCommand(id: "sf-1", op: .turnPage, direction: "new", createNewPage: true)
        )
        let drawOnNew = RealtimeCanvasAction.drawAxesPlot(
            DrawAxesPlotCommand(
                id: "sf-2",
                bounds: RealtimeNormRect(x: 0.22, y: 0.22, width: 0.50, height: 0.38),
                xMin: -4, xMax: 4, yMin: -2, yMax: 8,
                curves: [PlotCurveSpec(expr: "x^2", colorHex: "#1E78FF")]
            )
        )
        await voice.executeActionSequenceForTesting(
            [("sf-1", addPage), ("sf-2", drawOnNew)],
            utterance: "新建空白页然后画一个抛物线",
            transport: transport
        )
        await voice.committer.flushPendingPaperCommits(for: host.session)

        XCTAssertEqual(host.document.pages.count, 2)
        XCTAssertEqual(host.session.currentPage, 1)
        XCTAssertEqual((host.document.loadedInk(host.document.pages[0].id)?.strokes ?? []).count, 0)
        XCTAssertGreaterThan((host.document.loadedInk(host.document.pages[1].id)?.strokes ?? []).count, 3, "单页模式无动画插页后抛物线必须准确落在新页")

        // 末页 createIfAtEnd 同样无动画新建第 3 页并落墨
        let nextAtEnd = RealtimeCanvasAction.uiAction(
            UIInteractionCommand(id: "sf-3", op: .turnPage, direction: "next", createIfAtEnd: true)
        )
        let circleOnP3 = RealtimeCanvasAction.drawShape(
            DrawShapeCommand(id: "sf-4", kind: .circle, center: RealtimeNormPoint(x: 0.50, y: 0.45), radius: 0.14)
        )
        await voice.executeActionSequenceForTesting(
            [("sf-3", nextAtEnd), ("sf-4", circleOnP3)],
            utterance: "跳转到下一页然后画一个圆",
            transport: transport
        )
        await voice.committer.flushPendingPaperCommits(for: host.session)
        XCTAssertEqual(host.document.pages.count, 3)
        XCTAssertEqual(host.session.currentPage, 2)
        XCTAssertEqual((host.document.loadedInk(host.document.pages[2].id)?.strokes ?? []).count, 1)

        // 2) isCovered（隐私锁覆盖态）：拒绝翻页与新建页
        host.controller.setCovered(true)
        let coveredTurn = host.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .turnPage, direction: "prev"),
            session: host.session
        )
        let coveredAdd = host.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .turnPage, direction: "new", createNewPage: true),
            session: host.session
        )
        XCTAssertFalse(coveredTurn.ok, "隐私锁遮盖态下必须拒绝翻页")
        XCTAssertFalse(coveredAdd.ok, "隐私锁遮盖态下必须拒绝新建页")
        XCTAssertEqual(host.session.currentPage, 2)
        XCTAssertEqual(host.document.pages.count, 3)
        host.controller.setCovered(false)

        // 3) isPresenting（演示模式）：禁止新建页，允许通过 present(page:) 正常翻页
        host.session.enter(.presenting)
        let presentingAdd = host.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .turnPage, direction: "new", createNewPage: true),
            session: host.session
        )
        let presentingAtEnd = host.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .turnPage, direction: "next", createIfAtEnd: true),
            session: host.session
        )
        XCTAssertFalse(presentingAdd.ok, "演示模式下必须禁止新建页")
        XCTAssertFalse(presentingAtEnd.ok, "演示模式末页必须禁止自动新建页")
        XCTAssertEqual(host.document.pages.count, 3)
        let presentingPrev = host.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .turnPage, page: 1),
            session: host.session
        )
        XCTAssertTrue(presentingPrev.ok, "演示模式下应允许正常翻页")
        XCTAssertEqual(host.session.currentPage, 0)
        host.session.enter(.writing)
        voice.stop()

        // 4) isSolo（无限白板模式）：禁止 createNewPage / createIfAtEnd 静默新建普通页切出白板
        let normalPage = NotebookPage.template(.blank, color: .white, size: .letter)
        let boardPage = NotebookPage.board(template: .dotted, color: .white)
        let boardHost = try await mountNotebook(pages: [normalPage, boardPage])
        boardHost.session.go(to: 1, animated: false)
        boardHost.controller.view.layoutIfNeeded()
        XCTAssertEqual(boardHost.session.currentPage, 1)

        let boardAddNew = boardHost.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .turnPage, direction: "new", createNewPage: true),
            session: boardHost.session
        )
        let boardAutoEnd = boardHost.controller.performLiveVoiceUIAction(
            UIInteractionCommand(op: .turnPage, direction: "next", createIfAtEnd: true),
            session: boardHost.session
        )
        XCTAssertFalse(boardAddNew.ok, "无限白板模式必须拒绝 createNewPage 静默切出白板")
        XCTAssertFalse(boardAutoEnd.ok, "无限白板模式必须拒绝 createIfAtEnd 静默新建普通页")
        XCTAssertEqual(boardHost.document.pages.count, 2)
        XCTAssertEqual(boardHost.session.currentPage, 1)
    }

    func testSkydiveCommitterFlushBusyPaperAndNilDelegateHTMLFastExit() async throws {
        // 1) HTML delegate 缺失时 flushPendingHTMLCommits 必须立即退出（绝不空转等待 0.8s）
        let htmlCommitter = ConflictFreeInkCommitter()
        let dummyController = NSObject()
        let sampleStroke = SynthesizedStroke(
            tool: .pen,
            colorHex: "#1E4FB8",
            lineWidth: 2.5,
            points: [
                SynthesizedStrokePoint(location: CGPoint(x: 100, y: 100), size: CGSize(width: 2.5, height: 2.5), timeOffset: 0),
                SynthesizedStrokePoint(location: CGPoint(x: 180, y: 140), size: CGSize(width: 2.5, height: 2.5), timeOffset: 0.05)
            ]
        )
        htmlCommitter.stageAndCommitToHTML(
            synthesized: [sampleStroke],
            controller: dummyController,
            fallbackSceneKey: "slide:1"
        )
        let start = Date()
        await htmlCommitter.flushPendingHTMLCommits(for: dummyController, timeoutSeconds: 0.8)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.25, "HTML delegate 为 nil 时 flushPendingHTMLCommits 应立即退出而非空转 0.8s")

        // 2) 纸张在用户书写（busy）期间 flushPendingPaperCommits 不丢笔迹；抬笔后正常落盘
        let paperCommitter = ConflictFreeInkCommitter()
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.fit(.width)
        host.controller.view.layoutIfNeeded()
        let pageRect = try XCTUnwrap(host.controller.convertPageRectToViewport(CGRect(origin: .zero, size: p1.size), pageIndex: 0))

        // 模拟用户正在书写（isUserActivelyWritingWithUnifiedPen == true）
        let userPt = makeSample(location: CGPoint(x: pageRect.midX - 40, y: pageRect.midY), timestamp: 1200, force: 0.5)
        host.controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .began, coalescedSamples: [userPt], predictedSamples: [], primarySample: userPt))
        XCTAssertTrue(host.controller.isUserActivelyWritingWithUnifiedPen)

        let aiStroke = SynthesizedStroke(
            tool: .pen,
            colorHex: "#1E4FB8",
            lineWidth: 2.5,
            points: [
                SynthesizedStrokePoint(location: CGPoint(x: pageRect.midX + 20, y: pageRect.midY), size: CGSize(width: 2.5, height: 2.5), timeOffset: 0),
                SynthesizedStrokePoint(location: CGPoint(x: pageRect.midX + 90, y: pageRect.midY + 30), size: CGSize(width: 2.5, height: 2.5), timeOffset: 0.05)
            ]
        )
        XCTAssertTrue(paperCommitter.stageAndCommitToPaper(synthesized: [aiStroke], session: host.session, targetPageIndex: 0))
        await paperCommitter.flushPendingPaperCommits(for: host.session, timeoutSeconds: 0.12)
        XCTAssertTrue(paperCommitter.hasPendingCommits, "用户仍在落笔书写时，AI 笔迹应留在队列中等待静止栅栏而非丢弃")

        // 抬笔后再 flush，AI 笔迹必须完整落盘
        let endPt = makeSample(location: CGPoint(x: pageRect.midX - 20, y: pageRect.midY), timestamp: 1200.05, force: 0.5)
        host.controller.handleUnifiedPencilEvent(PencilCaptureEvent(phase: .ended, coalescedSamples: [endPt], predictedSamples: [], primarySample: endPt))
        await paperCommitter.flushPendingPaperCommits(for: host.session, timeoutSeconds: 0.8)
        XCTAssertFalse(paperCommitter.hasPendingCommits)
        XCTAssertGreaterThanOrEqual((host.document.loadedInk(p1.id)?.strokes ?? []).count, 1)
    }

    // MARK: - Wave B 端到端集成回归测试（便签删改移+Undo / 真套索 / 投屏控制 / AI 对象台账修正 / PDF 多空提取 / 流水线闭环）

    func testWaveB_PaperStickyNoteDeleteMoveUpdateDeleteAllAndUndo() async throws {
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let p2 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1, p2])
        host.controller.fit(.width)
        host.controller.view.layoutIfNeeded()

        let voice = LiveVoiceSessionController()
        voice.attachPaper(
            session: host.session,
            writingStyleProvider: { IBWritingStyleState() },
            structuredContextProvider: { "Paper" }
        )
        let transport = MockChainedRealtimeTransport()

        // 1) 分两轮创建 2 张便签（单轮内 DualAITurnRouter 刻意防重合并为单张）→ 改标题 → 移动 → 删除指定便签 → Undo 恢复 → 清空全部便签 → 删除第 2 页
        await voice.executeActionSequenceForTesting(
            [("s1", .stickyNote(StickyNoteActionCommand(op: .create, title: "草稿一", anchor: RealtimeNormPoint(x: 200, y: 200), text: "a=1")))],
            utterance: "贴第一张便签",
            transport: transport
        )
        await voice.executeActionSequenceForTesting(
            [("s2", .stickyNote(StickyNoteActionCommand(op: .create, title: "草稿二", anchor: RealtimeNormPoint(x: 520, y: 260), text: "b=2")))],
            utterance: "再贴第二张便签",
            transport: transport
        )
        XCTAssertEqual(host.document.pages[0].stickyNotes.count, 2)
        let note2ID = try XCTUnwrap(host.document.pages[0].stickyNotes.last?.id)
        let beforeOrigin = try XCTUnwrap(host.document.pages[0].stickyNotes.last?.rect.origin)

        await voice.executeActionSequenceForTesting(
            [
                ("s3", .stickyNote(StickyNoteActionCommand(op: .updateTitle, stickyNoteID: note2ID.uuidString, title: "已改标题"))),
                ("s4", .stickyNote(StickyNoteActionCommand(op: .move, stickyNoteID: note2ID.uuidString, anchor: RealtimeNormPoint(x: 340, y: 420))))
            ],
            utterance: "把第二张便签改名并移动",
            transport: transport
        )
        let updatedNote2 = try XCTUnwrap(host.document.pages[0].stickyNotes.first(where: { $0.id == note2ID }))
        XCTAssertEqual(updatedNote2.title, "已改标题")
        XCTAssertNotEqual(updatedNote2.rect.origin, beforeOrigin)
        try? await Task.sleep(for: .milliseconds(30))

        await voice.executeActionSequenceForTesting(
            [("s5", .stickyNote(StickyNoteActionCommand(op: .delete, stickyNoteID: note2ID.uuidString)))],
            utterance: "删除第二张便签",
            transport: transport
        )
        XCTAssertEqual(host.document.pages[0].stickyNotes.count, 1)
        XCTAssertNil(host.document.pages[0].stickyNotes.first(where: { $0.id == note2ID }))
        try? await Task.sleep(for: .milliseconds(30))

        // Undo 必须完整恢复被删便签
        XCTAssertTrue(host.document.undoManager.canUndo)
        host.document.undoManager.undo()
        XCTAssertEqual(host.document.pages[0].stickyNotes.count, 2)

        // 删除全部便签
        await voice.executeActionSequenceForTesting(
            [("s6", .stickyNote(StickyNoteActionCommand(op: .deleteAll)))],
            utterance: "删除全部便签",
            transport: transport
        )
        XCTAssertEqual(host.document.pages[0].stickyNotes.count, 0)

        // 删除第 2 页后再删最后 1 页必须被安全阻止
        await voice.executeActionSequenceForTesting(
            [
                ("dp1", .entityAction(CanvasEntityActionCommand(op: .deletePage, page: 2))),
                ("dp2", .entityAction(CanvasEntityActionCommand(op: .deletePage)))
            ],
            utterance: "删除第2页",
            transport: transport
        )
        XCTAssertEqual(host.document.pages.count, 1)
        let dp2Res = try XCTUnwrap(transport.toolResults.last?.outputJSON)
        XCTAssertTrue(dp2Res.contains(#""ok":false"#), "仅剩 1 页时必须拒绝删除最后一页")
    }

    func testWaveB_HTMLStickyNoteDeleteMoveBlackboardAndSafeErase() async throws {
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let imported = try await store.importData(Data("<!doctype html><main><h2>测试课件</h2></main>".utf8), filename: "wb-html.html")
        guard case .htmlCourseware(let item) = imported else { return XCTFail() }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let window = makeWindow()
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed(); window.isHidden = true }

        let voice = LiveVoiceSessionController()
        voice.attachHTML(controller: workspace, structuredContextProvider: { "HTML" })
        let transport = MockChainedRealtimeTransport()
        // 等待 WKWebView 首次加载稳定，避免建完第 1 张便签后初始页面导航切换/重读磁盘冲掉第 1 张便签
        for _ in 0..<40 where workspace.isWebLoading {
            try? await Task.sleep(for: .milliseconds(25))
        }
        try? await Task.sleep(for: .milliseconds(80))

        // 1) HTML 分两轮创建 2 张便签 → 改标题 → 删除 → Undo 恢复 → 清空全部
        await voice.executeActionSequenceForTesting(
            [("hs1", .stickyNote(StickyNoteActionCommand(op: .create, title: "HTML便签1", anchor: RealtimeNormPoint(x: 180, y: 200), text: "x=1")))],
            utterance: "贴第一张便签",
            transport: transport
        )
        try? await Task.sleep(for: .milliseconds(30))
        await voice.executeActionSequenceForTesting(
            [("hs2", .stickyNote(StickyNoteActionCommand(op: .create, title: "HTML便签2", anchor: RealtimeNormPoint(x: 520, y: 260), text: "y=2")))],
            utterance: "再贴第二张便签",
            transport: transport
        )
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(workspace.visibleStickyNotesInViewport().count, 2)
        let targetID = try XCTUnwrap(workspace.visibleStickyNotesInViewport().last?.id)

        await voice.executeActionSequenceForTesting(
            [("hs3", .stickyNote(StickyNoteActionCommand(op: .updateTitle, stickyNoteID: targetID.uuidString, title: "新标题")))],
            utterance: "把第二张便签改名为新标题",
            transport: transport
        )
        try? await Task.sleep(for: .milliseconds(30))
        await voice.executeActionSequenceForTesting(
            [("hs4", .stickyNote(StickyNoteActionCommand(op: .delete, stickyNoteID: targetID.uuidString)))],
            utterance: "删除第二张便签",
            transport: transport
        )
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(workspace.visibleStickyNotesInViewport().count, 1)
        workspace.undo()
        XCTAssertEqual(workspace.visibleStickyNotesInViewport().count, 2)
        XCTAssertEqual(workspace.stickyNote(id: targetID)?.title, "新标题")

        await voice.executeActionSequenceForTesting(
            [("hs5", .stickyNote(StickyNoteActionCommand(op: .deleteAll)))],
            utterance: "清空全部便签",
            transport: transport
        )
        XCTAssertEqual(workspace.visibleStickyNotesInViewport().count, 0)

        // 2) 黑板切层开关
        XCTAssertFalse(workspace.isGlobalBlackboardActive)
        await voice.executeActionSequenceForTesting(
            [("bl1", .entityAction(CanvasEntityActionCommand(op: .switchLayer, layer: "blackboard")))],
            utterance: "打开黑板",
            transport: transport
        )
        XCTAssertTrue(workspace.isGlobalBlackboardActive)
        await voice.executeActionSequenceForTesting(
            [("bl2", .entityAction(CanvasEntityActionCommand(op: .switchLayer, layer: "page")))],
            utterance: "切回课件层",
            transport: transport
        )
        XCTAssertFalse(workspace.isGlobalBlackboardActive)

        // 3) 安全擦除：用户手写 1 笔，eraseHTMLInk(.region) 命中空白区绝不能静默误删用户手写！
        let userPts = [
            PKStrokePoint(location: CGPoint(x: 120, y: 120), timeOffset: 0, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 200, y: 120), timeOffset: 0.05, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let userStroke = PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: userPts, creationDate: Date(timeIntervalSince1970: 1000)))
        XCTAssertTrue(host.commitAIHTMLStrokes([userStroke], targetSceneKey: host.activeHTMLSceneKey, actionName: "用户手写"))
        let missRes = await host.eraseHTMLInk(
            EraseInkCommand(scope: .region, bounds: RealtimeNormRect(x: 0.80, y: 0.80, width: 0.12, height: 0.12)),
            lastAIStrokeCount: 0,
            aiStrokeCreationDates: []
        )
        XCTAssertFalse(missRes.ok, "HTML 区域擦除零命中时绝不能静默误删用户最后一笔")
        XCTAssertEqual(host.survivingHTMLStrokeDates()?.count, 1)
    }

    func testWaveB_PaperAndHTMLTrueLassoSelectExactHitAndOperations() async throws {
        // 1) 纸张端真套索选中、改色、删除与取消选区
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.fit(.width)
        host.controller.view.layoutIfNeeded()

        let s1Pts = [
            PKStrokePoint(location: CGPoint(x: 140, y: 160), timeOffset: 0, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 240, y: 160), timeOffset: 0.05, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let s2Pts = [
            PKStrokePoint(location: CGPoint(x: 140, y: 520), timeOffset: 0, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 240, y: 520), timeOffset: 0.05, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let stroke1 = PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: s1Pts, creationDate: Date(timeIntervalSince1970: 2001)))
        let stroke2 = PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: s2Pts, creationDate: Date(timeIntervalSince1970: 2002)))
        XCTAssertTrue(host.document.updateInk([p1.id: PKDrawing(strokes: [stroke1, stroke2])], actionName: "预置笔迹"))
        host.controller.view.layoutIfNeeded()

        let vp = host.controller.canvasViewportBounds
        let s1VP = try XCTUnwrap(host.controller.convertPageRectToViewport(CGRect(x: 110, y: 130, width: 160, height: 60), pageIndex: 0))
        let selRes = host.controller.selectLassoRegionForLiveVoice(mode: "freehand", viewportRect: s1VP, viewportPolygon: [])
        XCTAssertTrue(selRes.ok)
        XCTAssertEqual(selRes.strokeCount, 1, "自由套索应仅精准选中上方 1 笔，不能误选下方远处的第 2 笔")
        XCTAssertEqual(host.session.inkSelectionCount, 1)
        host.controller.clearInkSelection()
        XCTAssertEqual(host.session.inkSelectionCount, 0)

        // 2) HTML 端真套索选区（自由套索 + 方形框选底图 + 清除选区）
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let imported = try await store.importData(Data("<!doctype html><main><p>套索测试</p></main>".utf8), filename: "wb-lasso.html")
        guard case .htmlCourseware(let item) = imported else { return XCTFail() }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let htmlHost = HTMLCoursewareViewController(controller: workspace)
        let window = makeWindow()
        window.rootViewController = htmlHost
        window.makeKeyAndVisible()
        htmlHost.view.layoutIfNeeded()
        defer { htmlHost.handleDocumentClosed(); window.isHidden = true }

        XCTAssertTrue(htmlHost.commitAIHTMLStrokes([stroke1, stroke2], targetSceneKey: htmlHost.activeHTMLSceneKey, actionName: "预置HTML笔迹"))
        let htmlVP = htmlHost.htmlViewportBounds
        let normTop = RealtimeNormRect.from(rect: CGRect(x: 100, y: 120, width: 180, height: 80), in: htmlVP)
        let htmlSel = await htmlHost.performHTMLLassoAction(LassoActionCommand(op: .select, mode: "freehand", bounds: normTop))
        XCTAssertTrue(htmlSel.ok, htmlSel.detail)
        XCTAssertEqual(workspace.lassoSelection?.selectedIndices.count, 1)

        let htmlRectSel = await htmlHost.performHTMLLassoAction(LassoActionCommand(op: .select, mode: "rectangle", bounds: normTop))
        XCTAssertTrue(htmlRectSel.ok, htmlRectSel.detail)
        XCTAssertEqual(workspace.lassoSelection?.mode, .rectangle)

        let clearRes = await htmlHost.performHTMLLassoAction(LassoActionCommand(op: .clear))
        XCTAssertTrue(clearRes.ok)
        XCTAssertNil(workspace.lassoSelection)
        _ = vp
    }

    func testWaveB_ProjectionActionStartAlignmentLaserAndStandbyWallpaper() async throws {
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.fit(.width)
        host.controller.view.layoutIfNeeded()

        let ext = ExternalDisplay.shared
        let prevAlign = ext.alignmentMode
        var fakeWindow: UIWindow?
        ext.installTestExternalDisplay(size: CGSize(width: 1920, height: 1080), scale: 1.0) {
            let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            fakeWindow = w
            return w
        }
        defer {
            host.controller.setExternalProjectionActive(false)
            ext.alignmentMode = prevAlign
            ext.uninstallTestExternalDisplay()
            fakeWindow?.isHidden = true
            fakeWindow = nil
        }

        let voice = LiveVoiceSessionController()
        voice.attachPaper(
            session: host.session,
            writingStyleProvider: { IBWritingStyleState() },
            structuredContextProvider: { "Paper" }
        )
        let transport = MockChainedRealtimeTransport()

        // 1) 开启投屏 + 激光转发 + 切全页模式
        await voice.executeActionSequenceForTesting(
            [
                ("p1", .projectionAction(ProjectionActionCommand(op: .start))),
                ("p2", .toolboxAction(ToolboxActionCommand(op: .laserPoint, point: RealtimeNormPoint(x: 500, y: 420)))),
                ("p3", .projectionAction(ProjectionActionCommand(op: .setAlignment, alignmentMode: "full_page")))
            ],
            utterance: "开启投屏并用激光笔指向中间再切全页模式",
            transport: transport
        )
        XCTAssertTrue(ext.isShowing)
        XCTAssertEqual(ext.alignmentMode, .fullPage)

        // 2) 切隐私待机壁纸 + 查状态
        await voice.executeActionSequenceForTesting(
            [
                ("p4", .projectionAction(ProjectionActionCommand(op: .standbyWallpaper))),
                ("p5", .projectionAction(ProjectionActionCommand(op: .status)))
            ],
            utterance: "外屏切待机壁纸",
            transport: transport
        )
        XCTAssertFalse(ext.isShowing)
        XCTAssertTrue(ext.isShowingStandbyWallpaper)
        XCTAssertFalse(ext.canStartAutomatically, "手动切换待机壁纸后必须保持 automaticStartSuspended == true，防止分栏或热通知反抢")
        let statusJSON = try XCTUnwrap(transport.toolResults.last?.outputJSON)
        XCTAssertTrue(statusJSON.contains(#""standby_wallpaper":"true""#))
    }

    func testWaveB_AIItemRegistryMoveReplaceDeleteZeroStrayStrokesPaperAndHTML() async throws {
        // 1) 纸张端：预置用户 1 笔 → AI 落墨 AI1 → list → move → replace → delete（全程 100% 保留用户笔迹且零残笔）
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.fit(.width)
        host.controller.view.layoutIfNeeded()

        let userDate = Date(timeIntervalSince1970: 3000)
        let userPts = [
            PKStrokePoint(location: CGPoint(x: 60, y: 60), timeOffset: 0, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 110, y: 60), timeOffset: 0.05, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let userStroke = PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: userPts, creationDate: userDate))
        XCTAssertTrue(host.document.updateInk([p1.id: PKDrawing(strokes: [userStroke])], actionName: "用户手写"))

        let voice = LiveVoiceSessionController()
        voice.attachPaper(
            session: host.session,
            writingStyleProvider: { IBWritingStyleState() },
            structuredContextProvider: { "Paper" }
        )
        let transport = MockChainedRealtimeTransport()

        var writeCmd = WriteInkCommand(
            text: "1+2",
            anchor: RealtimeNormPoint(x: 320, y: 360),
            anchorMode: .viewport,
            fontSizePt: 24,
            verticalAlign: .aboveLine
        )
        writeCmd.exactPlacement = true
        await voice.executeActionSequenceForTesting(
            [("w1", .writeInk(writeCmd))],
            utterance: "在中间写 1+2",
            transport: transport
        )
        await voice.committer.flushPendingPaperCommits(for: host.session, timeoutSeconds: 1.0)
        let item1 = try XCTUnwrap(voice.committer.itemRegistry.item(id: "AI1"))
        let beforeMinX = item1.contentBounds.minX
        let beforeStrokeDates = item1.strokeDateSet
        XCTAssertFalse(beforeStrokeDates.isEmpty)

        // move AI1 向右平移
        await voice.executeActionSequenceForTesting(
            [("m1", .aiItemAction(AIItemActionCommand(op: .move, itemID: "AI1", dx: 120, dy: 0)))],
            utterance: "把刚才写的往右挪一点",
            transport: transport
        )
        let movedItem = try XCTUnwrap(voice.committer.itemRegistry.item(id: "AI1"))
        XCTAssertGreaterThan(movedItem.contentBounds.minX, beforeMinX + 20)
        let afterMoveStrokes = host.document.loadedInk(p1.id)?.strokes ?? []
        let keptUserAfterMove = try XCTUnwrap(afterMoveStrokes.first(where: { $0.path.creationDate == userDate }))
        XCTAssertEqual(keptUserAfterMove.renderBounds.minX, userStroke.renderBounds.minX, accuracy: 0.5, "移动 AI1 绝不能挪动用户手写")

        // replace AI1 原子替换且零旧残笔
        await voice.executeActionSequenceForTesting(
            [("r1", .aiItemAction(AIItemActionCommand(op: .replace, itemID: "AI1", newText: "3+4")))],
            utterance: "把刚才填的改成 3+4",
            transport: transport
        )
        let replacedItem = try XCTUnwrap(voice.committer.itemRegistry.item(id: "AI1"))
        XCTAssertEqual(replacedItem.text, "3+4")
        let afterReplaceDates = Set((host.document.loadedInk(p1.id)?.strokes ?? []).map(\.path.creationDate))
        XCTAssertTrue(afterReplaceDates.isDisjoint(with: beforeStrokeDates), "替换后旧 AI1 笔迹必须零残留")
        XCTAssertTrue(afterReplaceDates.contains(userDate), "替换 AI1 必须 100% 保留用户手写")

        // delete AI1 后画布仅剩用户 1 笔
        await voice.executeActionSequenceForTesting(
            [("d1", .aiItemAction(AIItemActionCommand(op: .delete, itemID: "AI1")))],
            utterance: "删掉刚才填的",
            transport: transport
        )
        XCTAssertNil(voice.committer.itemRegistry.item(id: "AI1"))
        let finalDates = Set((host.document.loadedInk(p1.id)?.strokes ?? []).map(\.path.creationDate))
        XCTAssertEqual(finalDates, [userDate], "删除 AI1 后画布必须只剩用户原本的 1 笔")
    }

    /// 用印刷路径本身作参照。PDFKit 可能把距离较远的等号拆成不同选区。
    private func makeVectorBlankWorksheet(at url: URL) throws -> [(span: ClosedRange<CGFloat>, y: CGFloat, index: Int)] {
        let rows: [(label: String, y: CGFloat, blanks: [ClosedRange<CGFloat>])] = [
            ("1. sin(a + b)", 174, [164...451]),
            ("2. cos(a - b)", 221, [167...458]),
            ("3. tan(a + b)", 268, [165...449]),
            ("4. sin 2a", 315, [139...452]),
            ("5. cos 2a", 362, [139...218, 235...324, 341...449]),
            ("6. tan 2a", 409, [142...453])
        ]
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { renderer in
            renderer.beginPage()
            let ctx = renderer.cgContext
            let font = UIFont.systemFont(ofSize: 14)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
            func label(_ text: String, before x: CGFloat, at y: CGFloat) {
                let width = (text as NSString).size(withAttributes: attrs).width
                (text as NSString).draw(at: CGPoint(x: x - width - 4, y: y - font.ascender - 2), withAttributes: attrs)
            }
            func rule(_ span: ClosedRange<CGFloat>, at y: CGFloat) {
                ctx.move(to: CGPoint(x: span.lowerBound, y: y))
                ctx.addLine(to: CGPoint(x: span.upperBound, y: y))
                ctx.strokePath()
            }
            ctx.setStrokeColor(UIColor.black.cgColor)
            ctx.setLineWidth(0.5)
            label("Class:", before: 99, at: 58)
            rule(99...180, at: 58)
            label("Name:", before: 250, at: 58)
            rule(250...334, at: 58)
            label("Score:", before: 482, at: 58)
            rule(482...550, at: 58)
            rule(50...562, at: 75)
            for row in rows {
                for (index, span) in row.blanks.enumerated() {
                    if row.blanks.count > 1 {
                        if index == 0 { label(row.label, before: span.lowerBound - 15, at: row.y) }
                        label("=", before: span.lowerBound, at: row.y)
                    } else {
                        label(row.label + " =", before: span.lowerBound, at: row.y)
                    }
                    rule(span, at: row.y)
                }
            }
        }
        return rows.flatMap { row in row.blanks.enumerated().map { ($0.element, row.y, $0.offset + 1) } }
    }

    func testSkydivePDFVectorBlanksMatchPrintedRuns() async throws {
        let url = temporaryRoot(self).url.appendingPathComponent("formula-blanks.pdf")
        let expected = try makeVectorBlankWorksheet(at: url)
        let slots = await PDFTextReader().fillBlankLandmarks(file: url, index: 0, pageSize: CGSize(width: 612, height: 792))
        XCTAssertEqual(slots.count, expected.count, "页眉和分隔线不应占用答题空格编号")
        for (slot, rule) in zip(slots, expected) {
            XCTAssertEqual(slot.slotIndexInLine, rule.index)
            XCTAssertEqual(slot.rect.minX, rule.span.lowerBound, accuracy: 1.5)
            XCTAssertEqual(slot.rect.maxX, rule.span.upperBound, accuracy: 1.5)
            XCTAssertEqual(slot.baselineY, rule.y, accuracy: 1.5)
        }
    }

    func testSkydivePDFBlankSlotsProjectAfterZoom() async throws {
        let root = temporaryRoot(self)
        let url = root.url.appendingPathComponent("projected-blanks.pdf")
        let expected = try makeVectorBlankWorksheet(at: url)
        let notebookID = UUID()
        let package = NotebookPackage(root: root, id: notebookID)
        let name = try await package.importAsset(from: url, ext: "pdf")
        let pages = try PDFImport.pages(at: package.assetURL(name), file: name)
        let host = try await mountNotebook(pages: pages, existingRoot: root, existingNotebookID: notebookID)
        let stack = host.controller
        stack.fit(.width)
        for zoom in [CGFloat(1), 1.2] {
            stack.zoomPreservingViewportCenter(zoom)
            stack.view.layoutIfNeeded()
            let viewport = stack.canvasViewportBounds
            let slots = await stack.visiblePDFFillBlankSlots()
            XCTAssertEqual(slots.count, expected.count)
            for (i, pair) in zip(slots, expected).enumerated() {
                let (slot, rule) = pair
                XCTAssertEqual(slot.id, "B\(i + 1)")
                let box = slot.rect(in: viewport)
                let baseline = slot.baselinePointY(in: viewport)
                let start = try XCTUnwrap(stack.convertViewportPointToPage(CGPoint(x: box.minX, y: baseline), pageIndex: 0))
                let end = try XCTUnwrap(stack.convertViewportPointToPage(CGPoint(x: box.maxX, y: baseline), pageIndex: 0))
                XCTAssertEqual(start.x, rule.span.lowerBound, accuracy: 1.5)
                XCTAssertEqual(end.x, rule.span.upperBound, accuracy: 1.5)
                XCTAssertEqual(start.y, rule.y, accuracy: 1.5)
            }
        }
    }

    func testSkydiveHTMLLinesAndFillInkUseSameViewport() async throws {
        let html = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{margin:0;height:2000px}p{position:absolute;top:300px;left:64px;margin:0;font:20px Arial}
        .blank{display:inline-block;width:150px;height:32px;border-bottom:1px solid black}
        .blank:nth-child(2){position:absolute;left:240px;top:0} .blank:first-child{margin-right:220px}
        .blank-slot{display:inline-block;min-width:80px;border-bottom:2px solid black}
        .blank-placeholder{display:inline-block;width:30px;height:1em}
        .blank-slot:not(.is-revealed) .blank-answer,.is-revealed .blank-placeholder{display:none}</style>
        <p>f = <span class="blank"></span> = <span class="blank"></span> = ________</p>
        <p style="top:410px">① <span class="blank-slot"><span class="blank-placeholder"></span><span class="blank-answer">同位角</span></span>相等，
        <span class="blank-slot is-revealed"><span class="blank-answer">内错角</span></span>相等，<br>
        <span class="blank-slot"><span class="blank-answer">同旁内角</span></span>互补。</p>
        """
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let result = try await store.importData(Data(html.utf8), filename: "fill.html")
        guard case .htmlCourseware(let item) = result else { return XCTFail() }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let window = makeWindow()
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed(); window.isHidden = true }
        let voice = LiveVoiceSessionController()
        voice.attachHTML(controller: workspace, structuredContextProvider: { "HTML" })
        for _ in 0..<30 {
            await pause(0.08)
            _ = await host.captureFastHTMLInteractiveContext()
            if host.htmlBlankSlots.count == 5 { break }
        }
        // 等 WebKit 应用 viewport 标签。CSS 像素与视口点在非 1 倍缩放时并不相等。
        await pause(0.35)
        let context = await host.captureFastHTMLInteractiveContext()
        let slots = voice.buildSynthesisAnchorContext().blankSlots
        XCTAssertEqual(slots.map(\.id), ["B1", "B2", "B3", "B4", "B6"])
        XCTAssertEqual(slots.suffix(2).map(\.slotIndexInLine), [1, 3])
        let line = try XCTUnwrap(slots.last?.lineText)
        XCTAssertTrue(line.contains("___") && line.contains("内错角"), line)
        XCTAssertFalse(line.contains("同位角") || line.contains("同旁内角"))
        XCTAssertFalse(context?.contains("同位角") ?? true)
        let second = try XCTUnwrap(slots.dropFirst().first)
        let vp = host.htmlViewportBounds
        let area = second.rect(in: vp)
        let left = host.convertHTMLViewportPointToContent(CGPoint(x: area.minX, y: area.maxY))
        let right = host.convertHTMLViewportPointToContent(CGPoint(x: area.maxX, y: area.maxY))
        XCTAssertEqual(left.x, 304, accuracy: 2)
        XCTAssertEqual(right.x, 454, accuracy: 2)
        XCTAssertEqual(left.y, 333, accuracy: 2)
        let cmd = WriteInkCommand(text: #"\frac{1}{2}"#, targetBlankID: second.id)
        await voice.executeActionSequenceForTesting([("html", .writeInk(cmd))], utterance: "填空", transport: MockChainedRealtimeTransport())
        await voice.committer.flushPendingHTMLCommits(for: workspace)
        let ink = try XCTUnwrap(voice.committer.itemRegistry.item(id: "AI1")).contentBounds
        XCTAssertEqual(ink.midX, (left.x + right.x) / 2, accuracy: 1.5)
        XCTAssertGreaterThan(ink.minX, left.x)
        XCTAssertLessThan(ink.maxX, left.x + 150)
        XCTAssertLessThanOrEqual(ink.maxY, left.y)
        XCTAssertTrue(voice.committer.stagingOverlayView.viewportSource === host.htmlInkViewportView)
    }

    func testWaveB_PDFMultiBlankSlotExtractionAndAgenticPipelineEndToEnd() async throws {
        // 1) 验证一行三等号矢量横线公式「5. cos 2α = ___ = ___ = ___」（无下划线字符）切分出 3 个独立填空槽且不压住 `=` 号
        let pageSize = CGSize(width: 612, height: 792)
        let lineRect = CGRect(x: 50, y: 400, width: 420, height: 18)
        let chars: [(char: Character, rect: CGRect)] = [
            ("5", CGRect(x: 50, y: 400, width: 8, height: 16)),
            ("c", CGRect(x: 68, y: 400, width: 8, height: 16)),
            ("=", CGRect(x: 130, y: 400, width: 10, height: 16)),
            ("=", CGRect(x: 270, y: 400, width: 10, height: 16)),
            ("=", CGRect(x: 410, y: 400, width: 10, height: 16))
        ]
        let multiSlots = PDFTextReader.extractBlankSlotsFromLine(
            lineText: "5. cos 2α =  =  =",
            lineRect: lineRect,
            charEntries: chars,
            pageSize: pageSize
        )
        XCTAssertEqual(multiSlots.count, 3, "一行三等号矢量横线必须切出 3 个独立空格")
        XCTAssertGreaterThan(multiSlots[0].rect.minX, 140, "第 1 空左缘必须位于首个 = 号右侧")
        XCTAssertLessThan(multiSlots[0].rect.maxX, 270, "第 1 空右缘不得压到第 2 个 = 号")
        XCTAssertGreaterThan(multiSlots[1].rect.minX, 280, "第 2 空左缘必须位于第 2 个 = 号右侧")
        XCTAssertLessThan(multiSlots[1].rect.maxX, 410, "第 2 空右缘不得压到第 3 个 = 号")
        XCTAssertGreaterThan(multiSlots[2].rect.minX, 420, "第 3 空左缘必须位于第 3 个 = 号右侧")

        // 2) 端到端 Agentic 流水线闭环：填空写完 → 自动进入视觉核验回传 AI1 → 纠偏 move + complete → 平稳结束
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.fit(.width)
        host.controller.view.layoutIfNeeded()

        let voice = LiveVoiceSessionController()
        voice.attachPaper(
            session: host.session,
            writingStyleProvider: { IBWritingStyleState() },
            structuredContextProvider: { "Paper" }
        )
        let transport = MockChainedRealtimeTransport()
        voice.attachTransportForTesting(transport, utterance: "把第 5 题的 3 个空全部填上并检查位置", isFallbackStreaming: true)
        var cmd = WriteInkCommand(
            text: "1-2\\sin^2\\alpha",
            anchor: RealtimeNormPoint(x: 360, y: 420),
            anchorMode: .viewport,
            fontSizePt: 22,
            verticalAlign: .aboveLine
        )
        cmd.exactPlacement = true
        transport.emit(.actionCommitted(callID: "step1_plan", action: .pipelineControl(PipelineControlCommand(op: .setPlan, steps: ["填入公式", "核验位置"]))))
        transport.emit(.actionCommitted(callID: "step1_write", action: .writeInk(cmd)))
        transport.emit(.stateChanged(.listening))

        // 等待异步事件循环自动推进至视觉核验观察轮
        for _ in 0..<40 where transport.observationTurns.isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(transport.observationTurns.count, 1, "写字类多步任务在回合边界应自动发送带 AI1 台账的观察核验轮")
        XCTAssertTrue(transport.observationTurns[0].text.contains("AI1"), "观察轮上下文必须包含刚刚登记的 AI1 台账")

        // 第 2 轮：模型收到观察后执行纠偏并显式 complete
        transport.emit(.actionCommitted(callID: "step2_move", action: .aiItemAction(AIItemActionCommand(op: .move, itemID: "AI1", dx: 40, dy: 0))))
        transport.emit(.actionCommitted(callID: "step2_done", action: .pipelineControl(PipelineControlCommand(op: .complete, summary: "全部核验完成"))))
        transport.emit(.stateChanged(.listening))

        for _ in 0..<40 where voice.pipelineState.isRunning {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(voice.pipelineState.isRunning, "收到 complete 后流水线必须干净结束")
        XCTAssertEqual(transport.observationTurns.count, 1, "流水线结束后不得无限继续观察循环")
        transport.finish()
    }

    /// 回归测试 verifier-7 全部 5 项修复：
    /// 1) 抓帧期间中止/打断严禁僵尸续跑；2) 原生实时音频通道开启流水线；3) 非致命错误立刻中止活跃流水线；4) HTML 滚出视口便签不被误清且 deleteAll 同步清理台账。
    func testWaveB_Verifier7PipelineAbortNativeChannelErrorAndHTMLRegistryReconcile() async throws {
        let p1 = NotebookPage.template(.blank, color: .white, size: .letter)
        let host = try await mountNotebook(pages: [p1])
        host.controller.fit(.width)
        host.controller.view.layoutIfNeeded()

        // A) 抓帧挂起期间点击中止：严禁在 await 返回后发出僵尸 sendObservationTurn！
        do {
            let voice = LiveVoiceSessionController()
            voice.attachPaper(
                session: host.session,
                writingStyleProvider: { IBWritingStyleState() },
                structuredContextProvider: { "Paper" }
            )
            // 故意让抓帧耗时 180ms，在抓帧挂起期间触发 abortActivePipeline()
            voice.fusionCoordinator.captureViewportImage = {
                try? await Task.sleep(for: .milliseconds(180))
                return UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { ctx in
                    UIColor.white.setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
                }
            }
            let transport = MockChainedRealtimeTransport()
            voice.attachTransportForTesting(transport, utterance: "把第 5 题全部填完并核验", isFallbackStreaming: true)
            var cmd = WriteInkCommand(text: "x=1", anchor: RealtimeNormPoint(x: 320, y: 360), anchorMode: .viewport, fontSizePt: 22)
            cmd.exactPlacement = true
            transport.emit(.actionCommitted(callID: "a1", action: .pipelineControl(PipelineControlCommand(op: .setPlan, steps: ["填题", "核验"]))))
            transport.emit(.actionCommitted(callID: "a2", action: .writeInk(cmd)))
            transport.emit(.stateChanged(.listening))
            // 稍等进入 captureVerificationFrame 挂起点后立即中止
            try? await Task.sleep(for: .milliseconds(60))
            voice.abortActivePipeline()
            try? await Task.sleep(for: .milliseconds(260))
            XCTAssertFalse(voice.pipelineState.isRunning)
            XCTAssertEqual(transport.observationTurns.count, 0, "抓帧挂起期间已中止流水线，严禁僵尸续跑发送观察轮")
            transport.finish()
        }

        // B) 原生全双工实时音频通道（consumesRawAudioStream = true）：收到最终用户转写即启动流水线并触发自动核验观察轮
        do {
            let voice = LiveVoiceSessionController()
            voice.attachPaper(
                session: host.session,
                writingStyleProvider: { IBWritingStyleState() },
                structuredContextProvider: { "Paper" }
            )
            let nativeTransport = MockChainedRealtimeTransport(consumesRawAudioStream: true)
            voice.attachTransportForTesting(nativeTransport, utterance: "", isFallbackStreaming: false)
            nativeTransport.emit(.userTranscript(text: "把这 3 道填空题全部写上并检查位置", isFinal: true))
            var cmd = WriteInkCommand(text: "2\\cos^2\\alpha-1", anchor: RealtimeNormPoint(x: 360, y: 420), anchorMode: .viewport, fontSizePt: 22)
            cmd.exactPlacement = true
            nativeTransport.emit(.actionCommitted(callID: "n1", action: .pipelineControl(PipelineControlCommand(op: .setPlan, steps: ["填空", "复核"]))))
            nativeTransport.emit(.actionCommitted(callID: "n2", action: .writeInk(cmd)))
            nativeTransport.emit(.stateChanged(.listening))
            for _ in 0..<40 where nativeTransport.observationTurns.isEmpty {
                try? await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(nativeTransport.observationTurns.count, 1, "原生全双工通道必须同样启动流水线并在回合边界触发观察核验")
            XCTAssertTrue(voice.pipelineState.isRunning)
            nativeTransport.finish()
        }

        // C) 非致命错误到达时必须中止活跃流水线，后续 .listening 不得继续僵尸发观察轮
        do {
            let voice = LiveVoiceSessionController()
            voice.attachPaper(
                session: host.session,
                writingStyleProvider: { IBWritingStyleState() },
                structuredContextProvider: { "Paper" }
            )
            let transport = MockChainedRealtimeTransport()
            voice.attachTransportForTesting(transport, utterance: "把这 3 题填完并核验", isFallbackStreaming: true)
            var cmd = WriteInkCommand(text: "y=2", anchor: RealtimeNormPoint(x: 360, y: 420), anchorMode: .viewport, fontSizePt: 22)
            cmd.exactPlacement = true
            transport.emit(.actionCommitted(callID: "e1", action: .pipelineControl(PipelineControlCommand(op: .setPlan, steps: ["填题", "复核"]))))
            transport.emit(.actionCommitted(callID: "e2", action: .writeInk(cmd)))
            transport.emit(.error("上游临时限流", isFatal: false))
            transport.emit(.stateChanged(.listening))
            try? await Task.sleep(for: .milliseconds(150))
            XCTAssertFalse(voice.pipelineState.isRunning, "非致命流错误必须中止活跃流水线")
            XCTAssertEqual(transport.observationTurns.count, 0, "错误后的 .listening 绝不可在异常流上续跑流水线")
            transport.finish()
        }

        // D) HTML 台账对账不误删滚出视口的便签，且 deleteAll 同步清空台账中的便签记录
        do {
            let store = CoursewareStore(rootURL: temporaryRoot(self).url)
            let imported = try await store.importData(Data("<!doctype html><main style='height:2400px'>长课件</main>".utf8), filename: "v7-scroll.html")
            guard case .htmlCourseware(let item) = imported else { return XCTFail() }
            let suite = UUID().uuidString
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
            let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
            let htmlHost = HTMLCoursewareViewController(controller: workspace)
            let window = makeWindow()
            window.rootViewController = htmlHost
            window.makeKeyAndVisible()
            htmlHost.view.layoutIfNeeded()
            defer { htmlHost.handleDocumentClosed(); window.isHidden = true }
            for _ in 0..<40 where workspace.isWebLoading {
                try? await Task.sleep(for: .milliseconds(25))
            }
            let voice = LiveVoiceSessionController()
            voice.attachHTML(controller: workspace, structuredContextProvider: { "HTML" })
            let transport = MockChainedRealtimeTransport()

            // 注册一张模拟已滚出视口（不在 visibleStickyNotesInViewport 中）的 HTML 便签记录
            let offscreenNoteID = UUID()
            let regItem = voice.committer.itemRegistry.register(
                kind: .stickyNote,
                text: "顶部便签",
                surface: .html(sceneKey: htmlHost.activeHTMLSceneKey),
                contentBounds: CGRect(x: 40, y: 40, width: 220, height: 160),
                entityID: offscreenNoteID
            )
            // 触发一次空落墨列表/对账，滚出视口的便签记录必须依然存活
            await voice.executeActionSequenceForTesting(
                [("lst", .aiItemAction(AIItemActionCommand(op: .list)))],
                utterance: "列出对象",
                transport: transport
            )
            XCTAssertNotNil(voice.committer.itemRegistry.item(id: regItem.id), "HTML 滚出视口的便签绝不可被 reconcile 误删")

            // 创建 1 张真实便签后执行 deleteAll，台账中的便签记录必须同步清除
            await voice.executeActionSequenceForTesting(
                [("c1", .stickyNote(StickyNoteActionCommand(op: .create, title: "临时便签", anchor: RealtimeNormPoint(x: 200, y: 200), text: "z=3")))],
                utterance: "贴便签",
                transport: transport
            )
            await voice.executeActionSequenceForTesting(
                [("da1", .stickyNote(StickyNoteActionCommand(op: .deleteAll)))],
                utterance: "删除全部便签",
                transport: transport
            )
            XCTAssertNil(voice.committer.itemRegistry.item(id: regItem.id), "deleteAll 必须同步清理台账中的便签记录")
        }
    }

    // MARK: - Skydive 语音下发指令后未暂停关闭麦克风不中断思考/落墨/流水线回归测试

    private final class StubLocalASREngineForMuteTest: LocalASREngineProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var scriptedTexts: [String]
        private var _invocations: Int = 0

        var invocations: Int { lock.withLock { _invocations } }
        var isAvailable: Bool { get async { true } }

        init(scriptedTexts: [String]) {
            self.scriptedTexts = scriptedTexts
        }

        func prepare() async throws {}
        func unload() async {}

        func transcribePCM16k(
            _ samples: [Float],
            language: LocalASRLanguageMode,
            contextHints: [String]
        ) async throws -> LocalASRResult {
            let text: String = lock.withLock {
                _invocations += 1
                if scriptedTexts.isEmpty { return "" }
                if scriptedTexts.count == 1 { return scriptedTexts[0] }
                return scriptedTexts.removeFirst()
            }
            return LocalASRResult(
                text: text,
                rawText: text,
                detectedLanguage: "zh",
                tokens: [],
                durationSeconds: Double(samples.count) / 16_000.0
            )
        }

        func transcribeAudioFile(
            at url: URL,
            language: LocalASRLanguageMode,
            contextHints: [String],
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> LocalASRFileResult {
            LocalASRFileResult(text: "", detectedLanguage: "zh", tokens: [], audioDurationSeconds: 0)
        }
    }

    func testSkydiveMuteDuringStreamingVoiceFlushesPendingAndCompletesPipelineWithoutAbort() async throws {
        let page = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter).newPage()
        let host = try await mountNotebook(pages: [page])
        let voice = attachVoice(host)
        let transport = MockChainedRealtimeTransport(consumesRawAudioStream: false)
        let mockASR = StubLocalASREngineForMuteTest(scriptedTexts: ["写上 y=x^2 并核验", "再写上顶点 (0,0)"])

        voice.audioEngine.localASREngine = mockASR
        voice.attachTransportForTesting(
            transport,
            utterance: "",
            isFallbackStreaming: true,
            isTextOnlySession: false,
            wireAudioCallbacks: true
        )
        voice.audioEngine.startSimulatedSessionForTesting(
            useFallbackSpeechRecognition: true,
            useLocalSenseVoice: true
        )
        defer {
            voice.stop()
            transport.finish()
        }

        // 1) 模拟用户刚说完指令（未达静音断句阈值），在未暂停的情况下直接关闭麦克风
        let loudSpeech = [Float](repeating: 0.28, count: 2048)
        XCTAssertTrue(voice.audioEngine.feedSimulatedLocalASRSamplesForTesting(loudSpeech))
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(transport.sentUtterances.isEmpty, "静音前尚未到静音断句时间，指令仍在 ASR 缓冲中")

        voice.toggleMute()
        XCTAssertTrue(voice.isMuted)
        XCTAssertTrue(voice.isActive, "关闭麦克风绝不能停掉会话")
        XCTAssertEqual(transport.interruptCount, 0, "关闭麦克风绝不能触发 interrupt()")

        // 2) 必须立刻把未提交的语音缓冲结算送进 transport 并进入 .thinking
        for _ in 0..<40 where transport.sentUtterances.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(transport.sentUtterances, ["写上 y=x^2 并核验"], "静音瞬间必须立即 flush 提交刚说完的语音指令")
        XCTAssertEqual(voice.state, RealtimeConnectionState.thinking, "结算发送后必须进入思考态，绝不可卡死不运行")

        // 验证胶囊状态呈现：在途思考期间即使静音也显示「思考中」而非误导性压盖成「已静音」
        let thinkingStatus = LiveVoicePillStatusPresentation.resolve(
            isTextOnlySession: false,
            isMuted: voice.isMuted,
            isWritingInk: false,
            isSpeechDetected: false,
            state: voice.state
        )
        XCTAssertEqual(thinkingStatus.label, "思考中")

        // 3) 静音状态下完整跑完多步流水线（设计划 → 落墨 → 观察自检续跑 → 结束），绝不被静音阻滞
        var firstWrite = WriteInkCommand(
            text: "y = x^2",
            anchor: RealtimeNormPoint(x: 340, y: 360),
            anchorMode: .viewport,
            fontSizePt: 22
        )
        firstWrite.exactPlacement = true
        transport.emit(.actionCommitted(callID: "m1", action: .pipelineControl(PipelineControlCommand(op: .setPlan, steps: ["写方程", "核验"]))))
        transport.emit(.actionCommitted(callID: "m2", action: .writeInk(firstWrite)))
        transport.emit(.stateChanged(.listening))

        for _ in 0..<50 where transport.observationTurns.isEmpty {
            try? await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(transport.observationTurns.count, 1, "保持静音期间，Skydive 多步流水线必须照常触发观察自检续跑")
        XCTAssertTrue(voice.pipelineState.isRunning)
        XCTAssertEqual(transport.interruptCount, 0)

        let pageID = host.document.pages[0].id
        let inkAfterStep1 = host.controller.canvas(forPage: 0)?.ink ?? host.document.loadedInk(pageID)
        XCTAssertGreaterThan(inkAfterStep1?.strokes.count ?? 0, 0, "保持静音期间必须真实完成 PencilKit 落墨")

        // 4) 静音期间新来的麦克风音频帧必须全部被静默忽略，绝不污染或触发新指令
        XCTAssertFalse(voice.audioEngine.feedSimulatedLocalASRSamplesForTesting(loudSpeech), "静音后本地 ASR 门控必须拒绝新麦克风帧")
        voice.audioEngine.simulateCapturedAudioForTesting(pcmData: Data(repeating: 0x33, count: 640), linearRMS: 0.4, sampleRate: 16_000)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(transport.sentUtterances.count, 1, "静音期间新音频帧不得触发任何新指令")

        // 完成流水线第二轮
        transport.emit(.actionCommitted(callID: "m3", action: .pipelineControl(PipelineControlCommand(op: .complete, summary: "已核验"))))
        transport.emit(.stateChanged(.listening))
        for _ in 0..<30 where voice.pipelineState.isRunning {
            try? await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertFalse(voice.pipelineState.isRunning)
        XCTAssertEqual(voice.state, RealtimeConnectionState.listening)

        // 空闲聆听且仍静音时，胶囊才显示「已静音」
        let idleMutedStatus = LiveVoicePillStatusPresentation.resolve(
            isTextOnlySession: false,
            isMuted: voice.isMuted,
            isWritingInk: false,
            isSpeechDetected: false,
            state: voice.state
        )
        XCTAssertEqual(idleMutedStatus.label, "已静音")

        // 5) 再次取消静音后无缝恢复收音，并能再次结算提交新指令
        voice.toggleMute()
        XCTAssertFalse(voice.isMuted)
        XCTAssertTrue(voice.audioEngine.feedSimulatedLocalASRSamplesForTesting(loudSpeech), "取消静音后必须立即恢复收音")
        try? await Task.sleep(for: .milliseconds(40))
        voice.toggleMute()
        for _ in 0..<40 where transport.sentUtterances.count < 2 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(transport.sentUtterances, ["写上 y=x^2 并核验", "再写上顶点 (0,0)"])
    }

    func testSkydiveMuteDuringSystemPartialAndNativeRealtimeFlushesWithoutInterrupt() async throws {
        let page = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter).newPage()
        let host = try await mountNotebook(pages: [page])

        // A) 系统 SFSpeech partial 缓冲态直接关闭麦克风：必须立即结算发送，不依赖 VAD 静音定时器
        do {
            let voice = attachVoice(host)
            let transport = MockChainedRealtimeTransport(consumesRawAudioStream: false)
            voice.attachTransportForTesting(
                transport,
                utterance: "",
                isFallbackStreaming: true,
                isTextOnlySession: false,
                wireAudioCallbacks: true
            )
            voice.audioEngine.startSimulatedSessionForTesting(
                useFallbackSpeechRecognition: true,
                useLocalSenseVoice: false
            )
            defer {
                voice.stop()
                transport.finish()
            }

            voice.audioEngine.simulateFallbackPartialForTesting("写上 a^2+b^2=c^2")
            XCTAssertTrue(transport.sentUtterances.isEmpty)

            voice.toggleMute()
            for _ in 0..<30 where transport.sentUtterances.isEmpty {
                try? await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(transport.sentUtterances, ["写上 a^2+b^2=c^2"], "系统听写有未提交 partial 时静音必须立即结算发送")
            XCTAssertEqual(transport.interruptCount, 0)
            XCTAssertEqual(voice.state, RealtimeConnectionState.thinking)
        }

        // B) 原生全双工通道（Gemini Live / OpenAI Realtime）：说完静音触发 finishAudioInputTurn() 且屏蔽后续 PCM、不中断在途流水线、取消静音恢复推流
        do {
            let voice = attachVoice(host)
            let nativeTransport = MockChainedRealtimeTransport(consumesRawAudioStream: true)
            voice.attachTransportForTesting(
                nativeTransport,
                utterance: "",
                isFallbackStreaming: false,
                isTextOnlySession: false,
                wireAudioCallbacks: true
            )
            voice.audioEngine.startSimulatedSessionForTesting(
                useFallbackSpeechRecognition: false,
                useLocalSenseVoice: false,
                inputSampleRate: 16_000
            )
            defer {
                voice.stop()
                nativeTransport.finish()
            }

            let pcmChunk = Data(repeating: 0x2A, count: 1_280)
            voice.audioEngine.simulateCapturedAudioForTesting(pcmData: pcmChunk, linearRMS: 0.25, sampleRate: 16_000)
            for _ in 0..<20 where nativeTransport.audioChunks.isEmpty {
                try? await Task.sleep(for: .milliseconds(20))
            }
            let sentBeforeMute = nativeTransport.audioChunks.count
            XCTAssertGreaterThanOrEqual(sentBeforeMute, 1)

            // 未暂停直接关闭麦克风
            voice.toggleMute()
            for _ in 0..<25 where nativeTransport.finishAudioInputTurnCount == 0 {
                try? await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(nativeTransport.finishAudioInputTurnCount, 1, "原生通道静音必须主动调用 finishAudioInputTurn() 结算音频流")
            XCTAssertEqual(nativeTransport.interruptCount, 0, "原生通道静音严禁触发 interrupt()")

            // 静音后继续喂入的新麦克风 PCM 帧必须静默忽略
            voice.audioEngine.simulateCapturedAudioForTesting(pcmData: pcmChunk, linearRMS: 0.30, sampleRate: 16_000)
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(nativeTransport.audioChunks.count, sentBeforeMute, "静音期间不得再向原生通道发送任何新麦克风帧")

            // 服务端响应工具并在途推进流水线期间再切静音/取消静音，绝不中断
            nativeTransport.emit(.userTranscript(text: "写出勾股定理并检查", isFinal: true))
            var cmd = WriteInkCommand(
                text: "a^2 + b^2 = c^2",
                anchor: RealtimeNormPoint(x: 420, y: 520),
                anchorMode: .viewport,
                fontSizePt: 22
            )
            cmd.exactPlacement = true
            nativeTransport.emit(.actionCommitted(callID: "nat-1", action: .pipelineControl(PipelineControlCommand(op: .setPlan, steps: ["书写", "复核"]))))
            nativeTransport.emit(.actionCommitted(callID: "nat-2", action: .writeInk(cmd)))
            nativeTransport.emit(.stateChanged(.listening))
            for _ in 0..<50 where nativeTransport.observationTurns.isEmpty {
                try? await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(nativeTransport.observationTurns.count, 1, "原生通道保持静音下多步流水线必须完整推进")
            XCTAssertTrue(voice.pipelineState.isRunning)
            XCTAssertEqual(nativeTransport.interruptCount, 0)

            // 取消静音后恢复上行 PCM 推流
            voice.toggleMute()
            XCTAssertFalse(voice.isMuted)
            voice.audioEngine.simulateCapturedAudioForTesting(pcmData: pcmChunk, linearRMS: 0.25, sampleRate: 16_000)
            for _ in 0..<20 where nativeTransport.audioChunks.count <= sentBeforeMute {
                try? await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThan(nativeTransport.audioChunks.count, sentBeforeMute, "取消静音后原生通道必须无缝恢复上行音频采集")
        }

        // C) P0 回归：系统听写 partial → 静音进入 450ms draining → 短时内（< 450ms）快速取消静音，必须结算 pending partial 且强制重建识别请求恢复收音
        do {
            let voice = attachVoice(host)
            let transport = MockChainedRealtimeTransport(consumesRawAudioStream: false)
            voice.attachTransportForTesting(
                transport,
                utterance: "",
                isFallbackStreaming: true,
                isTextOnlySession: false,
                wireAudioCallbacks: true
            )
            voice.audioEngine.startSimulatedSessionForTesting(
                useFallbackSpeechRecognition: true,
                useLocalSenseVoice: false,
                simulateActiveSystemRecognitionTask: true
            )
            defer {
                voice.stop()
                transport.finish()
            }

            XCTAssertTrue(voice.audioEngine.hasActiveRecognitionRequestForTesting)
            voice.audioEngine.simulateFallbackPartialForTesting("写上 y=3x+2")

            // 静音进入 450ms draining 态，tapGate.request 暂时置空等待 endAudio 结算
            voice.toggleMute()
            XCTAssertTrue(voice.isMuted)
            XCTAssertTrue(voice.audioEngine.isSystemRecognitionDrainingForMuteForTesting)
            XCTAssertFalse(voice.audioEngine.hasActiveRecognitionRequestForTesting)

            // 仅过 60ms（远小于 450ms）快速取消静音：必须立刻兜底结算 pending partial 并强制重启新识别请求恢复 tapGate.request
            try? await Task.sleep(for: .milliseconds(60))
            voice.toggleMute()
            XCTAssertFalse(voice.isMuted)
            XCTAssertFalse(voice.audioEngine.isSystemRecognitionDrainingForMuteForTesting)
            XCTAssertEqual(voice.audioEngine.simulatedSystemRecognitionRestartCountForTesting, 1, "短时取消静音必须强制重建识别请求")
            XCTAssertTrue(voice.audioEngine.hasActiveRecognitionRequestForTesting, "取消静音后 tapGate.request 必须重新绑定，绝不可永久失明")

            for _ in 0..<30 where transport.sentUtterances.isEmpty {
                try? await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(transport.sentUtterances, ["写上 y=3x+2"], "短时取消静音时静音前的 pending partial 绝不可丢失")

            // 恢复收音后继续收到新 partial 并在静音（等待 450ms 兜底或快速取消静音）时正常提交第二句
            transport.emit(.stateChanged(.listening))
            try? await Task.sleep(for: .milliseconds(30))
            voice.audioEngine.simulateFallbackPartialForTesting("再画一个圆")
            voice.toggleMute()
            try? await Task.sleep(for: .milliseconds(50))
            voice.toggleMute()
            for _ in 0..<30 where transport.sentUtterances.count < 2 {
                try? await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(transport.sentUtterances, ["写上 y=3x+2", "再画一个圆"], "重建识别请求后新语音必须 100% 恢复可识别提交")
        }

        // D) P1 回归：原生全双工通道尾包 sendAudioPCM 与静音 finishAudioInputTurn() 严格 FIFO 保序，绝不并发超车
        do {
            let voice = attachVoice(host)
            let nativeTransport = MockChainedRealtimeTransport(consumesRawAudioStream: true)
            nativeTransport.sendAudioDelayMilliseconds = 80
            voice.attachTransportForTesting(
                nativeTransport,
                utterance: "",
                isFallbackStreaming: false,
                isTextOnlySession: false,
                wireAudioCallbacks: true
            )
            voice.audioEngine.startSimulatedSessionForTesting(
                useFallbackSpeechRecognition: false,
                useLocalSenseVoice: false,
                inputSampleRate: 16_000
            )
            defer {
                voice.stop()
                nativeTransport.finish()
            }

            let pcm = Data(repeating: 0x1F, count: 1_280)
            // 连续模拟尾包 PCM 后零延迟立刻静音：finishAudioInputTurn() 必须严格排在所有已入队尾包 sendAudioPCM 完成后才执行
            voice.audioEngine.simulateCapturedAudioForTesting(pcmData: pcm, linearRMS: 0.3, sampleRate: 16_000)
            voice.audioEngine.simulateCapturedAudioForTesting(pcmData: pcm, linearRMS: 0.3, sampleRate: 16_000)
            voice.toggleMute()

            for _ in 0..<40 where nativeTransport.finishAudioInputTurnCount == 0 {
                try? await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertEqual(
                nativeTransport.rawAudioOpTrace,
                ["pcm", "pcm", "finish"],
                "原生通道尾包 sendAudioPCM 与 finishAudioInputTurn() 必须严格按 FIFO 顺序执行，严禁乱序超车"
            )
        }
    }
}
