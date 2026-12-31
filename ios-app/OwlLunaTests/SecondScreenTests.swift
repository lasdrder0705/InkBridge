import XCTest
import SwiftUI
import UIKit
import WebKit
import PencilKit
import InkBridgeKit
@testable import OwlLuna

/// Where the page is put on a second screen while presenting.
final class SecondScreenTests: XCTestCase {
    private let letter = CGSize(width: 612, height: 792)
    private let screen = CGSize(width: 1920, height: 1080)
    private let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: SettingsKey.pageFlow)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: SettingsKey.pageFlow)
        super.tearDown()
    }

    @MainActor
    private func primaryScene() throws -> UIWindowScene {
        try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    @MainActor
    private func installMockExternalDisplay(size: CGSize = CGSize(width: 1920, height: 1080)) throws -> ExternalDisplay {
        let scene = try primaryScene()
        let display = ExternalDisplay.shared
        let previousAlignment = display.alignmentMode
        addTeardownBlock { @MainActor in
            display.uninstallTestExternalDisplay()
            display.alignmentMode = previousAlignment
        }
        display.installTestExternalDisplay(size: size, scale: 1.0) {
            let win = UIWindow(windowScene: scene)
            win.frame = CGRect(origin: .zero, size: size)
            return win
        }
        return display
    }

    @MainActor
    private func findSubview(in root: UIView, matching predicate: (UIView) -> Bool) -> UIView? {
        if predicate(root) { return root }
        for child in root.subviews {
            if let found = findSubview(in: child, matching: predicate) { return found }
        }
        return nil
    }

    @MainActor
    private func hasAccessibilityElement(in root: UIView, matching predicate: (NSObject) -> Bool) -> Bool {
        if predicate(root) { return true }
        if let elements = root.accessibilityElements as? [NSObject] {
            for element in elements {
                if predicate(element) { return true }
                if let subview = element as? UIView, hasAccessibilityElement(in: subview, matching: predicate) {
                    return true
                }
            }
        }
        for child in root.subviews {
            if hasAccessibilityElement(in: child, matching: predicate) { return true }
        }
        return false
    }

    @MainActor
    func testExternalSceneUsesDedicatedDelegateAndRegistersOnNewSystems() throws {
        let configuration = ExternalDisplaySceneDelegate.configuration()
        XCTAssertEqual(configuration.role, .windowExternalDisplayNonInteractive)
        XCTAssertTrue(configuration.sceneClass === UIWindowScene.self)
        XCTAssertTrue(configuration.delegateClass === ExternalDisplaySceneDelegate.self)
        let source = UIViewController()
        source.loadViewIfNeeded()
        let token = ExternalDisplaySceneDelegate.register(on: source) {}
        #if compiler(>=6.4) && !targetEnvironment(macCatalyst)
        if #available(iOS 27.0, *) {
            let registration = try XCTUnwrap(token as? UISceneAccessoryRegistration)
            XCTAssertTrue(registration.isEnabled)
            source.unregisterSceneAccessory(registration)
            return
        }
        #endif
        XCTAssertNil(token)
    }

    @MainActor
    func testAudienceWindowFillsActualDisplayAndRelayoutDoesNotStretchLastSlide() throws {
        let stage = PresentationStageController()
        stage.view.frame = CGRect(origin: .zero, size: screen)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }
        stage.showHTMLSnapshot(image, pageSize: image.size, viewport: whole, alignmentMode: .fitToProjectorAspect)
        let page = try XCTUnwrap(stage.view.subviews.first as? UIImageView)
        XCTAssertEqual(page.frame, stage.view.bounds)
        XCTAssertTrue(stage.prefersStatusBarHidden)
        XCTAssertTrue(stage.view.subviews.allSatisfy { $0 === page || $0 === stage.projectedInk || $0 is LaserTrailView })
        XCTAssertTrue(stage.projectedInk.isHidden)
        XCTAssertTrue(stage.projectedInk.subviews.isEmpty)
        XCTAssertFalse(stage.projectedInk.isUserInteractionEnabled)
        XCTAssertTrue(stage.projectedInk.accessibilityElementsHidden)
        stage.view.frame = CGRect(x: 0, y: 0, width: 1440, height: 1080)
        stage.view.setNeedsLayout()
        stage.view.layoutIfNeeded()
        XCTAssertEqual(stage.projectedInk.frame, stage.view.bounds)
        XCTAssertEqual(page.frame.height, 810, accuracy: 0.01)
        stage.showHTMLSnapshot(image, pageSize: CGSize(width: 144, height: 108), viewport: whole, alignmentMode: .fitToProjectorAspect)
        XCTAssertEqual(page.frame, stage.view.bounds)
    }

    func testPaperGuideRetainsMarginsAndLaserPositionAtPageEdges() {
        let paper = CGRect(origin: CGPoint(x: 16, y: 80), size: letter)
        let guide = CGRect(x: -14, y: 53, width: 672, height: 378)
        let viewport = PresentationStage.paperViewport(guide: guide, page: paper)
        XCTAssertLessThan(viewport.minX, 0)
        XCTAssertGreaterThan(viewport.maxX, 1)
        let frame = PresentationStage.pageFrame(pageSize: letter, viewport: viewport, in: screen)
        let scale = screen.width / guide.width
        XCTAssertEqual(frame.minX, (paper.minX - guide.minX) * scale, accuracy: 0.01)
        XCTAssertEqual(frame.minY, (paper.minY - guide.minY) * scale, accuracy: 0.01)
        XCTAssertEqual(frame.maxX, (paper.maxX - guide.minX) * scale, accuracy: 0.01)
        XCTAssertEqual(frame.minY + frame.height * viewport.midY, screen.height / 2, accuracy: 0.01)
    }

    func testAWholePageIsCentredAndFillsTheHeight() {
        let frame = PresentationStage.pageFrame(pageSize: letter, viewport: whole, in: screen)
        XCTAssertEqual(frame.height, 1080, accuracy: 0.01)
        XCTAssertEqual(frame.midX, 960, accuracy: 0.01)
        XCTAssertEqual(frame.width / frame.height, 612.0 / 792, accuracy: 0.0001)

        let slide = PresentationStage.pageFrame(pageSize: CGSize(width: 960, height: 540), viewport: whole, in: screen)
        XCTAssertEqual(slide, CGRect(x: 0, y: 0, width: 1920, height: 1080), "a widescreen page fills a widescreen display")
    }

    func testTheZoomedPartFillsTheScreen() {
        let quarter = CGRect(x: 0.5, y: 0.25, width: 0.5, height: 0.25)
        let frame = PresentationStage.pageFrame(pageSize: letter, viewport: quarter, in: screen)
        let shown = CGRect(x: frame.minX + quarter.minX * frame.width, y: frame.minY + quarter.minY * frame.height,
                           width: quarter.width * frame.width, height: quarter.height * frame.height)
        XCTAssertEqual(shown.midX, 960, accuracy: 0.01, "what the iPad is looking at sits in the middle")
        XCTAssertEqual(shown.midY, 540, accuracy: 0.01)
        XCTAssertEqual(shown.height, 1080, accuracy: 0.01, "and is as large as fits")
        XCTAssertLessThanOrEqual(shown.width, 1920)
        XCTAssertEqual(PresentationStage.pageFrame(pageSize: letter, viewport: .zero, in: screen),
                       PresentationStage.pageFrame(pageSize: letter, viewport: whole, in: screen), "nothing sensible to zoom to shows the whole page")
        XCTAssertEqual(PresentationStage.pageFrame(pageSize: .zero, viewport: whole, in: screen), .zero)
    }

    func testThePageIsRenderedSharpEnoughToZoomWithoutRunningAway() {
        let width = PresentationStage.renderWidth(pageSize: letter, pixels: screen)
        XCTAssertEqual(width, (612 * 1080 / 792 * 2).rounded(), "twice what fits on a 1080p screen")
        let huge = PresentationStage.renderWidth(pageSize: letter, pixels: CGSize(width: 7680, height: 4320))
        XCTAssertLessThanOrEqual(huge * huge * 792 / 612, 12_000_001, "an 8K screen doesn't ask for more than twelve megapixels")
    }

    // MARK: - 1. 主页/书架隐私待机壁纸与外屏窗口保活防镜像测试

    @MainActor
    func testExternalDisplayShowsStandbyWallpaperOnHomeSwitchesToNoteAndReturnsWithoutHidingWindow() throws {
        final class MockPresenter: ExternalDisplayOwner {
            func didYieldExternalDisplay() {}
        }

        let display = try installMockExternalDisplay(size: screen)
        let presenter = MockPresenter()

        // 1) 主页/书架态（尚无任何打开笔记）：外屏窗口必须立刻活跃显示待机壁纸，绝不置 hidden 触发 iPadOS 镜像书架
        let initialWindow = try XCTUnwrap(display.activeWindowForTesting)
        let stage = try XCTUnwrap(display.activeStageForTesting)
        XCTAssertTrue(display.isConnected)
        XCTAssertFalse(display.isShowing, "主页待机态并非笔记演示态")
        XCTAssertTrue(display.isShowingStandbyWallpaper)
        XCTAssertFalse(initialWindow.isHidden, "主页态外屏 UIWindow 必须保持可见以阻断 iPadOS 镜像书架")
        XCTAssertTrue(stage.isShowingStandbyWallpaper)
        let wallpaperView = try XCTUnwrap(
            findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.standbyWallpaper" }
        )
        XCTAssertFalse(wallpaperView.isHidden)
        XCTAssertEqual(wallpaperView.frame.size, screen)

        // 验证壁纸确实能正常绘制（无空画布/崩溃）
        let renderedWallpaper = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).image { ctx in
            let preview = ExternalDisplayStandbyWallpaperView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
            preview.layer.render(in: ctx.cgContext)
        }
        XCTAssertEqual(renderedWallpaper.size, CGSize(width: 320, height: 180))

        // 2) 打开笔记页面：原位无缝切为笔记内容，复用同一外屏窗口不闪烁
        let noteImage = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }
        display.begin(for: presenter)
        display.show(noteImage, pageSize: letter, by: presenter)
        XCTAssertTrue(display.activeWindowForTesting === initialWindow, "进入笔记应复用同一外屏窗口，零重建闪烁")
        XCTAssertFalse(initialWindow.isHidden)
        XCTAssertTrue(display.isShowing)
        XCTAssertFalse(display.isShowingStandbyWallpaper)
        XCTAssertFalse(stage.isShowingStandbyWallpaper)
        XCTAssertNil(findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.standbyWallpaper" })
        let pageImageView = try XCTUnwrap(findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.page" } as? UIImageView)
        XCTAssertNotNil(pageImageView.image)
        XCTAssertFalse(pageImageView.isHidden)

        // 3) 从笔记返回主页/书架：绝不可将外屏窗口置为 isHidden = true 或销毁，必须保持活跃并切回隐私壁纸！
        display.end(for: presenter)
        XCTAssertTrue(display.activeWindowForTesting === initialWindow, "返回主页时外屏窗口必须保持存活防回退镜像")
        XCTAssertFalse(initialWindow.isHidden, "关键防泄漏：返回主页绝不可隐藏外屏 UIWindow")
        XCTAssertFalse(display.isShowing)
        XCTAssertTrue(display.isShowingStandbyWallpaper)
        XCTAssertTrue(stage.isShowingStandbyWallpaper)
        XCTAssertNil(pageImageView.image, "返回主页后必须清空上一份笔记页面位图")
        XCTAssertNotNil(findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.standbyWallpaper" })

        // 4) 真正拔掉外接显示器：彻底关闭并释放窗口
        display.uninstallTestExternalDisplay()
        XCTAssertNil(display.activeWindowForTesting)
        XCTAssertFalse(display.isConnected)
        XCTAssertFalse(display.isShowing)
        XCTAssertFalse(display.isShowingStandbyWallpaper)
    }

    // MARK: - 2. 投屏状态下 iPad 操作端 Skydive（实时语音）入口可见可用、外屏纯净无浮窗

    @MainActor
    func testSkydiveLiveVoiceEntryRemainsVisibleWhilePresentingAndNeverAppearsOnExternalStage() async throws {
        // 策略层静态契约：纸张/PDF 与 HTML 课件在投屏态均保留 Skydive 入口
        XCTAssertTrue(ClassicPaperEditorView.shouldShowLiveVoicePill(isCovered: false, isReadOnly: false, isProjecting: false))
        XCTAssertTrue(ClassicPaperEditorView.shouldShowLiveVoicePill(isCovered: false, isReadOnly: false, isProjecting: true))
        XCTAssertFalse(ClassicPaperEditorView.shouldShowLiveVoicePill(isCovered: true, isReadOnly: false, isProjecting: true))
        XCTAssertFalse(ClassicPaperEditorView.shouldShowLiveVoicePill(isCovered: false, isReadOnly: true, isProjecting: true))
        XCTAssertTrue(HTMLCoursewareEditorView.shouldShowLiveVoicePill(isProjecting: false))
        XCTAssertTrue(HTMLCoursewareEditorView.shouldShowLiveVoicePill(isProjecting: true))

        // 真实视图挂载验证：纸张/PDF 编辑器在已连接外屏且正在独立投屏期间，iPad 端仍渲染实时语音入口，外屏纯净不含该控件
        let display = try installMockExternalDisplay(size: screen)
        display.alignmentMode = .fitToProjectorAspect
        let scene = try primaryScene()
        let root = temporaryRoot(self)
        let manifest = NotebookManifest(
            title: "投屏测验",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
            pages: [.template(.blank, color: .white, size: .letter)]
        )
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        let session = EditorSession(document: document)

        let editorView = ClassicPaperEditorView(session: session, isCovered: false, close: {})
            .appModels(AppModel.shared)
        let host = UIHostingController(rootView: editorView)
        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        ipadWindow.rootViewController = host
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            session.canvas?.setExternalProjectionActive(false)
            ipadWindow.isHidden = true
        }
        host.view.layoutIfNeeded()

        for _ in 0..<80 where session.canvas == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        let canvas = try XCTUnwrap(session.canvas)
        canvas.setExternalProjectionActive(true)
        try await Task.sleep(for: .milliseconds(120))
        host.view.layoutIfNeeded()

        XCTAssertTrue(session.ownsExternalProjection)
        XCTAssertTrue(display.isShowing)

        let paperProbe = try XCTUnwrap(
            findSubview(in: host.view) { $0 is LiveVoiceEntryProbeView } as? LiveVoiceEntryProbeView,
            "投屏状态下 iPad 主操作端必须可见并挂载 Skydive（实时语音）入口"
        )
        XCTAssertFalse(paperProbe.isHidden)
        XCTAssertGreaterThan(paperProbe.bounds.width, 40, "Skydive 入口必须具有真实可点触宽度")
        XCTAssertGreaterThan(paperProbe.bounds.height, 24, "Skydive 入口必须具有真实可点触高度")
        let paperPillFrame = paperProbe.convert(paperProbe.bounds, to: ipadWindow)
        XCTAssertTrue(ipadWindow.bounds.intersects(paperPillFrame), "Skydive 入口必须位于 iPad 可视屏内")
        XCTAssertLessThan(paperPillFrame.minX, 80, "Skydive 入口应保持在左下角惯用操作区")
        XCTAssertGreaterThan(paperPillFrame.maxY, ipadWindow.bounds.height - 90, "Skydive 入口应保持在底部操作区")
        let paperLiveVoice = try XCTUnwrap(paperProbe.controller, "Skydive 入口必须绑定至有效的 LiveVoiceSessionController")
        let initialSubtitles = paperLiveVoice.showSubtitles
        paperLiveVoice.toggleSubtitles()
        XCTAssertNotEqual(paperLiveVoice.showSubtitles, initialSubtitles, "投屏状态下 Skydive 入口控制器必须可正常交互触发")
        paperLiveVoice.toggleSubtitles()
        XCTAssertEqual(paperLiveVoice.showSubtitles, initialSubtitles)

        // 验证外接观众屏绝对纯净：不包含实时语音悬浮微囊或任何控制入口
        let stageView = try XCTUnwrap(display.activeStageForTesting?.view)
        XCTAssertNil(
            findSubview(in: stageView) { $0 is LiveVoiceEntryProbeView },
            "外接投影观众屏严禁渲染 Skydive 悬浮控制胶囊"
        )
        let leakedOnExternal = hasAccessibilityElement(in: stageView) { element in
            let id = (element as? UIAccessibilityIdentification)?.accessibilityIdentifier
            let label = element.accessibilityLabel
            return id == "editor.liveVoice.pill" || id == "editor.liveVoice.pill.probe" || label == "开启实时语音看屏协同"
        }
        XCTAssertFalse(leakedOnExternal, "外接投影观众屏严禁包含 Skydive 控件可访问元素")

        // 同步验证 HTML 课件编辑器在投屏状态下同样在 iPad 端保留 Skydive 入口且外屏纯净
        canvas.setExternalProjectionActive(false)
        let htmlStore = CoursewareStore(rootURL: temporaryRoot(self).url)
        guard case .htmlCourseware(let htmlItem) = try await htmlStore.importData(
            Data("<!doctype html><title>LiveVoiceCast</title><body style='height:2400px'>Hello</body>".utf8),
            filename: "cast.html"
        ) else {
            return XCTFail("导入测试 HTML 课件失败")
        }
        let htmlHost = UIHostingController(
            rootView: HTMLCoursewareEditorView(
                item: htmlItem,
                coursewareStore: htmlStore,
                externalDisplay: display,
                onClose: {}
            ).appModels(AppModel.shared)
        )
        let htmlWindow = UIWindow(windowScene: scene)
        htmlWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        htmlWindow.rootViewController = htmlHost
        htmlWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in htmlWindow.isHidden = true }
        htmlHost.view.layoutIfNeeded()
        for _ in 0..<80 where !display.isShowing {
            try await Task.sleep(for: .milliseconds(30))
        }
        htmlHost.view.layoutIfNeeded()
        XCTAssertTrue(display.isShowing)
        let htmlProbe = try XCTUnwrap(
            findSubview(in: htmlHost.view) { $0 is LiveVoiceEntryProbeView } as? LiveVoiceEntryProbeView,
            "HTML 课件投屏状态下 iPad 操作端同样必须可见并挂载 Skydive 入口"
        )
        XCTAssertFalse(htmlProbe.isHidden)
        XCTAssertGreaterThan(htmlProbe.bounds.width, 40)
        XCTAssertGreaterThan(htmlProbe.bounds.height, 24)
        let htmlPillFrame = htmlProbe.convert(htmlProbe.bounds, to: htmlWindow)
        XCTAssertTrue(htmlWindow.bounds.intersects(htmlPillFrame))
        let htmlLiveVoice = try XCTUnwrap(htmlProbe.controller)
        let initialHTMLSubtitles = htmlLiveVoice.showSubtitles
        htmlLiveVoice.toggleSubtitles()
        XCTAssertNotEqual(htmlLiveVoice.showSubtitles, initialHTMLSubtitles, "HTML 课件投屏态 Skydive 入口必须可交互触发")
        htmlLiveVoice.toggleSubtitles()
        XCTAssertEqual(htmlLiveVoice.showSubtitles, initialHTMLSubtitles)
        XCTAssertNil(
            findSubview(in: stageView) { $0 is LiveVoiceEntryProbeView },
            "HTML 课件外接观众屏严禁渲染 Skydive 控制浮窗"
        )
        let leakedFromHTML = hasAccessibilityElement(in: stageView) { element in
            let id = (element as? UIAccessibilityIdentification)?.accessibilityIdentifier
            let label = element.accessibilityLabel
            return id == "editor.liveVoice.pill" || id == "editor.liveVoice.pill.probe" || label == "开启实时语音看屏协同"
        }
        XCTAssertFalse(leakedFromHTML, "HTML 课件外接观众屏严禁渲染 Skydive 控制浮窗")
    }

    // MARK: - 3. 投屏实时跟滑测试（纸张/PDF 多页滚动 + 全页/贴合双模式 + HTML 课件实时视口跟滑）

    @MainActor
    func testPaperMultiPageScrollUpdatesExternalStageSynchronouslyDuringDragBeforeStop() async throws {
        let display = try installMockExternalDisplay(size: screen)
        let scene = try primaryScene()
        let root = temporaryRoot(self)
        let manifest = NotebookManifest(
            title: "多页滚动投屏测试",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
            pages: [
                .template(.blank, color: .white, size: .letter),
                .template(.blank, color: .white, size: .letter),
                .template(.blank, color: .white, size: .letter),
                .template(.blank, color: .white, size: .letter)
            ]
        )
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        let session = EditorSession(document: document)
        let controller = PageStackController(session: session)
        session.canvas = controller

        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 576)
        ipadWindow.rootViewController = controller
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            controller.setExternalProjectionActive(false)
            ipadWindow.isHidden = true
        }
        controller.view.layoutIfNeeded()
        for _ in 0..<80 where controller.canvas(forPage: 0)?.isLoaded != true {
            try await Task.sleep(for: .milliseconds(25))
        }

        let scrollView = controller.pageScrollViewForTesting
        let page0ID = document.pages[0].id
        let page1ID = document.pages[1].id

        for mode in [ProjectionAlignmentMode.fitToProjectorAspect, ProjectionAlignmentMode.fullPage] {
            display.alignmentMode = mode
            scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: 0)
            controller.setExternalProjectionActive(true)
            controller.scrollViewDidScroll(scrollView)

            let stage = try XCTUnwrap(display.activeStageForTesting)
            let startViewportY = stage.stackViewport.minY
            let startPage0Y = try XCTUnwrap(stage.stackTileFramesForTesting[page0ID]).minY

            // 模拟手指持续上滑但尚未松手（仅触发 scrollViewDidScroll，绝不调用 scrollViewDidEndDragging / Decelerating）
            var previousViewportY = startViewportY
            var previousPage0Y = startPage0Y
            for offsetY in [120, 260, 440, 680] as [CGFloat] {
                scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: offsetY)
                controller.scrollViewDidScroll(scrollView)

                let currentViewportY = stage.stackViewport.minY
                XCTAssertGreaterThan(
                    currentViewportY,
                    previousViewportY + 10,
                    "模式 \(mode)：手指拖动未停止时（offsetY=\(offsetY)），外屏视口必须即刻随 scrollViewDidScroll 同步下移"
                )
                if let tile0 = stage.stackTileFramesForTesting[page0ID] {
                    XCTAssertLessThan(
                        tile0.minY,
                        previousPage0Y - 10,
                        "模式 \(mode)：手指拖动未停止时，外屏第 1 页渲染坐标必须同步上移而非静止等手停"
                    )
                    previousPage0Y = tile0.minY
                }
                previousViewportY = currentViewportY
            }

            // 滚到第 1 页与第 2 页交界处时，两页瓦片应同时出现在外屏并共同顺滑移动，无单页跳变断层
            let boundaryY = max(0, scrollView.contentSize.height * 0.22)
            scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: boundaryY)
            controller.scrollViewDidScroll(scrollView)
            let framesAtBoundary = stage.stackTileFramesForTesting
            XCTAssertNotNil(framesAtBoundary[page0ID], "跨页边界拖动中第 1 页应仍在画面中平滑滑出")
            XCTAssertNotNil(framesAtBoundary[page1ID], "跨页边界拖动中第 2 页应已同步滑入而非等翻页后跳出")

            // 验证 Skydive 实时落墨（通过 document.updateInk 替换笔迹）在投屏期间也会即刻同步刷新外屏页面位图
            let skydiveStroke = dot(at: CGPoint(x: 180, y: 240))
            _ = document.undoManager.withInkUndoStep {
                document.updateInk([page0ID: PKDrawing(strokes: [skydiveStroke])], actionName: "AI 书写")
            }
            scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: 0)
            controller.scrollViewDidScroll(scrollView)
            for _ in 0..<80 {
                let stackTiles = stage.view.subviews
                    .first(where: { $0.accessibilityIdentifier == "presentation.stage.stack" })?
                    .subviews.compactMap { $0 as? UIImageView } ?? []
                if stackTiles.contains(where: { $0.image != nil }) { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let renderedStackTiles = stage.view.subviews
                .first(where: { $0.accessibilityIdentifier == "presentation.stage.stack" })?
                .subviews.compactMap { $0 as? UIImageView } ?? []
            XCTAssertTrue(renderedStackTiles.contains(where: { $0.image != nil }), "投屏期间 Skydive 落墨必须正常同步渲染到外屏画面")

            controller.setExternalProjectionActive(false)
        }
    }

    @MainActor
    func testHTMLCoursewareLiveViewportAndScrollFollowImmediatelyWithoutWaitingForStop() async throws {
        // 1) 纯数学单测：验证 HTML 实时平移与双指缩放的 0ms 视口映射公式
        let crop = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let snapTransform = CGAffineTransform.identity
        let scrolledTransform = CGAffineTransform(translationX: 0, y: -125)
        let scrolledViewport = HTMLCoursewareViewController.liveHTMLViewport(
            fromSnapshotTransform: snapTransform,
            snapshotCropRect: crop,
            toCurrentTransform: scrolledTransform,
            currentCropRect: crop
        )
        XCTAssertEqual(scrolledViewport.minX, 0, accuracy: 0.001)
        XCTAssertEqual(scrolledViewport.minY, 0.25, accuracy: 0.001, "向下滚动 125/500 应即刻映射为 viewport.minY = 0.25")
        XCTAssertEqual(scrolledViewport.width, 1, accuracy: 0.001)
        XCTAssertEqual(scrolledViewport.height, 1, accuracy: 0.001)

        let zoomedTransform = CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: -500, ty: -250)
        let zoomedViewport = HTMLCoursewareViewController.liveHTMLViewport(
            fromSnapshotTransform: snapTransform,
            snapshotCropRect: crop,
            toCurrentTransform: zoomedTransform,
            currentCropRect: crop
        )
        XCTAssertEqual(zoomedViewport, CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), "2x 居中放大应即时缩窄外屏视口")

        // 2) 真实 WKWebView + ExternalDisplay 集成验证：滚动刚发生（未等待 settle）外屏立即同步移动
        let (_, webView, stage, _) = try await mountProjectedHTML()
        let initialPageFrameY = stage.pageFrameForTesting.minY

        // 立刻滚动 180pt：不等待 settle 或异步截图结束，同步 KVO 回调就必须立刻把外屏视口与画面上移！
        webView.scrollView.setContentOffset(CGPoint(x: 0, y: 180), animated: false)
        XCTAssertGreaterThan(stage.viewport.minY, 0.1, "HTML 滚动发生瞬间外屏 viewport.minY 必须即刻随动")
        XCTAssertLessThan(stage.pageFrameForTesting.minY, initialPageFrameY - 100, "HTML 滚动发生瞬间外屏 pageView.frame 必须同步上移")

        // 即使持续连续滚动多个增量，也不得因偏移变化而卡死
        webView.scrollView.setContentOffset(CGPoint(x: 0, y: 360), animated: false)
        XCTAssertGreaterThan(stage.viewport.minY, 0.3, "连续滚动时外屏视口必须持续跟滑递增")
    }

    @MainActor
    private func mountProjectedHTML() async throws -> (HTMLCoursewareViewController, WKWebView, PresentationStageController, UIImageView) {
        let display = try installMockExternalDisplay(size: screen)
        display.alignmentMode = .fitToProjectorAspect
        let scene = try primaryScene()
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0;background:#fff} .block{height:2400px;background:linear-gradient(#eef,#fee)}</style>
        </head><body><div class="block">Tall HTML Courseware</div></body></html>
        """
        guard case .htmlCourseware(let item) = try await store.importData(Data(html.utf8), filename: "tall.html") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let suite = UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 960, height: 540)
        ipadWindow.rootViewController = host
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            host.handleDocumentClosed()
            ipadWindow.isHidden = true
        }
        host.view.layoutIfNeeded()
        let webView = try XCTUnwrap(findSubview(in: host.view) { $0 is WKWebView } as? WKWebView)
        for _ in 0..<120 where workspace.isWebLoading || webView.scrollView.contentSize.height < 1000 {
            try await Task.sleep(for: .milliseconds(30))
        }

        host.startExternalPresentation()
        let stage = try XCTUnwrap(display.activeStageForTesting)
        // 等待首帧 HTML 快照落地，建立锚点
        let pageImageView = try XCTUnwrap(findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.page" } as? UIImageView)
        for _ in 0..<120 where pageImageView.image == nil {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNotNil(pageImageView.image, "外屏应先渲染首帧 HTML 课件画面")
        return (host, webView, stage, pageImageView)
    }

    @MainActor
    func testHTMLWritingMovesWithoutSnapshotsAndHandsOffByRevision() async throws {
        let (host, _, stage, background) = try await mountProjectedHTML()
        let overlay = try XCTUnwrap(findSubview(in: host.view) { $0 is NotabilityOverlayView } as? NotabilityOverlayView)
        let ink = stage.projectedInk
        overlay.inkStabilization = 0
        let original = background.image
        let started = CACurrentMediaTime()
        var step = 0
        func write(_ phase: PencilStrokePhase, _ x: CGFloat, _ y: CGFloat) {
            step += 1
            let p = PencilSamplePoint(location: CGPoint(x: x, y: y), timestamp: started + Double(step)/120,
                                      normalizedForce: 0.7, rawForce: 1.4, maximumPossibleForce: 2, altitudeAngle: .pi/2,
                                      azimuthAngle: 0, azimuthUnitVector: .zero, rollAngle: 0, isPredicted: false)
            overlay.handlePencilEvent(.init(phase: phase, coalescedSamples: [p], predictedSamples: [], primarySample: p))
        }
        func alpha(_ x: CGFloat, _ y: CGFloat) throws -> UInt8 {
            if ink.isHidden { return 0 }
            ink.layer.displayIfNeeded()
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.translateBy(x: -x * ink.bounds.width / overlay.bounds.width, y: -y * ink.bounds.height / overlay.bounds.height)
            ink.layer.render(in: ctx)
            return try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)[3]
        }

        // 全程不让出主线程，WebKit 无法在中途返回截图。新采样必须单独推动外屏笔迹。
        let before = ink.revision
        for (row, kind) in [ToolBrushKind.fountainPen, .pencil, .highlighter].enumerated() {
            let y = CGFloat(row+1) * 100
            overlay.activeTool = kind == .highlighter ? .highlighter : .pen
            overlay.brush = CanvasBrushConfiguration(brushKind: kind, lineWidth: 12)
            write(.began, 100, y)
            for x in stride(from: CGFloat(110), through: 300, by: 10) {
                write(.moved, x, y)
                if x == 180 {
                    XCTAssertGreaterThan(try alpha(130, y), 0)
                    XCTAssertEqual(try alpha(240, y), 0)
                }
            }
            let moving = try alpha(240, y)
            XCTAssertGreaterThan(moving, 0)
            write(.ended, 300, y)
            XCTAssertEqual(try alpha(240, y), moving, accuracy: 3, "抬笔时不应闪空或叠色")
        }
        XCTAssertTrue(background.image === original)
        XCTAssertEqual(ink.revision, before + 3)

        // 模拟只带第一笔的迟到帧，后两笔和新的一笔均需留在外屏。
        // 长轴平行于行笔方向，仅两个间距大的样本也应连成完整的荧光笔带。
        write(.began, 100, 400)
        write(.moved, 200, 400)
        XCTAssertGreaterThan(try alpha(130, 400), 0)
        ink.didPresent(pageID: nil, through: before + 1)
        XCTAssertEqual(try alpha(130, 100), 0)
        for y in [200, 300, 400] as [CGFloat] { XCTAssertGreaterThan(try alpha(130, y), 0, "y=\(y)") }
        write(.cancelled, 200, 400)
        XCTAssertEqual(try alpha(130, 400), 0)
        write(.began, 100, 440)
        write(.moved, 200, 440)
        overlay.activeTool = .lasso
        XCTAssertFalse(overlay.isUserActivelyWriting)
        XCTAssertEqual(ink.revision, before + 4)
        XCTAssertGreaterThan(try alpha(130, 440), 0)
        write(.began, 100, 400)
        write(.moved, 200, 400)
        XCTAssertEqual(try alpha(130, 400), 0)
        write(.cancelled, 200, 400)
        for _ in 0..<100 {
            if try alpha(130, 300) == 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(background.image === original)
        XCTAssertEqual(try alpha(130, 440), 0)
        XCTAssertEqual(try alpha(130, 300), 0, "实际底图显示后不再重复绘制荧光笔")
        host.stopExternalPresentation()
        XCTAssertTrue(ink.isHidden)
    }

    // MARK: - 4. Verifier 边界回归单测（锁屏隐私保护、内存警告/删页缓存回收、HTML 静止→起滑防错位）

    @MainActor
    func testVerifier1_LockedCoveredNotebookNeverStealsDisplayAndLockingWhilePresentingReturnsToStandbyWallpaper() async throws {
        let display = try installMockExternalDisplay(size: screen)
        let scene = try primaryScene()
        let root = temporaryRoot(self)
        let manifest = NotebookManifest(
            title: "锁屏私密笔记",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
            pages: [.template(.blank, color: .white, size: .letter)]
        )
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        let session = EditorSession(document: document)

        // 1a) 冷启打开处于锁屏遮罩态的笔记：外屏必须保持待机壁纸，绝不能未经解锁就抢屏泄漏私密内容
        let lockedView = ClassicPaperEditorView(session: session, isCovered: true, close: {})
            .appModels(AppModel.shared)
        let host = UIHostingController(rootView: lockedView)
        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        ipadWindow.rootViewController = host
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            session.canvas?.setExternalProjectionActive(false)
            ipadWindow.isHidden = true
        }
        host.view.layoutIfNeeded()
        for _ in 0..<80 where session.canvas == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
        try await Task.sleep(for: .milliseconds(80))

        let pageStack = try XCTUnwrap(session.canvas as? PageStackController)
        XCTAssertTrue(pageStack.isCovered, "锁屏笔记的 PageStackController 必须同步收到 isCovered = true")
        XCTAssertFalse(session.ownsExternalProjection, "未解锁笔记不得开启外屏镜像")
        XCTAssertFalse(display.isShowing, "未解锁笔记绝不得抢占外屏展示笔记内容")
        XCTAssertTrue(display.isShowingStandbyWallpaper, "未解锁期间外屏必须持续显示隐私待机壁纸")
        XCTAssertFalse(try XCTUnwrap(display.activeWindowForTesting).isHidden)

        // 1b) 解锁并开启普通投屏后再次切入锁屏：外屏必须立即退回待机壁纸且窗口保持不隐藏
        pageStack.setCovered(false)
        pageStack.setExternalProjectionActive(true)
        XCTAssertTrue(display.isShowing)
        XCTAssertFalse(display.isShowingStandbyWallpaper)

        pageStack.setCovered(true)
        XCTAssertFalse(session.ownsExternalProjection)
        XCTAssertFalse(display.isShowing, "投屏中触发锁屏必须立即撤下笔记画面")
        XCTAssertTrue(display.isShowingStandbyWallpaper, "投屏中触发锁屏必须立刻切回隐私待机壁纸")
        XCTAssertFalse(try XCTUnwrap(display.activeWindowForTesting).isHidden)

        // 1c) 演示态（isPresenting == true）触发锁屏：必须同时退出 isPresenting 并切回待机壁纸
        pageStack.setCovered(false)
        session.enter(.presenting)
        XCTAssertTrue(pageStack.isPresenting)
        XCTAssertTrue(display.isShowing)

        pageStack.setCovered(true)
        XCTAssertFalse(pageStack.isPresenting, "演示态锁屏必须同步退出 isPresenting")
        XCTAssertFalse(display.isShowing, "演示态锁屏绝不可让私密内容滞留外屏")
        XCTAssertTrue(display.isShowingStandbyWallpaper)
        XCTAssertFalse(try XCTUnwrap(display.activeWindowForTesting).isHidden)
    }

    @MainActor
    func testVerifier2_MemoryWarningAndPageDeletionEvictProjectedPageCache() async throws {
        let display = try installMockExternalDisplay(size: screen)
        display.alignmentMode = .fitToProjectorAspect
        let scene = try primaryScene()
        let root = temporaryRoot(self)
        let manifest = NotebookManifest(
            title: "缓存回收测试",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
            pages: [
                .template(.blank, color: .white, size: .letter),
                .template(.blank, color: .white, size: .letter),
                .template(.blank, color: .white, size: .letter)
            ]
        )
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        let session = EditorSession(document: document)
        let controller = PageStackController(session: session)
        session.canvas = controller

        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 576)
        ipadWindow.rootViewController = controller
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            controller.setExternalProjectionActive(false)
            ipadWindow.isHidden = true
        }
        controller.view.layoutIfNeeded()
        for _ in 0..<80 where controller.canvas(forPage: 0)?.isLoaded != true {
            try await Task.sleep(for: .milliseconds(25))
        }

        let page1ID = document.pages[1].id
        controller.setExternalProjectionActive(true)
        for _ in 0..<100 where !controller.projectedPageCachedIDsForTesting.contains(page1ID) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(controller.projectedPageCachedIDsForTesting.contains(page1ID), "邻页预渲染应写入 projectedPageCache")

        // 删页后必须立即剔除被删页的缓存位图（总页数 <= 8 也不得滞留泄漏）
        document.removePages([page1ID])
        XCTAssertFalse(controller.projectedPageCachedIDsForTesting.contains(page1ID), "删除页面后必须立刻回收对应外屏缓存位图")

        // 收到系统内存警告时必须清空大位图缓存防 4K OOM
        XCTAssertGreaterThan(controller.projectedPageCacheCountForTesting, 0)
        controller.didReceiveMemoryWarning()
        XCTAssertEqual(controller.projectedPageCacheCountForTesting, 0, "didReceiveMemoryWarning 必须彻底释放外屏大位图缓存")
    }

    @MainActor
    func testVerifier3_HTMLStaticSnapshotDiscardsStaleFrameOnSuddenScrollWhileKeepingActiveScrollFrames() {
        let base = CGAffineTransform.identity
        let moved = CGAffineTransform(translationX: 0, y: -96)
        let regionA = HTMLBridgeScrollRegion(
            containerId: "id:left",
            containerRect: CGRect(x: 0, y: 0, width: 400, height: 600),
            scrollX: 0,
            scrollY: 0
        )
        let regionB = HTMLBridgeScrollRegion(
            containerId: "id:left",
            containerRect: CGRect(x: 0, y: 0, width: 400, height: 600),
            scrollX: 0,
            scrollY: 140
        )

        // 静止高清截帧（afterScreenUpdates = true）期间若突然起滑或滚动内部分栏，必须丢弃该过期帧防错位与双倍过冲
        XCTAssertTrue(HTMLCoursewareViewController.shouldDiscardStaticHTMLSnapshot(
            afterScreenUpdates: true,
            capturedTransform: base,
            currentTransform: moved,
            capturedRegions: [regionA],
            currentRegions: [regionA]
        ))
        XCTAssertTrue(HTMLCoursewareViewController.shouldDiscardStaticHTMLSnapshot(
            afterScreenUpdates: true,
            capturedTransform: base,
            currentTransform: base,
            capturedRegions: [regionA],
            currentRegions: [regionB]
        ))
        // 真正静止未动时保留该清晰定格帧
        XCTAssertFalse(HTMLCoursewareViewController.shouldDiscardStaticHTMLSnapshot(
            afterScreenUpdates: true,
            capturedTransform: base,
            currentTransform: base,
            capturedRegions: [regionA],
            currentRegions: [regionA]
        ))
        // 活跃滚动快速帧（afterScreenUpdates = false）绝不可因偏移/分栏变化而丢帧
        XCTAssertFalse(HTMLCoursewareViewController.shouldDiscardStaticHTMLSnapshot(
            afterScreenUpdates: false,
            capturedTransform: base,
            currentTransform: moved,
            capturedRegions: [regionA],
            currentRegions: [regionB]
        ))
    }
}

extension SecondScreenTests {
    @MainActor
    func testNightPaperProjectsBlackInkUnderTapeAndDropsPendingInkOnImmediatePageTurn() async throws {
        let display = try installMockExternalDisplay(size: screen)
        display.alignmentMode = .fullPage
        let oldFlow = UserDefaults.standard.object(forKey: SettingsKey.pageFlow)
        let oldNight = UserDefaults.standard.object(forKey: SettingsKey.darkPaper)
        defer {
            UserDefaults.standard.set(oldFlow, forKey: SettingsKey.pageFlow)
            UserDefaults.standard.set(oldNight, forKey: SettingsKey.darkPaper)
        }
        UserDefaults.standard.set(PageFlow.single.rawValue, forKey: SettingsKey.pageFlow)
        UserDefaults.standard.set(true, forKey: SettingsKey.darkPaper)
        var first = NotebookPage.template(.blank, color: .white, size: .letter)
        first.items = [PageItem(content: .tape(.mustard), center: CGPoint(x: first.size.width / 2, y: first.size.height / 2),
                                size: CGSize(width: 96, height: 60), rotation: 0.2)]
        let root = temporaryRoot(self)
        let manifest = NotebookManifest(title: "夜间单页投屏", defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
                                        pages: [first, .template(.blank, color: .white, size: .letter)])
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        let session = EditorSession(document: document)
        let controller = PageStackController(session: session)
        session.canvas = controller
        let window = UIWindow(windowScene: try primaryScene())
        window.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        controller.overrideUserInterfaceStyle = .dark
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { controller.setExternalProjectionActive(false); window.isHidden = true }
        controller.view.layoutIfNeeded()
        controller.fit(.page)
        controller.setExternalProjectionActive(true)
        let stage = try XCTUnwrap(display.activeStageForTesting)
        let base = try XCTUnwrap(findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.page" } as? UIImageView)
        for _ in 0..<150 where controller.canvas(forPage: 0)?.isLoaded != true || base.image == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let initial = try XCTUnwrap(base.image)
        let local = try XCTUnwrap(controller.convertPageRectToViewport(CGRect(origin: .zero, size: first.size), pageIndex: 0))
        controller.setWritingStyle(IBWritingStyleState(color: InkColor(red: 0, green: 0, blue: 0), lineWidth: 14, isPressureSensitive: false))

        // 直接采样外屏合成后的像素。持笔、抬笔和翻页之间都不让出主线程。
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        func red(_ x: CGFloat) -> UInt8 {
            let frame = stage.pageFrameForTesting
            stage.projectedInk.layer.displayIfNeeded()
            ctx.saveGState()
            ctx.translateBy(x: 0.5 - frame.minX - x * frame.width, y: 0.5 - frame.midY)
            stage.view.layer.render(in: ctx)
            ctx.restoreGState()
            return bytes[0]
        }
        func write(_ phase: PencilStrokePhase, _ i: Int) {
            let point = CGPoint(x: local.minX + local.width * (0.2 + CGFloat(i) * 0.02), y: local.midY)
            let sample = PencilSamplePoint(location: point, timestamp: 100 + Double(i) / 120, normalizedForce: 0.8,
                                           rawForce: 1.6, maximumPossibleForce: 2, altitudeAngle: .pi / 2, azimuthAngle: 0,
                                           azimuthUnitVector: .zero, rollAngle: 0, isPredicted: false)
            controller.handleUnifiedPencilEvent(.init(phase: phase, coalescedSamples: [sample], predictedSamples: [], primarySample: sample))
        }
        XCTAssertGreaterThan(red(0.32), 230)
        let tape = red(0.5)
        write(.began, 0)
        for i in 1...29 { write(.moved, i) }
        XCTAssertNotNil((findSubview(in: controller.view) { $0 is LiveStrokePreviewView } as? LiveStrokePreviewView)?.displayColorOverride)
        XCTAssertLessThan(red(0.32), 80, "教师端夜间反色不能让外屏白纸上的黑笔消失")
        XCTAssertLessThan(red(0.65), 80)
        XCTAssertEqual(red(0.5), tape, "书写中的笔迹不能覆盖胶带")
        write(.ended, 30)
        XCTAssertLessThan(red(0.32), 80, "底图到达前不能丢失刚写完的笔迹")
        XCTAssertEqual(red(0.5), tape)
        controller.scrollToPage(1, animated: false)
        XCTAssertEqual(controller.currentPage, 1)
        XCTAssertTrue(base.image === initial, "必须在底图替换前验证翻页")
        XCTAssertGreaterThan(red(0.32), 230, "上页未交接的黑笔不能串到下一页")
        XCTAssertEqual(document.loadedInk(first.id)?.strokes.count, 1)
    }

    // MARK: - 5. 回归与量化压测（主页壁纸零黑屏/退场防僵尸重入/重开自动投屏 + HTML & 纸张 N=500 性能压测）

    @MainActor
    func testHomeStandbyWallpaperNeverGoesBlackOnExitAndReopeningHTMLAutoResumesProjection() async throws {
        let display = try installMockExternalDisplay(size: CGSize(width: 2560, height: 1440))
        let scene = try primaryScene()
        let initialWindow = try XCTUnwrap(display.activeWindowForTesting)
        let stage = try XCTUnwrap(display.activeStageForTesting)

        // 1) 主页待机态：外屏直接呈现墨页壁纸
        XCTAssertTrue(display.isShowingStandbyWallpaper)
        XCTAssertFalse(display.isShowing)
        XCTAssertFalse(initialWindow.isHidden)

        // 2) 打开 HTML 课件 #1：自动投屏接管同一外屏窗口
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let html = "<!doctype html><html><body style='margin:0;height:1800px;background:#fff'>Trig Courseware</body></html>"
        guard case .htmlCourseware(let item) = try await store.importData(Data(html.utf8), filename: "trig.html") else {
            return XCTFail("导入测试 HTML 课件失败")
        }
        let suite = UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        prefs.autoEnterScreenSharingOnMirror = true

        let ws1 = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let vc1 = HTMLCoursewareViewController(controller: ws1)
        let win1 = UIWindow(windowScene: scene)
        win1.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        win1.rootViewController = vc1
        win1.makeKeyAndVisible()
        addTeardownBlock { @MainActor in win1.isHidden = true }
        vc1.view.layoutIfNeeded()
        vc1.viewWillAppear(false)
        vc1.viewDidAppear(false)

        XCTAssertTrue(display.isShowing, "打开 HTML 课件应自动进入投屏")
        XCTAssertFalse(display.isShowingStandbyWallpaper)
        XCTAssertTrue(display.activeWindowForTesting === initialWindow, "应复用同一外屏窗口")

        // 模拟用户在课件 #1 内曾手动关闭过一次投屏后又退回主页的场景，校验退回主页后自动投屏门禁恢复可用
        ws1.stopExternalPresentation()
        XCTAssertFalse(display.canStartAutomatically, "同一笔记内手动停止后应暂缓自动重启")
        vc1.viewWillDisappear(false)
        // 退场过渡期间即使外部连接通知抖动或误调 startExternalPresentation，也绝不得僵尸重入拆掉壁纸变黑屏
        NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
        vc1.startExternalPresentation()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(display.isShowing, "退场中的旧编辑器严禁僵尸重入抢屏变黑")
        XCTAssertTrue(display.isShowingStandbyWallpaper, "返回主页瞬间外屏必须持续展示墨页待机壁纸，绝不闪黑")
        XCTAssertTrue(display.activeWindowForTesting === initialWindow, "返回主页严禁销毁/隐藏外屏窗口")
        XCTAssertFalse(initialWindow.isHidden)
        XCTAssertTrue(display.canStartAutomatically, "返回主页后自动投屏门禁应复位，确保再开笔记自动恢复投屏")
        vc1.handleDocumentClosed()
        win1.isHidden = true

        // 3) 从主页再次打开同一 HTML 课件 #2：无需手动点「开始投屏演示」，必须自动恢复投屏！
        let ws2 = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let vc2 = HTMLCoursewareViewController(controller: ws2)
        let win2 = UIWindow(windowScene: scene)
        win2.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        win2.rootViewController = vc2
        win2.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            vc2.handleDocumentClosed()
            win2.isHidden = true
        }
        vc2.view.layoutIfNeeded()
        vc2.viewWillAppear(false)
        vc2.viewDidAppear(false)

        XCTAssertTrue(display.isShowing, "从主页重新打开 HTML 课件必须自动恢复投屏")
        XCTAssertFalse(display.isShowingStandbyWallpaper)
        XCTAssertTrue(ws2.isPresentingExternal)
        XCTAssertTrue(display.activeWindowForTesting === initialWindow)

        // 4) 再次退回主页：稳定回到墨页待机壁纸
        vc2.viewWillDisappear(false)
        vc2.handleDocumentClosed()
        XCTAssertFalse(display.isShowing)
        XCTAssertTrue(display.isShowingStandbyWallpaper)
        XCTAssertNotNil(findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.standbyWallpaper" })
        XCTAssertFalse(initialWindow.isHidden)
    }

    @MainActor
    func testHTMLProjectionPerformanceWith500StrokesUsesIncrementalCompositeAndZeroWebSnapshotsWhileWriting() async throws {
        let display = try installMockExternalDisplay(size: CGSize(width: 2560, height: 1440))
        display.alignmentMode = .fitToProjectorAspect
        let scene = try primaryScene()
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0;background:#fff;height:2000px}</style></head><body>Perf Test</body></html>
        """
        guard case .htmlCourseware(let item) = try await store.importData(Data(html.utf8), filename: "perf500.html") else {
            return XCTFail("导入 HTML 压测课件失败")
        }
        let suite = UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 960, height: 540)
        ipadWindow.rootViewController = host
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            host.handleDocumentClosed()
            ipadWindow.isHidden = true
        }
        host.view.layoutIfNeeded()
        host.viewWillAppear(false)
        host.viewDidAppear(false)
        let webView = try XCTUnwrap(findSubview(in: host.view) { $0 is WKWebView } as? WKWebView)
        for _ in 0..<120 where workspace.isWebLoading || webView.scrollView.contentSize.height < 800 {
            try await Task.sleep(for: .milliseconds(25))
        }

        // 1) 预置 500 条混合钢笔 + 荧光笔笔迹
        var seedStrokes: [PKStroke] = []
        seedStrokes.reserveCapacity(500)
        let baseDate = Date(timeIntervalSinceReferenceDate: 10_000)
        for i in 0..<500 {
            let isMarker = (i % 10 == 0)
            let row = CGFloat(i / 25)
            let col = CGFloat(i % 25)
            let x0: CGFloat = 24 + col * 36
            let y0: CGFloat = 24 + row * 24
            let ink = isMarker
                ? PKInk(.marker, color: UIColor.systemYellow.withAlphaComponent(1.0))
                : PKInk(.monoline, color: UIColor.black)
            var pts: [PKStrokePoint] = []
            for p in 0..<8 {
                let loc = CGPoint(x: x0 + CGFloat(p) * 3.5, y: y0 + sin(CGFloat(p)) * 3.0)
                let size = isMarker ? CGSize(width: 14, height: 5) : CGSize(width: 2.2 + CGFloat(p % 3) * 0.4, height: 2.2 + CGFloat(p % 3) * 0.4)
                pts.append(PKStrokePoint(location: loc, timeOffset: Double(p) * 0.008, size: size, opacity: isMarker ? 0.4 : 1.0, force: 0.6, azimuth: 0.2, altitude: .pi / 2))
            }
            let path = PKStrokePath(controlPoints: pts, creationDate: baseDate.addingTimeInterval(Double(i) * 0.01))
            seedStrokes.append(PKStroke(ink: ink, path: path))
        }
        XCTAssertTrue(host.commitAIHTMLStrokes(seedStrokes, targetSceneKey: workspace.currentSceneKey, actionName: "预置500笔"))

        // 2) 开启 2560x1440 外屏投屏并等待首帧落地（完成底页与 500 笔透明层首次烘焙）
        host.startExternalPresentation()
        let stage = try XCTUnwrap(display.activeStageForTesting)
        let pageView = try XCTUnwrap(findSubview(in: stage.view) { $0.accessibilityIdentifier == "presentation.stage.page" } as? UIImageView)
        for _ in 0..<160 where pageView.image == nil || host.externalFullInkCompositeCountForTesting == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotNil(pageView.image)

        let snapshotsBefore = host.externalWebSnapshotCountForTesting
        let fullInkBefore = host.externalFullInkCompositeCountForTesting
        let incInkBefore = host.externalIncrementalInkCompositeCountForTesting

        // 3) 在 500 笔基础上连续模拟 25 笔手写（每笔 25 点），实测主线程单帧 .moved 耗时与增量外屏合成
        let overlay = try XCTUnwrap(findSubview(in: host.view) { $0 is NotabilityOverlayView } as? NotabilityOverlayView)
        let inkView = stage.projectedInk
        overlay.inkStabilization = 0
        overlay.activeTool = .pen
        overlay.brush = CanvasBrushConfiguration(brushKind: .ballpoint, color: .graphite, lineWidth: 2.4)

        var movedDurationsMs: [Double] = []
        movedDurationsMs.reserveCapacity(25 * 25)
        let t0 = CACurrentMediaTime()
        var seq = 0
        func send(_ phase: PencilStrokePhase, _ x: CGFloat, _ y: CGFloat) {
            seq += 1
            let sample = PencilSamplePoint(
                location: CGPoint(x: x, y: y),
                timestamp: t0 + Double(seq) / 120.0,
                normalizedForce: 0.65,
                rawForce: 1.3,
                maximumPossibleForce: 2.0,
                altitudeAngle: .pi / 2,
                azimuthAngle: 0,
                azimuthUnitVector: .zero,
                rollAngle: 0,
                isPredicted: false
            )
            overlay.handlePencilEvent(.init(phase: phase, coalescedSamples: [sample], predictedSamples: [], primarySample: sample))
        }

        for s in 0..<25 {
            let y = CGFloat(60 + (s % 10) * 40)
            send(.began, 80, y)
            for step in 1...25 {
                let start = CACurrentMediaTime()
                send(.moved, 80 + CGFloat(step) * 14, y + sin(CGFloat(step) * 0.4) * 8)
                inkView.layer.displayIfNeeded()
                movedDurationsMs.append((CACurrentMediaTime() - start) * 1000.0)
            }
            send(.ended, 450, y)
            XCTAssertTrue(inkView.hasPendingBitmapCacheForTesting || inkView.pendingCountForTesting == 0)
        }

        // 等待增量外屏合成完成交接
        for _ in 0..<120 where inkView.pendingCountForTesting > 0 {
            try await Task.sleep(for: .milliseconds(25))
        }

        let sortedMs = movedDurationsMs.sorted()
        let p95Ms = sortedMs[Int(Double(sortedMs.count - 1) * 0.95)]
        let avgMs = sortedMs.reduce(0, +) / Double(max(sortedMs.count, 1))
        let deltaSnapshots = host.externalWebSnapshotCountForTesting - snapshotsBefore
        let deltaFullInk = host.externalFullInkCompositeCountForTesting - fullInkBefore
        let deltaIncInk = host.externalIncrementalInkCompositeCountForTesting - incInkBefore

        print(String(format: "[Perf][HTML N=500 @2560x1440] moved avg=%.2fms p95=%.2fms webSnapshots=%d fullInk=%d incrementalInk=%d pendingAfter=%d",
                     avgMs, p95Ms, deltaSnapshots, deltaFullInk, deltaIncInk, inkView.pendingCountForTesting))

        XCTAssertEqual(deltaSnapshots, 0, "连续手写期间底页未变，严禁触发任何 WKWebView.takeSnapshot 抢占主线程")
        XCTAssertEqual(deltaFullInk, 0, "在 500 笔已有缓存上新增手写应走 O(1) 增量合成，不应触发全量 500 笔重绘")
        XCTAssertGreaterThan(deltaIncInk, 0, "必须通过 O(1) 增量笔迹合成将新笔交接到底图")
        XCTAssertEqual(inkView.pendingCountForTesting, 0, "增量底图上屏后 ProjectedInkView.pending 必须全部清空")
        XCTAssertLessThan(p95Ms, 12.0, "500 笔投屏书写主线程单帧 P95 耗时必须远低于卡顿阈值")
    }

    @MainActor
    func testPaperPDFProjectionPerformanceWith500StrokesUsesSingleFlightDebounceAndIncrementalLayerCache() async throws {
        let display = try installMockExternalDisplay(size: CGSize(width: 2560, height: 1440))
        display.alignmentMode = .fitToProjectorAspect
        let scene = try primaryScene()
        let root = temporaryRoot(self)
        let page0 = NotebookPage.template(.grid, color: .white, size: .letter)
        let manifest = NotebookManifest(
            title: "纸张500笔投屏压测",
            defaults: PageDefaults(template: .grid, paperColor: .white, pageSize: .letter),
            pages: [page0]
        )
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)

        // 预置 500 条笔迹（450 条钢笔 + 50 条荧光笔）
        var seedStrokes: [PKStroke] = []
        seedStrokes.reserveCapacity(500)
        let t0 = Date(timeIntervalSinceReferenceDate: 20_000)
        for i in 0..<500 {
            let isMarker = (i < 50)
            let row = CGFloat(i / 25)
            let col = CGFloat(i % 25)
            let x0: CGFloat = 30 + col * 22
            let y0: CGFloat = 40 + row * 34
            let ink = isMarker
                ? PKInk(.marker, color: UIColor.systemYellow.withAlphaComponent(0.45))
                : PKInk(.pen, color: UIColor.black)
            let pts = (0..<6).map { p in
                PKStrokePoint(location: CGPoint(x: x0 + CGFloat(p) * 3, y: y0 + CGFloat(p % 2) * 2),
                              timeOffset: Double(p) * 0.01,
                              size: isMarker ? CGSize(width: 14, height: 6) : CGSize(width: 3, height: 3),
                              opacity: 1, force: 0.6, azimuth: 0, altitude: .pi / 2)
            }
            seedStrokes.append(PKStroke(ink: ink, path: PKStrokePath(controlPoints: pts, creationDate: t0.addingTimeInterval(Double(i) * 0.01))))
        }
        _ = await document.ink(page0.id)
        XCTAssertTrue(document.updateInk([page0.id: PKDrawing(strokes: seedStrokes)], actionName: "预置500笔"))
        XCTAssertEqual(document.loadedInk(page0.id)?.strokes.count, 500)

        // 校验跨线程 EvenHighlights 缓存命中性能（后台两次调用第 2 次直接命中锁保护缓存）
        let markers = seedStrokes.filter { $0.ink.inkType == .marker }
        let (coldMarksMs, warmMarksMs) = await Task.detached(priority: .utility) { () -> (Double, Double) in
            let s1 = CACurrentMediaTime()
            _ = EvenHighlights.marks(of: markers, toPage: .identity, onDark: false, appearance: .light)
            let d1 = (CACurrentMediaTime() - s1) * 1000.0
            let s2 = CACurrentMediaTime()
            _ = EvenHighlights.marks(of: markers, toPage: .identity, onDark: false, appearance: .light)
            let d2 = (CACurrentMediaTime() - s2) * 1000.0
            return (d1, d2)
        }.value

        let session = EditorSession(document: document)
        let controller = PageStackController(session: session)
        session.canvas = controller
        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 576)
        ipadWindow.rootViewController = controller
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            controller.setExternalProjectionActive(false)
            ipadWindow.isHidden = true
        }
        controller.view.layoutIfNeeded()
        for _ in 0..<80 where controller.canvas(forPage: 0)?.isLoaded != true {
            try await Task.sleep(for: .milliseconds(25))
        }

        controller.setExternalProjectionActive(true)
        for _ in 0..<120 where controller.projectedPageFullRenderCountForTesting == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        let fullBefore = controller.projectedPageFullRenderCountForTesting
        let incBefore = controller.projectedPageIncrementalRenderCountForTesting

        // 快速连续落笔 20 笔（每笔间隔 15ms），验证防抖合批 + 单飞串行 + O(1) 增量合成
        var running = seedStrokes
        let burstStart = CACurrentMediaTime()
        for k in 0..<20 {
            let stroke = dot(at: CGPoint(x: 100 + CGFloat(k) * 18, y: 680))
            running.append(stroke)
            _ = document.updateInk([page0.id: PKDrawing(strokes: running)], actionName: "连写 \(k)")
            try await Task.sleep(for: .milliseconds(15))
        }
        let burstMainThreadElapsedMs = (CACurrentMediaTime() - burstStart) * 1000.0

        for _ in 0..<120 where controller.projectedPageIncrementalRenderCountForTesting == incBefore {
            try await Task.sleep(for: .milliseconds(25))
        }
        let fullAfter = controller.projectedPageFullRenderCountForTesting
        let incAfter = controller.projectedPageIncrementalRenderCountForTesting

        print(String(format: "[Perf][Paper N=500 @2560x1440] maxConcurrent=%d fullDelta=%d incDelta=%d burst20=%.1fms evenMarksCold=%.2fms warm=%.2fms",
                     controller.projectedPageMaxConcurrentRendersForTesting,
                     fullAfter - fullBefore,
                     incAfter - incBefore,
                     burstMainThreadElapsedMs,
                     coldMarksMs,
                     warmMarksMs))

        XCTAssertLessThanOrEqual(controller.projectedPageMaxConcurrentRendersForTesting, 1, "单页外屏渲染必须保持单飞串行，严禁并发堆积多个 12MP 任务")
        XCTAssertEqual(fullAfter - fullBefore, 0, "新增非荧光笔必须命中分层增量合成，不应重绘 500 条旧笔与底页")
        XCTAssertGreaterThanOrEqual(incAfter - incBefore, 1, "20 笔防抖合批后必须触发 O(1) 增量合成更新外屏")
        XCTAssertLessThan(warmMarksMs, max(coldMarksMs, 5.0), "跨线程 EvenHighlights 缓存应在后台线程生效")
    }

    @MainActor
    func testPaperIncrementalCacheInvalidatesOnInPlaceMutationFollowedByAppendPartialEraserSplitAndWholeWhiteboard() async throws {
        let display = try installMockExternalDisplay(size: CGSize(width: 2560, height: 1440))
        display.alignmentMode = .fitToProjectorAspect
        let scene = try primaryScene()
        let root = temporaryRoot(self)
        let page0 = NotebookPage.template(.blank, color: .white, size: .letter)
        let manifest = NotebookManifest(
            title: "增量缓存防脏图回归",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
            pages: [page0]
        )
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        _ = await document.ink(page0.id)

        func makeStroke(x0: CGFloat, x1: CGFloat, y: CGFloat, color: UIColor, stamp: Date, width: CGFloat = 12) -> PKStroke {
            let pts = (0..<8).map { i in
                let t = CGFloat(i) / 7
                return PKStrokePoint(
                    location: CGPoint(x: x0 + (x1 - x0) * t, y: y),
                    timeOffset: Double(i) * 0.01,
                    size: CGSize(width: width, height: width),
                    opacity: 1,
                    force: 1,
                    azimuth: 0,
                    altitude: .pi / 2
                )
            }
            return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: pts, creationDate: stamp))
        }

        let t0 = Date(timeIntervalSinceReferenceDate: 30_000)
        let s0 = makeStroke(x0: 80, x1: 220, y: 120, color: .black, stamp: t0)
        let s1 = makeStroke(x0: 80, x1: 220, y: 240, color: .black, stamp: t0.addingTimeInterval(1))
        let s2 = makeStroke(x0: 80, x1: 320, y: 360, color: .black, stamp: t0.addingTimeInterval(2))
        XCTAssertTrue(document.updateInk([page0.id: PKDrawing(strokes: [s0, s1, s2])], actionName: "初始三笔"))

        let session = EditorSession(document: document)
        let controller = PageStackController(session: session)
        session.canvas = controller
        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 576)
        ipadWindow.rootViewController = controller
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            controller.setExternalProjectionActive(false)
            ipadWindow.isHidden = true
        }
        controller.view.layoutIfNeeded()
        for _ in 0..<80 where controller.canvas(forPage: 0)?.isLoaded != true {
            try await Task.sleep(for: .milliseconds(25))
        }

        controller.setExternalProjectionActive(true)
        for _ in 0..<120 where controller.projectedPageFullRenderCountForTesting == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }

        // 复现 A：原地改色/移位 S0（笔数仍为 3）后 30ms 内紧接追加 S3（总笔数 4 且 S2 creationDate 未变）
        // 必须作废旧 bakedCanvas 并走全量笔迹重绘，严禁把 S3 叠画到含旧版 S0 的脏缓存上！
        let fullBeforeA = controller.projectedPageFullRenderCountForTesting
        let incBeforeA = controller.projectedPageIncrementalRenderCountForTesting
        let s0Moved = makeStroke(x0: 360, x1: 500, y: 120, color: .systemRed, stamp: t0)
        XCTAssertTrue(document.updateInk([page0.id: PKDrawing(strokes: [s0Moved, s1, s2])], actionName: "移笔改色S0"))
        try await Task.sleep(for: .milliseconds(30))
        let s3 = makeStroke(x0: 80, x1: 220, y: 480, color: .black, stamp: t0.addingTimeInterval(3))
        XCTAssertTrue(document.updateInk([page0.id: PKDrawing(strokes: [s0Moved, s1, s2, s3])], actionName: "紧接写S3"))
        for _ in 0..<120 where controller.projectedPageFullRenderCountForTesting == fullBeforeA {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThanOrEqual(controller.projectedPageFullRenderCountForTesting - fullBeforeA, 1,
                                    "原地改色/移位 S0 后紧接追加 S3 必须执行全量笔迹重绘，禁止复用脏 bakedCanvas")
        XCTAssertEqual(controller.projectedPageIncrementalRenderCountForTesting - incBeforeA, 0,
                       "S0 已失效的缓存窗口内不得误命中增量追加")

        // 先等一次稳定完成确保缓存已更新至 [s0Moved, s1, s2, s3]
        try await Task.sleep(for: .milliseconds(260))

        // 复现 B：模拟 PencilKit 部分/像素橡皮将末笔 s3 从中间擦断为两段 [s3a, s3b]（保留相同 creationDate，总笔数 +1）
        // 必须识别为非追加并拒绝增量合成，立即走全量笔迹重绘抹除被擦除中段！
        let fullBeforeB = controller.projectedPageFullRenderCountForTesting
        let incBeforeB = controller.projectedPageIncrementalRenderCountForTesting
        let s3Stamp = t0.addingTimeInterval(3)
        let s3a = makeStroke(x0: 80, x1: 120, y: 480, color: .black, stamp: s3Stamp)
        let s3b = makeStroke(x0: 180, x1: 220, y: 480, color: .black, stamp: s3Stamp)
        XCTAssertTrue(document.updateInk([page0.id: PKDrawing(strokes: [s0Moved, s1, s2, s3a, s3b])], actionName: "像素橡皮拆断末笔"))
        for _ in 0..<120 where controller.projectedPageFullRenderCountForTesting == fullBeforeB {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThanOrEqual(controller.projectedPageFullRenderCountForTesting - fullBeforeB, 1,
                                    "像素橡皮将末笔拆成两段同 creationDate 时必须走全量重绘")
        XCTAssertEqual(controller.projectedPageIncrementalRenderCountForTesting - incBeforeB, 0,
                       "像素橡皮拆笔严禁误判为纯末尾追加")

        // 复现 C：无限白板未裁切全幅（page.isBoard && page.cut == nil）动态重算 cut 原点时必须禁用增量复用，防坐标错位
        let board = NotebookPage.board(template: .grid, color: .white)
        let boardInk1 = PKDrawing(strokes: [s0])
        let initialBoard = PageRenderer.compositeProjectedPage(
            page: board,
            ink: boardInk1,
            cachedBackground: nil,
            previousBakedCanvas: nil,
            appendedNonMarkerStrokes: nil,
            assets: document.package.assetsDirectory,
            width: 800
        )
        let boardInk2 = PKDrawing(strokes: [s0, s3])
        let nextBoard = PageRenderer.compositeProjectedPage(
            page: board,
            ink: boardInk2,
            cachedBackground: initialBoard.background,
            previousBakedCanvas: initialBoard.bakedCanvas,
            appendedNonMarkerStrokes: [s3],
            assets: document.package.assetsDirectory,
            width: 800
        )
        XCTAssertFalse(nextBoard.usedIncrementalInk, "无限白板未裁切全幅动态重算原点时必须禁用增量复用，避免坐标系偏移错位")
    }

    @MainActor
    func testHTMLLassoDragNeverFreezesExternalInkCacheAndInPlaceRecolorForcesRedraw() async throws {
        let display = try installMockExternalDisplay(size: CGSize(width: 2560, height: 1440))
        display.alignmentMode = .fitToProjectorAspect
        let scene = try primaryScene()
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0;background:#fff;height:1200px}</style></head><body>Interactive Preview Test</body></html>
        """
        guard case .htmlCourseware(let item) = try await store.importData(Data(html.utf8), filename: "preview_cache.html") else {
            return XCTFail("导入 HTML 测试课件失败")
        }
        let suite = UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let ipadWindow = UIWindow(windowScene: scene)
        ipadWindow.frame = CGRect(x: 0, y: 0, width: 960, height: 540)
        ipadWindow.rootViewController = host
        ipadWindow.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            host.handleDocumentClosed()
            ipadWindow.isHidden = true
        }
        host.view.layoutIfNeeded()
        host.viewWillAppear(false)
        host.viewDidAppear(false)
        let webView = try XCTUnwrap(findSubview(in: host.view) { $0 is WKWebView } as? WKWebView)
        for _ in 0..<120 where workspace.isWebLoading || webView.scrollView.contentSize.height < 600 {
            try await Task.sleep(for: .milliseconds(25))
        }

        let stamp = Date(timeIntervalSinceReferenceDate: 40_000)
        let pts = (0..<8).map { i in
            PKStrokePoint(
                location: CGPoint(x: 120 + CGFloat(i) * 20, y: 180),
                timeOffset: Double(i) * 0.01,
                size: CGSize(width: 8, height: 8),
                opacity: 1, force: 0.8, azimuth: 0, altitude: .pi / 2
            )
        }
        let s0 = PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: pts, creationDate: stamp))
        XCTAssertTrue(host.commitAIHTMLStrokes([s0], targetSceneKey: workspace.currentSceneKey, actionName: "初始笔迹"))

        host.startExternalPresentation()
        for _ in 0..<120 where host.externalFullInkCompositeCountForTesting == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }

        // 1) 进入互动预览态（overlay.eraserPreview != nil，部分橡皮切分并连续微调期间两帧笔数与 creationDate 均未变化）：
        //    两帧都必须走实时全量重绘且不覆写持久笔迹缓存，严禁因复用旧缓存导致外屏冻结！
        let overlay = try XCTUnwrap(findSubview(in: host.view) { $0 is NotabilityOverlayView } as? NotabilityOverlayView)
        overlay.activeTool = .eraser
        overlay.eraserMode = .partial
        overlay.eraserWidth = 14
        func eraserSample(_ x: CGFloat, _ y: CGFloat, dt: Double) -> PencilSamplePoint {
            PencilSamplePoint(
                location: CGPoint(x: x, y: y),
                timestamp: 500 + dt,
                normalizedForce: 0.5,
                rawForce: 1.0,
                maximumPossibleForce: 2.0,
                altitudeAngle: .pi / 2,
                azimuthAngle: 0,
                azimuthUnitVector: .zero,
                rollAngle: 0,
                isPredicted: false
            )
        }
        let e0 = eraserSample(180, 170, dt: 0.0)
        overlay.handlePencilEvent(.init(phase: .began, coalescedSamples: [e0], predictedSamples: [], primarySample: e0))
        let e1 = eraserSample(180, 190, dt: 0.02)
        overlay.handlePencilEvent(.init(phase: .moved, coalescedSamples: [e1], predictedSamples: [], primarySample: e1))
        let previewAfterE1 = try XCTUnwrap(overlay.eraserPreview, "部分橡皮擦过笔迹期间应处于活跃交互预览态")
        XCTAssertFalse(previewAfterE1.strokes.isEmpty, "部分橡皮应将笔迹切分为非空两段而非整笔删除")

        let fullBeforePreview = host.externalFullInkCompositeCountForTesting
        let incBeforePreview = host.externalIncrementalInkCompositeCountForTesting

        let previewFrame1 = await host.projectionProbeImage()
        XCTAssertNotNil(previewFrame1)

        let e2 = eraserSample(196, 180, dt: 0.04)
        overlay.handlePencilEvent(.init(phase: .moved, coalescedSamples: [e2], predictedSamples: [], primarySample: e2))
        let previewFrame2 = await host.projectionProbeImage()
        XCTAssertNotNil(previewFrame2)

        XCTAssertGreaterThanOrEqual(host.externalFullInkCompositeCountForTesting - fullBeforePreview, 2,
                                    "互动预览（套索拖拽/橡皮预览/吸附）期间连续帧都必须实时全量重绘，严禁复用旧缓存冻结外屏")
        XCTAssertEqual(host.externalIncrementalInkCompositeCountForTesting - incBeforePreview, 0,
                       "互动预览期间不得误命中复用/增量分支")
        overlay.handlePencilEvent(.init(phase: .cancelled, coalescedSamples: [e2], predictedSamples: [], primarySample: e2))

        // 2) 套索选中原地改色（笔数不变、creationDate 不变但颜色变更）—— 全前缀指纹与 needsFullInkRedraw 必须强制全量重绘
        let selectedSnapshot = overlay.selectLassoProgrammatically(
            mode: .rectangle,
            contentRect: CGRect(x: 90, y: 140, width: 220, height: 90),
            contentPolygon: []
        )
        XCTAssertNotNil(selectedSnapshot, "套索应命中目标区域")
        XCTAssertFalse(overlay.selectedStrokeIndices.isEmpty, "套索应选中目标笔迹")
        let fullBeforeRecolor = host.externalFullInkCompositeCountForTesting
        let incBeforeRecolor = host.externalIncrementalInkCompositeCountForTesting
        overlay.recolorLassoSelection(to: .systemRed)
        let recoloredFrame = await host.projectionProbeImage()
        XCTAssertNotNil(recoloredFrame)
        XCTAssertGreaterThanOrEqual(host.externalFullInkCompositeCountForTesting - fullBeforeRecolor, 1,
                                    "套索原地改色后必须全量重绘笔迹层，严禁复用旧色缓存")
        XCTAssertEqual(host.externalIncrementalInkCompositeCountForTesting - incBeforeRecolor, 0,
                       "原地改色不得误命中增量复用")
    }

    @MainActor
    func testProjectedInkViewPreservesEarlierPendingStrokesOnContextRecreationAndReleasesActiveBufferOnReset() throws {
        let inkView = ProjectedInkView(frame: .zero)
        let preview = LiveStrokePreviewView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let brush = CanvasBrushConfiguration(brushKind: .ballpoint, color: InkColor(red: 0, green: 0, blue: 0), lineWidth: 16)
        preview.activeBrush = brush

        func makeCompleted(y: CGFloat) -> UnifiedInkStrokeSession.CompletedStroke {
            let pts = (0..<10).map { i in
                UnifiedInkRibbonPoint(
                    location: CGPoint(x: 40 + CGFloat(i) * 28, y: y),
                    width: 16,
                    height: 16,
                    azimuth: 0,
                    opacity: 1.0
                )
            }
            return UnifiedInkStrokeSession.CompletedStroke(
                samples: [],
                ribbonPoints: pts,
                snappedShape: nil,
                snappedStart: .zero
            )
        }

        let placement = ProjectedInkView.Placement(
            toContent: .identity,
            clip: CGRect(x: 0, y: 0, width: 400, height: 300),
            covered: []
        )

        // 1) 尺寸为 .zero 时先设视口并提交第 1 笔（此时 pendingContext 尚未创建，pending.count == 1）
        inkView.setViewport(CGRect(x: 0, y: 0, width: 400, height: 300))
        inkView.begin(preview, placement: placement)
        inkView.invalidateWriting(in: CGRect(x: 30, y: 50, width: 300, height: 40))
        inkView.commitWriting(makeCompleted(y: 70))
        XCTAssertEqual(inkView.pendingCountForTesting, 1)
        XCTAssertFalse(inkView.hasPendingBitmapContextForTesting)

        // 2) 赋予真实尺寸但尚未触发布局（pendingContext 仍为 nil）时直接提交第 2 笔：
        //    必走 appendPendingToBuffer -> ensurePendingContext() 新建空白缓冲分支（recreated == true && pending.count == 2），
        //    必须重绘全部 pending，确保第 1 笔（y=70）与第 2 笔（y=210）都清晰留在外屏缓冲中，绝不丢弃第 1 笔！
        inkView.bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        XCTAssertFalse(inkView.hasPendingBitmapContextForTesting, "提交第 2 笔前缓冲尚未创建，确保精确命中 recreated 分支")
        inkView.begin(preview, placement: placement)
        inkView.invalidateWriting(in: CGRect(x: 30, y: 190, width: 300, height: 40))
        inkView.commitWriting(makeCompleted(y: 210))
        XCTAssertEqual(inkView.pendingCountForTesting, 2)
        XCTAssertTrue(inkView.hasPendingBitmapCacheForTesting)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            inkView.draw(inkView.bounds)
        }
        guard let cg = rendered.cgImage,
              let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else {
            XCTFail("无法读取 ProjectedInkView 渲染像素")
            return
        }
        let bpr = cg.bytesPerRow
        func luminance(x: Int, y: Int) -> UInt8 {
            let offset = y * bpr + x * 4
            return ptr[offset]
        }
        XCTAssertLessThan(luminance(x: 150, y: 70), 80, "上下文重建后第 1 笔待交接笔迹绝不可丢失")
        XCTAssertLessThan(luminance(x: 150, y: 210), 80, "第 2 笔待交接笔迹必须正常呈现在外屏缓冲中")
        XCTAssertGreaterThan(luminance(x: 150, y: 140), 230, "两笔之间空白区应保持纯净白底")

        // 3) 正在书写实心圆笔触发 activeContext 分配后，调用 reset()（切待机壁纸/退出投屏）必须彻底释放 activeContext 与 pendingContext
        let activeStroke = makeCompleted(y: 140)
        preview.activeBrush = brush
        preview.coalescedRibbonPoints = activeStroke.ribbonPoints
        preview.predictedRibbonPoints = []
        preview.snappedShapePreview = nil
        inkView.begin(preview, placement: placement)
        inkView.invalidateWriting(in: CGRect(x: 30, y: 120, width: 300, height: 40))
        _ = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: format).image { _ in
            inkView.draw(inkView.bounds)
        }
        XCTAssertTrue(inkView.hasActiveBitmapContextForTesting, "实心圆笔书写期应分配增量 activeContext")
        inkView.reset()
        XCTAssertFalse(inkView.hasActiveBitmapContextForTesting, "reset() 切待机态必须彻底释放约 15MB activeContext 缓冲")
        XCTAssertFalse(inkView.hasPendingBitmapContextForTesting, "reset() 切待机态必须彻底释放 pendingContext 缓冲")
        XCTAssertEqual(inkView.pendingCountForTesting, 0)
    }
}
