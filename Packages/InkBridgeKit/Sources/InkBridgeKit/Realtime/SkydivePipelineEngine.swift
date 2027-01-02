import CoreGraphics
import Foundation

// MARK: - Skydive Agentic 指令流水线引擎（Observe → Act → Flush → Verify → Loop/Repair）

/// 单条工具调用在流水线中的结构化回执。
public struct SkydivePipelineStepResult: Codable, Hashable, Sendable {
    public var callID: String
    public var toolName: String
    public var ok: Bool
    public var summary: String
    public var itemID: String?
    public var placedBBox1000: [Int]?
    public var erasedCount: Int?
    public var extra: [String: String]

    public init(
        callID: String,
        toolName: String,
        ok: Bool,
        summary: String,
        itemID: String? = nil,
        placedBBox1000: [Int]? = nil,
        erasedCount: Int? = nil,
        extra: [String: String] = [:]
    ) {
        self.callID = callID
        self.toolName = toolName
        self.ok = ok
        self.summary = summary
        self.itemID = itemID
        self.placedBBox1000 = placedBBox1000
        self.erasedCount = erasedCount
        self.extra = extra
    }

    public var jsonObject: [String: Any] {
        var dict: [String: Any] = [
            "call_id": callID,
            "tool": toolName,
            "ok": ok,
            "summary": summary
        ]
        if let itemID, !itemID.isEmpty { dict["item_id"] = itemID }
        if let placedBBox1000, placedBBox1000.count == 4 { dict["placed_bbox_1000"] = placedBBox1000 }
        if let erasedCount { dict["erased_count"] = erasedCount }
        for (k, v) in extra where dict[k] == nil {
            dict[k] = v
        }
        return dict
    }

    public func toJSONString() -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return #"{"ok":\#(ok)}"#
        }
        return str
    }
}

/// 流水线运行状态快照（驱动 `LiveVoiceFloatingPill` 克制单行进度展示与中断控制）。
public struct SkydivePipelineState: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case idle
        case planning
        case executing
        case verifying
        case repairing
        case completed
        case aborted
        case failed
    }

    public var runID: UUID
    public var phase: Phase
    public var utterance: String
    public var planSteps: [String]
    public var currentStepIndex: Int
    public var totalIterations: Int
    public var maxIterations: Int
    public var repairAttempts: Int
    public var maxRepairAttempts: Int
    public var statusLabel: String?
    public var lastSummary: String?

    public init(
        runID: UUID = UUID(),
        phase: Phase = .idle,
        utterance: String = "",
        planSteps: [String] = [],
        currentStepIndex: Int = 0,
        totalIterations: Int = 0,
        maxIterations: Int = 16,
        repairAttempts: Int = 0,
        maxRepairAttempts: Int = 2,
        statusLabel: String? = nil,
        lastSummary: String? = nil
    ) {
        self.runID = runID
        self.phase = phase
        self.utterance = utterance
        self.planSteps = planSteps
        self.currentStepIndex = currentStepIndex
        self.totalIterations = totalIterations
        self.maxIterations = maxIterations
        self.repairAttempts = repairAttempts
        self.maxRepairAttempts = maxRepairAttempts
        self.statusLabel = statusLabel
        self.lastSummary = lastSummary
    }

    public var isRunning: Bool {
        switch phase {
        case .planning, .executing, .verifying, .repairing:
            return true
        case .idle, .completed, .aborted, .failed:
            return false
        }
    }

    /// 供 `LiveVoiceFloatingPill` 展示的极简进度文案（零 emoji，例如「步骤 2/6 · 校验落位」）。
    public var progressBadgeText: String? {
        guard isRunning else { return nil }
        let total = planSteps.count
        if total >= 2 {
            let stepNum = min(max(1, currentStepIndex + 1), total)
            let label = statusLabel ?? planSteps[min(currentStepIndex, total - 1)]
            let shortLabel = String(label.prefix(16))
            return "步骤 \(stepNum)/\(total) · \(shortLabel)"
        }
        switch phase {
        case .verifying:
            return statusLabel ?? "视觉复核落位中…"
        case .repairing:
            return statusLabel ?? "自动纠偏中…"
        case .planning:
            return statusLabel ?? "规划执行步骤…"
        case .executing:
            if totalIterations > 1 {
                return statusLabel ?? "流水线第 \(totalIterations) 步…"
            }
            return statusLabel
        default:
            return nil
        }
    }
}

