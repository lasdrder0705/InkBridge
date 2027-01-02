import XCTest
import SwiftUI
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

    // MARK: - HTML 页 Skydive 悬浮按钮长按拖动、安全区钳制、持久化与防误触测试

    func testHTMLSkydiveDraggablePillPlacementAcrossOrientationsSplitViewAndProjection() {
        let pillIdle = CGSize(width: 118, height: 36)
        let pillExpanded = CGSize(width: 310, height: 36)
        let safeInsets = EdgeInsets(top: 54, leading: 12, bottom: 24, trailing: 12)
        let edgePadding = LiveVoicePillPlacementGeometry.defaultEdgePadding

        // 1) 默认归一化位置 (0, 1) 必须精准落在左下角安全区边距处
        let landscape = CGSize(width: 1366, height: 1024)
        let defaultOrigin = LiveVoicePillPlacementGeometry.resolvedOrigin(
            for: .defaultBottomLeading,
            containerSize: landscape,
            safeAreaInsets: safeInsets,
            pillSize: pillIdle,
            edgePadding: edgePadding
        )
        XCTAssertEqual(defaultOrigin.x, safeInsets.leading + edgePadding.leading, accuracy: 0.01)
        XCTAssertEqual(defaultOrigin.y, landscape.height - safeInsets.bottom - edgePadding.bottom - pillIdle.height, accuracy: 0.01)

        // 2) 任意自定义位置经归一化往返应零漂移
        let customOrigin = CGPoint(x: 920, y: 240)
        let normalized = LiveVoicePillPlacementGeometry.normalizedPosition(
            fromOrigin: customOrigin,
            containerSize: landscape,
            safeAreaInsets: safeInsets,
            pillSize: pillIdle,
            edgePadding: edgePadding
        )
        let restored = LiveVoicePillPlacementGeometry.resolvedOrigin(
            for: normalized,
            containerSize: landscape,
            safeAreaInsets: safeInsets,
            pillSize: pillIdle,
            edgePadding: edgePadding
        )
        XCTAssertEqual(restored.x, customOrigin.x, accuracy: 0.5)
        XCTAssertEqual(restored.y, customOrigin.y, accuracy: 0.5)

        // 3) 跨横屏、竖屏、iPad 分屏 Slide Over、外接投屏裁剪窗口尺寸变化 + 胶囊展开变宽，均严格钳制在安全区内
        let stageSizes: [CGSize] = [
            CGSize(width: 1366, height: 1024), // 横屏
            CGSize(width: 1024, height: 1366), // 竖屏
            CGSize(width: 375, height: 900),   // iPad 分屏/窄屏
            CGSize(width: 680, height: 520)    // 投屏缩放舞台
        ]
        let extremeNormalizedPositions: [LiveVoicePillNormalizedPosition] = [
            normalized,
            .init(rx: -2.0, ry: -3.0),
            .init(rx: 5.0, ry: 5.0),
            .init(rx: .nan, ry: .infinity),
            .init(rx: 1.0, ry: 0.0)
        ]

        for stage in stageSizes {
            for size in [pillIdle, pillExpanded] {
                for pos in extremeNormalizedPositions {
                    let origin = LiveVoicePillPlacementGeometry.resolvedOrigin(
                        for: pos,
                        containerSize: stage,
                        safeAreaInsets: safeInsets,
                        pillSize: size,
                        edgePadding: edgePadding
                    )
                    XCTAssertGreaterThanOrEqual(origin.x, safeInsets.leading + edgePadding.leading - 0.01)
                    XCTAssertGreaterThanOrEqual(origin.y, safeInsets.top + edgePadding.top - 0.01, "绝不可遮挡顶部系统状态栏或安全区")
                    let movable = LiveVoicePillPlacementGeometry.movableOriginRect(
                        containerSize: stage,
                        safeAreaInsets: safeInsets,
                        pillSize: size,
                        edgePadding: edgePadding
                    )
                    XCTAssertLessThanOrEqual(origin.x, movable.maxX + 0.01)
                    XCTAssertLessThanOrEqual(origin.y, movable.maxY + 0.01)
                }
            }
        }

        // 4) 拖动至极端越界点 (-500, -500) 和 (5000, 5000) 必须钳制到安全边缘
        let clampedTopLeft = LiveVoicePillPlacementGeometry.clampedOrigin(
            CGPoint(x: -500, y: -500),
            containerSize: landscape,
            safeAreaInsets: safeInsets,
            pillSize: pillIdle,
            edgePadding: edgePadding
        )
        XCTAssertEqual(clampedTopLeft.x, safeInsets.leading + edgePadding.leading, accuracy: 0.01)
        XCTAssertEqual(clampedTopLeft.y, safeInsets.top + edgePadding.top, accuracy: 0.01)

        // 5) 靠右自动右对齐、靠顶自动向下展开副条，且含字幕/快捷输入框整体不越界
        let topRight = LiveVoicePillNormalizedPosition(rx: 0.92, ry: 0.08)
        XCTAssertEqual(LiveVoicePillPlacementGeometry.auxiliaryAlignment(for: topRight), .trailing)
        XCTAssertTrue(LiveVoicePillPlacementGeometry.expandsAuxiliaryBelow(for: topRight))
        XCTAssertEqual(LiveVoicePillPlacementGeometry.auxiliaryAlignment(for: .defaultBottomLeading), .leading)
        XCTAssertFalse(LiveVoicePillPlacementGeometry.expandsAuxiliaryBelow(for: .defaultBottomLeading))

        let topRightOrigin = LiveVoicePillPlacementGeometry.resolvedOrigin(
            for: topRight,
            containerSize: landscape,
            safeAreaInsets: safeInsets,
            pillSize: pillIdle,
            edgePadding: edgePadding
        )
        let expandedStackOrigin = LiveVoicePillPlacementGeometry.resolvedStackOrigin(
            capsuleOrigin: topRightOrigin,
            capsuleSize: pillIdle,
            totalStackSize: CGSize(width: 340, height: 104),
            auxiliaryAlignment: .trailing,
            expandsBelow: true,
            containerSize: landscape,
            safeAreaInsets: safeInsets,
            edgePadding: edgePadding
        )
        XCTAssertGreaterThanOrEqual(expandedStackOrigin.y, safeInsets.top + edgePadding.top - 0.01)
        XCTAssertLessThanOrEqual(expandedStackOrigin.x + 340, landscape.width - safeInsets.trailing - edgePadding.trailing + 0.01)
    }

    func testHTMLSkydiveDraggablePillPersistenceDragStateMachineAndMountProbe() throws {
        // 1) UserDefaults 持久化读写、损坏容错与重置
        let suiteName = "skydive-pill-pos-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LiveVoicePillPositionStore(defaults: defaults, storageKey: "test.pill.pos")
        XCTAssertEqual(store.load(), .defaultBottomLeading)
        XCTAssertFalse(store.hasCustomPosition())

        let savedPos = LiveVoicePillNormalizedPosition(rx: 0.78, ry: 0.26)
        store.save(savedPos)
        XCTAssertTrue(store.hasCustomPosition())
        XCTAssertEqual(store.load().rx, 0.78, accuracy: 0.0001)
        XCTAssertEqual(store.load().ry, 0.26, accuracy: 0.0001)

        // 写入损坏数据时优雅回退默认左下角
        defaults.set(Data("corrupted-json".utf8), forKey: "test.pill.pos")
        XCTAssertEqual(store.load(), .defaultBottomLeading)

        // 复位清除偏好
        store.save(savedPos)
        store.reset()
        XCTAssertFalse(store.hasCustomPosition())
        XCTAssertEqual(store.load(), .defaultBottomLeading)

        // 2) 长按拖动状态机：短按绝不误触发拖动且不设点击冷却；长按 >= 0.32s 激活并屏蔽松手残余按钮点击
        var machine = LiveVoicePillDragStateMachine()
        let container = CGSize(width: 1024, height: 768)
        let safeInsets = EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0)
        let pillSize = CGSize(width: 118, height: 36)
        let startOrigin = LiveVoicePillPlacementGeometry.resolvedOrigin(
            for: .defaultBottomLeading,
            containerSize: container,
            safeAreaInsets: safeInsets,
            pillSize: pillSize
        )

        let t0 = Date(timeIntervalSince1970: 1_000)
        machine.beginPress(at: CGPoint(x: 50, y: 700), now: t0)
        XCTAssertFalse(machine.isDragging)
        XCTAssertFalse(machine.blocksButtonTap(at: t0.addingTimeInterval(0.10)))
        XCTAssertFalse(
            machine.activateLongPressIfReady(currentOrigin: startOrigin, now: t0.addingTimeInterval(0.15)),
            "未满 0.32s 短按绝不可进入拖动模式"
        )
        let shortTapResult = machine.endInteraction(
            containerSize: container,
            safeAreaInsets: safeInsets,
            pillSize: pillSize,
            now: t0.addingTimeInterval(0.18)
        )
        XCTAssertNil(shortTapResult, "短按抬手不得产出拖动位置变更")
        XCTAssertFalse(machine.blocksButtonTap(at: t0.addingTimeInterval(0.18)), "短按抬手不得触发按钮点击冷却")

        // 长按未满前快速滑离超过 10pt 取消长按
        machine.beginPress(at: CGPoint(x: 50, y: 700), now: t0)
        XCTAssertTrue(machine.updatePreActivationMove(to: CGPoint(x: 75, y: 700)))
        XCTAssertFalse(machine.activateLongPressIfReady(currentOrigin: startOrigin, now: t0.addingTimeInterval(0.50)))

        // 达标长按 (>= 0.32s) → 激活自由拖动 → 拖动到右上角 → 期间及松手后 180ms 屏蔽按钮误触 → 冷却后恢复短按
        machine.beginPress(at: CGPoint(x: 50, y: 700), now: t0)
        XCTAssertTrue(machine.activateLongPressIfReady(currentOrigin: startOrigin, now: t0.addingTimeInterval(0.32)))
        XCTAssertTrue(machine.isDragging)
        XCTAssertTrue(machine.blocksButtonTap(at: t0.addingTimeInterval(0.35)), "拖动期间必须屏蔽按钮点击")

        let moved = machine.updateDrag(
            translation: CGSize(width: 600, height: -420),
            containerSize: container,
            safeAreaInsets: safeInsets,
            pillSize: pillSize
        )
        XCTAssertNotNil(moved)
        let dropTime = t0.addingTimeInterval(0.80)
        let committed = machine.endInteraction(
            containerSize: container,
            safeAreaInsets: safeInsets,
            pillSize: pillSize,
            now: dropTime
        )
        XCTAssertNotNil(committed)
        XCTAssertFalse(committed?.isNearDefault() ?? true)
        XCTAssertTrue(machine.blocksButtonTap(at: dropTime.addingTimeInterval(0.05)), "松手瞬间必须拦截残余 tap 防误触开关")
        XCTAssertFalse(machine.blocksButtonTap(at: dropTime.addingTimeInterval(0.25)), "冷却期结束后正常短按立即恢复")

        // 拖回左下角 22pt 磁吸区松手：自动归位默认左下角并清除持久化自定义键
        machine.activateDrag(fromOrigin: CGPoint(x: startOrigin.x + 200, y: startOrigin.y - 200))
        _ = machine.updateDrag(
            translation: CGSize(width: -192, height: 194),
            containerSize: container,
            safeAreaInsets: safeInsets,
            pillSize: pillSize
        )
        let snapped = machine.endInteraction(
            containerSize: container,
            safeAreaInsets: safeInsets,
            pillSize: pillSize,
            now: dropTime.addingTimeInterval(1.0)
        )
        XCTAssertEqual(snapped, .defaultBottomLeading, "靠近左下角磁吸区松手应自动归位默认左下角")
        store.save(try XCTUnwrap(snapped))
        XCTAssertFalse(store.hasCustomPosition())

        // 3) 真实 UIHostingController 挂载 DraggableLiveVoicePillOverlay 验证 LiveVoiceEntryProbeView 绑定与真实可视尺寸
        let liveVoice = LiveVoiceSessionController()
        let overlayView = DraggableLiveVoicePillOverlay(
            controller: liveVoice,
            compact: false,
            storageKey: "test.pill.mount",
            defaults: defaults
        )
        let host = UIHostingController(rootView: overlayView)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        host.view.layoutIfNeeded()

        func findProbe(in view: UIView) -> LiveVoiceEntryProbeView? {
            if let probe = view as? LiveVoiceEntryProbeView { return probe }
            for sub in view.subviews {
                if let found = findProbe(in: sub) { return found }
            }
            return nil
        }
        let probe = try XCTUnwrap(findProbe(in: host.view), "DraggableLiveVoicePillOverlay 必须挂载 LiveVoiceEntryProbeView 兼容投屏探针检查")
        XCTAssertTrue(probe.controller === liveVoice)
        XCTAssertFalse(probe.isHidden)
        XCTAssertGreaterThan(probe.bounds.width, 40)
        XCTAssertGreaterThan(probe.bounds.height, 24)
    }
}
