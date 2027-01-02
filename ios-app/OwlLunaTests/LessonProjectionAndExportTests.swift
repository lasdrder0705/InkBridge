import InkBridgeKit
import PDFKit
import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import OwlLuna

/// 覆盖 AI 讲题全场景纯净投屏（主页独立 / 笔记内嵌 / 步骤与批注同步 / 原图缩放 / 退出恢复 / 零操控 HUD）
/// 以及纸张/PDF 笔记与 HTML 课件的完整双格式导出（PDF + 离线自包含 HTML）。
@MainActor
final class LessonProjectionAndExportTests: XCTestCase {
    private let screenSize = CGSize(width: 1920, height: 1080)

    override func tearDown() {
        LessonExternalProjectionHub.shared.clearAll()
        ExternalDisplay.shared.uninstallTestExternalDisplay()
        super.tearDown()
    }

    private func primaryScene() throws -> UIWindowScene {
        try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    private func installMockExternalDisplay(size: CGSize = CGSize(width: 1920, height: 1080)) throws -> ExternalDisplay {
        let scene = try primaryScene()
        let display = ExternalDisplay.shared
        addTeardownBlock { @MainActor in
            LessonExternalProjectionHub.shared.clearAll()
            display.uninstallTestExternalDisplay()
        }
        display.installTestExternalDisplay(size: size, scale: 1.0) {
            let win = UIWindow(windowScene: scene)
            win.frame = CGRect(origin: .zero, size: size)
            return win
        }
        return display
    }

    private func findSubview(in root: UIView, matching predicate: (UIView) -> Bool) -> UIView? {
        if predicate(root) { return root }
        for child in root.subviews {
            if let found = findSubview(in: child, matching: predicate) { return found }
        }
        return nil
    }

    private func makeStroke(from a: CGPoint, to b: CGPoint, color: UIColor = .systemBlue, width: CGFloat = 4) -> PKStroke {
        let now = Date()
        let points = (0...6).map { idx -> PKStrokePoint in
            let t = CGFloat(idx) / 6.0
            let pt = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            return PKStrokePoint(
                location: pt,
                timeOffset: TimeInterval(idx) * 0.01,
                size: CGSize(width: width, height: width),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: points, creationDate: now))
    }

    private func makeSamplePNGData(color: UIColor = .systemIndigo, size: CGSize = CGSize(width: 480, height: 320)) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let data = UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 40, y: 40, width: size.width - 80, height: size.height - 80))
        }
        XCTAssertFalse(data.isEmpty)
        return data
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "inkbridge-export-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - 1. AI 讲题独立投屏（从主页进入 → 同步步骤/批注/原图缩放 → 开关切换 → 退出恢复待机壁纸，零操控 HUD）

    func testStandaloneLessonProjectionFromHomeSyncsStepsAnnotationsAndRestoresStandbyWithoutHidingWindow() async throws {
        let display = try installMockExternalDisplay(size: screenSize)
        let initialWindow = try XCTUnwrap(display.activeWindowForTesting)
        let stage = try XCTUnwrap(display.activeStageForTesting)

        // 1) 主页态初始必为待机壁纸，窗口可见防镜像
        XCTAssertTrue(display.isConnected)
        XCTAssertTrue(display.isShowingStandbyWallpaper)
        XCTAssertFalse(display.isShowing)
        XCTAssertFalse(initialWindow.isHidden)

        // 2) 从主页独立启动 AI 讲题会话并开启投屏
        let historyRoot = try makeTempDir()
        let controller = LessonSessionController(
            windowID: "home-qa-proj-\(UUID().uuidString)",
            historyStore: LessonHistoryStore(baseDirectory: historyRoot)
        )
        controller.isSoundMuted = true
        let photoPNG = try makeSamplePNGData()
        let draft = LessonMaterialDraft(
            source: LessonSource(kind: .photoAttachment, summary: "已知 x^2 + 1/2 = 3/4，求 x", isReadOnly: true),
            compositeImageData: photoPNG,
            preferredMode: .composite
        )
        controller.prepare(material: draft, skipConfirmation: true)
        controller.setExternalProjectionEnabled(true, userInitiated: true)
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertTrue(controller.isExternalProjectionEnabled)
        XCTAssertTrue(display.isShowing, "独立 AI 讲题开启投屏后外接屏必须切换为活跃演示态")
        XCTAssertTrue(display.isShowingLesson, "外接屏必须处于 AI 讲题展示态")
        XCTAssertFalse(display.isShowingStandbyWallpaper, "独立 AI 讲题投屏时应离开待机壁纸")
        XCTAssertTrue(display.activeWindowForTesting === initialWindow, "应复用同一外屏窗口，零重建黑屏闪烁")
        XCTAssertFalse(initialWindow.isHidden)

        let lessonOverlay = try XCTUnwrap(
            findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.lessonOverlay" }
        )
        XCTAssertFalse(lessonOverlay.isHidden)
        XCTAssertFalse(lessonOverlay.isUserInteractionEnabled, "外接观众屏 AI 讲题层严禁可交互")

        // 3) 实时同步公开步骤快照、手写批注、主题与原图缩放视角
        let step = LessonStep(say: "先把二分之一移项。", line: "x^2 = 3/4 - 1/2 = 1/4")
        let pubObj = LessonObject(
            objectID: "aux_line",
            origin: .aiTemporary,
            kind: .line,
            geometry: LessonObjectGeometry(points: [LessonPoint(x: 60, y: 80), LessonPoint(x: 420, y: 260)]),
            visibleFraction: 1.0,
            status: .completed
        )
        let snapshot = LessonPresentationSnapshot(
            lessonID: controller.state.identity.lessonID,
            sceneRevision: 3,
            title: "二次方程移项",
            visibleObjects: [pubObj],
            revealedLines: [
                LessonRevealedBoardLine(
                    stepID: step.stepID,
                    stepIndex: 0,
                    fullTextLength: step.line.utf16.count,
                    visibleText: step.line,
                    revealFraction: 1.0
                )
            ],
            publicSubtitle: "先把二分之一移项。",
            problemText: "已知 x^2 + 1/2 = 3/4，求 x。",
            formulaDockItems: ["x = ±1/2"]
        )
        LessonExternalProjectionHub.shared.update(windowID: controller.windowID, snapshot: snapshot, showSubtitles: true)

        // 教师在讲题板上手写批注，必须实时同步到 Hub
        let annotationStroke = makeStroke(from: CGPoint(x: 100, y: 120), to: CGPoint(x: 260, y: 220))
        controller.teacherAnnotationDrawing = PKDrawing(strokes: [annotationStroke])
        XCTAssertEqual(LessonExternalProjectionHub.shared.teacherAnnotationDrawing.strokes.count, 1, "讲题板手写批注必须实时同步到外接屏 Hub")

        // 切换画布主题与原图放大视口，必须实时同步到 Hub
        controller.canvasTheme = .blackboardDark
        XCTAssertEqual(LessonExternalProjectionHub.shared.canvasTheme, .blackboardDark)
        controller.showingOriginalSourceOnly = true
        let zoomedRect = CGRect(x: 0.2, y: 0.15, width: 0.5, height: 0.5)
        controller.originalQuestionNormalizedViewport = zoomedRect
        XCTAssertTrue(LessonExternalProjectionHub.shared.showingOriginalSourceOnly)
        XCTAssertEqual(LessonExternalProjectionHub.shared.originalQuestionNormalizedViewport, zoomedRect)
        XCTAssertNotNil(LessonExternalProjectionHub.shared.originalQuestionImage)

        controller.showingOriginalSourceOnly = false
        try await Task.sleep(for: .milliseconds(80))
        stage.view.layoutIfNeeded()

        // 4) 核验外接观众屏绝对纯净：无任何 UIButton / UITextField / 操控 HUD / 历史按钮
        XCTAssertNil(findSubview(in: stage.view) { $0 is UIButton }, "外接观众屏绝不可出现 iPad 操控按钮")
        XCTAssertNil(findSubview(in: stage.view) { $0 is UITextField || $0 is UITextView }, "外接观众屏绝不可出现文本输入框")
        XCTAssertNil(findSubview(in: stage.view) {
            ["lesson.projectionToggle", "homeQA.uploadMenu", "homeQA.historyButton"].contains($0.accessibilityIdentifier ?? "")
        })

        // 5) 手动关闭投屏开关 → 立即回到待机壁纸，再打开 → 立即恢复讲题投屏
        controller.toggleExternalProjection()
        XCTAssertFalse(controller.isExternalProjectionEnabled)
        XCTAssertFalse(display.isShowingLesson)
        XCTAssertTrue(display.isShowingStandbyWallpaper, "独立 AI 讲题关闭投屏后应切回待机壁纸")
        XCTAssertFalse(initialWindow.isHidden)

        controller.toggleExternalProjection()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(controller.isExternalProjectionEnabled)
        XCTAssertTrue(display.isShowingLesson)
        XCTAssertFalse(display.isShowingStandbyWallpaper)

        // 6) 退出 AI 讲题 → 无缝恢复「墨页 INKBRIDGE」待机壁纸，绝不隐藏外屏窗口泄漏主页
        controller.endSession()
        XCTAssertFalse(controller.isExternalProjectionEnabled)
        XCTAssertFalse(display.isShowingLesson)
        XCTAssertFalse(display.isShowing)
        XCTAssertTrue(display.isShowingStandbyWallpaper, "退出独立 AI 讲题必须无缝恢复待机壁纸")
        XCTAssertTrue(display.activeWindowForTesting === initialWindow)
        XCTAssertFalse(initialWindow.isHidden, "退出独立 AI 讲题绝不可隐藏外屏窗口触发主页镜像")
        XCTAssertNotNil(findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.standbyWallpaper" })
    }

    // MARK: - 2. 从笔记内进入 AI 讲题投屏 → 退出时无缝恢复原笔记投屏（零黑屏、不踢出底台）

    func testEmbeddedLessonProjectionOverNoteRestoresUnderlyingNoteOnExit() async throws {
        final class MockNotePresenter: ExternalDisplayOwner {
            var didYield = false
            func didYieldExternalDisplay() { didYield = true }
        }

        let display = try installMockExternalDisplay(size: screenSize)
        let stage = try XCTUnwrap(display.activeStageForTesting)
        let notePresenter = MockNotePresenter()
        let noteImage = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }

        // 1) 原笔记正在投屏
        display.begin(for: notePresenter)
        display.show(noteImage, pageSize: CGSize(width: 612, height: 792), by: notePresenter)
        XCTAssertTrue(display.ownsDisplay(notePresenter))
        XCTAssertTrue(display.isShowing)
        XCTAssertFalse(display.isShowingLesson)

        // 2) 在笔记内打开 AI 讲题并开启投屏：绝不踢出原笔记 presenter
        let historyRoot = try makeTempDir()
        let controller = LessonSessionController(
            windowID: "paper-lesson-\(UUID().uuidString)",
            historyStore: LessonHistoryStore(baseDirectory: historyRoot)
        )
        controller.isSoundMuted = true
        controller.startBlankSession()
        controller.setExternalProjectionEnabled(true, userInitiated: true)
        let snap = LessonPresentationSnapshot(
            lessonID: controller.state.identity.lessonID,
            sceneRevision: 1,
            revealedLines: [
                LessonRevealedBoardLine(stepID: "s1", stepIndex: 0, fullTextLength: 10, visibleText: "由已知 AB = DE", revealFraction: 1.0)
            ],
            problemText: "证明 △ABC ≌ △DEF"
        )
        LessonExternalProjectionHub.shared.update(windowID: controller.windowID, snapshot: snap, showSubtitles: true)
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertFalse(notePresenter.didYield, "笔记内 AI 讲题投屏绝不得驱逐底层笔记投屏所有权")
        XCTAssertTrue(display.ownsDisplay(notePresenter))
        XCTAssertTrue(display.isShowingLesson)
        XCTAssertTrue(stage.isShowingLessonOverlay)

        // 3) 退出 AI 讲题：立即撤下讲题层，无缝恢复原笔记画面（绝不退回待机壁纸或黑屏）
        controller.endSession()
        try await Task.sleep(for: .milliseconds(40))

        XCTAssertFalse(display.isShowingLesson)
        XCTAssertFalse(stage.isShowingLessonOverlay)
        XCTAssertTrue(display.ownsDisplay(notePresenter))
        XCTAssertTrue(display.isShowing, "退出笔记内 AI 讲题必须保持原笔记仍在投屏")
        XCTAssertFalse(display.isShowingStandbyWallpaper)
        let pageImageView = try XCTUnwrap(
            findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.page" } as? UIImageView
        )
        XCTAssertTrue(pageImageView.image === noteImage, "退出 AI 讲题后原笔记位图应完好无损立即露出")
    }

    // MARK: - 3. HTML 课件导出离线自包含 .html（含离线 KaTeX 与手写矢量笔迹/便签/胶带/文本框）

    func testHTMLCoursewareExportSelfContainedHTMLIncludesOfflineKaTeXAndAnnotations() async throws {
        let storeRoot = try makeTempDir()
        let store = CoursewareStore(rootURL: storeRoot)
        let sourceHTML = """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8">
          <title>勾股定理互动课件</title>
          <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/katex@0.16.9/dist/katex.min.css">
          <script src="https://cdn.jsdelivr.net/npm/katex@0.16.9/dist/katex.min.js"></script>
          <style>body { font-family: -apple-system, sans-serif; padding: 24px; }</style>
        </head>
        <body>
          <h1>勾股定理与直角三角形</h1>
          <div class="formula" data-latex="a^2 + b^2 = c^2"></div>
        </body>
        </html>
        """
        guard case .htmlCourseware(let item) = try await store.importData(
            Data(sourceHTML.utf8),
            filename: "pythagoras.html",
            title: "勾股定理互动课件"
        ) else {
            return XCTFail("导入 HTML 测试课件失败")
        }

        // 写入用户手写笔迹、复习胶带、带手写的便签与文本框
        let stroke = makeStroke(from: CGPoint(x: 60, y: 120), to: CGPoint(x: 280, y: 160), color: .systemRed, width: 5)
        let drawing = PKDrawing(strokes: [stroke])
        let noteDrawing = PKDrawing(strokes: [makeStroke(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 100, y: 60))])
        let layer = HTMLSceneLayerState(
            sceneKey: HTMLCoursewareDocument.defaultSceneKey,
            drawingData: drawing.dataRepresentation(),
            tapes: [TapeAnnotation(rect: CGRect(x: 40, y: 220, width: 180, height: 34), style: .classicCream, isRevealed: false, label: "核心结论")],
            textBoxes: [TextAnnotation(rect: CGRect(x: 320, y: 100, width: 220, height: 60), text: "注意斜边是最长边")],
            stickyNotes: [
                StickyNoteAnnotation(
                    rect: CGRect(x: 40, y: 290, width: 240, height: 180),
                    style: .warmButter,
                    title: "课堂要点",
                    typedText: "3-4-5 勾股数",
                    drawingData: noteDrawing.dataRepresentation()
                )
            ]
        )
        let saveResult = store.saveSceneLayer(layer, for: item.id, immediately: true)
        XCTAssertEqual(saveResult?.status, .saved)

        let exportedURL = try await HTMLCoursewareExporter.exportHTML(item: item, store: store)
        addTeardownBlock { ExportFolder.discard([exportedURL]) }

        XCTAssertEqual(exportedURL.pathExtension.lowercased(), "html")
        let htmlText = try String(contentsOf: exportedURL, encoding: .utf8)
        XCTAssertTrue(htmlText.contains("勾股定理与直角三角形"), "导出的 HTML 必须保留原课件正文")
        XCTAssertTrue(htmlText.contains("data-inkbridge-katex=\"offline\""), "导出的 HTML 必须内嵌离线 KaTeX 运行时")
        XCTAssertFalse(htmlText.contains("cdn.jsdelivr.net"), "导出的离线 HTML 应移除外链 CDN KaTeX 依赖")
        XCTAssertTrue(htmlText.contains("id=\"inkbridge-export-annotations\""), "导出的 HTML 必须包含批注叠层")
        XCTAssertTrue(htmlText.contains("ib-exp-ink-svg") && htmlText.contains("<g id=\"ink\">"), "导出的 HTML 必须包含用户矢量 SVG 手写笔迹")
        XCTAssertTrue(htmlText.contains("ib-exp-tape") && htmlText.contains("核心结论"), "导出的 HTML 必须包含复习胶带")
        XCTAssertTrue(htmlText.contains("ib-exp-sticky") && htmlText.contains("3-4-5 勾股数"), "导出的 HTML 必须包含便签及其文字与笔迹")
        XCTAssertTrue(htmlText.contains("ib-exp-textbox") && htmlText.contains("注意斜边是最长边"), "导出的 HTML 必须包含文本框批注")
    }

    // MARK: - 4. HTML 课件导出高清晰度矢量 .pdf（验证 %PDF- 文件头与有效 PDFDocument 页数）

    func testHTMLCoursewareExportPDFProducesValidVectorPDFWithAnnotations() async throws {
        let storeRoot = try makeTempDir()
        let store = CoursewareStore(rootURL: storeRoot)
        let tallHTML = """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head><meta charset="utf-8"><title>函数单调性讲义</title>
        <style>body{margin:0;padding:32px;font-family:-apple-system,"PingFang SC",sans-serif;background:#fff}.sec{height:1100px;border-bottom:1px solid #ddd}</style>
        </head>
        <body>
          <div class="sec"><h1>一、函数单调性的定义</h1><p>对于区间 I 上任意 x₁ &lt; x₂，若 f(x₁) &lt; f(x₂) 则单调递增。</p></div>
          <div class="sec"><h2>二、导数判定法</h2><p>若在区间内 f′(x) &gt; 0，则函数在该区间严格递增。</p></div>
        </body></html>
        """
        guard case .htmlCourseware(let item) = try await store.importData(
            Data(tallHTML.utf8),
            filename: "monotonicity.html",
            title: "函数单调性讲义"
        ) else {
            return XCTFail("导入 HTML 测试课件失败")
        }

        let drawing = PKDrawing(strokes: [
            makeStroke(from: CGPoint(x: 40, y: 80), to: CGPoint(x: 340, y: 120), color: .systemBlue, width: 4),
            makeStroke(from: CGPoint(x: 40, y: 1300), to: CGPoint(x: 320, y: 1360), color: .systemOrange, width: 6)
        ])
        let layer = HTMLSceneLayerState(
            sceneKey: HTMLCoursewareDocument.defaultSceneKey,
            drawingData: drawing.dataRepresentation(),
            tapes: [TapeAnnotation(rect: CGRect(x: 50, y: 200, width: 160, height: 32))],
            textBoxes: [TextAnnotation(rect: CGRect(x: 400, y: 140, width: 200, height: 50), text: "必考重点")],
            stickyNotes: [StickyNoteAnnotation(rect: CGRect(x: 50, y: 300, width: 220, height: 150), title: "笔记", typedText: "定义域优先")]
        )
        _ = store.saveSceneLayer(layer, for: item.id, immediately: true)

        let pdfURL = try await HTMLCoursewareExporter.exportPDF(item: item, store: store)
        addTeardownBlock { ExportFolder.discard([pdfURL]) }

        XCTAssertEqual(pdfURL.pathExtension.lowercased(), "pdf")
        let rawBytes = try Data(contentsOf: pdfURL)
        XCTAssertGreaterThan(rawBytes.count, 512)
        XCTAssertEqual(String(decoding: rawBytes.prefix(5), as: UTF8.self), "%PDF-", "导出文件必须具有合法 %PDF- 文件头")

        let pdfDoc = try XCTUnwrap(PDFDocument(url: pdfURL), "导出的 HTML PDF 必须能被 PDFDocument 正常解析")
        XCTAssertGreaterThanOrEqual(pdfDoc.pageCount, 2, "超过 2200pt 的长 HTML 课件应合理分页且页数 >= 2")
        let firstPage = try XCTUnwrap(pdfDoc.page(at: 0))
        let bounds = firstPage.bounds(for: .mediaBox)
        XCTAssertGreaterThan(bounds.width, 300)
        XCTAssertGreaterThan(bounds.height, 300)
    }

    // MARK: - 5. 纸张 / PDF 笔记导出 .pdf 与离线自包含多页 .html

    func testPaperNotebookExportsValidPDFAndSelfContainedMultiPageHTML() async throws {
        let root = temporaryRoot(self)
        let id = UUID()
        let package = NotebookPackage(root: root, id: id)
        let defaults = PageDefaults(template: .grid, paperColor: .white, pageSize: .letter)
        var page1 = defaults.newPage()
        page1.bookmark = "第一章 极限与连续"
        page1.items = [
            PageItem(content: .text(TextBox(string: "重要定理：夹逼准则", fontSize: 16, isBold: true)), center: CGPoint(x: 240, y: 120), size: CGSize(width: 280, height: 50))
        ]
        var page2 = defaults.newPage()
        page2.bookmark = "第二章 导数与微分"
        let page3 = defaults.newPage()

        let manifest = NotebookManifest(id: id, title: "高等数学课堂笔记", defaults: defaults, pages: [page1, page2, page3])
        try await package.create(manifest)

        let page1Ink = PKDrawing(strokes: [makeStroke(from: CGPoint(x: 80, y: 200), to: CGPoint(x: 420, y: 240), color: .black, width: 3.5)])
        let page2Ink = PKDrawing(strokes: [makeStroke(from: CGPoint(x: 100, y: 180), to: CGPoint(x: 360, y: 310), color: .systemBlue, width: 4.0)])
        let input = NotebookExporter.Input(
            title: manifest.title,
            pages: [page1, page2, page3],
            inMemoryInk: [page1.id: page1Ink, page2.id: page2Ink],
            package: package
        )

        // 1) 验证 PDF 导出
        let pdfURL = try await NotebookExporter.export(input) { _ in }
        addTeardownBlock { ExportFolder.discard([pdfURL]) }
        let pdfBytes = try Data(contentsOf: pdfURL)
        XCTAssertEqual(String(decoding: pdfBytes.prefix(5), as: UTF8.self), "%PDF-")
        let pdfDoc = try XCTUnwrap(PDFDocument(url: pdfURL))
        XCTAssertEqual(pdfDoc.pageCount, 3, "3 页笔记导出的 PDF 必须为 3 页")

        // 2) 验证离线自包含单文件 HTML 导出
        let htmlURL = try await NotebookHTMLExporter.export(input) { _ in }
        addTeardownBlock { ExportFolder.discard([htmlURL]) }
        XCTAssertEqual(htmlURL.pathExtension.lowercased(), "html")
        let html = try String(contentsOf: htmlURL, encoding: .utf8)
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html>"))
        XCTAssertTrue(html.contains("高等数学课堂笔记"))
        XCTAssertTrue(html.contains("id=\"page-1\"") && html.contains("id=\"page-2\"") && html.contains("id=\"page-3\""), "多页笔记 HTML 必须包含全部 3 页结构")
        XCTAssertTrue(html.contains("第一章 极限与连续") && html.contains("第二章 导数与微分"), "目录与页眉必须保留书签标题")
        XCTAssertTrue(html.contains("<g id=\"ink\">") && html.contains("<path "), "纸张笔记 HTML 必须包含用户矢量手写笔迹")
        XCTAssertTrue(html.contains("@media print"), "纸张笔记 HTML 必须支持离线打印分页样式")
        let strippedNamespaces = html
            .replacingOccurrences(of: "http://www.w3.org/2000/svg", with: "")
            .replacingOccurrences(of: "http://www.w3.org/1999/xlink", with: "")
        XCTAssertFalse(strippedNamespaces.contains("http://") || strippedNamespaces.contains("https://"), "纸张笔记离线 HTML 不得依赖外部网络资源")
    }

    // MARK: - 6. Verifier 回归：尊重笔记端手动暂停自动投屏门禁 + 离线内联严防兄弟目录越权读取

    func testLessonAutoProjectionRespectsSuspendedAutoStartAndManualToggleStillWorks() async throws {
        final class MockNoteOwner: ExternalDisplayOwner {
            func didYieldExternalDisplay() {}
        }

        let display = try installMockExternalDisplay(size: screenSize)
        let noteOwner = MockNoteOwner()
        display.begin(for: noteOwner)
        display.pauseAutomaticStart(for: noteOwner)
        display.end(for: noteOwner)

        XCTAssertFalse(display.isShowing)
        XCTAssertFalse(display.canStartAutomatically, "用户手动暂停投屏后 automaticStartSuspended 应拦截自动接管")
        XCTAssertTrue(display.isShowingStandbyWallpaper)

        let historyRoot = try makeTempDir()
        let controller = LessonSessionController(
            windowID: "suspended-guard-\(UUID().uuidString)",
            historyStore: LessonHistoryStore(baseDirectory: historyRoot)
        )
        controller.isSoundMuted = true
        controller.startBlankSession()
        controller.syncExternalProjectionPreference(autoStart: true)

        XCTAssertFalse(controller.isExternalProjectionEnabled, "自动投屏不得绕过用户刚手动暂停的自动投屏门禁")
        XCTAssertFalse(display.isShowingLesson)
        XCTAssertTrue(display.isShowingStandbyWallpaper)

        // 用户主动点击「投屏」不受自动门禁限制，应立即接管
        controller.setExternalProjectionEnabled(true, userInitiated: true)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(controller.isExternalProjectionEnabled)
        XCTAssertTrue(display.isShowingLesson)
        controller.endSession()
    }

    func testHTMLCoursewareExporterBlocksSiblingDirectoryPrefixTraversal() async throws {
        let storeRoot = try makeTempDir()
        let store = CoursewareStore(rootURL: storeRoot)
        guard case .htmlCourseware(let item) = try await store.importData(
            Data("<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body><h1>安全边界</h1></body></html>".utf8),
            filename: "safe.html",
            title: "安全边界课件"
        ) else {
            return XCTFail("导入课件失败")
        }

        let bundleDir = try XCTUnwrap(item.resolvedBundleDirectoryURL(packagesRoot: store.packagesRootURL))
        let entryURL = try XCTUnwrap(item.resolvedEntryFileURL(packagesRoot: store.packagesRootURL))

        // 构造共享路径前缀的兄弟目录（如 <bundleDir>-secret/leak.css）检验防绕过边界
        let siblingDir = bundleDir.deletingLastPathComponent().appending(path: bundleDir.lastPathComponent + "-secret", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)
        let secretCSS = siblingDir.appending(path: "leak.css")
        try Data("/* SECRET_SHOULD_NOT_INLINE */ body { color: red; }".utf8).write(to: secretCSS)

        let maliciousHTML = """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <link rel="stylesheet" href="../\(siblingDir.lastPathComponent)/leak.css">
        </head><body><h1>安全边界</h1></body></html>
        """
        try Data(maliciousHTML.utf8).write(to: entryURL, options: .atomic)

        let exportedURL = try await HTMLCoursewareExporter.exportHTML(item: item, store: store)
        addTeardownBlock { ExportFolder.discard([exportedURL]) }
        let exported = try String(contentsOf: exportedURL, encoding: .utf8)
        XCTAssertFalse(exported.contains("SECRET_SHOULD_NOT_INLINE"), "兄弟目录前缀绕过文件绝不得被内联到导出 HTML 中")
    }
}