/// 流水线安全护栏与自检策略配置。
public struct SkydivePipelinePolicy: Equatable, Sendable {
    public var maxSteps: Int
    public var maxLoopIterations: Int
    public var maxRepairAttempts: Int
    public var enableAutoPostWriteVerification: Bool
    public var minWritesForAutoVerify: Int
    public var stepIdleTimeoutSeconds: TimeInterval
    public var totalTimeoutSeconds: TimeInterval

    public init(
        maxSteps: Int = 16,
        maxLoopIterations: Int = 20,
        maxRepairAttempts: Int = 2,
        enableAutoPostWriteVerification: Bool = true,
        minWritesForAutoVerify: Int = 2,
        stepIdleTimeoutSeconds: TimeInterval = 20.0,
        totalTimeoutSeconds: TimeInterval = 180.0
    ) {
        self.maxSteps = max(1, maxSteps)
        self.maxLoopIterations = max(maxSteps, maxLoopIterations)
        self.maxRepairAttempts = max(0, maxRepairAttempts)
        self.enableAutoPostWriteVerification = enableAutoPostWriteVerification
        self.minWritesForAutoVerify = max(1, minWritesForAutoVerify)
        self.stepIdleTimeoutSeconds = max(3.0, stepIdleTimeoutSeconds)
        self.totalTimeoutSeconds = max(15.0, totalTimeoutSeconds)
    }

    public static let `default` = SkydivePipelinePolicy()
}

/// 用户意图分类器：区分「纠偏/移位」「批量/循环/长流水线」「普通单步短口令」。
public enum SkydivePipelineIntentClassifier {
    private static let correctionMarkers: [String] = [
        "偏了", "写偏", "填偏", "画偏", "错位", "位置不对", "位置错", "老是错", "压住", "压到", "叠在一起", "重叠",
        "往右", "往左", "往上", "往下", "向右", "向左", "向上", "向下", "挪", "移到", "移一下", "移过去", "调整位置", "改一下位置",
        "右边有空", "左边有空", "下面有空", "上面有空", "空着不填", "没填进去", "没对齐", "对齐横线",
        "修正", "纠正", "改一下刚才", "修改刚才", "改错", "重新填", "换个位置", "重调"
    ]

    private static let batchOrLoopMarkers: [String] = [
        "逐页", "每一页", "每页", "逐题", "每一题", "每题", "每道题", "全部填", "都填上", "默写", "所有空", "全部空",
        "从第", "依次", "逐一", "一个个", "循环", "批量", "流水线", "一步一步", "逐步",
        "检查并修正", "检查位置", "填完检查", "填完再检查", "检查一下", "不对就改", "偏了就调", "如果"
    ]

    private static let fillBlankMarkers: [String] = [
        "填空", "默写", "填上", "填进", "填到", "填入", "补全公式", "把公式填", "空白处填", "横线上填", "空里填"
    ]

    public static func isCorrectionOrMoveIntent(_ utterance: String) -> Bool {
        let lower = utterance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return correctionMarkers.contains { lower.contains($0) }
    }

    public static func isBatchOrLoopIntent(_ utterance: String) -> Bool {
        let lower = utterance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if batchOrLoopMarkers.contains(where: { lower.contains($0) }) { return true }
        // 含多个显式顺序连接词的长复合指令自动识别为流水线任务
        let clauses = RealtimeFallbackActionSynthesizer.splitCompoundClauses(utterance)
        return clauses.count >= 3
    }

    public static func isFillBlankIntent(_ utterance: String) -> Bool {
        let lower = utterance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return fillBlankMarkers.contains { lower.contains($0) }
    }
}

/// 每一轮流水线执行结束后由 `SkydivePipelineEngine` 给出的下一步调度决策。
public enum SkydivePipelineDecision: Equatable, Sendable {
    /// 已全部完成（或无需额外轮次），结束当前流水线。
    case finish(summary: String)
    /// 需要立即抓取最新观察帧并向模型发起下一轮 Observe-Act-Verify 续跑。
    case continueWithObservation(
        phase: SkydivePipelineState.Phase,
        regionBBox1000: [Int]?,
        directivePrompt: String
    )
    /// 达到安全护栏上限或显式中止，停止流水线并向用户给出清晰状态。
    case abort(reason: String)
}

