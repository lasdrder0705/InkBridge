import CoreGraphics
import Foundation
import XCTest
@testable import InkBridgeKit

final class SkydivePipelineAndRegistryTests: XCTestCase {

    // MARK: - 1. CommittedAIItemRegistry CRUD / 重投影 / 存活对账

    func testCommittedAIItemRegistryRegisterResolveUpdateMoveDeleteAndReconcile() {
        var registry = CommittedAIItemRegistry()
        let pageID = UUID()
        let d1 = Date(timeIntervalSinceReferenceDate: 100.001)
        let d2 = Date(timeIntervalSinceReferenceDate: 100.002)
        let d3 = Date(timeIntervalSinceReferenceDate: 100.003)

        let item1 = registry.register(
            kind: .writeInk,
            text: #"1-2\sin^{2}\alpha"#,
            colorHex: "#1E4FB8",
            fontSizePt: 24,
            tool: .pen,
            verticalAlign: .aboveLine,
            surface: .paper(pageID: pageID, pageIndex: 0),
            contentBounds: CGRect(x: 300, y: 500, width: 120, height: 28),
            strokeCreationDates: [d1, d2],
            turnID: 1
        )
        let item2 = registry.register(
            kind: .writeInk,
            text: #"\frac{\tan\alpha+\tan\beta}{1-\tan\alpha\tan\beta}"#,
            surface: .paper(pageID: pageID, pageIndex: 0),
            contentBounds: CGRect(x: 200, y: 320, width: 140, height: 48),
            strokeCreationDates: [d3],
            turnID: 1
        )

        XCTAssertEqual(item1.id, "AI1")
        XCTAssertEqual(item2.id, "AI2")
        XCTAssertEqual(registry.resolve(idOrQuery: "ai1")?.id, "AI1")
        XCTAssertEqual(registry.resolve(idOrQuery: "1")?.id, "AI1")
        XCTAssertEqual(registry.resolve(idOrQuery: "latest")?.id, "AI2")
        XCTAssertEqual(registry.resolve(idOrQuery: "1-2sin²α")?.id, "AI1")

        // 平移并验证包围盒更新
        let moved = registry.offsetItem(id: "AI1", dx: 80, dy: -4)
        XCTAssertEqual(moved?.contentBounds, CGRect(x: 380, y: 496, width: 120, height: 28))

        // 视口反投影摘要
        let vp = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let summaries = registry.promptSummaries(
            for: registry.items(onPaperPageID: pageID),
            projectBounds: { $0.contentBounds },
            viewportBounds: vp
        )
        XCTAssertEqual(summaries.count, 2)
        XCTAssertEqual(summaries[0].id, "AI1")
        XCTAssertEqual(summaries[0].bbox1000, [380, 496, 500, 524])

        // 激光圈相交命中 AI1
        let laserHit = registry.resolveIntersecting(
            viewportRect: CGRect(x: 375, y: 490, width: 130, height: 40),
            in: registry.items(onPaperPageID: pageID),
            projectBounds: { $0.contentBounds }
        )
        XCTAssertEqual(laserHit?.id, "AI1")

        // 存活对账：模拟用户手动撤销/擦掉了 d3（AI2 全部笔画消失），AI1 仅剩 d1
        registry.reconcile(survivingStrokeDates: [d1], survivingEntityIDs: nil, onPaperPageID: pageID)
        XCTAssertEqual(registry.count, 1)
        XCTAssertEqual(registry.item(id: "AI1")?.strokeCreationDates, [d1])
        XCTAssertNil(registry.item(id: "AI2"))

        // 精确删除
        let removed = registry.remove(id: "AI1")
        XCTAssertEqual(removed?.id, "AI1")
        XCTAssertTrue(registry.isEmpty)
    }

    // MARK: - 2. 新工具 Schema 四路径解析（删除便签 / 完整套索 / 投屏 / AI 对象 CRUD / 实体 / 流水线 / 讲题）

