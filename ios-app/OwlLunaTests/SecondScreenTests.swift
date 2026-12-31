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
}