/// 纯 Swift、零 UIKit 依赖的 Skydive 流水线状态机与调度决策器（可直接单元测试，也可嵌入 `LiveVoiceSessionController`）。
public struct SkydivePipelineEngine: Sendable {
    public private(set) var policy: SkydivePipelinePolicy
    public private(set) var state: SkydivePipelineState
    public private(set) var stepHistory: [SkydivePipelineStepResult] = []

    /// 当前单次模型轮次（iteration）内采集的统计信息。
    private var currentIterationResults: [SkydivePipelineStepResult] = []
    private var currentIterationWriteCount: Int = 0
    private var currentIterationWriteItemIDs: [String] = []
    private var currentIterationInspectRegion1000: [Int]?
    private var currentIterationRequestedInspect: Bool = false
    private var currentIterationExplicitComplete: String?
    private var currentIterationExplicitAbort: String?
    private var currentIterationDidMutateCanvas: Bool = false
    private var currentIterationDidNavigate: Bool = false
    private var hasPerformedPostWriteVerification: Bool = false
    private var isLoopStyleRun: Bool = false

    public init(policy: SkydivePipelinePolicy = .default) {
        self.policy = policy
        self.state = SkydivePipelineState(maxIterations: policy.maxSteps, maxRepairAttempts: policy.maxRepairAttempts)
    }

    public mutating func reset() {
        state = SkydivePipelineState(maxIterations: policy.maxSteps, maxRepairAttempts: policy.maxRepairAttempts)
        stepHistory.removeAll()
        clearIterationBuffer()
        hasPerformedPostWriteVerification = false
        isLoopStyleRun = false
    }

    /// 开启一条新的指令执行（单步快路径或复杂流水线均可经此统一进入）。
    @discardableResult
    public mutating func beginRun(utterance: String) -> UUID {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLoop = SkydivePipelineIntentClassifier.isBatchOrLoopIntent(trimmed)
        isLoopStyleRun = isLoop
        let maxIter = isLoop ? policy.maxLoopIterations : policy.maxSteps
        let runID = UUID()
        state = SkydivePipelineState(
            runID: runID,
            phase: .executing,
            utterance: trimmed,
            planSteps: [],
            currentStepIndex: 0,
            totalIterations: 1,
            maxIterations: maxIter,
            repairAttempts: 0,
            maxRepairAttempts: policy.maxRepairAttempts,
            statusLabel: nil,
            lastSummary: nil
        )
        stepHistory.removeAll()
        clearIterationBuffer()
        hasPerformedPostWriteVerification = false
        return runID
    }

    public mutating func setPlan(_ steps: [String]) {
        let cleaned = steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        state.planSteps = cleaned
        state.currentStepIndex = min(state.currentStepIndex, max(0, cleaned.count - 1))
        state.statusLabel = cleaned[state.currentStepIndex]
        if state.phase == .planning || state.phase == .idle {
            state.phase = .executing
        }
    }

    public mutating func recordStepResult(
        _ result: SkydivePipelineStepResult,
        isWriteMutation: Bool = false,
        isNavigation: Bool = false,
        isCanvasMutation: Bool = false
    ) {
        currentIterationResults.append(result)
        stepHistory.append(result)
        if isWriteMutation && result.ok {
            currentIterationWriteCount += 1
            if let itemID = result.itemID {
                currentIterationWriteItemIDs.append(itemID)
            }
        }
        if isNavigation && result.ok {
            currentIterationDidNavigate = true
        }
        if isCanvasMutation && result.ok {
            currentIterationDidMutateCanvas = true
        }
    }

    public mutating func recordInspectRequest(regionBBox1000: [Int]?) {
        currentIterationRequestedInspect = true
        currentIterationInspectRegion1000 = regionBBox1000
    }

    public mutating func recordExplicitComplete(summary: String?) {
        currentIterationExplicitComplete = summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "已完成全部步骤"
    }

    public mutating func recordExplicitAbort(reason: String?) {
        currentIterationExplicitAbort = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "已中止流水线"
    }