    func testNewToolsSchemaParsingAndFallbackSynthesis() {
        // 1) 删除便签（NDJSON + 别名 + 中文兜底）
        var parser = RealtimeNDJSONActionParser()
        let ndjson = """
        {"tool":"sticky_note","action":"delete"}
        {"tool":"sticky_note","action":"delete_all"}
        {"tool":"sticky_note","action":"move","anchor":{"x":520,"y":240}}
        {"tool":"ai_item_action","op":"move","item_id":"AI5","dx":120,"dy":0}
        {"tool":"replace_ai_item","item_id":"AI3","text":"\\\\frac{\\\\tan\\\\alpha+\\\\tan\\\\beta}{1-\\\\tan\\\\alpha\\\\tan\\\\beta}","target_blank_id":"B3","vertical_align":"above_line"}
        {"tool":"lasso_action","op":"select","mode":"rectangle","target_landmark_id":"L2"}
        {"tool":"lasso_action","op":"teach","attach_mode":"composite"}
        {"tool":"projection_action","op":"start"}
        {"tool":"projection_action","op":"standby_wallpaper"}
        {"tool":"projection_action","op":"set_alignment","alignment_mode":"full_page"}
        {"tool":"entity_action","op":"delete_page","page":2}
        {"tool":"pipeline_control","op":"set_plan","steps":["逐题填6空","视觉复核纠偏"]}
        {"tool":"inspect_canvas","region":{"x":120,"y":580,"w":760,"h":120}}
        {"tool":"pipeline_control","op":"complete","summary":"全部完成"}
        {"tool":"teaching_action","op":"start_lesson","attach_mode":"composite"}
        """
        let items = parser.feed(ndjson) + parser.finish()
        let actions = items.compactMap(\.action)
        XCTAssertEqual(actions.count, 15)

        if case .stickyNote(let del) = actions[0] {
            XCTAssertEqual(del.op, .delete)
        } else { XCTFail("Expected sticky_note delete") }

        if case .stickyNote(let delAll) = actions[1] {
            XCTAssertEqual(delAll.op, .deleteAll)
        } else { XCTFail("Expected sticky_note delete_all") }

        if case .stickyNote(let mv) = actions[2] {
            XCTAssertEqual(mv.op, .move)
            XCTAssertNotNil(mv.anchor)
        } else { XCTFail("Expected sticky_note move") }

        if case .aiItemAction(let mvItem) = actions[3] {
            XCTAssertEqual(mvItem.op, .move)
            XCTAssertEqual(mvItem.itemID, "AI5")
            XCTAssertEqual(mvItem.dx ?? 0, 0.12, accuracy: 1e-4)
        } else { XCTFail("Expected ai_item_action move") }

        if case .aiItemAction(let rep) = actions[4] {
            XCTAssertEqual(rep.op, .replace)
            XCTAssertEqual(rep.itemID, "AI3")
            XCTAssertEqual(rep.targetBlankID, "B3")
            XCTAssertEqual(rep.verticalAlign, .aboveLine)
        } else { XCTFail("Expected replace_ai_item") }

        if case .lassoAction(let sel) = actions[5] {
            XCTAssertEqual(sel.op, .select)
            XCTAssertEqual(sel.mode, "rectangle")
            XCTAssertEqual(sel.targetLandmarkID, "L2")
        } else { XCTFail("Expected lasso_action select") }

        if case .lassoAction(let teach) = actions[6] {
            XCTAssertEqual(teach.op, .teach)
            XCTAssertEqual(teach.attachMode, "composite")
        } else { XCTFail("Expected lasso_action teach") }

        if case .projectionAction(let projStart) = actions[7] {
            XCTAssertEqual(projStart.op, .start)
        } else { XCTFail("Expected projection_action start") }

        if case .projectionAction(let standby) = actions[8] {
            XCTAssertEqual(standby.op, .standbyWallpaper)
        } else { XCTFail("Expected projection_action standby_wallpaper") }

        if case .projectionAction(let align) = actions[9] {
            XCTAssertEqual(align.op, .setAlignment)
            XCTAssertEqual(align.alignmentMode, "full_page")
        } else { XCTFail("Expected projection_action set_alignment") }

        if case .entityAction(let delPage) = actions[10] {
            XCTAssertEqual(delPage.op, .deletePage)
            XCTAssertEqual(delPage.page, 2)
        } else { XCTFail("Expected entity_action delete_page") }

        if case .pipelineControl(let plan) = actions[11] {
            XCTAssertEqual(plan.op, .setPlan)
            XCTAssertEqual(plan.steps.count, 2)
        } else { XCTFail("Expected pipeline_control set_plan") }

        if case .pipelineControl(let inspect) = actions[12] {
            XCTAssertEqual(inspect.op, .inspectCanvas)
            XCTAssertNotNil(inspect.region)
        } else { XCTFail("Expected inspect_canvas") }

        if case .pipelineControl(let done) = actions[13] {
            XCTAssertEqual(done.op, .complete)
        } else { XCTFail("Expected pipeline_control complete") }

        if case .teachingAction(let lesson) = actions[14] {
            XCTAssertEqual(lesson.op, .startLesson)
        } else { XCTFail("Expected teaching_action start_lesson") }

        // OpenAI / Gemini 函数声明包含全部新工具
        let openAITools = RealtimeToolSchemaRegistry.openAIToolDeclarations(includeCoursewareTools: false)
        let toolNames = Set(openAITools.compactMap { $0["name"] as? String })
        for expected in ["sticky_note", "ai_item_action", "lasso_action", "projection_action", "entity_action", "pipeline_control", "teaching_action"] {
            XCTAssertTrue(toolNames.contains(expected), "Missing OpenAI tool declaration: \(expected)")
        }
        let geminiTools = RealtimeToolSchemaRegistry.geminiFunctionDeclarations(includeCoursewareTools: false)
        XCTAssertEqual(geminiTools.count, openAITools.count)

        // 兜底合成器：复现录屏 1「删除便签」「用套索选中这一页的题目」及「投屏」
        let delNoteFB = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "删除便签",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .stickyNote(let cmd)? = delNoteFB.action {
            XCTAssertEqual(cmd.op, .delete)
        } else { XCTFail("删除便签必须兜底命中 sticky_note(delete)，不能返回空动作") }

        let lassoFB = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "用套索选中这一页的题目",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .lassoAction(let cmd)? = lassoFB.action {
            XCTAssertEqual(cmd.op, .select)
            XCTAssertEqual(cmd.mode, "rectangle")
        } else { XCTFail("用套索选中题目必须兜底命中 lasso_action(select)，绝不能画蓝圈") }

        let projFB = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "切换隐私壁纸",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .projectionAction(let cmd)? = projFB.action {
            XCTAssertEqual(cmd.op, .standbyWallpaper)
        } else { XCTFail("切换隐私壁纸应命中 projection_action(standby_wallpaper)") }
    }

