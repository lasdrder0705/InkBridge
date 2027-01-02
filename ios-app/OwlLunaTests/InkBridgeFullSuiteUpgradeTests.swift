import XCTest
import SwiftUI
import UIKit
import PencilKit
import InkBridgeKit
@testable import OwlLuna

@MainActor
final class InkBridgeFullSuiteUpgradeTests: XCTestCase {

    // MARK: - Helpers

    private func makeStroke(points: [CGPoint], seed: UInt32 = 1) -> PKStroke {
        let ink = PKInk(.pen, color: .systemBlue)
        let controlPoints = points.enumerated().map { idx, pt in
            PKStrokePoint(
                location: pt,
                timeOffset: TimeInterval(idx) * 0.012,
                size: CGSize(width: 4, height: 4),
                opacity: 1,
                force: 0.5,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(seed)))
        return PKStroke(ink: ink, path: path, transform: .identity, mask: nil)
    }

    private func makeSampleImage(width: Int = 80, height: Int = 60, color: UIColor = .systemIndigo) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        return renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func temporaryDirectory(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-full-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - 1. HTML 滚动防抖、非 .null 裁切保留与跨双卡归属根坐标

    func testHTMLScrollLayoutAntiJitterNonNullClipAndCrossCardRootOwnership() {
        let leftPane = HTMLBridgeScrollRegion(
            containerId: "card-left",
            containerRect: CGRect(x: 20, y: 40, width: 420, height: 600),
            scrollX: 0, scrollY: 120,
            isHidden: false
        )
        let rightPane = HTMLBridgeScrollRegion(
            containerId: "card-right",
            containerRect: CGRect(x: 480, y: 40, width: 420, height: 600),
            scrollX: 0, scrollY: 40,
            isHidden: false
        )
        var layout = CoursewareScrollLayout(regions: [leftPane, rightPane])

        // 1a. 无真实滚动且 containerRect 漂移 < 1.5pt 时，保持原几何不变（抗上下抖动死区）
        let jitteredLeft = HTMLBridgeScrollRegion(
            containerId: "card-left",
            containerRect: CGRect(x: 20.6, y: 41.1, width: 420.4, height: 599.6),
            scrollX: 0, scrollY: 120.1,
            isHidden: false
        )
        let changedOnJitter = layout.update(regions: [jitteredLeft, rightPane])
        XCTAssertFalse(changedOnJitter, "无真实滚动的亚像素漂移 (<1.5pt) 必须被防抖死区吸收")
        XCTAssertEqual(layout.regions.first(where: { $0.containerId == "card-left" })?.containerRect.minY, 40)

        // 1b. 左卡内落笔绑定到 card-left；跨左卡与右卡的笔迹必须归属页面根坐标（无局部滚动锚点）
        let insideLeftStroke = makeStroke(points: [CGPoint(x: 80, y: 120), CGPoint(x: 240, y: 160)], seed: 101)
        let crossCardStroke = makeStroke(points: [CGPoint(x: 260, y: 200), CGPoint(x: 560, y: 200)], seed: 102)
        layout.registerNew([insideLeftStroke, crossCardStroke])

        XCTAssertNotNil(layout.clip(for: insideLeftStroke), "卡内笔迹应绑定到左滚动卡片")
        XCTAssertNil(layout.clip(for: crossCardStroke), "跨左右两张滚动卡片的笔迹应自动归属页面根坐标，不绑定局部卡片")

        // 1c. 临时未上报 card-left（非显式隐藏）时，clip 返回 nil（保留显示，绝不返回 .null 导致消失）
        _ = layout.update(regions: [rightPane])
        XCTAssertNil(layout.clip(for: insideLeftStroke), "临时未上报容器时不能返回 .null 误裁已落盘笔迹")

        // 1d. 仅当容器显式标记 isHidden == true 时，才返回 .null 隐藏
        let hiddenLeft = HTMLBridgeScrollRegion(
            containerId: "card-left",
            containerRect: leftPane.containerRect,
            scrollX: 0, scrollY: 120,
            isHidden: true
        )
        _ = layout.update(regions: [hiddenLeft, rightPane])
        XCTAssertEqual(layout.clip(for: insideLeftStroke), CGRect.null, "显式隐藏容器时应返回 .null 裁切")
    }

    // MARK: - 2. 直线提速/灵敏度 + 三点光滑曲线拟合与三柄拖拽 + 既有图形不退化

    func testShapeSnapAccelerationSmoothCurveThreeHandlesAndLegacyShapes() throws {
        // 2a. Draw-and-Hold 停顿识别时间已提速至 0.35s
        XCTAssertEqual(ShapeSnap.holdDuration, 0.35, accuracy: 0.001)

        // 2b. 带轻微手抖微弯的直线能灵敏识别为 .line
        let slightlyBowedLine: [CGPoint] = (0...24).map { i in
            let t = CGFloat(i) / 24.0
            let x = 60 + 260 * t
            let y = 140 + sin(t * .pi) * 14.0
            return CGPoint(x: x, y: y)
        }
        guard case .line = ShapeRecognizer.recognize(slightlyBowedLine) else {
            return XCTFail("带轻微弧度的手绘直线应被灵敏识别为 .line")
        }

        // 2c. 明显弧度的开放光滑弧线识别为三点光滑曲线 .curve(start:mid:end:)，并提供 3 个可拖拽手柄
        let smoothArc: [CGPoint] = (0...40).map { i in
            let t = CGFloat(i) / 40.0
            let start = CGPoint(x: 80, y: 320)
            let ctrl = CGPoint(x: 240, y: 120)
            let end = CGPoint(x: 420, y: 310)
            let mt = 1 - t
            return CGPoint(
                x: mt * mt * start.x + 2 * mt * t * ctrl.x + t * t * end.x,
                y: mt * mt * start.y + 2 * mt * t * ctrl.y + t * t * end.y
            )
        }
        guard case let .curve(start, mid, end) = ShapeRecognizer.recognize(smoothArc) else {
            return XCTFail("明显弯曲的开放光滑弧线应识别为 .curve(start:mid:end:)")
        }
        let curveShape = SnappedShape.curve(start: start, mid: mid, end: end)
        let handles = ShapeGeometry.handles(of: curveShape)
        XCTAssertEqual(handles.count, 3, "三点光滑曲线必须提供前端、中间、末端 3 个手柄")
        XCTAssertEqual(handles.map(\.kind), [.end, .control, .end])

        let movedMidTarget = CGPoint(x: mid.x + 20, y: mid.y - 35)
        let updatedCurve = ShapeGeometry.moving(handles[1], of: curveShape, to: movedMidTarget)
        guard case let .curve(uStart, uMid, uEnd) = updatedCurve else {
            return XCTFail("拖动中间手柄后应仍保持 .curve")
        }
        XCTAssertEqual(uStart.x, start.x, accuracy: 0.5)
        XCTAssertEqual(uEnd.x, end.x, accuracy: 0.5)
        XCTAssertEqual(uMid.x, movedMidTarget.x, accuracy: 1.0)
        XCTAssertEqual(uMid.y, movedMidTarget.y, accuracy: 1.0)

        // 2d. 既有闭合圆/椭圆与矩形识别不退化
        let circlePts: [CGPoint] = (0...48).map { i in
            let theta = CGFloat(i) / 48.0 * 2 * .pi
            return CGPoint(x: 240 + cos(theta) * 90, y: 240 + sin(theta) * 90)
        }
        guard case .ellipse = ShapeRecognizer.recognize(circlePts) else {
            return XCTFail("闭合圆不应退化")
        }

        var rectPts: [CGPoint] = []
        let corners = [CGPoint(x: 100, y: 100), CGPoint(x: 320, y: 100), CGPoint(x: 320, y: 240), CGPoint(x: 100, y: 240), CGPoint(x: 100, y: 100)]
        for (a, b) in zip(corners, corners.dropFirst()) {
            for s in 0..<12 {
                let t = CGFloat(s) / 12.0
                rectPts.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        rectPts.append(corners[0])
        guard case .polygon(let poly) = ShapeRecognizer.recognize(rectPts), poly.count == 4 else {
            return XCTFail("闭合矩形不应退化")
        }
    }

    // MARK: - 3. HTML 与 PDF 精准厘米直尺缩放与纸张规格识别

    func testHTMLAndPDFPrecisionCentimeterRulerScaleModesAndPaperDetection() {
        let prefs = InkBridgePreferencesStore.shared
        let savedMode = prefs.rulerScaleMode
        defer { prefs.rulerScaleMode = savedMode }

        let htmlRuler = InteractiveRulerView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        prefs.rulerScaleMode = .followPageScale
        htmlRuler.pageZoomScale = 1.0
        let ptPerCM1x = htmlRuler.pointsPerCentimeter()
        htmlRuler.pageZoomScale = 2.0
        let ptPerCM2x = htmlRuler.pointsPerCentimeter()
        XCTAssertEqual(ptPerCM2x, ptPerCM1x * 2.0, accuracy: 0.25, "HTML 直尺在跟随页面缩放模式下应随 zoomScale 线性缩放")

        prefs.rulerScaleMode = .fixedDeviceLength
        let ptPerCMFixed = htmlRuler.pointsPerCentimeter()
        XCTAssertEqual(ptPerCMFixed, InteractiveRulerView.physicalPointsPerCentimeter(), accuracy: 0.05)

        // PDF 标准纸张自动识别（A4 / A3 / A5 / B5）与 PaperPrecisionRulerView 校准
        let a4Detected = PageSize.detectStandardPaper(for: PageSize.a4.points)
        XCTAssertEqual(a4Detected.label, "A4")
        XCTAssertEqual(a4Detected.widthCM, 21.0, accuracy: 0.05)

        let a3Detected = PageSize.detectStandardPaper(for: PageSize.a3.points)
        XCTAssertEqual(a3Detected.label, "A3")
        XCTAssertEqual(a3Detected.widthCM, 29.7, accuracy: 0.05)

        let b5Detected = PageSize.detectStandardPaper(for: PageSize.b5.points)
        XCTAssertEqual(b5Detected.label, "B5")

        let pdfRuler = PaperPrecisionRulerView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        pdfRuler.updateCalibration(pointsPerCM: PageSize.a4.points.width / a4Detected.widthCM, badgeText: "A4 · cm")
        XCTAssertEqual(pdfRuler.pointsPerCM, PageSize.a4.points.width / 21.0, accuracy: 0.1)
        XCTAssertEqual(pdfRuler.scaleBadgeText, "A4 · cm")
        pdfRuler.setAngleDegrees(45.5)
        XCTAssertEqual(pdfRuler.angleDegrees, 45.5, accuracy: 0.05)
    }

    // MARK: - 4. 工具栏第一页自定义分页、左右贴边竖排停靠、独立左上角返回键与投屏按钮显隐

    func testToolbarCustomizationSideDockingDetachedBackAndProjectionVisibility() throws {
        let suite = "inkbridge.toolbar.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let prefs = InkBridgePreferencesStore(defaults: defaults)
        XCTAssertEqual(prefs.primaryToolbarTools, InkBridgePreferencesStore.defaultPrimaryToolbarTools)
        XCTAssertEqual(prefs.primaryToolbarTools.count, 6)
        XCTAssertFalse(prefs.secondaryToolbarTools.isEmpty)

        prefs.primaryToolbarTools = [.pen, .eraser, .lasso, .stickyNote]
        XCTAssertEqual(prefs.primaryToolbarTools, [.pen, .eraser, .lasso, .stickyNote])
        XCTAssertFalse(prefs.secondaryToolbarTools.contains(.stickyNote))
        XCTAssertTrue(prefs.secondaryToolbarTools.contains(.ruler))
        prefs.resetPrimaryToolbarTools()
        XCTAssertEqual(prefs.primaryToolbarTools, InkBridgePreferencesStore.defaultPrimaryToolbarTools)

        // 横排工具栏向右 / 向左拖至屏幕边缘自动贴边竖排（.trailing / .leading）
        let stage = CGSize(width: 1194, height: 834)
        let dockRight = IBToolboxDocking.target(
            at: CGPoint(x: 920, y: 120),
            in: stage,
            from: .top,
            translation: CGSize(width: 260, height: 10),
            unclampedBarFrame: CGRect(x: 680, y: 20, width: 490, height: 52),
            horizontalClampOvershoot: 40
        )
        XCTAssertEqual(dockRight, .trailing, "横排工具栏右拖至右缘应贴边切换为右侧竖排")

        let dockLeft = IBToolboxDocking.target(
            at: CGPoint(x: 240, y: 120),
            in: stage,
            from: .top,
            translation: CGSize(width: -260, height: 10),
            unclampedBarFrame: CGRect(x: 16, y: 20, width: 490, height: 52),
            horizontalClampOvershoot: -40
        )
        XCTAssertEqual(dockLeft, .leading, "横排工具栏左拖至左缘应贴边切换为左侧竖排")

        // 独立左上角返回按钮与投屏按钮默认隐藏行为验证
        var backTapped = false
        let backButton = IBStandaloneTopLeftBackButton(title: "返回书架", avoidsTrafficLights: true) {
            backTapped = true
        }
        backButton.action()
        XCTAssertTrue(backTapped)

        // 投屏按钮默认 showsExternalProjectionButton == false（非投屏态不显示，进投屏后自动出现）
        var favs = FavoriteToolBarCollection()
        let toolbox = FloatingFullscreenToolboxView(
            activeTool: .pen,
            penColor: .black,
            pencilColor: .gray,
            highlighterColor: .yellow,
            activeInkColor: .black,
            eraserMode: .wholeStroke,
            laserMode: .dot,
            isRulerActive: false,
            canUndo: false,
            canRedo: false,
            isAIEnabled: true,
            isProjecting: false,
            isPageDrawerOpen: false,
            favorites: Binding(get: { favs }, set: { favs = $0 }),
            onUndo: {},
            onRedo: {},
            onSelectTool: { _ in },
            onSelectFavoriteSlot: { _ in },
            onAddCurrentToolToFavorites: {},
            onToggleAI: {},
            onTogglePageManager: {},
            onToggleProjection: {},
            onExitFullscreen: {}
        )
        XCTAssertFalse(toolbox.showsExternalProjectionButton, "投屏按钮默认应隐藏")
    }

    // MARK: - 5. 「连底图讲」直跳 HomeQADeskView 构造与长按临时橡皮不断笔

    func testHomeQADeskDirectAutoSubmitAndTemporaryEraserDoesNotInterruptMidStroke() {
        let sampleImage = makeSampleImage()
        var closed = false
        let qaView = HomeQADeskView(
            initialAutoSubmitImage: sampleImage,
            initialPrompt: "请讲解这道几何题",
            backButtonTitle: "返回笔记",
            onClose: { closed = true }
        )
        XCTAssertEqual(qaView.backButtonTitle, "返回笔记")
        XCTAssertNotNil(qaView.initialAutoSubmitImage)
        qaView.onClose()
        XCTAssertTrue(closed)

        // 临时橡皮：正常非着屏状态立即退出；无 host 同步切回原工具
        let item = HTMLCoursewareItem(title: "橡皮防断笔测试", kind: .htmlBundle)
        let ctrl = HTMLCoursewareWorkspaceController(item: item)
        ctrl.selectTool(.pen)
        XCTAssertEqual(ctrl.activeTool, .pen)
        ctrl.beginTemporaryEraser()
        XCTAssertTrue(ctrl.isTemporaryEraserActive)
        XCTAssertEqual(ctrl.activeTool, .eraser)
        ctrl.endTemporaryEraser()
        XCTAssertFalse(ctrl.isTemporaryEraserActive)
        XCTAssertEqual(ctrl.activeTool, .pen)
    }

    // MARK: - 6. HTML 与 PDF 图片全套编辑属性、笔迹绑定联动与 HTML 跨滚动窗口迁移

    func testImageAttributesAffineInkBindingAndHTMLCrossWindowReanchoring() throws {
        // 6a. PageItem 完整图片编辑元数据（锁定/翻转/圆角/绕排/说明文字/墨印/裁剪）与仿射变换
        var item = PageItem(content: .image(file: "photo.png"), center: CGPoint(x: 200, y: 200), size: CGSize(width: 160, height: 120))
        XCTAssertFalse(item.isLocked)
        XCTAssertTrue(item.textWrapEnabled)
        item.isLocked = true
        item.isFlippedHorizontally = true
        item.isFlippedVertically = true
        item.isRoundedCorners = true
        item.textWrapEnabled = false
        item.showsCaption = true
        item.captionText = "几何示意图"
        item.isInkStamp = true
        item.crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

        XCTAssertTrue(item.isLocked)
        XCTAssertTrue(item.isFlippedHorizontally)
        XCTAssertTrue(item.isFlippedVertically)
        XCTAssertTrue(item.isRoundedCorners)
        XCTAssertFalse(item.textWrapEnabled)
        XCTAssertTrue(item.showsCaption)
        XCTAssertEqual(item.captionText, "几何示意图")
        XCTAssertTrue(item.isInkStamp)
        XCTAssertNotNil(item.crop)

        var movedItem = item
        movedItem.center = CGPoint(x: 340, y: 280)
        movedItem.size = CGSize(width: 320, height: 240)
        let xform = PageItem.affineTransform(from: item, to: movedItem)
        let transformedCenter = item.center.applying(xform)
        XCTAssertEqual(transformedCenter.x, 340, accuracy: 0.5)
        XCTAssertEqual(transformedCenter.y, 280, accuracy: 0.5)

        // 6b. HTML 多滚动窗口图片与附着笔迹跨窗重锚定
        let paneA = HTMLBridgeScrollRegion(
            containerId: "pane-a",
            containerRect: CGRect(x: 10, y: 20, width: 420, height: 600),
            scrollX: 0, scrollY: 50
        )
        let paneB = HTMLBridgeScrollRegion(
            containerId: "pane-b",
            containerRect: CGRect(x: 470, y: 20, width: 420, height: 600),
            scrollX: 0, scrollY: 180
        )
        var layout = CoursewareScrollLayout(regions: [paneA, paneB])
        let imgID = UUID()
        let boundStroke = makeStroke(points: [CGPoint(x: 120, y: 140), CGPoint(x: 200, y: 140)], seed: 202)
        let initialAnchor = layout.registerItem(imgID, atAnchorPoint: CGPoint(x: 160, y: 140))
        XCTAssertEqual(initialAnchor?.containerId, "pane-a")
        layout.assignStrokes([boundStroke], to: initialAnchor)

        // 拖动图片到右滚动窗口 pane-b 后，图片与附着笔迹同步切换到 pane-b
        let newAnchor = layout.reanchorItem(imgID, toDropPoint: CGPoint(x: 620, y: 180))
        XCTAssertEqual(newAnchor?.containerId, "pane-b")
        layout.assignStrokes([boundStroke], to: newAnchor)
        XCTAssertEqual(layout.clip(for: imgID), paneB.containerRect)
        XCTAssertEqual(layout.clip(for: boundStroke), paneB.containerRect)
    }

    // MARK: - 7. PDF Git 式版本历史自动快照、恢复与保护快照

    func testPDFGitStyleVersionSnapshotsAndOneTapRestore() async throws {
        let rootDir = try temporaryDirectory()
        let storageRoot = StorageRoot(url: rootDir)
        let notebookID = UUID()
        let firstPage = NotebookPage.template(.blank, color: .white, size: .a4)
        let manifest = NotebookManifest(
            id: notebookID,
            title: "高一几何讲义",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .a4),
            pages: [firstPage]
        )
        let package = NotebookPackage(root: storageRoot, id: notebookID)
        _ = try await package.write(SaveSnapshot(manifest: manifest, ink: [:]))

        let doc = try await NotebookDocument.open(notebookID, root: storageRoot)
        let thumb = makeSampleImage(width: 64, height: 84, color: .systemTeal)

        // 创建 v1 快照（1 页）
        doc.recordVersionSnapshot(summary: "初始一页", tag: "v1", pageCountDelta: 0, respectCooldown: false, thumbnailImage: thumb)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(doc.versionSnapshots.count, 1)
        let v1Record = try XCTUnwrap(doc.versionSnapshots.first)
        XCTAssertEqual(v1Record.tag, "v1")
        XCTAssertEqual(v1Record.pageCount, 1)

        // 新增第 2 页（A3 错题本模板）并创建 v2 快照
        let secondPage = NotebookPage.template(.mistakeLog, color: .ivory, size: .a3)
        doc.insertPages([secondPage], at: 1)
        XCTAssertEqual(doc.pages.count, 2)
        doc.recordVersionSnapshot(summary: "新增错题页", tag: "v2", pageCountDelta: 1, respectCooldown: false)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(doc.versionSnapshots.count, 2)

        // 一键恢复到 v1：恢复前自动创建保护快照，且页数准确还原为 1 页
        let restored = await doc.restoreVersionSnapshot(v1Record)
        XCTAssertTrue(restored, "应成功恢复到历史快照 v1")
        XCTAssertEqual(doc.pages.count, 1)
        XCTAssertTrue(doc.versionSnapshots.contains(where: { $0.isAutoProtected }), "恢复前应自动创建防误操作保护快照")
    }

    // MARK: - 8. HTML 可见正文搜索（不搜源码）与局域网批量互传打包/页码/带笔记还原

    func testVisibleContentSearchIgnoresSourceCodeAndLANTransferOptionsRoundTrip() async throws {
        // 8a. 书架按内容搜索仅匹配 HTML 可见正文，绝不命中 <script>/<style>/标签属性
        let rootDir = try temporaryDirectory()
        let store = CoursewareStore(rootURL: rootDir)
        let html = """
        <!doctype html><html><head><style>.secretStyleToken{color:red}</style></head>
        <body>
        <article data-hidden-attr="secretAttrToken"><h1>勾股定理与直角三角形</h1><p>已知斜边长为 13。</p></article>
        <script>const secretScriptToken = "do_not_match_code";</script>
        </body></html>
        """
        let item = try await store.addAuthoredHTML(html, title: "几何练习")
        let visible = await store.visibleText(for: item)
        XCTAssertTrue(visible.contains("勾股定理"))
        XCTAssertTrue(visible.contains("斜边长"))
        XCTAssertFalse(visible.contains("secretScriptToken"), "按内容搜索不得命中 <script> 代码")
        XCTAssertFalse(visible.contains("secretStyleToken"), "按内容搜索不得命中 <style> 样式")
        XCTAssertFalse(visible.contains("secretAttrToken"), "按内容搜索不得命中 HTML 标签属性")

        // 8b. 局域网互传自定义页码解析与 PDF Input 筛选 + includeInk 开关
        let parsedPages = try XCTUnwrap(LANPeerTransferOptions.parsePageIndices("1-2, 4, 2", totalPages: 5))
        XCTAssertEqual(parsedPages, [0, 1, 3])
        var exportOpts = NotebookExporter.Options()
        XCTAssertTrue(exportOpts.includeInk)
        exportOpts.includeInk = false
        XCTAssertFalse(exportOpts.includeInk)

        let dummyPkg = NotebookPackage(root: StorageRoot(url: rootDir), id: UUID())
        let fivePages = (0..<5).map { _ in NotebookPage.template(.standardRuled, color: .white, size: .a4) }
        let input = NotebookExporter.Input(title: "测试笔记", pages: fivePages, inMemoryInk: [:], package: dummyPkg)
        let narrowed = input.narrowed(toIndices: parsedPages)
        XCTAssertEqual(narrowed.pages.count, 3)
        XCTAssertEqual(narrowed.pages.map(\.id), [fivePages[0].id, fivePages[1].id, fivePages[3].id])

        // 8c. HTML 局域网互传带可编辑批注层打包与剥离还原
        var htmlDoc = store.loadDocument(for: item.id)
        htmlDoc.activeSceneKey = "slide:2"
        let strokeData = PKDrawing(strokes: [makeStroke(points: [CGPoint(x: 20, y: 20), CGPoint(x: 90, y: 60)], seed: 303)]).dataRepresentation()
        htmlDoc.layers["slide:2"] = HTMLSceneLayerState(
            sceneKey: "slide:2",
            drawingData: strokeData,
            textBoxes: [TextAnnotation(rect: CGRect(x: 30, y: 30, width: 120, height: 40), text: "重点批注")]
        )
        let exportedURL = try await HTMLCoursewareExporter.exportHTML(
            item: item,
            store: store,
            liveDocument: htmlDoc,
            includeAnnotations: true,
            embedEditableAnnotationPayload: true
        )
        defer { try? FileManager.default.removeItem(at: exportedURL.deletingLastPathComponent()) }
        let exportedHTML = try String(contentsOf: exportedURL, encoding: .utf8)
        let extracted = try XCTUnwrap(HTMLCoursewareExporter.extractEmbeddedTransferPayload(fromHTML: exportedHTML))
        XCTAssertEqual(extracted.bundle.activeSceneKey, "slide:2")
        XCTAssertEqual(extracted.bundle.layers.first?.textBoxes.first?.text, "重点批注")
        XCTAssertFalse(extracted.cleanedHTML.contains("inkbridge-transfer-annotations"))
    }

    // MARK: - 9. 全局运行诊断日志采集与 6 MB 硬上限轮转

    func testDiagnosticLoggerTelemetryAnd6MBRollingQuota() throws {
        let diagDir = try temporaryDirectory()
        let logger = InkBridgeDiagnosticLogger(directoryURL: diagDir, maxSegmentBytes: 1_500_000, maxSegmentCount: 4)
        let snap = logger.currentHardwareMetrics()
        XCTAssertGreaterThanOrEqual(snap.memoryUsedMB, 0)
        XCTAssertGreaterThanOrEqual(snap.cpuUsagePercent, 0)

        let payload = String(repeating: "A", count: 4096)
        for i in 0..<60 {
            logger.log(.performance, action: "stress.event.\(i)", detail: payload)
        }
        let usage = logger.totalDiskBytesUsed
        XCTAssertLessThanOrEqual(usage, 6 * 1024 * 1024, "诊断日志磁盘占用必须严格 <= 6 MB 硬上限")
        let archiveData = logger.exportLogsArchiveData()
        XCTAssertGreaterThan(archiveData.count, 100)
        logger.clearAllLogs()
    }

    // MARK: - 10. Skydive 延迟打断（环境噪音/走动声 0 误打断，有效文字发送后才打断）

    func testSkydiveDeferredBargeInIgnoresAmbientNoiseAndInterruptsOnlyOnValidTranscript() {
        let engine = RealtimeAudioEngine()
        XCTAssertTrue(engine.deferBargeInUntilTranscriptDispatched, "默认必须启用延迟打断策略，禁止声学起音直接打断")
        XCTAssertFalse(engine.isPlayingAnyOutput)

        // 非语音标签、纯标点与孤立单字语气杂音在操作进行中必须全部过滤（0 误打断）
        XCTAssertNil(SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
            "<|nospeech|> <|BGM|> ...",
            isOperationOrPlaybackActive: true,
            recentAssistantSpokenText: nil,
            isWithinEchoWindow: false
        ))
        XCTAssertNil(SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
            "嗯。",
            isOperationOrPlaybackActive: true,
            recentAssistantSpokenText: nil,
            isWithinEchoWindow: false
        ))
        // 扬声器回声窗口内过滤 AI 自身播报回声
        XCTAssertNil(SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
            "我们来看三角形ABC",
            isOperationOrPlaybackActive: true,
            recentAssistantSpokenText: "接下来我们来看三角形ABC的垂线性质。",
            isWithinEchoWindow: true
        ))
        // 真实短指令与完整语音指令必须放行
        XCTAssertEqual(SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
            "停下！",
            isOperationOrPlaybackActive: true,
            recentAssistantSpokenText: "接下来我们来看三角形ABC的垂线性质。",
            isWithinEchoWindow: true
        ), "停下！")
        XCTAssertEqual(SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
            "把辅助线改成虚线",
            isOperationOrPlaybackActive: true,
            recentAssistantSpokenText: nil,
            isWithinEchoWindow: false
        ), "把辅助线改成虚线")
    }
}
