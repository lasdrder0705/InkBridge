import XCTest
import UIKit
import PencilKit
import InkBridgeKit
import InkBridgeAuthoring
@testable import OwlLuna

@MainActor
final class SplitCanvasAuthoringTests: XCTestCase {
    private final class MockCanvasProvider: InkAuthoringCanvasProvider {
        let canvasNoteID: UUID
        let canvasNoteTitle: String
        let canvasKind: String

        init(noteID: UUID = UUID(), title: String = "线框草稿", kind: String = "paper_notebook") {
            self.canvasNoteID = noteID
            self.canvasNoteTitle = title
            self.canvasKind = kind
        }

        func readNoteCanvas(scope: String, pageIndex: Int?, includeImage: Bool, includeOCR: Bool, includeShapes: Bool) async throws -> InkCanvasSnapshotPayload {
            InkCanvasSnapshotPayload(
                revision: "1-0",
                kind: canvasKind,
                pageIndex: pageIndex ?? 0,
                pageCount: 1,
                scope: scope,
                imageDataURL: nil,
                structuredJSON: "{}"
            )
        }

        func listNotePages() async throws -> [InkCanvasPageSummary] {
            [InkCanvasPageSummary(pageIndex: 0, title: "第 1 页", isBoard: false, hasInk: true, textPreview: "")]
        }

        func importNoteImage(itemID: String) async throws -> InkCanvasImportedImage {
            InkCanvasImportedImage(name: "\(itemID).png", mime: "image/png", dataBase64: "")
        }
    }

    private final class FocusHolderView: UIView {
        override var canBecomeFirstResponder: Bool { true }
    }