    // MARK: - 3. 填空基线对齐与纠偏不锁回激光框

    func testWriteInkAboveLineAndBlankSlotDoesNotOverlapLineOrLockBackIntoLaser() {
        let viewport = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        // 模拟第 5 题第 3 空：印刷 `=` 在 x=580，右边空白槽 B6 在 x=[600, 820]，下划线在 y=650
        let slotB6 = RealtimeBlankSlot(
            id: "B6",
            lineText: "5. cos 2α = ___ = ___ = ___",
            slotIndexInLine: 3,
            bounds: RealtimeNormRect(x: 0.60, y: 0.61, width: 0.22, height: 0.04),
            baselineY: 0.65
        )
        // 模拟用户激光红圈套在压着 `=` 的错误旧字（x=[480, 595]），同时导演 AI 误把 laser_region 指向旧圈
        let staleLaserBox = CGRect(x: 480, y: 610, width: 115, height: 48)
        let badLaserDirective = SpatialLayoutDirective(
            placementMode: .laserRegion,
            writeRegion1000: [480, 610, 595, 658]
        )
        let pdfLineObstacle = CGRect(x: 100, y: 620, width: 760, height: 34)

        let ctx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            laserBoxInViewport: staleLaserBox,
            suggestedWriteZoneInViewport: staleLaserBox,
            avoidRects: [pdfLineObstacle],
            laserPreferredAnchorMode: .laserInside,
            layoutDirective: badLaserDirective,
            blankSlots: [slotB6],
            isCorrectionOrMoveTurn: true
        )

        // 1) 通过 target_blank_id="B6" + above_line 写入分式：必须精准落在 x >= 600 且底边 <= 650，绝不穿线也不锁回 x=480！
        let fracCmd = WriteInkCommand(
            text: #"\frac{\tan\alpha+\tan\beta}{1-\tan\alpha\tan\beta}"#,
            fontSizePt: 24,
            verticalAlign: .aboveLine,
            targetBlankID: "B6"
        )
        let outcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(fracCmd, context: ctx)
        XCTAssertFalse(outcome.strokes.isEmpty)
        XCTAssertGreaterThanOrEqual(outcome.placedBounds.minX, 598, "填空答案必须落在 B6 空格内，不能左偏压等号")
        XCTAssertLessThanOrEqual(outcome.placedBounds.maxY, 650.5, "分式底边必须贴在横线 y=650 上方，不能穿线")

