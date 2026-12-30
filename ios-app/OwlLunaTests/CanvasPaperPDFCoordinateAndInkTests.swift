import XCTest
import UIKit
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