    private func settled(_ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(50))
        return condition()
    }

    // MARK: - 1. 分屏宽度约束、窄屏降级与偏好持久化

    func testSplitWidthConstraintsAndLayoutResolution() throws {
        XCTAssertEqual(SplitCanvasLayoutMath.dividerWidth, 14)
        XCTAssertEqual(SplitCanvasLayoutMath.defaultRightWidth, 460)
        XCTAssertEqual(SplitCanvasLayoutMath.minRightWidth, 420)
        XCTAssertEqual(SplitCanvasLayoutMath.maxRightWidth, 620)
        XCTAssertEqual(SplitCanvasLayoutMath.minSideBySideTotalWidth, 820)

        // 基础钳制 [420, 620]
        XCTAssertEqual(SplitCanvasLayoutMath.clampRightWidth(200), 420)
        XCTAssertEqual(SplitCanvasLayoutMath.clampRightWidth(460), 460)
        XCTAssertEqual(SplitCanvasLayoutMath.clampRightWidth(900), 620)

        // 宽屏 1194pt 正常并排
        let wide = SplitCanvasLayoutMath.resolve(
            totalWidth: 1194,
            preferredRightWidth: 460,
            isSplitOpen: true,
            isExpanded: false
        )
        XCTAssertTrue(wide.canShowSideBySide)
        XCTAssertFalse(wide.isEffectivelyExpanded)
        XCTAssertTrue(wide.showsDivider)
        XCTAssertFalse(wide.coversLeft)
        XCTAssertEqual(wide.rightWidth, 460)
        XCTAssertEqual(wide.leftWidth, 1194 - 14 - 460)
        XCTAssertEqual(wide.rightOriginX, wide.leftWidth + 14)

        // 850pt 窗口下右栏上限自动收紧，确保左侧保留 >= 386pt 书写宽度
        let tight = SplitCanvasLayoutMath.resolve(
            totalWidth: 850,
            preferredRightWidth: 620,
            isSplitOpen: true,
            isExpanded: false
        )
        XCTAssertTrue(tight.canShowSideBySide)
        XCTAssertEqual(tight.rightWidth, 850 - 14 - SplitCanvasLayoutMath.minLeftWidth)
        XCTAssertEqual(tight.leftWidth, SplitCanvasLayoutMath.minLeftWidth)

        // 宽屏下全屏展开：右栏覆盖全宽，且左侧保持原并排宽度不触发多余重排
        let expanded = SplitCanvasLayoutMath.resolve(
            totalWidth: 1194,
            preferredRightWidth: 460,
            isSplitOpen: true,
            isExpanded: true
        )
        XCTAssertTrue(expanded.isEffectivelyExpanded)
        XCTAssertFalse(expanded.showsDivider)
        XCTAssertTrue(expanded.coversLeft)
        XCTAssertEqual(expanded.rightWidth, 1194)
        XCTAssertEqual(expanded.rightOriginX, 0)
        XCTAssertEqual(expanded.leftWidth, wide.leftWidth)

        // 窄屏 (< 820pt) 优雅降级为全屏覆盖
        let narrow = SplitCanvasLayoutMath.resolve(
            totalWidth: 768,
            preferredRightWidth: 460,
            isSplitOpen: true,
            isExpanded: false
        )
        XCTAssertFalse(narrow.canShowSideBySide)
        XCTAssertTrue(narrow.isEffectivelyExpanded)
        XCTAssertFalse(narrow.showsDivider)
        XCTAssertTrue(narrow.coversLeft)
        XCTAssertEqual(narrow.rightWidth, 768)
        XCTAssertEqual(narrow.rightOriginX, 0)

        // 关闭分屏时左栏占满全宽
        let closed = SplitCanvasLayoutMath.resolve(
            totalWidth: 1194,
            preferredRightWidth: 520,
            isSplitOpen: false,
            isExpanded: false
        )
        XCTAssertEqual(closed.leftWidth, 1194)
        XCTAssertEqual(closed.rightWidth, 0)
        XCTAssertFalse(closed.showsDivider)

        // UserDefaults 偏好宽度持久化与越界钳制
        let suiteName = "split-width-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        XCTAssertEqual(SplitCanvasLayoutMath.loadPreferredWidth(from: defaults), 460)
        SplitCanvasLayoutMath.savePreferredWidth(540, to: defaults)
        XCTAssertEqual(SplitCanvasLayoutMath.loadPreferredWidth(from: defaults), 540)
        SplitCanvasLayoutMath.savePreferredWidth(999, to: defaults)
        XCTAssertEqual(SplitCanvasLayoutMath.loadPreferredWidth(from: defaults), 620)
    }

    // MARK: - 2. 展开 / 收起及容器切换复用同一个 InkAuthoringViewController 实例

    func testSplitExpandCollapseAndHandoffReuseSingleEditorInstance() throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url.appendingPathComponent("shelf"))
        let tasks = CourseAuthoringTasks()
        let presenter = CourseAuthoringPresenter(
            workspaceURL: root.url.appendingPathComponent("drafts"),
            tasks: tasks
        )
        let noteID = UUID()
        let provider = MockCanvasProvider(noteID: noteID)
        let session = presenter.openOrResumeSplit(in: store, subject: nil, canvasProvider: provider)
        XCTAssertEqual(session.presentationMode, .embeddedSplit)
        XCTAssertEqual(session.canvasNoteID, noteID)

        let splitContainer = CourseSplitEditorContainer(
            session: session,
            presenter: presenter,
            isExpanded: false
        )
        splitContainer.loadViewIfNeeded()

        let initialEditor = try XCTUnwrap(session.hostedEditor)
        let initialID = ObjectIdentifier(initialEditor)
        XCTAssertTrue(initialEditor.parent === splitContainer)

        // 在分屏态与全屏展开态之间往返切换：零重建 InkAuthoringViewController
        splitContainer.update(isExpanded: true, onRequestExpand: nil, onCloseSplit: nil, onFinish: nil)
        XCTAssertEqual(session.hostedEditor.map(ObjectIdentifier.init), initialID)
        splitContainer.update(isExpanded: false, onRequestExpand: nil, onCloseSplit: nil, onFinish: nil)
        XCTAssertEqual(session.hostedEditor.map(ObjectIdentifier.init), initialID)

        // 即使迁移到全屏 CourseEditorContainer 再迁回分屏容器，也复用同一实例且不误销毁
        let fullContainer = CourseEditorContainer(session: session, presenter: presenter)
        fullContainer.loadViewIfNeeded()
        XCTAssertEqual(session.hostedEditor.map(ObjectIdentifier.init), initialID)
        XCTAssertTrue(initialEditor.parent === fullContainer)
        // 旧分屏容器 dismantle 时由于 editor 已迁出，不得 invalidate
        splitContainer.dismissEditor()
        XCTAssertNotNil(session.hostedEditor)
        XCTAssertEqual(session.hostedEditor.map(ObjectIdentifier.init), initialID)

        // 暂存到任务池后按同一 canvasNoteID 续接，仍复用同一会话与编辑器实例
        presenter.parkSplitSession(session)
        fullContainer.dismissEditor()
        XCTAssertNotNil(session.hostedEditor)

        let resumedSession = presenter.openOrResumeSplit(in: store, subject: nil, canvasProvider: provider)
        XCTAssertTrue(resumedSession === session)
        let secondSplitContainer = CourseSplitEditorContainer(
            session: resumedSession,
            presenter: presenter,
            isExpanded: false
        )
        secondSplitContainer.loadViewIfNeeded()
        XCTAssertEqual(resumedSession.hostedEditor.map(ObjectIdentifier.init), initialID)

        // 收起空闲会话后正常释放，避免内存泄漏
        presenter.closeSplitSession(resumedSession)
        secondSplitContainer.dismissEditor()
        XCTAssertNil(resumedSession.hostedEditor)
    }

    // MARK: - 3. 左侧数学识别开关自动暂停与恢复

    func testMathRecognitionGuardAutoPauseAndRestore() {
        var guardState = SplitMathRecognitionGuard()

        // 场景 A：原为开启 -> 开分屏自动暂停 -> 关分屏自动恢复
        XCTAssertEqual(guardState.beginSplit(currentAIEnabled: true), false)
        XCTAssertTrue(guardState.didAutoPause)
        // 重复调用幂等，不丢暂停记录
        XCTAssertNil(guardState.beginSplit(currentAIEnabled: false))
        XCTAssertTrue(guardState.didAutoPause)
        XCTAssertEqual(guardState.endSplit(currentAIEnabled: false), true)
        XCTAssertFalse(guardState.didAutoPause)

        // 场景 B：原为关闭 -> 开分屏不修改 -> 关分屏保持关闭
        XCTAssertNil(guardState.beginSplit(currentAIEnabled: false))
        XCTAssertFalse(guardState.didAutoPause)
        XCTAssertNil(guardState.endSplit(currentAIEnabled: false))

        // 场景 C：开分屏自动暂停后，用户手动在分屏期间切换开关 -> 尊重用户选择，关分屏不强制覆写
        XCTAssertEqual(guardState.beginSplit(currentAIEnabled: true), false)
        guardState.noteManualUserToggle()
        XCTAssertFalse(guardState.didAutoPause)
        XCTAssertNil(guardState.endSplit(currentAIEnabled: false))
    }

    // MARK: - 4. NotebookDocument 画布版本号递增、多播观察者与不覆盖 onStructureChange

    func testDocumentCanvasRevisionAndMulticastObserversPreserveStructureChange() async throws {
        let root = temporaryRoot(self)
        let pageA = NotebookPage.template(.blank, color: .white, size: .letter)
        let pageB = NotebookPage.board(template: .dotted, color: .white)
        let manifest = NotebookManifest(
            title: "线框笔记",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
            pages: [pageA, pageB]
        )
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)

        var structureCalls = 0
        document.onStructureChange = { structureCalls += 1 }

        var events1: [(UUID, Int)] = []
        var events2: [(UUID, Int)] = []
        let token1 = document.addCanvasMutationObserver { pageID, rev in events1.append((pageID, rev)) }
        let token2 = document.addCanvasMutationObserver { pageID, rev in events2.append((pageID, rev)) }

        let revA0 = document.canvasRevision(for: pageA.id)
        let revB0 = document.canvasRevision(for: pageB.id)

        // 落笔路径（setInk）：递增 pageA 版本号，通知全部观察者，且不触发 structureChanged
        let stroke1 = PKDrawing(strokes: [dot(at: CGPoint(x: 40, y: 60))])
        document.canvasDidChangeInk(pageA.id, to: stroke1)
        let revA1 = document.canvasRevision(for: pageA.id)
        XCTAssertNotEqual(revA1, revA0)
        XCTAssertEqual(document.canvasRevision(for: pageB.id), revB0)
        XCTAssertEqual(structureCalls, 0)
        XCTAssertEqual(events1.count, 1)
        XCTAssertEqual(events2.count, 1)
        XCTAssertEqual(events1[0].0, pageA.id)

        let stroke2 = PKDrawing(strokes: [dot(at: CGPoint(x: 40, y: 60)), dot(at: CGPoint(x: 90, y: 120))])
        document.canvasDidChangeInk(pageA.id, to: stroke2)
        let revA2 = document.canvasRevision(for: pageA.id)
        XCTAssertNotEqual(revA2, revA1)
        XCTAssertGreaterThan(events1[1].1, events1[0].1)

        // 结构变更（插入新页 / 修改页面项）：版本号递增、多播观察者收到通知，且原 onStructureChange 照常生效
        document.insertPages([NotebookPage.template(.grid, color: .white, size: .letter)], at: 2)
        let revA3 = document.canvasRevision(for: pageA.id)
        XCTAssertNotEqual(revA3, revA2)
        XCTAssertEqual(structureCalls, 1)
        XCTAssertEqual(events1.count, 3)
        XCTAssertEqual(events2.count, 3)
        XCTAssertGreaterThan(events1[2].1, events1[1].1)

        // 移除观察者 1 后仅观察者 2 持续接收
        document.removeCanvasMutationObserver(token1)
        document.canvasDidChangeInk(pageB.id, to: stroke1)
        XCTAssertEqual(events1.count, 3)
        XCTAssertEqual(events2.count, 4)
        XCTAssertEqual(events2.last?.0, pageB.id)
        document.removeCanvasMutationObserver(token2)
    }

    // MARK: - 5. 350ms 画布变更节流逻辑

    func testCanvasChangeThrottlerCoalescesBurstsAndDeliversLatest() async throws {
        // 默认节流窗口必须为 350ms
        let defaultThrottler = CanvasChangeThrottler<Int> { _ in }
        XCTAssertEqual(defaultThrottler.interval, .milliseconds(350))

        var delivered: [String] = []
        let throttler = CanvasChangeThrottler<String>(interval: .milliseconds(120)) { value in
            delivered.append(value)
        }
        for step in 1...12 {
            throttler.enqueue("rev-\(step)")
        }
        // 高频写入期间不会立即洪水式推送
        XCTAssertTrue(delivered.isEmpty)

        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(delivered, ["rev-12"])

        // 取消后待投递消息不再触发
        throttler.enqueue("rev-cancelled")
        throttler.cancel()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(delivered, ["rev-12"])
    }

    // MARK: - 6. 无限白板拖拽防抖 + 焦点隔离 + 视口截图辅助

    func testWhiteboardResizeSettleFocusSuppressionAndPureViewportSnapshot() async throws {
        let root = temporaryRoot(self)
        let board = NotebookPage.board(template: .dotted, color: .white)
        let manifest = NotebookManifest(
            title: "无线白板",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
            pages: [board]
        )
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        let session = EditorSession(document: document)
        let controller = PageStackController(session: session)
        session.canvas = controller

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in window.isHidden = true }
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        // 验证无限白板已以 solo 形态展开
        XCTAssertEqual(controller.openBoardID, board.id)

        // 连续模拟拖拽分屏分隔条：白板在拖拽过程中使用 resizeSettle 防抖而非逐帧重绘
        let bakesBeforeDrag = controller.bakeCount
        for width in stride(from: CGFloat(980), through: 760, by: -20) {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            window.layoutIfNeeded()
            controller.view.layoutIfNeeded()
        }
        XCTAssertLessThanOrEqual(
            controller.bakeCount - bakesBeforeDrag,
            1,
            "白板拖拽分屏过程中应由 resizeSettle 防抖，避免逐帧重绘 40,000x40,000 画布"
        )
        // 停止拖拽 0.3s 后稳定重排一次
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertEqual(controller.bakeCount - bakesBeforeDrag, 2)

        // 焦点隔离：右侧工坊编辑态时 suppressAutoFirstResponder = true，抑制 ResponderAnchor 抢占焦点
        let anchor = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? ResponderAnchor }.first)
        let externalEditor = FocusHolderView()
        window.addSubview(externalEditor)
        controller.suppressAutoFirstResponder = true
        XCTAssertTrue(externalEditor.becomeFirstResponder())
        externalEditor.resignFirstResponder()
        controller.toolTrayDidChange()
        controller.setModalShowing(true)
        controller.setModalShowing(false)
        controller.reclaimKeys()
        let stolenWhileSuppressed = try await settled { anchor.isFirstResponder }
        XCTAssertFalse(stolenWhileSuppressed, "suppressAutoFirstResponder 开启时不得抢回键盘焦点")

        // 关闭右侧工坊后恢复自动接管键盘快捷键
        controller.suppressAutoFirstResponder = false
        let reclaimedAfterClose = try await settled { anchor.isFirstResponder }
        XCTAssertTrue(reclaimedAfterClose, "关闭分屏后应恢复 ResponderAnchor 快捷键焦点")

        // 左侧落笔回调透传验证
        var touchDownCount = 0
        controller.onCanvasTouchDown = { touchDownCount += 1 }
        controller.strokeHold.onTouchDown?()
        XCTAssertEqual(touchDownCount, 1)

        // 纯净视口截图辅助验证
        let snapshot = controller.capturePureViewportImage(scale: 1.0)
        XCTAssertNotNil(snapshot)
        XCTAssertGreaterThan(snapshot?.size.width ?? 0, 100)
        XCTAssertNil(controller.capturePureSelectionImage(scale: 1.0), "无选区时选区截图应返回 nil")
    }
}
