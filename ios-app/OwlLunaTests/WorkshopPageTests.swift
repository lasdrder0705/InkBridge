import XCTest
import WebKit
import PencilKit
import InkBridgeKit
@testable import OwlLuna

@MainActor
final class WorkshopPageTests: XCTestCase {
    private func find<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
        if let result = root as? T { return result }
        for child in root.subviews {
            if let result = find(type, in: child) { return result }
        }
        return nil
    }

    private func waitForPage(
        _ detail: @autoclosure () -> String = "",
        file: StaticString = #filePath,
        line: UInt = #line,
        _ ready: () -> Bool
    ) async throws {
        for _ in 0..<160 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        let extra = detail()
        XCTAssertTrue(ready(), extra.isEmpty ? "未等到课件的页面和笔迹定位完成" : "未等到课件的页面和笔迹定位完成：\(extra)", file: file, line: line)
    }

    private func draw(in overlay: NotabilityOverlayView) {
        let time = CACurrentMediaTime()
        for i in 0...12 {
            let point = PencilSamplePoint(
                location: CGPoint(x: 90 + i * 3, y: 120), timestamp: time + Double(i) * 0.012,
                normalizedForce: 0.5, rawForce: 1, maximumPossibleForce: 2,
                altitudeAngle: .pi / 2, azimuthAngle: 0, azimuthUnitVector: .zero, rollAngle: 0, isPredicted: false
            )
            overlay.handlePencilEvent(PencilCaptureEvent(
                phase: i == 0 ? .began : (i == 12 ? .ended : .moved),
                coalescedSamples: [point], predictedSamples: [], primarySample: point
            ))
        }
    }

    private func openCourse(_ html: String, stageSize: CGSize? = nil) async throws -> (HTMLCoursewareViewController, UIWindow, WKWebView) {
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        guard case .htmlCourseware(let item) = try await store.importData(Data(html.utf8), filename: "lesson.html")
        else { throw CocoaError(.fileReadCorruptFile) }
        let suite = UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(
            item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil)
        )
        let host = HTMLCoursewareViewController(controller: workspace)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        if let stageSize {
            let container = UIViewController()
            window.rootViewController = container
            container.addChild(host)
            host.view.frame = CGRect(origin: .zero, size: stageSize)
            container.view.addSubview(host.view)
            host.didMove(toParent: container)
        } else {
            window.rootViewController = host
        }
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let web = try XCTUnwrap(find(WKWebView.self, in: host.view))
        return (host, window, web)
    }

    func testResizingProjectedLessonKeepsPagePinchOffsetAndInkTogether() async throws {
        let display = ExternalDisplay.shared
        try XCTSkipUnless(!display.isConnected, "本测试使用模拟外接屏")
        let oldSize = display.simulatedExternalSize
        defer { display.simulatedExternalSize = oldSize }
        display.simulatedExternalSize = CGSize(width: 1920, height: 1080)
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body {margin:0} .slide {height:100vh}</style>
        <main><section class="slide" data-slide="one" hidden></section>
        <section class="slide is-active" data-slide="two">第二页</section></main>
        """
        let initial = CGSize(width: 1280, height: 720)
        let (host, window, web) = try await openCourse(html, stageSize: initial)
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }
        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))
        let scroll = web.scrollView
        try await waitForPage { host.controller.lastWebSceneKey == "slide:two" && scroll.maximumZoomScale >= 2 }
        _ = try await web.evaluateJavaScript("window.probeMarker = 42")
        draw(in: overlay)
        scroll.setZoomScale(2, animated: false)
        scroll.setContentOffset(CGPoint(x: 80, y: 48), animated: false)
        let start = overlay.anchorTransform.contentToScreen
        XCTAssertEqual(start.a, 2, accuracy: 0.01)
        XCTAssertEqual(start.tx, -80, accuracy: 1)
        for width in [352, 1024, 1280] as [CGFloat] {
            let ratio = width / initial.width
            let size = CGSize(width: width, height: initial.height * ratio)
            host.view.frame = CGRect(origin: .zero, size: size)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            let layout = try XCTUnwrap(host.controller.projectionLayout)
            XCTAssertEqual(layout.ipadViewportSize, size)
            XCTAssertEqual(web.frame.width, width, accuracy: 0.5)
            XCTAssertEqual(web.frame.height, size.height, accuracy: 0.5)
            XCTAssertEqual(web.frame.minX, 0, accuracy: 0.5)
            XCTAssertEqual(web.frame.minY, 0, accuracy: 0.5)
            let crop = web.convert(layout.projectionGuideRect, from: web.superview)
            XCTAssertEqual(crop.width, initial.width, accuracy: 1)
            XCTAssertEqual(crop.height, initial.height, accuracy: 1)
            let transform = overlay.anchorTransform.contentToScreen
            XCTAssertEqual(transform.a, start.a * ratio, accuracy: 0.01)
            XCTAssertEqual(transform.tx, start.tx * ratio, accuracy: 1)
            XCTAssertEqual(transform.ty, start.ty * ratio, accuracy: 1)
            XCTAssertEqual(overlay.contentDrawing.strokes.count, 1)
            XCTAssertTrue(host.controller.canUndo)
            XCTAssertEqual(host.controller.lastWebSceneKey, "slide:two")
            let marker = try await web.evaluateJavaScript("window.probeMarker")
            XCTAssertEqual(marker as? Int, 42)
        }
    }

    func testCoursewareKeepsPinchAndFastClicksAfterNavigation() async throws {
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,user-scalable=no,maximum-scale=1">
        <title>Taps</title><div id="pane" style="overflow:auto;height:40px"></div>
        <canvas style="touch-action:none"></canvas><iframe srcdoc="<button>Next</button>"></iframe>
        """
        let (host, window, web) = try await openCourse(html)
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }
        XCTAssertTrue(web.configuration.ignoresViewportScaleLimits)
        for title in ["Taps", "More"] {
            if title == "More" { web.loadHTMLString(html.replacingOccurrences(of: "Taps", with: title), baseURL: nil) }
            try await waitForPage { !web.isLoading && web.title == title }
            let result = try await web.evaluateJavaScript("""
            (() => {
                const pane = document.querySelector('#pane');
                const button = pane.appendChild(document.createElement('button'));
                let clicks = 0;
                button.onclick = () => ++clicks;
                for (let i = 0; i < 8; ++i) button.click();
                const frame = document.querySelector('iframe').contentDocument;
                return [document.documentElement, pane, button, frame.querySelector('button'), document.querySelector('canvas')]
                    .map(el => el.ownerDocument.defaultView.getComputedStyle(el).touchAction).concat(String(clicks));
            })()
            """)
            XCTAssertEqual(result as? [String], ["manipulation", "manipulation", "manipulation", "manipulation", "none", "8"])
            XCTAssertTrue(web.scrollView.isScrollEnabled)
            XCTAssertTrue(web.scrollView.pinchGestureRecognizer?.isEnabled == true)
        }
    }

    func testSingleDocumentAndLinkedChapterAreDistinguished() async throws {
        let (host, window, web) = try await openCourse("<!doctype html><title>Entry</title><h1>Entry</h1>")
        let workspace = host.controller
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }
        try await waitForPage { !workspace.isWebLoading && web.title == "Entry" }
        let page = try await workspace.prepareForAuthoring()
        XCTAssertNil(page)
        XCTAssertFalse(workspace.authoringHasInk)
        XCTAssertTrue(workspace.authoringMarkedSceneKeys.isEmpty)

        let entry = try XCTUnwrap(workspace.item.resolvedEntryFileURL(packagesRoot: workspace.store.packagesRootURL))
        let directory = entry.deletingLastPathComponent()
        let chapter = directory.appendingPathComponent("chapter2.html")
        try Data("<!doctype html><title>Chapter</title><h1>Chapter</h1>".utf8).write(to: chapter)
        web.loadFileURL(chapter, allowingReadAccessTo: directory)
        try await waitForPage { !workspace.isWebLoading && web.title == "Chapter" }
        do {
            _ = try await workspace.prepareForAuthoring()
            XCTFail("独立章节不能作为课件入口编辑")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("入口文件"))
        }
        XCTAssertEqual(web.title, "Chapter")
    }

    func testSourceCoverKeepsManualProjectionUntilDocumentCloses() async throws {
        let display = ExternalDisplay.shared
        try XCTSkipUnless(display.canStartAutomatically && !display.isConnected, "本测试需独占外屏会话")
        let (host, window, web) = try await openCourse("<!doctype html><title>Entry</title><p>Entry</p>")
        let workspace = host.controller
        defer { window.isHidden = true }
        try await waitForPage { !workspace.isWebLoading && web.title == "Entry" }
        workspace.startExternalPresentation()
        let id = workspace.authoringSessionID
        workspace.isEditingCoursewareSource = true
        let editor = UIViewController()
        editor.modalPresentationStyle = .fullScreen
        host.present(editor, animated: false)
        try await waitForPage { host.presentedViewController === editor && !editor.isBeingPresented }
        XCTAssertTrue(display.ownsDisplay(host))
        XCTAssertTrue(workspace.isPresentingExternal)
        XCTAssertEqual(workspace.authoringSessionID, id)
        host.handleDocumentClosed()
        XCTAssertFalse(display.ownsDisplay(host))
        XCTAssertFalse(workspace.isEditingCoursewareSource)
        XCTAssertFalse(workspace.isPresentingExternal)
        editor.dismiss(animated: false)
    }

    func testEditingAndReorderingSlidesKeepsDraftInkAndUndo() async throws {
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Before</title>
        <style>body{margin:0}.slide{display:none;height:100vh}.slide.is-active{display:flex}
        #pane{overflow:auto;width:50vw;height:75vh}</style></head>
        <body><main><section class="slide is-active" data-slide="start">First</section>
        <section class="slide" data-slide="target-9" data-current-step="0" data-total-steps="3">
          <div style="width:50vw">Figure</div>
          <div id="pane" data-ink-scroll-region><div style="height:2400px">Proof</div></div>
        </section></main>
        <script>
        const pages=[...document.querySelectorAll('main > .slide')];
        window.__DECK__={
          go(i){pages.forEach((p,j)=>p.classList.toggle('is-active',i===j))},
          step(){const p=document.querySelector('.slide.is-active');p.dataset.currentStep=Number(p.dataset.currentStep)+1}
        };
        </script></body></html>
        """
        let (host, window, web) = try await openCourse(html)
        let workspace = host.controller
        let store = workspace.store
        let item = workspace.item
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }
        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))
        try await waitForPage { !workspace.isWebLoading && workspace.lastWebSceneKey == "slide:start" }
        _ = try await web.evaluateJavaScript("""
        window.__DECK__.go(1); window.__DECK__.step(); window.__DECK__.step();
        window.testMarker = 42; window.location.hash='#proof';
        document.getElementById('pane').scrollTop=96; window.__inkBridgeForceSync('ready')
        """)
        try await waitForPage {
            workspace.lastWebSceneKey == "slide:target-9" && web.url?.fragment == "proof"
                && overlay.scrollLayout.regions.contains { $0.scrollY == 96 }
        }
        let draft = "draft:workshop"
        workspace.switchScene(to: draft)
        draw(in: overlay)
        let page = try await workspace.prepareForAuthoring()
        XCTAssertEqual(page, 2)
        XCTAssertTrue(workspace.authoringHasInk)
        XCTAssertEqual(workspace.authoringMarkedSceneKeys, [draft])
        XCTAssertTrue(workspace.canUndo)
        let stored = store.loadSceneLayer(itemID: item.id, sceneKey: draft)
        XCTAssertEqual(try PKDrawing(data: stored.drawingData).strokes.count, 1)
        // 取消后不重载，页面脚本的运行状态保持不变。
        let marker = try await web.evaluateJavaScript("window.testMarker")
        XCTAssertEqual(marker as? Int, 42)

        let newHTML = html.replacingOccurrences(of: "Before", with: "After")
            .replacingOccurrences(of: "First</section>", with: "First</section><section class='slide' data-slide='new'>New</section>")
        let entry = try XCTUnwrap(item.resolvedEntryFileURL(packagesRoot: store.packagesRootURL))
        try Data(newHTML.utf8).write(to: entry, options: .atomic)
        workspace.reloadAuthoredCourse(item, page: page)
        try await waitForPage { !workspace.isWebLoading && web.title == "After" }
        XCTAssertTrue(web === find(WKWebView.self, in: host.view))
        XCTAssertEqual(web.url?.fragment, "proof")
        let restored = try await web.evaluateJavaScript("""
        (()=>{const p=document.querySelector('.slide.is-active');
        return [pages.indexOf(p)+1,Number(p.dataset.currentStep),document.getElementById('pane').scrollTop]})()
        """)
        XCTAssertEqual(restored as? [Int], [3, 2, 96])
        XCTAssertEqual(workspace.lastWebSceneKey, "slide:target-9")
        XCTAssertEqual(workspace.currentSceneKey, draft)
        XCTAssertTrue(workspace.isManualLayerLocked)
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 1)
        XCTAssertTrue(workspace.canUndo)
        workspace.undo()
        XCTAssertTrue(overlay.contentDrawing.strokes.isEmpty)
        XCTAssertTrue(workspace.authoringMarkedSceneKeys.isEmpty)
        XCTAssertTrue(store.loadSceneLayer(itemID: item.id, sceneKey: "slide:start").isEmpty)
    }

    private func draw(at origin: CGPoint, in overlay: NotabilityOverlayView) {
        let time = CACurrentMediaTime()
        for i in 0...10 {
            let pt = PencilSamplePoint(
                location: CGPoint(x: origin.x + CGFloat(i) * 4, y: origin.y),
                timestamp: time + Double(i) * 0.01,
                normalizedForce: 0.5, rawForce: 1, maximumPossibleForce: 2,
                altitudeAngle: .pi / 2, azimuthAngle: 0, azimuthUnitVector: .zero, rollAngle: 0, isPredicted: false
            )
            overlay.handlePencilEvent(PencilCaptureEvent(
                phase: i == 0 ? .began : (i == 10 ? .ended : .moved),
                coalescedSamples: [pt], predictedSamples: [], primarySample: pt
            ))
        }
    }

    func testMultiPaneSplitSidebarCollapseAndSubTabIsolationEndToEnd() async throws {
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>二次函数综合</title>
        <style>
          html,body{margin:0;height:100vh;overflow:hidden;font-family:-apple-system,sans-serif}
          .app{display:flex;height:100vh;width:100vw}
          aside.sidebar{width:240px;flex:0 0 240px;border-right:1px solid #ddd}
          aside.sidebar.collapsed{display:none}
          main.workspace{flex:1;min-width:0;display:flex;flex-direction:column;height:100vh;overflow:hidden}
          .topbar{height:52px;display:flex;align-items:center;gap:8px;padding:0 12px}
          .sub-tabs{display:flex;gap:8px}
          .split{flex:1;min-height:0;display:flex}
          #left-pane{flex:1;min-width:0;overflow-y:auto}
          #right-diagram{flex:1;min-width:0;overflow:hidden;position:sticky;top:0}
        </style></head>
        <body><div class="app">
          <aside class="sidebar" id="sidebar">
            <button type="button" class="chapter active" id="ch3">题型三</button>
          </aside>
          <main class="workspace">
            <div class="topbar">
              <button type="button" id="collapse-btn" class="sidebar-toggle">折叠目录</button>
              <div class="sub-tabs" role="tablist">
                <button type="button" class="sub-tab active" role="tab" aria-selected="true" id="tab-ex">例题</button>
                <button type="button" class="sub-tab" role="tab" aria-selected="false" id="tab-v1">变式3-1</button>
                <button type="button" class="sub-tab" role="tab" aria-selected="false" id="tab-v2">变式3-2</button>
              </div>
            </div>
            <div class="split">
              <section id="left-pane"><div style="height:2200px">例题与逐步解析</div></section>
              <aside id="right-diagram" class="visual-panel">动态图像</aside>
            </div>
          </main>
        </div>
        <script>
          document.getElementById('collapse-btn').onclick=()=>{document.getElementById('sidebar').classList.toggle('collapsed')};
          document.querySelectorAll('.sub-tab').forEach(tab=>{
            tab.onclick=()=>{
              document.querySelectorAll('.sub-tab').forEach(t=>{t.classList.remove('active');t.setAttribute('aria-selected','false')});
              tab.classList.add('active');tab.setAttribute('aria-selected','true');
            };
          });
        </script></body></html>
        """
        let stage = CGSize(width: 1200, height: 800)
        let (host, window, web) = try await openCourse(html, stageSize: stage)
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }
        let workspace = host.controller
        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))

        try await waitForPage("initial scene=\(workspace.currentSceneKey) regions=\(overlay.scrollLayout.regions.map(\.containerId))") {
            workspace.currentSceneKey.contains("__tab:例题")
                && overlay.scrollLayout.regions.contains { $0.containerId == "id:left-pane" }
                && overlay.scrollLayout.regions.contains { $0.containerId == "id:right-diagram" }
        }
        let exampleScene = workspace.currentSceneKey
        let leftBefore = try XCTUnwrap(overlay.scrollLayout.regions.first { $0.containerId == "id:left-pane" })
        let rightBefore = try XCTUnwrap(overlay.scrollLayout.regions.first { $0.containerId == "id:right-diagram" })

        let leftDrawPt = CGPoint(x: leftBefore.containerRect.minX + 80, y: leftBefore.containerRect.minY + 180)
        let rightDrawPt = CGPoint(x: rightBefore.containerRect.minX + 80, y: rightBefore.containerRect.minY + 180)
        draw(at: leftDrawPt.applying(overlay.anchorTransform.contentToScreen), in: overlay)
        draw(at: rightDrawPt.applying(overlay.anchorTransform.contentToScreen), in: overlay)
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 2)

        func firstPoint(_ stroke: PKStroke) throws -> CGPoint {
            try XCTUnwrap(stroke.path.first).location.applying(stroke.transform)
        }
        let origLeftPt = try firstPoint(overlay.contentDrawing.strokes[0])
        let origRightPt = try firstPoint(overlay.contentDrawing.strokes[1])

        // 1. 滚动左栏 160px：左栏笔迹上移 160px，右栏固定图像笔迹纹丝不动
        _ = try await web.evaluateJavaScript("document.getElementById('left-pane').scrollTop = 160;")
        try await waitForPage {
            overlay.scrollLayout.regions.contains { $0.containerId == "id:left-pane" && abs($0.scrollY - 160) < 1 }
        }
        XCTAssertEqual(try firstPoint(overlay.contentDrawing.strokes[0]).y, origLeftPt.y - 160, accuracy: 1.0)
        XCTAssertEqual(try firstPoint(overlay.contentDrawing.strokes[1]).y, origRightPt.y, accuracy: 0.5)

        // 2. 折叠左侧目录栏：sceneKey 稳定不变，且左栏/右栏笔迹各随己栏平移，绝不串栏
        _ = try await web.evaluateJavaScript("document.getElementById('collapse-btn').click();")
        try await waitForPage {
            (overlay.scrollLayout.regions.first { $0.containerId == "id:left-pane" }?.containerRect.minX ?? 999) < 10
        }
        let leftCollapsed = try XCTUnwrap(overlay.scrollLayout.regions.first { $0.containerId == "id:left-pane" })
        let rightCollapsed = try XCTUnwrap(overlay.scrollLayout.regions.first { $0.containerId == "id:right-diagram" })
        XCTAssertEqual(workspace.currentSceneKey, exampleScene)
        let leftDx = leftCollapsed.containerRect.minX - leftBefore.containerRect.minX
        let rightDx = rightCollapsed.containerRect.minX - rightBefore.containerRect.minX
        XCTAssertEqual(try firstPoint(overlay.contentDrawing.strokes[0]).x, origLeftPt.x + leftDx, accuracy: 1.0)
        XCTAssertEqual(try firstPoint(overlay.contentDrawing.strokes[1]).x, origRightPt.x + rightDx, accuracy: 1.0)
        XCTAssertLessThan(try firstPoint(overlay.contentDrawing.strokes[0]).x, rightCollapsed.containerRect.minX)

        // 3. 切换 [例题] -> [变式3-1] -> [变式3-2] -> [例题] 严格隔离并完整还原
        _ = try await web.evaluateJavaScript("document.getElementById('tab-v1').click();")
        try await waitForPage("tab-v1 scene=\(workspace.currentSceneKey)") { workspace.currentSceneKey.contains("__tab:变式3-1") }
        XCTAssertTrue(overlay.contentDrawing.strokes.isEmpty)
        draw(at: rightDrawPt.applying(overlay.anchorTransform.contentToScreen), in: overlay)
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 1)

        _ = try await web.evaluateJavaScript("document.getElementById('tab-v2').click();")
        try await waitForPage("tab-v2 scene=\(workspace.currentSceneKey)") { workspace.currentSceneKey.contains("__tab:变式3-2") }
        XCTAssertTrue(overlay.contentDrawing.strokes.isEmpty)

        _ = try await web.evaluateJavaScript("document.getElementById('tab-ex').click();")
        try await waitForPage("tab-ex scene=\(workspace.currentSceneKey) expected=\(exampleScene)") { workspace.currentSceneKey == exampleScene }
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 2)
    }
}