    public mutating func abortExternally(reason: String = "用户已中断") {
        state.phase = .aborted
        state.lastSummary = reason
        state.statusLabel = nil
        clearIterationBuffer()
    }

    /// 当单次模型轮次结束（所有本轮工具都已落盘完毕）时调用，决定是结束、视觉自检、失败自愈还是继续循环下一步。
    public mutating func evaluateIterationBoundary() -> SkydivePipelineDecision {
        defer { clearIterationBuffer() }

        guard state.isRunning else {
            return .finish(summary: state.lastSummary ?? "")
        }

        // 1) 模型显式要求中止
        if let abortReason = currentIterationExplicitAbort {
            state.phase = .aborted
            state.lastSummary = abortReason
            state.statusLabel = nil
            return .abort(reason: abortReason)
        }

        // 2) 模型显式声明全部完成
        if let completeSummary = currentIterationExplicitComplete {
            state.phase = .completed
            state.lastSummary = completeSummary
            state.statusLabel = nil
            return .finish(summary: completeSummary)
        }

        // 3) 达到最大迭代次数硬护栏（彻底杜绝死循环）
        if state.totalIterations >= state.maxIterations {
            let reason = "已达流水线最大步数上限（\(state.maxIterations) 步），已保留当前全部成果"
            state.phase = .completed
            state.lastSummary = reason
            state.statusLabel = nil
            return .abort(reason: reason)
        }

        // 4) 模型主动调用 inspect_canvas 请求看最新画面再决策
        if currentIterationRequestedInspect {
            state.totalIterations += 1
            state.phase = .verifying
            state.statusLabel = "查看最新画面并核验…"
            let directive = "你请求了 inspect_canvas。下方已附带全部笔迹落盘后的最新真实画面、committed_ai_items 台账与 blank_slots 填空槽。请核对实际位置与状态：若需要修正请调用 move_ai_item / replace_ai_item / delete_ai_item 或继续下一步工具；若已全部准确完成，请调用 pipeline_control(op=\"complete\")。"
            return .continueWithObservation(
                phase: .verifying,
                regionBBox1000: currentIterationInspectRegion1000,
                directivePrompt: directive
            )
        }

        // 5) 本轮出现工具失败（ok == false），且仍在自愈预算内 → 立即回传失败详情与最新画面让模型修复重试
        let failedSteps = currentIterationResults.filter { !$0.ok }
        if !failedSteps.isEmpty && state.repairAttempts < state.maxRepairAttempts {
            state.repairAttempts += 1
            state.totalIterations += 1
            state.phase = .repairing
            state.statusLabel = "自动修正失败步骤（\(state.repairAttempts)/\(state.maxRepairAttempts)）…"
            let failureBrief = failedSteps.map { "\($0.toolName): \($0.summary)" }.joined(separator: "；")
            let directive = "上一步有操作未成功（\(failureBrief)）。请根据最新真实画面与 committed_ai_items 调整参数并修正执行；若确认无需重试则调用 pipeline_control(op=\"complete\")。"
            return .continueWithObservation(
                phase: .repairing,
                regionBBox1000: nil,
                directivePrompt: directive
            )
        }

        // 6) 自动落墨视觉复核（Post-Write Self-Verification）：
        //    当本轮批量写了 >= minWritesForAutoVerify 处内容，或属于填空/纠偏场景并产生了写字/移动/替换落墨时，
        //    自动送回落盘后的最新带 AI1/AI2... 标尺图做 1 次视觉验收，压等号/错位立刻自修！
        let isCorrectionOrFill = SkydivePipelineIntentClassifier.isCorrectionOrMoveIntent(state.utterance)
            || SkydivePipelineIntentClassifier.isFillBlankIntent(state.utterance)
        let shouldAutoVerify = policy.enableAutoPostWriteVerification
            && !hasPerformedPostWriteVerification
            && state.repairAttempts < state.maxRepairAttempts
            && (
                currentIterationWriteCount >= policy.minWritesForAutoVerify
                || (isCorrectionOrFill && currentIterationWriteCount >= 1)
            )
        if shouldAutoVerify {
            hasPerformedPostWriteVerification = true
            state.totalIterations += 1
            state.phase = .verifying
            state.statusLabel = "视觉复核落墨位置…"
            let idsList = currentIterationWriteItemIDs.isEmpty ? "刚写入的 AI 项" : currentIterationWriteItemIDs.joined(separator: ", ")
            let directive = """
            [落墨自检] 刚才已落盘 \(idsList)。请仔细查看最新画面（青色虚线框标出了你写下的 AI1..AIn 真实落位）与 committed_ai_items / blank_slots：
            1. 逐项核对是否压住印刷文字、等号「=」或偏离对应横线/空格，以及上下分式是否居中贴合横线上方；
            2. 偏移时用 ai_item_action，传 op="move"、原 item_id 和对应横线的 target_blank_id。需要改字时用 op="replace"。有目标横线时不要估算偏移量或叠写；
            3. 若所有位置均已准确且原任务全部完成，立刻输出 {"tool":"pipeline_control","op":"complete","summary":"位置已核对无误"} 结束。
            """
            return .continueWithObservation(
                phase: .verifying,
                regionBBox1000: nil,
                directivePrompt: directive
            )
        }

        // 7) 显式多步计划或循环任务：若模型尚未调用 complete 且本轮执行了有效步骤（如翻页进入下一次循环迭代），推进下一步并回传新画面
        let hasRemainingPlan = !state.planSteps.isEmpty && (state.currentStepIndex + 1 < state.planSteps.count)
        let shouldContinueLoop = !currentIterationResults.isEmpty && (
            hasRemainingPlan
            || (isLoopStyleRun && (currentIterationDidNavigate || currentIterationDidMutateCanvas))
        )
        if shouldContinueLoop {
            if hasRemainingPlan {
                state.currentStepIndex += 1
                state.statusLabel = state.planSteps[state.currentStepIndex]
            } else {
                state.statusLabel = "继续执行第 \(state.totalIterations + 1) 步…"
            }
            state.totalIterations += 1
            state.phase = .executing
            let nextHint: String = {
                if !state.planSteps.isEmpty && state.currentStepIndex < state.planSteps.count {
                    return "当前进度：准备执行计划第 \(state.currentStepIndex + 1)/\(state.planSteps.count) 步「\(state.planSteps[state.currentStepIndex])」。"
                }
                return "上一步动作已全部落盘，请基于最新画面继续执行用户指令「\(state.utterance)」的下一步或下一轮循环；若原任务已全部完成，请调用 pipeline_control(op=\"complete\")。"
            }()
            return .continueWithObservation(
                phase: .executing,
                regionBBox1000: nil,
                directivePrompt: nextHint
            )
        }

        // 8) 默认完成（单步普通口令 1 轮直出零额外延迟）
        let summary = currentIterationResults.last?.summary ?? "已完成"
        state.phase = .completed
        state.lastSummary = summary
        state.statusLabel = nil
        return .finish(summary: summary)
    }

