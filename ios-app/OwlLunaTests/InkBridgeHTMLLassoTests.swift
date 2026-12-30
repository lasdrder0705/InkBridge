import XCTest
import WebKit
import PencilKit
import InkBridgeKit
@testable import OwlLuna

@MainActor
final class InkBridgeHTMLLassoTests: XCTestCase {
    private func find<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
        if let result = root as? T { return result }
        for child in root.subviews {
            if let result = find(type, in: child) { return result }
        }
        return nil
    }

    // A wide, inverted triangle with a circle inside and a separate line next to it.
    private func diagram() throws -> PKDrawing {
        let identity = InkAnchorTransform(contentToScreen: .identity, screenToContent: .identity,
                                          visibleContainerClipRect: .zero, isGlobalBlackboard: false)
        let origin = CGPoint(x: 120, y: 220)
        let shapes: [SnappedShape] = [
            .line(CGPoint(x: 112, y: 190), CGPoint(x: 280, y: 90)),
            .polygon([origin, CGPoint(x: 760, y: 240), CGPoint(x: 428, y: 438)]),
            .ellipse(center: CGPoint(x: 430, y: 328), radii: CGSize(width: 80, height: 80), rotation: 0)
        ]
        let strokes = shapes.flatMap {
            CanvasStrokeEngine.makeSnappedPKStrokes(shape: $0, startingNear: origin,
                brush: CanvasBrushConfiguration(), referenceSamples: [], transform: identity)
        }
        return try PKDrawing(data: PKDrawing(strokes: strokes).dataRepresentation())
    }

    private func loop(_ point: CGPoint, radius: CGFloat, height: CGFloat? = nil,
                      overshoot: Int = 0, on overlay: NotabilityOverlayView) {
        let time = CACurrentMediaTime()
        let t = overlay.anchorTransform.contentToScreen
        for i in 0...(60 + overshoot) {
            let angle = CGFloat(i) * .pi / 30
            let p = CGPoint(x: point.x + radius * cos(angle), y: point.y + (height ?? radius) * sin(angle))
            let sample = PencilSamplePoint(location: p.applying(t), timestamp: time + Double(i) * 0.008,
                normalizedForce: 0.5, rawForce: 1, maximumPossibleForce: 2,
                altitudeAngle: .pi / 2, azimuthAngle: 0, azimuthUnitVector: .zero, rollAngle: 0, isPredicted: false)
            let phase: PencilStrokePhase = i == 0 ? .began : (i == 60 + overshoot ? .ended : .moved)
            overlay.handlePencilEvent(PencilCaptureEvent(phase: phase, coalescedSamples: [sample],
                                                        predictedSamples: [], primarySample: sample))
        }
    }

    func testTightLoopAroundOneCornerOfSavedTriangleLeavesCircleAlone() throws {
        let viewport = CGRect(x: 0, y: 0, width: 1360, height: 920)
        let transform = CGAffineTransform(a: 1.55, b: 0, c: 0, d: 1.55, tx: -52, ty: -91)
        let anchor = InkAnchorTransform(contentToScreen: transform, screenToContent: transform.inverted(),
                                        visibleContainerClipRect: viewport, isGlobalBlackboard: false)
        let overlay = NotabilityOverlayView(frame: viewport)
        overlay.activeTool = .lasso
        let drawing = try diagram()
        XCTAssertEqual(drawing.strokes.count, 3)
        overlay.syncLayerState(drawing: drawing, tapes: [], textBoxes: [], transform: anchor)
        loop(CGPoint(x: 727, y: 255), radius: 58, height: 70, overshoot: 5, on: overlay)
        XCTAssertEqual(overlay.selectedStrokeIndices, [1])
        loop(CGPoint(x: 430, y: 328), radius: 95, on: overlay)
        XCTAssertEqual(overlay.selectedStrokeIndices, [2])
        loop(CGPoint(x: 444, y: 330), radius: 385, height: 147, on: overlay)
        XCTAssertEqual(overlay.selectedStrokeIndices, [1, 2])
    }

    func testCornerSelectsTheFarSideOfAThreeStrokeTriangleInAPane() throws {
        let frame = CGRect(x: 0, y: 0, width: 920, height: 680)
        let anchor = InkAnchorTransform(contentToScreen: .identity, screenToContent: .identity,
                                        visibleContainerClipRect: frame, isGlobalBlackboard: false)
        let a = CGPoint(x: 120, y: 220), b = CGPoint(x: 760, y: 240), c = CGPoint(x: 428, y: 438)
        let lines: [SnappedShape] = [.line(a, b), .line(b, c), .line(c, a)]
        var strokes = lines.flatMap {
            CanvasStrokeEngine.makeSnappedPKStrokes(shape: $0, startingNear: a,
                brush: CanvasBrushConfiguration(), referenceSamples: [], transform: anchor)
        }
        strokes.append(try XCTUnwrap(diagram().strokes.last))
        let overlay = NotabilityOverlayView(frame: frame)
        overlay.activeTool = .lasso
        var layout = CoursewareScrollLayout(regions: [.init(containerId: "pane", containerRect: frame)])
        layout.registerNew(strokes)
        layout.regions[0].scrollY = 57
        let projected = layout.projected(PKDrawing(strokes: strokes))
        overlay.scrollLayout = layout
        overlay.syncLayerState(drawing: projected, tapes: [], textBoxes: [], transform: anchor)
        loop(CGPoint(x: 727, y: 198), radius: 62, on: overlay)
        XCTAssertEqual(overlay.selectedStrokeIndices, [0, 1, 2])
        overlay.deleteLassoSelection()
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 1)
        XCTAssertEqual(overlay.contentDrawing.strokes.first?.renderBounds, projected.strokes.last?.renderBounds)
    }

    func testPinchOutFromSettledMagnificationRevealsInkBetweenVectorRedraws() throws {
        let canvas = UnifiedInkCanvasView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let circle = try XCTUnwrap(diagram().strokes.last)
        let drawing = PKDrawing(strokes: [circle])
        let zoom = CGAffineTransform(scaleX: 4, y: 4)
        canvas.renderFullDrawing(drawing, transform: zoom)
        XCTAssertTrue(canvas.layer.sublayers?.isEmpty ?? true)

        let firstDelta = CGAffineTransform(scaleX: 0.4, y: 0.4)
        canvas.layer.setAffineTransform(firstDelta)
        canvas.revealInkDuringZoom(drawing, transform: zoom, delta: firstDelta, minimumScale: 1)
        let margin = try XCTUnwrap(canvas.layer.sublayers?.first)
        XCTAssertTrue(margin.frame.applying(firstDelta).intersects(canvas.bounds))
        let image = try XCTUnwrap(margin.contents) as! CGImage
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        XCTAssertTrue(bytes.contains { $0 > 0 }, "松手前，原视口外的笔迹应已有可显示像素")

        func unexpectedRedraw() -> PKDrawing {
            XCTFail("同次捏合应复用已生成的边缘笔迹")
            return drawing
        }
        canvas.layer.setAffineTransform(zoom.inverted())
        canvas.revealInkDuringZoom(unexpectedRedraw(), transform: zoom, delta: zoom.inverted(), minimumScale: 1)
        XCTAssertTrue(margin.superlayer === canvas.layer)
        canvas.layer.setAffineTransform(.identity)
        canvas.renderFullDrawing(drawing, transform: .identity)
        XCTAssertNil(margin.superlayer)
        XCTAssertTrue(canvas.layer.sublayers?.contains { $0.contents != nil } == true)
    }

    func testSelectionRelayoutDoesNotResetScrollingInkBetweenVectorRedraws() async throws {
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <body style="margin:0"><main style="height:2600px">Figure</main></body>
        """
        try await checkScroll(Data(html.utf8), deck: false)
        if let path = ProcessInfo.processInfo.environment["INKBRIDGE_LOCAL_PARALLEL"] {
            try await checkScroll(Data(contentsOf: URL(fileURLWithPath: path)), deck: true)
        }
    }

    private func checkScroll(_ data: Data, deck: Bool) async throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let result = try await store.importData(data, filename: "figure.html")
        guard case .htmlCourseware(let item) = result else { return XCTFail("Import failed") }
        let name = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        parent.addChild(host)
        host.view.frame = CGRect(x: 0, y: 0, width: 1040, height: 720)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed(); window.isHidden = true }
        let web = try XCTUnwrap(find(WKWebView.self, in: host.view))
        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))
        let canvas = try XCTUnwrap(find(UnifiedInkCanvasView.self, in: host.view))
        for _ in 0..<100 {
            if web.url != nil && !web.isLoading && (deck || web.scrollView.contentSize.height > 1400) { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        if deck {
            _ = try await web.evaluateJavaScript("(() => {const a=window.DeckAPI||window.__DECK__; (a.goTo||a.go)(1); window.__inkBridgeForceSync('scroll')})()")
            for _ in 0..<100 {
                if workspace.currentSceneKey == "slide:1" { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(workspace.currentSceneKey, "slide:1")
            web.scrollView.maximumZoomScale = max(web.scrollView.maximumZoomScale, 2)
            web.scrollView.setZoomScale(1.6, animated: false)
        } else {
            XCTAssertGreaterThan(web.scrollView.contentSize.height, 1400)
        }
        try await Task.sleep(for: .milliseconds(150))
        let drawing = try diagram()
        workspace.selectTool(.lasso)
        overlay.onDrawingCommitted?(drawing, "图形")
        loop(CGPoint(x: 430, y: 328), radius: 95, on: overlay)
        XCTAssertEqual(overlay.selectedStrokeIndices, [2])
        let start = try XCTUnwrap(workspace.lassoSelection).screenBounds
        let originalOffset = web.scrollView.contentOffset
        print("Lasso layout check \(workspace.currentSceneKey), zoom \(web.scrollView.zoomScale), y \(start.midY)")
        for y: CGFloat in [37, 108, 52, 179, 19, 0] {
            web.scrollView.contentOffset = CGPoint(x: originalOffset.x, y: originalOffset.y + y)
            let box = try XCTUnwrap(workspace.lassoSelection).screenBounds
            XCTAssertEqual(box.midY, start.midY - y, accuracy: 0.5)
            XCTAssertEqual(start.applying(canvas.layer.affineTransform()).midY, box.midY, accuracy: 0.5)
            // A floating lasso bar invalidates SwiftUI layout as the selection moves.
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            XCTAssertEqual(start.applying(canvas.layer.affineTransform()).midY, box.midY, accuracy: 0.5,
                           "The ink must follow the selection even during same-size view layout")
        }
        web.scrollView.contentOffset = CGPoint(x: 0, y: 70)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(canvas.layer.affineTransform().isIdentity)
        XCTAssertEqual(try XCTUnwrap(workspace.lassoSelection).screenBounds.midY, start.midY - 70, accuracy: 0.5)
        // Catalyst WebKit may reset pinch zoom to 1. Check the transient GPU zoom independently.
        let pinch = CGAffineTransform(a: 1.5, b: 0, c: 0, d: 1.5, tx: -33, ty: -31)
        canvas.layer.setAffineTransform(pinch)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        XCTAssertEqual(canvas.layer.affineTransform(), pinch)
        host.view.frame.size.width = 924
        host.view.layoutIfNeeded()
        XCTAssertEqual(canvas.bounds.size, host.view.bounds.size)
        XCTAssertTrue(canvas.layer.affineTransform().isIdentity)
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 3)
    }

    // MARK: - Video 1: 全局双指缩放/居中/弹性回弹锚定 & 边缘书写不回缩回归测试

    func testNativeZoomResolverTracksZoomOutCenteringAndPresentationBounce() {
        // 1. 捏合缩小 (< 1x) 且 WKContentView 居中偏移（contentOffset = 0, zoomOriginInScroll.x = +192）
        let centeredScale: CGFloat = 0.6
        let contentW: CGFloat = 1000
        let contentH: CGFloat = 2000
        let centeredSnapshot = NativeWebLayerSnapshot(
            modelZoomScale: centeredScale,
            modelContentOffset: .zero,
            scrollBoundsOrigin: .zero,
            scrollFrameOrigin: .zero,
            webFrameOrigin: .zero,
            webFitTransform: .identity,
            hasZoomView: true,
            modelZoomLayerScale: centeredScale,
            activeZoomLayerScale: centeredScale,
            activeZoomLayerPosition: CGPoint(x: 192 + contentW * 0.5 * centeredScale, y: contentH * 0.5 * centeredScale),
            activeZoomLayerAnchorPoint: CGPoint(x: 0.5, y: 0.5),
            activeZoomLayerBounds: CGRect(x: 0, y: 0, width: contentW, height: contentH),
            activeZoomLayerTransform: CGAffineTransform(scaleX: centeredScale, y: centeredScale),
            isUsingPresentationLayer: false
        )
        let centeredResolved = HTMLCoursewareNativeZoomResolver.resolve(snapshot: centeredSnapshot)
        XCTAssertEqual(centeredResolved.nativeZoomScale, 0.6, accuracy: 0.0001)
        XCTAssertEqual(centeredResolved.nativeContentOffset.x, -192, accuracy: 0.01)
        XCTAssertEqual(centeredResolved.nativeContentOffset.y, 0, accuracy: 0.01)
        let centeredTransform = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: HTMLBridgeViewportState(isDocumentScroll: true, viewportWidth: 984, viewportHeight: 720),
            isGlobalBlackboard: false,
            nativeZoomScale: centeredResolved.nativeZoomScale,
            nativeContentOffset: centeredResolved.nativeContentOffset,
            cachedBaseContainerRect: nil,
            viewportBounds: CGRect(x: 0, y: 0, width: 984, height: 720)
        )
        // 右侧空白边距 CSS x=950 在 0.6x 居中缩放下必须严丝合缝落在 192 + 950*0.6 = 762
        let rightMarginScreen = CGPoint(x: 950, y: 240).applying(centeredTransform.contentToScreen)
        XCTAssertEqual(rightMarginScreen.x, 762, accuracy: 0.01)
        XCTAssertEqual(rightMarginScreen.y, 144, accuracy: 0.01)

        // 2. 双指缩小松手进入 isZoomBouncing：模型层已瞬间跳回 1.0x / (0, 0)，但呈现层仍在 0.585x / (-114, -80)
        let bounceScale: CGFloat = 0.585
        let bounceSnapshot = NativeWebLayerSnapshot(
            modelZoomScale: 1.0,
            modelContentOffset: .zero,
            scrollBoundsOrigin: CGPoint(x: -114, y: -80),
            scrollFrameOrigin: .zero,
            webFrameOrigin: .zero,
            webFitTransform: .identity,
            hasZoomView: true,
            modelZoomLayerScale: 1.0,
            activeZoomLayerScale: bounceScale,
            activeZoomLayerPosition: CGPoint(x: contentW * 0.5 * bounceScale, y: contentH * 0.5 * bounceScale),
            activeZoomLayerAnchorPoint: CGPoint(x: 0.5, y: 0.5),
            activeZoomLayerBounds: CGRect(x: 0, y: 0, width: contentW, height: contentH),
            activeZoomLayerTransform: CGAffineTransform(scaleX: bounceScale, y: bounceScale),
            isUsingPresentationLayer: true
        )
        let bounceResolved = HTMLCoursewareNativeZoomResolver.resolve(snapshot: bounceSnapshot)
        XCTAssertEqual(bounceResolved.nativeZoomScale, 0.585, accuracy: 0.0001)
        XCTAssertEqual(bounceResolved.nativeContentOffset.x, -114, accuracy: 0.01)
        XCTAssertEqual(bounceResolved.nativeContentOffset.y, -80, accuracy: 0.01)

        // 3. 放大至 1.6x + Stage Manager fit 缩放 (0.8x) 联合求解
        let fitScale: CGFloat = 0.8
        let zoomInScale: CGFloat = 1.6
        let fitSnapshot = NativeWebLayerSnapshot(
            modelZoomScale: zoomInScale,
            modelContentOffset: CGPoint(x: 240, y: 180),
            scrollBoundsOrigin: CGPoint(x: 240, y: 180),
            scrollFrameOrigin: .zero,
            webFrameOrigin: .zero,
            webFitTransform: CGAffineTransform(scaleX: fitScale, y: fitScale),
            hasZoomView: true,
            modelZoomLayerScale: zoomInScale,
            activeZoomLayerScale: zoomInScale,
            activeZoomLayerPosition: CGPoint(x: contentW * 0.5 * zoomInScale, y: contentH * 0.5 * zoomInScale),
            activeZoomLayerAnchorPoint: CGPoint(x: 0.5, y: 0.5),
            activeZoomLayerBounds: CGRect(x: 0, y: 0, width: contentW, height: contentH),
            activeZoomLayerTransform: CGAffineTransform(scaleX: zoomInScale, y: zoomInScale),
            isUsingPresentationLayer: false
        )
        let fitResolved = HTMLCoursewareNativeZoomResolver.resolve(snapshot: fitSnapshot)
        XCTAssertEqual(fitResolved.nativeZoomScale, zoomInScale * fitScale, accuracy: 0.0001)
        XCTAssertEqual(fitResolved.nativeContentOffset.x, 240 * fitScale, accuracy: 0.01)
        XCTAssertEqual(fitResolved.nativeContentOffset.y, 180 * fitScale, accuracy: 0.01)
    }

    func testNativeZoomResolverFindsRealWKWebViewContentViewEvenWhenScrollDelegateIsNil() {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let scroll = webView.scrollView
        // 回归核心根因：WKScrollView.delegate 返回 _externalDelegate（默认 nil），绝不能依赖 scroll.delegate
        XCTAssertNil(scroll.delegate)

        let resolvedZoomView = HTMLCoursewareNativeZoomResolver.resolveZoomView(
            in: scroll,
            webView: webView
        )
        XCTAssertNotNil(resolvedZoomView, "即使 scrollView.delegate 为 nil，也必须解析出真实的 WKContentView")
        XCTAssertTrue(resolvedZoomView?.superview === scroll)
        XCTAssertEqual(resolvedZoomView?.layer.anchorPoint, .zero)

        scroll.minimumZoomScale = 0.5
        scroll.maximumZoomScale = 3.0
        for (targetZoom, offset) in [(CGFloat(1.8), CGPoint(x: 320, y: 240)), (CGFloat(0.6), CGPoint(x: -180, y: -90))] {
            scroll.setZoomScale(targetZoom, animated: false)
            scroll.contentOffset = offset
            let captured = HTMLCoursewareNativeZoomResolver.captureSnapshot(
                scrollView: scroll,
                webView: webView,
                cachedZoomView: resolvedZoomView
            )
            XCTAssertTrue(captured.snapshot.hasZoomView)
            XCTAssertFalse(captured.snapshot.isUsingPresentationLayer, "无几何 CoreAnimation 时应直读实时模型层避免 1 帧滞后")
            XCTAssertEqual(captured.snapshot.modelZoomLayerScale, targetZoom, accuracy: 0.001)
            let resolved = HTMLCoursewareNativeZoomResolver.resolve(snapshot: captured.snapshot)
            XCTAssertEqual(resolved.nativeZoomScale, targetZoom, accuracy: 0.001)
            XCTAssertEqual(resolved.nativeContentOffset.x, offset.x, accuracy: 0.01)
            XCTAssertEqual(resolved.nativeContentOffset.y, offset.y, accuracy: 0.01)
        }

        // 结构兜底验证：即使 webView == nil 且 delegate == nil，也能跳过滚动条与无缩放浮层，精确命中内容子视图
        let plainScroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let contentSubview = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 2400))
        contentSubview.layer.anchorPoint = .zero
        contentSubview.layer.position = .zero
        contentSubview.isUserInteractionEnabled = true
        let unscaledOverlay = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        unscaledOverlay.isUserInteractionEnabled = false
        let indicator = UIImageView(frame: CGRect(x: 1018, y: 0, width: 6, height: 200))
        plainScroll.addSubview(indicator)
        plainScroll.addSubview(unscaledOverlay)
        plainScroll.addSubview(contentSubview)
        XCTAssertTrue(
            HTMLCoursewareNativeZoomResolver.resolveZoomView(in: plainScroll, webView: nil) === contentSubview
        )

        // 几何动画精确过滤：bounds/transform/position/group 返回 true；backgroundColor/opacity 返回 false
        let testLayer = CALayer()
        XCTAssertFalse(HTMLCoursewareNativeZoomResolver.hasGeometryAnimation(on: testLayer))

        let bgAnim = CABasicAnimation(keyPath: "backgroundColor")
        bgAnim.duration = 0.3
        testLayer.add(bgAnim, forKey: "backgroundColor")
        XCTAssertFalse(HTMLCoursewareNativeZoomResolver.hasGeometryAnimation(on: testLayer), "backgroundColor 动画不得误触发呈现层追踪")

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.duration = 0.3
        testLayer.add(opacityAnim, forKey: "opacity")
        XCTAssertFalse(HTMLCoursewareNativeZoomResolver.hasGeometryAnimation(on: testLayer))

        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.duration = 0.3
        testLayer.add(transformAnim, forKey: "transform")
        XCTAssertTrue(HTMLCoursewareNativeZoomResolver.hasGeometryAnimation(on: testLayer))

        testLayer.removeAllAnimations()
        let group = CAAnimationGroup()
        let boundsAnim = CABasicAnimation(keyPath: "bounds.origin")
        group.animations = [opacityAnim, boundsAnim]
        group.duration = 0.3
        testLayer.add(group, forKey: "bounceGroup")
        XCTAssertTrue(HTMLCoursewareNativeZoomResolver.hasGeometryAnimation(on: testLayer))
    }

    func testNativeZoomResolverBounceBackAndPostZoomEndInvariance() {
        let viewport = HTMLBridgeViewportState(isDocumentScroll: true, viewportWidth: 1280, viewportHeight: 960)
        let viewportBounds = CGRect(x: 0, y: 0, width: 1280, height: 960)
        let contentBounds = CGRect(x: 0, y: 0, width: 1280, height: 3200)

        // 1. 精确复现录屏 v_220635.mp4 的双指缩小松手回弹序列（模型层已跳回 1.0x / (0,0)，呈现层按弹簧曲线插值）
        //    anchorPoint = .zero（WKContentView 真实锚点）
        let axisTop = CGPoint(x: 624, y: 464)
        let axisBottom = CGPoint(x: 624, y: 608)
        let hyperbolaPt = CGPoint(x: 1058, y: 448)
        let bounceFrames: [(scale: CGFloat, scrollOrigin: CGPoint)] = [
            (0.561, CGPoint(x: -226, y: -112)),
            (0.719, CGPoint(x: -142, y: -73)),
            (0.971, CGPoint(x: -17, y: -9)),
            (1.000, .zero)
        ]

        var prevTransform = CGAffineTransform.identity
        for frame in bounceFrames {
            let snap = NativeWebLayerSnapshot(
                modelZoomScale: 1.0,
                modelContentOffset: .zero,
                scrollBoundsOrigin: frame.scrollOrigin,
                scrollFrameOrigin: .zero,
                webFrameOrigin: .zero,
                webFitTransform: .identity,
                hasZoomView: true,
                modelZoomLayerScale: 1.0,
                activeZoomLayerScale: frame.scale,
                activeZoomLayerPosition: .zero,
                activeZoomLayerAnchorPoint: .zero,
                activeZoomLayerBounds: contentBounds,
                activeZoomLayerTransform: CGAffineTransform(scaleX: frame.scale, y: frame.scale),
                isUsingPresentationLayer: frame.scale < 1.0
            )
            let resolved = HTMLCoursewareNativeZoomResolver.resolve(snapshot: snap)
            let anchor = InkAnchorEngine.computeNativeWebViewTransform(
                viewport: viewport,
                isGlobalBlackboard: false,
                nativeZoomScale: resolved.nativeZoomScale,
                nativeContentOffset: resolved.nativeContentOffset,
                cachedBaseContainerRect: nil,
                viewportBounds: viewportBounds
            )

            // 必须同时按 frame.scale 等比缩放并叠加 -scrollOrigin，绝不可回退到 1.0x 导致 axisX 爆炸到 850
            let mappedTop = axisTop.applying(anchor.contentToScreen)
            let mappedBottom = axisBottom.applying(anchor.contentToScreen)
            let mappedHyp = hyperbolaPt.applying(anchor.contentToScreen)
            XCTAssertEqual(mappedTop.x, axisTop.x * frame.scale - frame.scrollOrigin.x, accuracy: 0.01)
            XCTAssertEqual(mappedTop.y, axisTop.y * frame.scale - frame.scrollOrigin.y, accuracy: 0.01)
            XCTAssertEqual(mappedBottom.y - mappedTop.y, 144.0 * frame.scale, accuracy: 0.01)
            XCTAssertEqual(mappedHyp.x, hyperbolaPt.x * frame.scale - frame.scrollOrigin.x, accuracy: 0.01)
            XCTAssertEqual(mappedHyp.y, hyperbolaPt.y * frame.scale - frame.scrollOrigin.y, accuracy: 0.01)

            // 验证 GPU delta 增量矩阵链与直接矢量重绘 0.00px 等价
            let delta = prevTransform.inverted().concatenating(anchor.contentToScreen)
            let viaGPU = axisTop.applying(prevTransform).applying(delta)
            XCTAssertEqual(viaGPU.x, mappedTop.x, accuracy: 0.01)
            XCTAssertEqual(viaGPU.y, mappedTop.y, accuracy: 0.01)
            prevTransform = anchor.contentToScreen
        }

        // 2. 放大超限 (> maximumZoomScale 5.0x) 松手回弹：5.8x -> 5.0x
        let overZoomBounce = NativeWebLayerSnapshot(
            modelZoomScale: 5.0,
            modelContentOffset: CGPoint(x: 1200, y: 1800),
            scrollBoundsOrigin: CGPoint(x: 1450, y: 2100),
            scrollFrameOrigin: .zero,
            webFrameOrigin: .zero,
            webFitTransform: .identity,
            hasZoomView: true,
            modelZoomLayerScale: 5.0,
            activeZoomLayerScale: 5.8,
            activeZoomLayerPosition: .zero,
            activeZoomLayerAnchorPoint: .zero,
            activeZoomLayerBounds: contentBounds,
            activeZoomLayerTransform: CGAffineTransform(scaleX: 5.8, y: 5.8),
            isUsingPresentationLayer: true
        )
        let overResolved = HTMLCoursewareNativeZoomResolver.resolve(snapshot: overZoomBounce)
        XCTAssertEqual(overResolved.nativeZoomScale, 5.8, accuracy: 0.0001)
        XCTAssertEqual(overResolved.nativeContentOffset.x, 1450, accuracy: 0.01)
        XCTAssertEqual(overResolved.nativeContentOffset.y, 2100, accuracy: 0.01)

        // 3. scrollViewDidEndZooming 结束重栅格化 + Stage Manager 窄窗 fitScale = 0.75：任意缩放/滚动下往返 0px 漂移
        let fitScale: CGFloat = 0.75
        for settledZoom: CGFloat in [0.7, 1.0, 1.25, 2.4, 3.0] {
            let offset = CGPoint(x: settledZoom >= 1 ? 380 * (settledZoom - 1) : -120, y: 420 * settledZoom)
            let settledSnap = NativeWebLayerSnapshot(
                modelZoomScale: settledZoom,
                modelContentOffset: offset,
                scrollBoundsOrigin: offset,
                scrollFrameOrigin: .zero,
                webFrameOrigin: .zero,
                webFitTransform: CGAffineTransform(scaleX: fitScale, y: fitScale),
                hasZoomView: true,
                modelZoomLayerScale: settledZoom,
                activeZoomLayerScale: settledZoom,
                activeZoomLayerPosition: .zero,
                activeZoomLayerAnchorPoint: .zero,
                activeZoomLayerBounds: contentBounds,
                activeZoomLayerTransform: CGAffineTransform(scaleX: settledZoom, y: settledZoom),
                isUsingPresentationLayer: false
            )
            let res = HTMLCoursewareNativeZoomResolver.resolve(snapshot: settledSnap)
            let anchor = InkAnchorEngine.computeNativeWebViewTransform(
                viewport: viewport,
                isGlobalBlackboard: false,
                nativeZoomScale: res.nativeZoomScale,
                nativeContentOffset: res.nativeContentOffset,
                cachedBaseContainerRect: nil,
                viewportBounds: viewportBounds
            )
            let screen = hyperbolaPt.applying(anchor.contentToScreen)
            let expectedX = (hyperbolaPt.x * settledZoom - offset.x) * fitScale
            let expectedY = (hyperbolaPt.y * settledZoom - offset.y) * fitScale
            XCTAssertEqual(screen.x, expectedX, accuracy: 0.001)
            XCTAssertEqual(screen.y, expectedY, accuracy: 0.001)
            let roundTrip = screen.applying(anchor.screenToContent)
            XCTAssertEqual(roundTrip.x, hyperbolaPt.x, accuracy: 0.001)
            XCTAssertEqual(roundTrip.y, hyperbolaPt.y, accuracy: 0.001)
        }
    }

    func testEdgeWritingTailPreservationAndPredictedOvershootClamping() {
        let now = CACurrentMediaTime()
        func sample(_ x: CGFloat, _ y: CGFloat, dt: TimeInterval, force: CGFloat) -> PencilSamplePoint {
            PencilSamplePoint(
                location: CGPoint(x: x, y: y),
                timestamp: now + dt,
                normalizedForce: force,
                rawForce: force * 4.0,
                maximumPossibleForce: 4.0,
                altitudeAngle: .pi / 2,
                azimuthAngle: 0,
                azimuthUnitVector: .zero,
                rollAngle: 0,
                isPredicted: false
            )
        }

        // 1. 笔尖顺势划向右侧边缘（共线且压感平缓降至 0.0016）：StrokeTailTrimmer 不应裁切缩回
        let edgeSwipeSamples: [PencilSamplePoint] = [
            sample(910, 220, dt: 0.000, force: 0.30),
            sample(922, 220, dt: 0.004, force: 0.30),
            sample(934, 220, dt: 0.008, force: 0.25),
            sample(944, 220, dt: 0.012, force: 0.12),
            sample(952, 220, dt: 0.016, force: 0.0018),
            sample(958, 220, dt: 0.020, force: 0.0015)
        ]
        let keptForward = StrokeTailTrimmer.trimmedCount(samples: edgeSwipeSamples, isSnapped: false, isRuler: false)
        XCTAssertEqual(keptForward, edgeSwipeSamples.count, "顺势划向屏幕边缘的共线收锋不应被裁剪缩回")

        // 2. 低力 >48° 急折微钩仍应被规则 B 干净裁除
        let hookedSamples: [PencilSamplePoint] = [
            sample(300, 220, dt: 0.000, force: 0.30),
            sample(312, 220, dt: 0.004, force: 0.30),
            sample(324, 220, dt: 0.008, force: 0.30),
            sample(336, 220, dt: 0.012, force: 0.28),
            sample(334, 225, dt: 0.016, force: 0.006)
        ]
        let keptHook = StrokeTailTrimmer.trimmedCount(samples: hookedSamples, isSnapped: false, isRuler: false)
        XCTAssertEqual(keptHook, 4, "抬笔低力急折微钩应继续由规则 B 裁除")

        // 3. 临近右边缘时的预测超前衰减与越界钳制
        let viewport = CGRect(x: 0, y: 0, width: 960, height: 720)
        let overshootPredicted = [
            sample(962, 220, dt: 0.024, force: 0.2),
            sample(972, 220, dt: 0.028, force: 0.2)
        ]
        let clampedNearEdge = NotabilityOverlayView.clampPredictedSamplesForEdgeAndOvershoot(
            overshootPredicted,
            from: CGPoint(x: 952, y: 220),
            in: viewport
        )
        for pt in clampedNearEdge {
            XCTAssertLessThanOrEqual(pt.location.x, viewport.maxX)
            XCTAssertLessThanOrEqual(pt.location.x - 952, 3.2)
        }

        // 4. 端到端右边缘手写落盘（x = 910 -> 959）：抬笔后实际落盘笔迹须抵达右边缘，不得回缩
        let overlay = NotabilityOverlayView(frame: viewport)
        overlay.activeTool = .pen
        overlay.inkStabilization = 0.24
        let anchor = InkAnchorTransform(contentToScreen: .identity, screenToContent: .identity,
                                        visibleContainerClipRect: .zero, isGlobalBlackboard: false)
        overlay.syncLayerState(drawing: PKDrawing(), tapes: [], textBoxes: [], transform: anchor)
        let strokePoints: [CGFloat] = [910, 920, 930, 940, 948, 954, 959]
        for (i, x) in strokePoints.enumerated() {
            let s = sample(x, 220, dt: Double(i) * 0.008, force: i == strokePoints.count - 1 ? 0.05 : 0.30)
            let phase: PencilStrokePhase = i == 0 ? .began : (i == strokePoints.count - 1 ? .ended : .moved)
            overlay.handlePencilEvent(PencilCaptureEvent(phase: phase, coalescedSamples: [s], predictedSamples: [], primarySample: s))
        }
        guard let committed = overlay.contentDrawing.strokes.first else {
            return XCTFail("右边缘笔迹必须成功提交")
        }
        XCTAssertGreaterThanOrEqual(committed.renderBounds.maxX, 956.5, "右边缘落盘笔迹不得回缩远离屏幕右缘")
    }

    // MARK: - Video 2: 套索拖动免旧分栏裁切 + 释放重锚定 + 整组防分裂 + 一步撤销

    private func makeLineStroke(from a: CGPoint, to b: CGPoint, seed: UInt32) -> PKStroke {
        let now = Date()
        let pts = stride(from: 0, through: 8, by: 1).map { i -> PKStrokePoint in
            let t = CGFloat(i) / 8.0
            return PKStrokePoint(
                location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t),
                timeOffset: TimeInterval(i) * 0.004,
                size: CGSize(width: 3, height: 3),
                opacity: 1,
                force: 0.5,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        return PKStroke(
            ink: PKInk(.pen, color: .systemRed),
            path: PKStrokePath(controlPoints: pts, creationDate: now),
            transform: .identity,
            mask: nil,
            randomSeed: seed
        )
    }

    func testCoursewareScrollLayoutLassoDragUnclipsAndReanchorsCohesively() {
        let figCard = HTMLBridgeScrollRegion(
            containerId: "fig-1-1",
            containerRect: CGRect(x: 100, y: 140, width: 460, height: 300),
            scrollX: 0,
            scrollY: 60
        )
        let lowerPane = HTMLBridgeScrollRegion(
            containerId: "pane-lower",
            containerRect: CGRect(x: 100, y: 500, width: 460, height: 220),
            scrollX: 0,
            scrollY: 45
        )

        // 复现视频 2：抛物线主体在图 1-1 上方（文档空间），x 轴在图 1-1 内部（绑定 fig-1-1），卡片内另有一条未选中笔迹
        let parabola = makeLineStroke(from: CGPoint(x: 240, y: 60), to: CGPoint(x: 340, y: 130), seed: 101)
        let xAxis = makeLineStroke(from: CGPoint(x: 200, y: 185), to: CGPoint(x: 420, y: 185), seed: 102)
        let bystander = makeLineStroke(from: CGPoint(x: 150, y: 260), to: CGPoint(x: 220, y: 260), seed: 103)

        var layout = CoursewareScrollLayout(regions: [figCard, lowerPane])
        layout.registerNew([parabola, xAxis, bystander])
        XCTAssertNil(layout.clip(for: parabola))
        XCTAssertEqual(layout.clip(for: xAxis), figCard.containerRect)
        XCTAssertEqual(layout.clip(for: bystander), figCard.containerRect)

        // 1. 拖动预览期间：被拖动的 x 轴免旧分栏裁切，未选中的 bystander 保持原裁切
        let dragShift = CGAffineTransform(translationX: 80, y: 280)
        let movedParabola = InkLasso.changed(parabola, by: dragShift)
        let movedXAxis = InkLasso.changed(xAxis, by: dragShift)
        layout.setPreviewUnclipped([movedParabola, movedXAxis])
        XCTAssertNil(layout.clip(for: movedXAxis), "拖动预览期间不得被旧分栏 clipRect 裁切")
        XCTAssertEqual(layout.clip(for: bystander), figCard.containerRect, "未选中的分栏笔迹应保留原裁剪框")
        layout.clearPreviewUnclipped()

        // 2. 释放落入空白文档区（y ≈ 340..465 跨出图 1-1 下边界至空白带或完全位于文档区）：重锚定清除旧绑定
        let docShift = CGAffineTransform(translationX: 520, y: 200)
        let docParabola = InkLasso.changed(parabola, by: docShift)
        let docXAxis = InkLasso.changed(xAxis, by: docShift)
        let beforeSnapshot = layout.strokeAnchorSnapshot
        layout.reanchor([docParabola, docXAxis])
        XCTAssertNil(layout.clip(for: docParabola))
        XCTAssertNil(layout.clip(for: docXAxis), "落入文档区后必须清除旧 fig-1-1 绑定与裁切")

        // 图 1-1 继续滚动后，已移出的 x 轴绝不跟旧卡片漂移或分离
        layout.regions[0].scrollY = 180
        let projectedDoc = layout.projected(PKDrawing(strokes: [docParabola, docXAxis, bystander]))
        let gapY = projectedDoc.strokes[1].renderBounds.midY - projectedDoc.strokes[0].renderBounds.midY
        let expectedGapY = docXAxis.renderBounds.midY - docParabola.renderBounds.midY
        XCTAssertEqual(gapY, expectedGapY, accuracy: 0.01, "移出后的曲线与坐标轴相对位置必须零分离")

        // 3. 撤销快照恢复：精确还原回 fig-1-1 锚定
        layout.restoreStrokeAnchors(beforeSnapshot)
        XCTAssertEqual(layout.scrollAnchor(for: xAxis)?.containerId, "fig-1-1")

        // 4. 拖入另一已滚动分栏 lowerPane：整组重锚定至 lowerPane 当前 contentOrigin，零跳变并跟随新分栏滚动
        let toLowerShift = CGAffineTransform(translationX: 0, y: 470)
        let lowerParabola = InkLasso.changed(parabola, by: toLowerShift) // y: 530..600 (in lowerPane 500..720)
        let lowerXAxis = InkLasso.changed(xAxis, by: toLowerShift)       // y: 655 (in lowerPane 500..720)
        layout.reanchor([lowerParabola, lowerXAxis])
        XCTAssertEqual(layout.scrollAnchor(for: lowerParabola)?.containerId, "pane-lower")
        XCTAssertEqual(layout.scrollAnchor(for: lowerXAxis)?.containerId, "pane-lower")
        XCTAssertEqual(layout.clip(for: lowerXAxis), lowerPane.containerRect)
        let storedLower = layout.stored(PKDrawing(strokes: [lowerParabola, lowerXAxis]))
        XCTAssertEqual(storedLower.strokes[1].renderBounds.midY, lowerXAxis.renderBounds.midY, accuracy: 0.01)
        layout.regions[1].scrollY = 95 // 向下多滚 50pt
        let scrolledLower = layout.projected(storedLower)
        XCTAssertEqual(scrolledLower.strokes[0].renderBounds.midY, lowerParabola.renderBounds.midY - 50, accuracy: 0.5)
        XCTAssertEqual(scrolledLower.strokes[1].renderBounds.midY, lowerXAxis.renderBounds.midY - 50, accuracy: 0.5)

        // 5. 跨分栏/文档边界落点（抛物线在文档区 y=420..490，x 轴在 lowerPane y=545）：整组防分裂统一归属文档空间
        let straddleShift = CGAffineTransform(translationX: 0, y: 360)
        let straddleParabola = InkLasso.changed(parabola, by: straddleShift) // y: 420..490 (outside lowerPane 500..720, partly outside fig-1-1)
        let straddleXAxis = InkLasso.changed(xAxis, by: straddleShift)       // y: 545 (inside lowerPane)
        layout.regions[0].containerRect = CGRect(x: 100, y: 140, width: 460, height: 240) // ends at 380
        layout.reanchor([straddleParabola, straddleXAxis])
        XCTAssertNil(layout.scrollAnchor(for: straddleParabola))
        XCTAssertNil(layout.scrollAnchor(for: straddleXAxis), "跨分栏与文档边界的组合图形不得被劈裂绑定")
    }

    func testLassoDragOutOfScrolledPaneKeepsSelectionIntactAndSupportsOneStepUndoRedo() async throws {
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;height:1400px}
        .card{position:absolute;left:80px;top:160px;width:460px;height:280px;overflow:auto}
        .inner{height:900px}</style></head>
        <body><div class="card" data-ink-scroll-region><div class="inner">Fig 1-1</div></div></body></html>
        """
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let result = try await store.importData(Data(html.utf8), filename: "lasso-reanchor.html")
        guard case .htmlCourseware(let item) = result else { return XCTFail("Import failed") }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        parent.addChild(host)
        host.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed(); window.isHidden = true }

        let web = try XCTUnwrap(find(WKWebView.self, in: host.view))
        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))
        let canvas = try XCTUnwrap(find(UnifiedInkCanvasView.self, in: host.view))

        for _ in 0..<100 {
            if web.url != nil && !web.isLoading && !overlay.scrollLayout.regions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertFalse(overlay.scrollLayout.regions.isEmpty)
        XCTAssertEqual(host.preferredScreenEdgesDeferringSystemGestures, .all)

        // 先将卡片滚动 40px，然后分别在卡片上方（文档空间）和卡片内部各画一笔
        _ = try await web.evaluateJavaScript("(() => { const c = document.querySelector('.card'); c.scrollTop = 40; window.__inkBridgeForceSync('scroll'); })()")
        for _ in 0..<80 {
            if overlay.scrollLayout.regions.first?.scrollY == 40 { break }
            try await Task.sleep(for: .milliseconds(30))
        }

        let topStroke = makeLineStroke(from: CGPoint(x: 200, y: 110), to: CGPoint(x: 320, y: 130), seed: 501)
        let inCardAxis = makeLineStroke(from: CGPoint(x: 180, y: 210), to: CGPoint(x: 340, y: 210), seed: 502)
        overlay.onIncrementalStrokesCommitted?([topStroke], PKDrawing(strokes: [topStroke]), "手写笔迹")
        overlay.onIncrementalStrokesCommitted?([inCardAxis], PKDrawing(strokes: [topStroke, inCardAxis]), "手写笔迹")
        overlay.syncLayerState(
            drawing: PKDrawing(strokes: [topStroke, inCardAxis]),
            tapes: [],
            textBoxes: [],
            transform: overlay.anchorTransform
        )
        XCTAssertNil(canvas.scrollLayout.clip(for: topStroke))
        XCTAssertNotNil(canvas.scrollLayout.clip(for: inCardAxis))

        // 套索同时框选两笔
        workspace.selectTool(.lasso)
        loop(CGPoint(x: 260, y: 165), radius: 130, height: 95, on: overlay)
        XCTAssertEqual(overlay.selectedStrokeIndices, [0, 1])

        // 将两笔向下拖出卡片（dy = +340 -> y=450 & y=550，完全离开 160..440 卡片区域）
        let shift = CGAffineTransform(translationX: 0, y: 340)
        let movedTop = InkLasso.changed(topStroke, by: shift)
        let movedAxis = InkLasso.changed(inCardAxis, by: shift)
        let movedDrawing = PKDrawing(strokes: [movedTop, movedAxis])
        overlay.onTransformPreviewStrokesChanged?([movedTop, movedAxis])
        XCTAssertNil(canvas.scrollLayout.clip(for: movedAxis), "拖动预览期间画布瓦片渲染不得被旧卡片裁切")

        overlay.onTransformPreviewStrokesChanged?([])
        overlay.onDrawingCommittedWithReanchor?(movedDrawing, "移动选中笔迹", Set([0, 1]))

        // 释放后：x 轴旧锚点已清除、选区框保留不消失、旧卡片继续滚动不再拉走 x 轴
        XCTAssertNil(canvas.scrollLayout.clip(for: movedAxis))
        XCTAssertEqual(overlay.selectedStrokeIndices, [0, 1], "释放后有效选区不得被误清")
        XCTAssertEqual(overlay.contentDrawing.strokes[1].renderBounds.midY, 550, accuracy: 1.0)

        _ = try await web.evaluateJavaScript("(() => { const c = document.querySelector('.card'); c.scrollTop = 140; window.__inkBridgeForceSync('scroll'); })()")
        for _ in 0..<80 {
            if overlay.scrollLayout.regions.first?.scrollY == 140 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(overlay.contentDrawing.strokes[1].renderBounds.midY, 550, accuracy: 1.0, "移出卡片后旧卡片滚动不得再影响已移出笔迹")

        // 复制选中笔迹：不得与原笔迹产生 StrokeKey 冲突
        overlay.duplicateLassoSelection()
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 4)
        XCTAssertNotEqual(overlay.contentDrawing.strokes[1].randomSeed, overlay.contentDrawing.strokes[3].randomSeed)

        // 撤销复制 -> 回到 2 笔；再一步撤销移动 -> 恢复至卡片内并恢复 fig 滚动锚点（卡片已多滚 100px，所以投影 y=210-100=110！）
        host.performUndo()
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 2)
        host.performUndo()
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 2)
        XCTAssertNotNil(canvas.scrollLayout.clip(for: overlay.contentDrawing.strokes[1]), "一步撤销必须恢复旧分栏锚定")
        XCTAssertEqual(overlay.contentDrawing.strokes[1].renderBounds.midY, 110, accuracy: 1.5, "撤销回旧分栏后应立即遵循该分栏当前滚动位置")

        // 重做移动 -> 重新回到文档区 y=550 且无分栏裁剪
        host.performRedo()
        XCTAssertNil(canvas.scrollLayout.clip(for: overlay.contentDrawing.strokes[1]))
        XCTAssertEqual(overlay.contentDrawing.strokes[1].renderBounds.midY, 550, accuracy: 1.5)
    }

    func testScrollRegionBoundaryOverflowAndCohesiveAIBatchAvoidSilentClipping() {
        let pane = HTMLBridgeScrollRegion(
            containerId: "card-fig",
            containerRect: CGRect(x: 100, y: 140, width: 420, height: 280), // maxX = 520
            scrollX: 0,
            scrollY: 30
        )
        var layout = CoursewareScrollLayout(regions: [pane])

        // 1. 仍在分栏内或贴边 4pt（<= boundaryTolerance 6pt）的笔画正常绑定至分栏
        let insideStroke = makeLineStroke(from: CGPoint(x: 200, y: 220), to: CGPoint(x: 340, y: 220), seed: 801)
        let grazingStroke = makeLineStroke(from: CGPoint(x: 420, y: 240), to: CGPoint(x: 524, y: 240), seed: 802)
        layout.registerNew([insideStroke, grazingStroke])
        XCTAssertEqual(layout.scrollAnchor(for: insideStroke)?.containerId, "card-fig")
        XCTAssertEqual(layout.scrollAnchor(for: grazingStroke)?.containerId, "card-fig")

        // 2. 单笔从分栏内划出右边缘（60% 在分栏内 x=400..520，40% 伸出右缘至 x=600，超出 80pt > 18pt）：
        // 绝不强行锁入分栏导致抬笔瞬间被 clipRect 拦腰裁没
        let protrudingSingle = makeLineStroke(from: CGPoint(x: 400, y: 260), to: CGPoint(x: 600, y: 260), seed: 803)
        layout.registerNew([protrudingSingle])
        XCTAssertNil(layout.scrollAnchor(for: protrudingSingle), "明显伸出分栏外的单笔必须保留在文档空间防裁切")
        XCTAssertNil(layout.clip(for: protrudingSingle))

        // 3. Skydive 整批笔迹跨分栏右边缘（前两笔完全在分栏内，后一笔落在分栏外右侧边距）：
        // cohesiveGroup: true 必须将整批保持在文档空间，不得劈裂成一半绑定分栏、一半文档空间
        let aiPartInsideA = makeLineStroke(from: CGPoint(x: 380, y: 300), to: CGPoint(x: 440, y: 300), seed: 804)
        let aiPartInsideB = makeLineStroke(from: CGPoint(x: 450, y: 300), to: CGPoint(x: 505, y: 300), seed: 805)
        let aiPartOutside = makeLineStroke(from: CGPoint(x: 540, y: 300), to: CGPoint(x: 610, y: 300), seed: 806)
        layout.registerNew([aiPartInsideA, aiPartInsideB, aiPartOutside], cohesiveGroup: true)
        XCTAssertNil(layout.scrollAnchor(for: aiPartInsideA), "跨分栏边缘的 AI 批次不得被劈裂绑定")
        XCTAssertNil(layout.scrollAnchor(for: aiPartInsideB))
        XCTAssertNil(layout.scrollAnchor(for: aiPartOutside))
        XCTAssertNil(layout.clip(for: aiPartInsideA))

        // 4. Skydive 整批笔迹完全干净落入同一分栏内：整批统一绑定该分栏以跟随分栏滚动
        let aiCleanA = makeLineStroke(from: CGPoint(x: 180, y: 340), to: CGPoint(x: 260, y: 340), seed: 807)
        let aiCleanB = makeLineStroke(from: CGPoint(x: 270, y: 340), to: CGPoint(x: 350, y: 340), seed: 808)
        layout.registerNew([aiCleanA, aiCleanB], cohesiveGroup: true)
        XCTAssertEqual(layout.scrollAnchor(for: aiCleanA)?.containerId, "card-fig")
        XCTAssertEqual(layout.scrollAnchor(for: aiCleanB)?.containerId, "card-fig")
        XCTAssertEqual(layout.clip(for: aiCleanA), pane.containerRect)
    }

    // MARK: - 便签全宽顶栏拖移、揭开态折叠胶条拖移与 Skydive 即刻追加笔迹刷新回归测试

    func testStickyNoteFullHeaderAndPeeledStripDragHitAreasAndScrollYield() {
        let note = StickyNoteAnnotation(
            rect: CGRect(x: 100, y: 120, width: 280, height: 224),
            style: .warmButter,
            title: "微积分推导",
            author: .skydive
        )
        let hostScroll = PageScrollView(frame: CGRect(x: 0, y: 0, width: 800, height: 1000))
        let card = StickyNoteCardView(annotation: note, scale: 1.0)
        card.frame = card.resolvedDisplayFrame(fromUnpeeledScreenFrame: note.rect, isPeeled: false)
        hostScroll.addSubview(card)
        card.setNeedsLayout()
        card.layoutIfNeeded()

        // 1. 展开态：顶栏高度在 34–38pt 且触控热区 >= 36pt，绝不向下侵入纸面书写区
        let headerFrame = card.testHeaderBarView.frame
        let bodyFrame = card.testBodyContainerView.frame
        XCTAssertGreaterThanOrEqual(headerFrame.height, 34.0)
        XCTAssertLessThanOrEqual(headerFrame.height, 38.0)
        XCTAssertGreaterThanOrEqual(headerFrame.height + StickyNoteCardView.headerTopHitOutset, 36.0)
        XCTAssertEqual(bodyFrame.minY, headerFrame.maxY, accuracy: 0.5, "顶栏不得遮挡纸面书写区域")
        XCTAssertFalse(card.testTitleField.isUserInteractionEnabled, "非编辑态标题输入框不得吞噬顶栏拖动手势")

        // 2. 展开态整条顶栏除右侧 4 个功能按钮外，任意处（左侧图标、标题左/中/右、空白区、上缘热区）全部命中 headerBar 且可拖动
        let firstButtonMinX = card.testHeaderActionButtons.map(\.frame.minX).min() ?? 160
        let sampleXs: [CGFloat] = [6, 14, 30, (30 + firstButtonMinX) * 0.5, firstButtonMinX - 8]
        for x in sampleXs {
            for y: CGFloat in [-2, 4, headerFrame.midY, headerFrame.maxY - 2] {
                let pt = CGPoint(x: x, y: y)
                let hit = card.hitTest(pt, with: nil)
                XCTAssertTrue(hit === card.testHeaderBarView, "展开态顶栏点 \(pt) 必须直达 headerBar 而非被 titleField 拦截，实际命中: \(String(describing: hit))")
                XCTAssertTrue(card.isPointInDraggableChrome(pt), "展开态顶栏非按钮点 \(pt) 必须属于可拖动区域")
            }
        }

        // 3. 右侧 4 个功能按钮必须精确命中各自 UIButton 且不属于拖动区（轻点 100% 灵敏不误触发拖动）
        XCTAssertEqual(card.testHeaderActionButtons.count, 4)
        for button in card.testHeaderActionButtons {
            let centerInCard = card.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
            let hit = card.hitTest(centerInCard, with: nil)
            XCTAssertTrue(hit === button, "顶栏功能按钮必须精确命中自身 UIButton")
            XCTAssertFalse(card.isPointInDraggableChrome(centerInCard), "顶栏功能按钮不得误判定为拖动区")
        }

        // 4. 外层 UIScrollView.panGestureRecognizer 必须等待便签顶栏拖动手势失败，且不并发识别
        XCTAssertTrue(
            card.gestureRecognizer(card.testHeaderPanGesture, shouldBeRequiredToFailBy: hostScroll.panGestureRecognizer),
            "外层 UIScrollView.panGestureRecognizer 必须等待便签顶栏拖动手势失败"
        )
        XCTAssertFalse(
            card.gestureRecognizer(card.testHeaderPanGesture, shouldRecognizeSimultaneouslyWith: hostScroll.panGestureRecognizer)
        )

        // 5. 缩小缩放比例（0.65x）时视觉顶栏 >= 34pt，叠加顶边外扩热区仍 >= 36pt
        card.update(
            annotation: note,
            screenFrame: CGRect(x: 65, y: 78, width: 280 * 0.65, height: 224 * 0.65),
            scale: 0.65
        )
        XCTAssertGreaterThanOrEqual(card.testHeaderBarView.frame.height, 34.0)
        XCTAssertGreaterThanOrEqual(card.testHeaderBarView.frame.height + StickyNoteCardView.headerTopHitOutset, 36.0)

        // 6. 揭开态：整条折叠胶条高 >= 36pt，任意位置均可拖动且轻点盖回与拖动互斥不打架
        var peeledNote = note
        peeledNote.isPeeled = true
        let peeledCard = StickyNoteCardView(annotation: peeledNote, scale: 1.0)
        peeledCard.frame = peeledCard.resolvedDisplayFrame(fromUnpeeledScreenFrame: note.rect, isPeeled: true)
        hostScroll.addSubview(peeledCard)
        peeledCard.setNeedsLayout()
        peeledCard.layoutIfNeeded()

        let stripFrame = peeledCard.testPeeledStripView.frame
        XCTAssertGreaterThanOrEqual(stripFrame.height, 36.0, "揭开态折叠胶条高度必须 >= 36pt")
        for x: CGFloat in [10, stripFrame.width * 0.35, stripFrame.midX, stripFrame.width * 0.78, stripFrame.width - 14] {
            let pt = CGPoint(x: x, y: stripFrame.midY)
            XCTAssertTrue(peeledCard.hitTest(pt, with: nil) === peeledCard.testPeeledStripView, "揭开态胶条点 \(pt) 必须直达 peeledStripView")
            XCTAssertTrue(peeledCard.isPointInDraggableChrome(pt), "揭开态胶条点 \(pt) 必须支持直接拖动挪位置")
        }
        XCTAssertTrue(
            peeledCard.gestureRecognizer(peeledCard.testPeeledPanGesture, shouldBeRequiredToFailBy: hostScroll.panGestureRecognizer),
            "揭开态胶条拖动手势必须优先于外层 UIScrollView 滚动"
        )
        XCTAssertEqual(peeledCard.testPeeledPanGesture.maximumNumberOfTouches, 1)
        XCTAssertEqual(peeledCard.testPeeledTapGesture.numberOfTapsRequired, 1)
    }

    func testStickyNoteCreateEmptyThenImmediateAppendLocalStrokesRefreshesAndSupportsUndoRedo() async throws {
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <body style="margin:0"><main style="height:1800px">Calculus</main></body>
        """
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let result = try await store.importData(Data(html.utf8), filename: "sticky-immediate-ink.html")
        guard case .htmlCourseware(let item) = result else { return XCTFail("Import failed") }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        parent.addChild(host)
        host.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed(); window.isHidden = true }

        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))

        // 1. 模拟 Skydive 先创建空便签，紧接着在同一同步 turn 立刻写入局部坐标笔迹（含触发自动增高的低位笔迹）
        let noteID = try XCTUnwrap(host.createStickyNote(
            inViewportRect: CGRect(x: 120, y: 90, width: 280, height: 200),
            title: "Skydive 推导",
            style: .sageMint,
            author: .skydive,
            initialLocalStrokes: [],
            autoExpandHeight: true
        ))
        let cardBeforeAppend = try XCTUnwrap(find(StickyNoteCardView.self, in: overlay))
        XCTAssertTrue(cardBeforeAppend.testInkCanvasView.drawing.strokes.isEmpty)
        XCTAssertGreaterThan(cardBeforeAppend.testInkCanvasView.bounds.height, 100, "新建便签后内置 PKCanvasView 必须即刻完成有效布局")

        let strokeTop = makeLineStroke(from: CGPoint(x: 16, y: 24), to: CGPoint(x: 220, y: 28), seed: 901)
        let strokeBottom = makeLineStroke(from: CGPoint(x: 16, y: 310), to: CGPoint(x: 240, y: 318), seed: 902)
        let appended = host.appendStrokesToStickyNote(
            [strokeTop, strokeBottom],
            stickyNoteID: noteID,
            coordinateSpace: .localBody,
            autoExpandHeight: true,
            actionName: "AI 便签书写"
        )
        XCTAssertTrue(appended)

        let updatedNote = try XCTUnwrap(host.stickyNote(id: noteID))
        let cardAfterAppend = try XCTUnwrap(find(StickyNoteCardView.self, in: overlay))
        XCTAssertEqual(cardAfterAppend.testInkCanvasView.drawing.strokes.count, 2, "紧接追加笔迹后 inkCanvasView.drawing 必须立即刷新零漏刷")
        XCTAssertGreaterThanOrEqual(updatedNote.rect.height, 318 + StickyNoteCardView.visualHeaderHeightBase + 20, "笔迹超长时必须自动增高便签")
        XCTAssertEqual(cardAfterAppend.frame.height, updatedNote.rect.height, accuracy: 2.0, "便签视图 frame.height 必须同步更新")
        XCTAssertGreaterThanOrEqual(cardAfterAppend.testInkCanvasView.bounds.height, updatedNote.writableSize.height - 1.0)
        XCTAssertGreaterThanOrEqual(cardAfterAppend.testInkCanvasView.contentSize.height, updatedNote.writableSize.height - 1.0)

        // 2. Undo 一步回退笔迹与增高；Redo 一步完整恢复笔迹与增高
        host.performUndo()
        let undoneNote = try XCTUnwrap(host.stickyNote(id: noteID))
        XCTAssertTrue(undoneNote.drawingData.isEmpty)
        XCTAssertTrue(cardAfterAppend.testInkCanvasView.drawing.strokes.isEmpty)
        XCTAssertLessThan(undoneNote.rect.height, updatedNote.rect.height)

        host.performRedo()
        let redoneNote = try XCTUnwrap(host.stickyNote(id: noteID))
        XCTAssertEqual(cardAfterAppend.testInkCanvasView.drawing.strokes.count, 2)
        XCTAssertEqual(redoneNote.rect.height, updatedNote.rect.height, accuracy: 0.5)
    }

    func testStickyNoteNarrowCardAndSameFrameImmediateInkRefreshWithoutPriorLayout() {
        // 1. 极窄最小宽度便签（176pt，Skydive 身份）：4 个按钮互不重叠，左侧顶栏任意处仍命中 headerBar 可拖动
        let narrowNote = StickyNoteAnnotation(
            rect: CGRect(x: 40, y: 40, width: StickyNoteAnnotation.minSize.width, height: StickyNoteAnnotation.minSize.height),
            style: .ivoryGrid,
            title: "要点",
            author: .skydive
        )
        let narrowCard = StickyNoteCardView(annotation: narrowNote, scale: 1.0)
        narrowCard.frame = narrowCard.resolvedDisplayFrame(fromUnpeeledScreenFrame: narrowNote.rect, isPeeled: false)
        narrowCard.setNeedsLayout()
        narrowCard.layoutIfNeeded()

        let sortedButtons = narrowCard.testHeaderActionButtons.sorted { $0.frame.minX < $1.frame.minX }
        for idx in 1..<sortedButtons.count {
            XCTAssertGreaterThanOrEqual(sortedButtons[idx].frame.minX, sortedButtons[idx - 1].frame.maxX - 0.1, "极窄便签顶栏按钮不得重叠")
        }
        XCTAssertLessThanOrEqual(narrowCard.testTitleField.frame.maxX, sortedButtons[0].frame.minX, "极窄便签标题不得与按钮重叠")
        let dragMidPt = CGPoint(x: sortedButtons[0].frame.minX * 0.5, y: narrowCard.testHeaderBarView.frame.midY)
        XCTAssertTrue(narrowCard.hitTest(dragMidPt, with: nil) === narrowCard.testHeaderBarView)
        XCTAssertTrue(narrowCard.isPointInDraggableChrome(dragMidPt))

        // 2. 模拟同一 RunLoop turn 尚未 layoutSubviews 时：空便签紧接 update 写入不触发增高的笔迹（frame == targetFrame），必须立即完成布局并刷新 inkCanvasView
        let emptyNote = StickyNoteAnnotation(
            rect: CGRect(x: 80, y: 100, width: 280, height: 224),
            style: .skyMist,
            title: "短推导",
            author: .skydive
        )
        let card = StickyNoteCardView(annotation: emptyNote, scale: 1.0)
        card.frame = card.resolvedDisplayFrame(fromUnpeeledScreenFrame: emptyNote.rect, isPeeled: false)
        // 刻意不调用 layoutIfNeeded()，此时 inkCanvasView.bounds 仍为 .zero
        XCTAssertEqual(card.testInkCanvasView.bounds, .zero)

        let shortStroke = makeLineStroke(from: CGPoint(x: 16, y: 20), to: CGPoint(x: 180, y: 24), seed: 911)
        var updatedSameSize = emptyNote
        updatedSameSize.drawingData = PKDrawing(strokes: [shortStroke]).dataRepresentation()
        card.update(annotation: updatedSameSize, screenFrame: emptyNote.rect, scale: 1.0)

        XCTAssertGreaterThan(card.testInkCanvasView.bounds.height, 100, "同尺寸紧接写笔迹前必须强制完成 inkCanvasView 首次布局")
        XCTAssertEqual(card.testInkCanvasView.drawing.strokes.count, 1, "同尺寸紧接写入笔迹后必须 100% 即刻渲染零漏刷")
    }

    func testPaperPageStackStickyNoteCreateEmptyThenAppendLocalStrokesAndUndoRedo() async throws {
        let root = temporaryRoot(self)
        let paper = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter)
        let manifest = NotebookManifest(title: "StickyPaperLab", defaults: paper, pages: [paper.newPage()])
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        let session = EditorSession(document: document)
        let controller = PageStackController(session: session)
        session.canvas = controller

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 834, height: 1194)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in window.isHidden = true }
        controller.view.layoutIfNeeded()

        // 1. 纸张端创建空便签 -> 紧接同一同步 turn 写入局部坐标笔迹并自动增高
        let noteID = try XCTUnwrap(controller.createStickyNote(
            inViewportRect: CGRect(x: 120, y: 180, width: 280, height: 200),
            title: "纸张推导",
            style: .blushPeach,
            author: .skydive,
            initialLocalStrokes: [],
            autoExpandHeight: true
        ))
        let slot = try XCTUnwrap(find(PageSlotView.self, in: controller.view))
        let cardBefore = try XCTUnwrap(slot.stickyNoteViews[noteID])
        XCTAssertTrue(cardBefore.testInkCanvasView.drawing.strokes.isEmpty)
        XCTAssertGreaterThan(cardBefore.testInkCanvasView.bounds.height, 100)

        let strokeA = makeLineStroke(from: CGPoint(x: 16, y: 20), to: CGPoint(x: 210, y: 24), seed: 921)
        let strokeB = makeLineStroke(from: CGPoint(x: 16, y: 315), to: CGPoint(x: 230, y: 320), seed: 922)
        let appended = controller.appendStrokesToStickyNote(
            [strokeA, strokeB],
            stickyNoteID: noteID,
            coordinateSpace: .localBody,
            autoExpandHeight: true,
            actionName: "AI 便签书写"
        )
        XCTAssertTrue(appended)

        let updated = try XCTUnwrap(controller.stickyNote(id: noteID))
        let cardAfter = try XCTUnwrap(slot.stickyNoteViews[noteID])
        XCTAssertEqual(cardAfter.testInkCanvasView.drawing.strokes.count, 2, "纸张端紧接追加局部笔迹必须立刻刷新渲染")
        XCTAssertGreaterThanOrEqual(updated.rect.height, 320 + StickyNoteCardView.visualHeaderHeightBase + 20)
        XCTAssertLessThanOrEqual(updated.rect.maxY, document.pages[0].size.height - 11.5, "自动增高后的便签不得被页面底边裁切")

        // 2. Undo / Redo 完整闭环
        document.undoManager.undo()
        let undone = try XCTUnwrap(controller.stickyNote(id: noteID))
        XCTAssertTrue(undone.drawingData.isEmpty)
        XCTAssertTrue(cardAfter.testInkCanvasView.drawing.strokes.isEmpty)

        document.undoManager.redo()
        let redone = try XCTUnwrap(controller.stickyNote(id: noteID))
        XCTAssertEqual(cardAfter.testInkCanvasView.drawing.strokes.count, 2)
        XCTAssertEqual(redone.rect.height, updated.rect.height, accuracy: 0.5)
    }

    /// 真实离屏像素断言：验证黄色便签程序化写入 Skydive 局部笔迹后，纸面区域确实渲染出清晰深色像素（彻底杜绝真机全空白）。
    func testStickyNoteRenderedPixelsContainVisibleDarkInkStrokes() throws {
        func countDarkBlueInkPixels(in view: UIView, bodyTopY: CGFloat) throws -> Int {
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1.0
            fmt.opaque = true
            let image = UIGraphicsImageRenderer(bounds: view.bounds, format: fmt).image { ctx in
                UIColor.white.setFill()
                ctx.fill(view.bounds)
                view.layer.render(in: ctx.cgContext)
            }
            let cgImage = try XCTUnwrap(image.cgImage)
            let w = cgImage.width
            let h = cgImage.height
            let bytesPerRow = w * 4
            var pixels = [UInt8](repeating: 0, count: h * bytesPerRow)
            let space = CGColorSpaceCreateDeviceRGB()
            guard let bitmap = CGContext(
                data: &pixels,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                XCTFail("Failed to allocate RGBA bitmap")
                return 0
            }
            bitmap.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            let startY = min(h - 1, max(0, Int(ceil(bodyTopY)) + 6))
            let endY = max(startY, h - 40)
            var count = 0
            for y in startY..<endY {
                for x in 12..<max(12, w - 12) {
                    let off = y * bytesPerRow + x * 4
                    let r = Int(pixels[off])
                    let g = Int(pixels[off + 1])
                    let b = Int(pixels[off + 2])
                    // 暖黄底纸与横线为高红高绿（R > 200, G > 180）；深蓝/深墨笔迹则 R 显著偏低且深暗
                    if r < 140 && g < 150 && (b >= r + 20 || (r < 90 && g < 90 && b < 90)) {
                        count += 1
                    }
                }
            }
            return count
        }

        let rect = CGRect(x: 0, y: 0, width: 280, height: 224)
        let emptyNote = StickyNoteAnnotation(
            rect: rect,
            style: .warmButter,
            title: "椭圆标准方程",
            author: .skydive
        )
        let card = StickyNoteCardView(annotation: emptyNote, scale: 1.0)
        card.frame = rect
        card.setNeedsLayout()
        card.layoutIfNeeded()

        let emptyDarkPixels = try countDarkBlueInkPixels(in: card, bodyTopY: card.testHeaderBarView.frame.maxY)
        XCTAssertEqual(emptyDarkPixels, 0, "空便签暖黄纸面不应包含深色笔迹像素")

        // 构造 Skydive 同源 PKInk(.monoline, color: #1E4FB8) 多段局部笔迹并更新到便签
        let blueInk = PKInk(.monoline, color: UIColor(red: 0.118, green: 0.310, blue: 0.722, alpha: 1.0))
        func makeBlueStroke(y: CGFloat, seed: UInt32) -> PKStroke {
            let pts = stride(from: CGFloat(24), through: CGFloat(224), by: 8).enumerated().map { idx, x in
                PKStrokePoint(
                    location: CGPoint(x: x, y: y),
                    timeOffset: TimeInterval(idx) * 0.005,
                    size: CGSize(width: 2.8, height: 2.8),
                    opacity: 1.0,
                    force: 1.0,
                    azimuth: 0,
                    altitude: .pi * 0.42
                )
            }
            return PKStroke(ink: blueInk, path: PKStrokePath(controlPoints: pts, creationDate: Date()), transform: .identity, mask: nil, randomSeed: seed)
        }
        var writtenNote = emptyNote
        writtenNote.drawingData = PKDrawing(strokes: [
            makeBlueStroke(y: 36, seed: 1001),
            makeBlueStroke(y: 72, seed: 1002),
            makeBlueStroke(y: 108, seed: 1003)
        ]).dataRepresentation()
        card.update(annotation: writtenNote, screenFrame: rect, scale: 1.0)

        XCTAssertFalse(card.testInkDisplayView.isHidden, "静止态必须展示同源矢量笔迹层防止 PencilKit 瓦片空白")
        XCTAssertNotNil(card.testInkCanvasView.layer.mask, "静止态必须遮蔽原生 PKCanvasView 防双层重影")
        let renderedDarkPixels = try countDarkBlueInkPixels(in: card, bodyTopY: card.testHeaderBarView.frame.maxY)
        XCTAssertGreaterThan(renderedDarkPixels, 300, "写入笔迹后离屏像素实测必须包含清晰深蓝笔迹像素，绝不可全空白")
    }

    /// 回归测试：超长推导自动撑高时严控在视口安全高度内、底边不越出屏幕、右下角卷边折角永远可见且便签内启用纵向滚动。
    func testStickyNoteAutoExpandClampsInsideViewportKeepsCurlVisibleAndEnablesInnerScroll() async throws {
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <body style="margin:0"><main style="height:1800px">Hyperbola</main></body>
        """
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let result = try await store.importData(Data(html.utf8), filename: "sticky-clamp-scroll.html")
        guard case .htmlCourseware(let item) = result else { return XCTFail("Import failed") }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        parent.addChild(host)
        let viewportH: CGFloat = 768
        host.view.frame = CGRect(x: 0, y: 0, width: 1024, height: viewportH)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed(); window.isHidden = true }

        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))
        let noteID = try XCTUnwrap(host.createStickyNote(
            inViewportRect: CGRect(x: 500, y: 280, width: 320, height: 220),
            title: "超长双曲线推导",
            style: .warmButter,
            author: .skydive,
            initialLocalStrokes: [],
            autoExpandHeight: true
        ))
        // 写入纵向延伸至 y = 780 的长推导
        let longStrokes = [
            makeLineStroke(from: CGPoint(x: 16, y: 24), to: CGPoint(x: 260, y: 28), seed: 1101),
            makeLineStroke(from: CGPoint(x: 16, y: 420), to: CGPoint(x: 260, y: 424), seed: 1102),
            makeLineStroke(from: CGPoint(x: 16, y: 780), to: CGPoint(x: 260, y: 786), seed: 1103)
        ]
        XCTAssertTrue(host.appendStrokesToStickyNote(
            longStrokes,
            stickyNoteID: noteID,
            coordinateSpace: .localBody,
            autoExpandHeight: true
        ))

        let card = try XCTUnwrap(find(StickyNoteCardView.self, in: overlay))
        let maxExpectedH = min(viewportH * StickyNoteCardView.maxAutoExpandedViewportRatio, StickyNoteCardView.maxAutoExpandedVisibleHeight)
        XCTAssertLessThanOrEqual(card.frame.height, maxExpectedH + 1.5, "便签自动撑高不得超过视口安全高度上限")
        XCTAssertLessThanOrEqual(card.frame.maxY, viewportH - 16.0, "便签底边必须上移保持在视口安全线内，严禁把右下角折角裁到屏外")
        let curlInOverlay = card.convert(card.testPeelCurlView.frame, to: overlay)
        XCTAssertTrue(overlay.bounds.contains(curlInOverlay), "右下角卷边揭开折角必须 100% 完整落在可见视口内")
        XCTAssertTrue(card.testBodyScrollView.isScrollEnabled, "超长推导超出可视纸面高度时必须自动启用便签内纵向滚动")
        XCTAssertGreaterThan(card.testBodyScrollView.contentSize.height, card.testBodyScrollView.bounds.height + 150.0)
    }

    /// 回归测试：激光笔模式下便签不截留 Apple Pencil，GPU CAShapeLayer 连续 200 点增量绘制零卡顿且切工具立即清空。
    func testLaserPointerGPULayerPathIncrementalUpdateAndYieldsNothingToStickyNote() {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let anchor = InkAnchorTransform(contentToScreen: .identity, screenToContent: .identity, visibleContainerClipRect: viewport, isGlobalBlackboard: false)
        let overlay = NotabilityOverlayView(frame: viewport)
        let note = StickyNoteAnnotation(rect: CGRect(x: 240, y: 180, width: 320, height: 260), style: .warmButter, title: "测试便签")
        overlay.syncLayerState(drawing: PKDrawing(), tapes: [], textBoxes: [], stickyNotes: [note], transform: anchor)
        overlay.activeTool = .laser

        let noteCenter = CGPoint(x: 400, y: 300)
        XCTAssertFalse(overlay.shouldYieldPencilTouchToInteractiveSubview(at: noteCenter), "激光笔模式下便签不得拦截 Apple Pencil")

        let t0 = CACurrentMediaTime()
        for i in 0..<200 {
            let pt = CGPoint(x: 160 + CGFloat(i) * 3.0, y: 260 + sin(CGFloat(i) * 0.12) * 40.0)
            let sample = PencilSamplePoint(
                location: pt,
                timestamp: t0 + Double(i) * 0.004,
                normalizedForce: 0.5,
                rawForce: 1,
                maximumPossibleForce: 2,
                altitudeAngle: .pi / 2,
                azimuthAngle: 0,
                azimuthUnitVector: .zero,
                rollAngle: 0,
                isPredicted: false
            )
            let phase: PencilStrokePhase = i == 0 ? .began : (i == 199 ? .ended : .moved)
            overlay.handlePencilEvent(PencilCaptureEvent(phase: phase, coalescedSamples: [sample], predictedSamples: [], primarySample: sample))
        }
        let elapsed = CACurrentMediaTime() - t0
        XCTAssertFalse(overlay.testLaserOverlayView.isHidden, "激光笔连续绘制后 GPU 激光层应处于可见展示状态")
        XCTAssertLessThan(elapsed, 0.25, "200 点连续激光路径增量更新必须在毫秒级完成，杜绝 CPU 卷积卡顿")

        overlay.activeTool = .pen
        XCTAssertTrue(overlay.testLaserOverlayView.isHidden, "切换离开激光笔后激光层必须立即清空隐藏")
    }

    /// 回归测试：Skydive 便签书写左留白像素审计、横向滚动锁零、缩放倍率内边距换算、HTML 分栏不削切首字以及视口左边界防裁切。
    func testStickyNoteLeftMarginPixelsZeroClippingOnSplitPaneHTMLAndZoomedPaper() async throws {
        // 1. 不同缩放倍率下的逻辑内边距与视觉留白守恒（0.5x 缩小、1.0x 默认、2.0x 横屏 A4 放大）
        for displayScale in [CGFloat(0.5), 1.0, 2.0] {
            let contentScale = 1.0 / displayScale
            let noteLogicalW = max(StickyNoteAnnotation.minSize.width, 300.0 * contentScale)
            let m = ConflictFreeInkCommitter.resolveStickyNoteLayoutMetrics(
                fontSizePt: 21.0,
                lineWidth: 2.0,
                contentScale: contentScale,
                noteLogicalWidth: noteLogicalW
            )
            let visualLeft = m.insetLeft * displayScale
            let visualRight = m.insetRight * displayScale
            XCTAssertGreaterThanOrEqual(visualLeft, 18.0 - 0.1, "scale=\(displayScale) 时屏幕左留白必须 >= 18pt，实际 \(visualLeft)")
            XCTAssertGreaterThanOrEqual(visualRight, 16.0 - 0.1, "scale=\(displayScale) 时屏幕右留白必须 >= 16pt，实际 \(visualRight)")
            XCTAssertGreaterThanOrEqual(m.insetLeft, 18.0, "逻辑左留白不得低于 18pt")
        }

        // 2. 真实 StickyNoteCardView 离屏 RGBA 像素审计：每行首字完整位于左安全留白右侧，左侧 4..<16pt 留白带零墨水，横向禁止滚动漂移
        let cardRect = CGRect(x: 0, y: 0, width: 280, height: 240)
        let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: "解：由椭圆标准方程得\n第一步：a = 5, b = 4\n第二步：e = \\frac{3}{5}",
            noteRect: CGRect(x: 0, y: 0, width: cardRect.width, height: cardRect.height - StickyNoteAnnotation.headerHeight),
            headerHeight: 0,
            fontSizePt: 21,
            colorHex: "#1E4FB8"
        )
        let pkStrokes = ConflictFreeInkCommitter.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
        let drawing = PKDrawing(strokes: pkStrokes)
        let note = StickyNoteAnnotation(
            rect: cardRect,
            style: .warmButter,
            title: "椭圆推导",
            drawingData: drawing.dataRepresentation(),
            author: .skydive
        )
        let card = StickyNoteCardView(annotation: note, scale: 1.0)
        card.frame = cardRect
        card.setNeedsLayout()
        card.layoutIfNeeded()

        XCTAssertEqual(
            card.testBodyScrollView.contentSize.width,
            card.testBodyContainerView.bounds.width,
            accuracy: 0.5,
            "便签内部滚动容器宽度必须严格锁定等于可视纸面宽，杜绝横向漂移吃掉首字"
        )
        XCTAssertEqual(card.testBodyScrollView.contentOffset.x, 0, accuracy: 0.1)

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let image = UIGraphicsImageRenderer(bounds: card.bounds, format: fmt).image { ctx in
            UIColor.white.setFill()
            ctx.fill(card.bounds)
            card.layer.render(in: ctx.cgContext)
        }
        let cgImage = try XCTUnwrap(image.cgImage)
        let w = cgImage.width
        let h = cgImage.height
        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: h * bytesPerRow)
        let bitmap = try XCTUnwrap(CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        bitmap.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let startY = Int(ceil(card.testHeaderBarView.frame.maxY)) + 4
        let endY = max(startY, h - 32)
        var leftGutterDark = 0
        var firstCharBandDark = 0
        for y in startY..<endY {
            for x in 4..<min(56, w) {
                let off = y * bytesPerRow + x * 4
                let r = Int(pixels[off]), g = Int(pixels[off + 1]), b = Int(pixels[off + 2])
                if r < 140 && g < 150 && (b >= r + 20 || (r < 90 && g < 90 && b < 90)) {
                    if x < 16 { leftGutterDark += 1 }
                    else if x >= 18 && x < 54 { firstCharBandDark += 1 }
                }
            }
        }
        XCTAssertEqual(leftGutterDark, 0, "便签左侧 4..<16pt 留白带不得被文字压边，实际像素=\(leftGutterDark)")
        XCTAssertGreaterThan(firstCharBandDark, 40, "便签首字列（x=18..<54）必须清晰完整渲染出每行第一个字，实际像素=\(firstCharBandDark)")

        // 3. HTML 双栏滚动容器防左削切：跨越右侧分栏左边缘 35pt 的便签不得被绑定到右栏 mask 切掉首字
        let rightPane = HTMLBridgeScrollRegion(
            containerId: "right-pane",
            containerRect: CGRect(x: 380, y: 0, width: 644, height: 768),
            scrollX: 0,
            scrollY: 0
        )
        var scrollLayout = CoursewareScrollLayout(regions: [rightPane])
        let overhangingID = UUID()
        let overhangingRect = CGRect(x: 345, y: 180, width: 300, height: 240)
        scrollLayout.registerItem(overhangingID, rect: overhangingRect)
        XCTAssertNil(
            scrollLayout.clip(for: overhangingID),
            "左侧探出滚动分栏边界的便签绝不可被分栏 mask 裁切首列文字"
        )

        // 原本完整在分栏内的便签若被挪到跨左边界位置，reanchorItem 必须立即释放旧分栏裁切
        let insideID = UUID()
        scrollLayout.registerItem(insideID, rect: CGRect(x: 420, y: 180, width: 280, height: 220))
        XCTAssertNotNil(scrollLayout.clip(for: insideID))
        scrollLayout.reanchorItem(insideID, rect: CGRect(x: 345, y: 180, width: 280, height: 220))
        XCTAssertNil(scrollLayout.clip(for: insideID), "移动越过分栏左边界后必须解除旧分栏遮罩")

        // 4. HTML createStickyNote 传入偏左/出屏视口坐标时，必须自动向右钳制至安全左边界内，杜绝首字被视口裁掉
        let html = "<!doctype html><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><body style=\"margin:0\"><main style=\"height:1200px\">Note</main></body>"
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let imported = try await store.importData(Data(html.utf8), filename: "sticky-left-clamp.html")
        guard case .htmlCourseware(let item) = imported else { return XCTFail("Import failed") }
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        parent.addChild(host)
        host.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed(); window.isHidden = true }

        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))
        _ = try XCTUnwrap(host.createStickyNote(
            inViewportRect: CGRect(x: -24, y: 160, width: 280, height: 220),
            title: "左边界钳制",
            style: .warmButter,
            author: .skydive,
            initialLocalStrokes: pkStrokes,
            autoExpandHeight: true
        ))
        let createdCard = try XCTUnwrap(find(StickyNoteCardView.self, in: overlay))
        XCTAssertGreaterThanOrEqual(createdCard.frame.minX, 11.5, "便签左边缘必须完整落在安全视口内，严禁被左屏边裁切每行首字")
    }
}