        // 2) 纠偏轮次显式传 anchor 到右边 (620, 645) + above_line：导演的 stale laserRegion 绝不能劫持回 x=480！
        var coordinator = RealtimeTurnLayoutCoordinator()
        coordinator.beginTurn(
            utterance: "不是你这个位置怎么老是错的呀，右边有空你不填",
            sceneKey: "page:1",
            activeLaserBox: staleLaserBox
        )
        let fixCmd = WriteInkCommand(
            text: #"1-2\sin^{2}\alpha"#,
            anchor: RealtimeNormPoint(x: 0.62, y: 0.645),
            anchorMode: .viewport,
            fontSizePt: 22,
            verticalAlign: .aboveLine
        )
        let (_, fixOutcome) = coordinator.synthesizeNextWithOutcome(
            action: .writeInk(fixCmd),
            baseContext: ctx,
            sceneKey: "page:1"
        )
        XCTAssertNotNil(fixOutcome)
        XCTAssertGreaterThanOrEqual(fixOutcome!.placedBounds.minX, 610, "纠偏落点必须尊重模型向右移位，绝不被旧激光框吸回等号")
        XCTAssertLessThanOrEqual(fixOutcome!.placedBounds.maxY, 646, "above_line 必须使底边高于目标基线")
    }

    // MARK: - 4. SkydivePipelineEngine 多步/自动复核/纠偏/循环/防死循环

    func testPipelineEngineAutoVerifyAfterBatchFillAndCompleteAfterRepair() {
        var engine = SkydivePipelineEngine(policy: SkydivePipelinePolicy(
            maxSteps: 10,
            maxLoopIterations: 12,
            maxRepairAttempts: 2,
            enableAutoPostWriteVerification: true,
            minWritesForAutoVerify: 2
        ))
        engine.beginRun(utterance: "把这 6 道公式全部默写填到对应横线上，然后检查位置")
        engine.setPlan(["填写 6 道公式", "视觉复核位置并纠偏"])
        XCTAssertEqual(engine.state.progressBadgeText, "步骤 1/2 · 填写 6 道公式")

        // Iteration 1: 写入 2 题
        engine.recordStepResult(
            SkydivePipelineStepResult(callID: "c1", toolName: "write_ink", ok: true, summary: "书写 Q1", itemID: "AI1", placedBBox1000: [200, 200, 420, 235]),
            isWriteMutation: true,
            isCanvasMutation: true
        )
        engine.recordStepResult(
            SkydivePipelineStepResult(callID: "c2", toolName: "write_ink", ok: true, summary: "书写 Q5_3", itemID: "AI2", placedBBox1000: [520, 620, 620, 650]),
            isWriteMutation: true,
            isCanvasMutation: true
        )
        let d1 = engine.evaluateIterationBoundary()
        if case .continueWithObservation(let phase, _, let prompt) = d1 {
            XCTAssertEqual(phase, .verifying)
            XCTAssertTrue(prompt.contains("AI1"))
            XCTAssertTrue(prompt.contains("AI2"))
        } else {
            XCTFail("批量填空后应自动触发一次视觉复核，而非直接结束")
        }

        // Iteration 2: 模型发现 AI2 偏左，调用 move_ai_item + inspect_canvas 复查
        engine.recordStepResult(
            SkydivePipelineStepResult(callID: "c3", toolName: "ai_item_action", ok: true, summary: "已精准移动 AI2", itemID: "AI2", placedBBox1000: [610, 620, 710, 650]),
            isWriteMutation: true,
            isCanvasMutation: true
        )
        engine.recordInspectRequest(regionBBox1000: [500, 580, 860, 700])
        let d2 = engine.evaluateIterationBoundary()
        if case .continueWithObservation(let phase, let region, _) = d2 {
            XCTAssertEqual(phase, .verifying)
            XCTAssertEqual(region, [500, 580, 860, 700])
        } else {
            XCTFail("inspect_canvas 必须触发下一轮局部放大观察")
        }

        // Iteration 3: 确认无误，调用 complete 结束
        engine.recordExplicitComplete(summary: "全部 6 空已核对无误")
        let d3 = engine.evaluateIterationBoundary()
        XCTAssertEqual(d3, .finish(summary: "全部 6 空已核对无误"))
        XCTAssertEqual(engine.state.phase, .completed)
        XCTAssertNil(engine.state.progressBadgeText)
    }

    func testPipelineEngineHandlesLoopMaxStepsGuardAndFailureRepair() {
        var engine = SkydivePipelineEngine(policy: SkydivePipelinePolicy(
            maxSteps: 3,
            maxLoopIterations: 3,
            maxRepairAttempts: 1,
            enableAutoPostWriteVerification: false
        ))
        engine.beginRun(utterance: "逐页检查第 1 到 5 页并标出重点")

        // Iteration 1: 出现一次失败 → 触发自愈修复
        engine.recordStepResult(SkydivePipelineStepResult(callID: "f1", toolName: "lasso_action", ok: false, summary: "选区为空"))
        let d1 = engine.evaluateIterationBoundary()
        if case .continueWithObservation(let phase, _, let prompt) = d1 {
            XCTAssertEqual(phase, .repairing)
            XCTAssertTrue(prompt.contains("选区为空"))
        } else {
            XCTFail("工具失败在修复预算内必须触发自愈重试")
        }

        // Iteration 2: 翻页循环继续
        engine.recordStepResult(
            SkydivePipelineStepResult(callID: "p2", toolName: "ui_action", ok: true, summary: "已翻到第 2 页"),
            isNavigation: true
        )
        let d2 = engine.evaluateIterationBoundary()
        if case .continueWithObservation(let phase, _, _) = d2 {
            XCTAssertEqual(phase, .executing)
        } else {
            XCTFail("循环指令翻页后应继续下一步观察")
        }

        // Iteration 3: 触及 maxLoopIterations=3 硬上限 → 安全中止防死循环
        engine.recordStepResult(
            SkydivePipelineStepResult(callID: "p3", toolName: "ui_action", ok: true, summary: "已翻到第 3 页"),
            isNavigation: true
        )
        let d3 = engine.evaluateIterationBoundary()
        if case .abort(let reason) = d3 {
            XCTAssertTrue(reason.contains("上限"))
        } else {
            XCTFail("达到 maxLoopIterations 时必须触发硬上限中止防死循环")
        }
    }

    func testSingleSimpleCommandFinishesInOneIterationWithZeroExtraOverhead() {
        var engine = SkydivePipelineEngine()
        engine.beginRun(utterance: "删除便签")
        engine.recordStepResult(
            SkydivePipelineStepResult(callID: "s1", toolName: "sticky_note", ok: true, summary: "已删除便签"),
            isCanvasMutation: true
        )
        let decision = engine.evaluateIterationBoundary()
        XCTAssertEqual(decision, .finish(summary: "已删除便签"))
        XCTAssertEqual(engine.state.totalIterations, 1)
    }

    func testSpatialLayoutGridOverlayDrawsCommittedAIItemsAndBlankSlots() {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cg = CGContext(
            data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 1600,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let base = cg.makeImage() else {
            return XCTFail("Failed to make base CGImage")
        }
        let item = RealtimeCommittedAIItemPromptSummary(
            id: "AI1",
            kind: "write_ink",
            text: "1-2sin²α",
            bounds: RealtimeNormRect(x: 0.50, y: 0.60, width: 0.14, height: 0.05),
            strokeCount: 11
        )
        let slot = RealtimeBlankSlot(
            id: "B6",
            lineText: "5. cos 2α = ___",
            slotIndexInLine: 3,
            bounds: RealtimeNormRect(x: 0.62, y: 0.60, width: 0.20, height: 0.05),
            baselineY: 0.65
        )
        let rendered = SpatialLayoutGridOverlayRenderer.renderGridOverlay(
            baseImage: base,
            committedAIItems: [item],
            blankSlots: [slot]
        )
        XCTAssertNotNil(rendered)
        XCTAssertEqual(rendered?.width, 400)
        XCTAssertEqual(rendered?.height, 300)
    }

    func testStreamingTransportSendObservationTurnAfterDisconnectDoesNotEmitThinkingOrLeakTask() async throws {
        let config = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://example.invalid/v1",
            model: "gpt-4o-mini",
            apiKey: "test-key",
            enableVoicePlayback: false,
            includeCoursewareTools: false
        )
        let transport = StreamingVoiceFallbackTransport(config: config)
        try await transport.connect()
        await transport.disconnect()
        await transport.sendObservationTurn(text: "请核验 AI1 位置", visualFrame: nil)
        await transport.sendTextUtterance("断线后文本")
        await transport.interrupt()

        var sawDisconnected = false
        var sawThinkingOrTranscriptAfterDisconnect = false
        for await event in transport.events {
            switch event {
            case .stateChanged(.disconnected):
                sawDisconnected = true
            case .stateChanged(.thinking), .userTranscript:
                if sawDisconnected {
                    sawThinkingOrTranscriptAfterDisconnect = true
                }
            case .interrupted:
                if sawDisconnected {
                    XCTAssertFalse(
                        sawThinkingOrTranscriptAfterDisconnect,
                        "disconnect() 后调用 sendObservationTurn / sendTextUtterance 绝不可再发出 .thinking 或泄漏网络 Task"
                    )
                    return
                }
            default:
                break
            }
        }
        XCTFail("应收到断线后的哨兵事件")
    }
}