    /// 构造标准化的下一轮 Observation 文本（供流式通道与原生 Realtime 通道复用）。
    public static func buildObservationPrompt(
        stepIndex: Int,
        originalUtterance: String,
        results: [SkydivePipelineStepResult],
        committedItems: [RealtimeCommittedAIItemPromptSummary],
        blankSlots: [RealtimeBlankSlot],
        directivePrompt: String
    ) -> String {
        var payload: [String: Any] = [
            "pipeline_step": stepIndex,
            "original_utterance": originalUtterance,
            "step_results": results.map(\.jsonObject)
        ]
        if !committedItems.isEmpty {
            payload["committed_ai_items"] = committedItems.map(\.promptJSONObject)
        }
        if !blankSlots.isEmpty {
            payload["blank_slots"] = blankSlots.map(\.promptJSONObject)
        }
        let jsonStr: String = {
            guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let str = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return str
        }()
        return "[Skydive 流水线执行回执与最新观察]\n\(jsonStr)\n\(directivePrompt)"
    }

    private mutating func clearIterationBuffer() {
        currentIterationResults.removeAll(keepingCapacity: true)
        currentIterationWriteCount = 0
        currentIterationWriteItemIDs.removeAll(keepingCapacity: true)
        currentIterationInspectRegion1000 = nil
        currentIterationRequestedInspect = false
        currentIterationExplicitComplete = nil
        currentIterationExplicitAbort = nil
        currentIterationDidMutateCanvas = false
        currentIterationDidNavigate = false
    }
}
