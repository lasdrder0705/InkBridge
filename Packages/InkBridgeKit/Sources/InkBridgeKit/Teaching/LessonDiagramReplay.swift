import Foundation

extension LessonReducer {
    /// 旧版矢量历史只存了第一次生成的指图结果。复用本地已存的原始拍次重新绑定几何，
    /// 既不请求模型，也不改动磁盘上的历史。复杂变换和未写完的半笔保留原检查点。
    public static func restoreVectorBoard(
        in state: inout LessonState, before cursor: Int, migrateLegacy: Bool, baseVisuals: [LessonActiveSyncVisual] = []
    ) {
        let vector = state.source.photoLayout == .vectorBoard
        let restored = vector && state.source.directPhoto != true && restoreEmptyDiagram(in: &state)
        if vector, migrateLegacy || restored {
            LessonDiagramReconciliation.alignGivenGeometry(in: &state)
            rebuildDrawing(in: &state, before: cursor, resynchronize: true)
        }
        var initial = baseVisuals
        if vector {
            for v in LessonDiagramCues.givenVisuals(in: state) {
                LessonActiveSyncVisual.merge(v, into: &initial)
            }
        }
        state.persistentSyncVisuals = rebuildPersistentSyncVisuals(
            from: state.plan.steps, upToExclusive: cursor, knownPoints: state.visiblePoints, baseVisuals: initial)
        state.formulaDockItems = []
        for step in state.plan.steps.prefix(max(0, cursor)) {
            if step.ops.contains(where: { $0.op.kind == .clearAI }) { state.formulaDockItems.removeAll() }
            let derived = step.syncActions.filter { $0.zone == .zoneFormulaDock && !$0.ephemeral }.compactMap(\.contentText)
            for text in [step.formulaDockText].compactMap({ $0 }) + derived
                where !text.isEmpty && !state.formulaDockItems.contains(text) { state.formulaDockItems.append(text) }
        }
    }

    /// 题图和播放图层都为空时，尝试仅根据原始条件恢复，不把后续步骤或笔迹变成题设。
    private static func restoreEmptyDiagram(in state: inout LessonState) -> Bool {
        guard state.objects.isEmpty, state.partialInks.isEmpty, !state.plan.steps.isEmpty,
              state.plan.steps.allSatisfy({ $0.ops.isEmpty && $0.anchors.isEmpty }) else { return false }
        let text = state.problemText.isEmpty ? state.source.summary : state.problemText
        guard !text.isEmpty else { return false }
        let draft = LessonStep(say: "", anchors: state.source.anchors.filter { !$0.needsUserConfirmation }
            .map { LessonAnchorSpec(name: $0.name, point: $0.boardPoint) }, problemText: text)
        let outline = state.source.anchors.isEmpty
            ? LessonDiagramReconstruction.parallelRayOutline(statement: text) ?? draft : draft
        var base = LessonState(source: state.source)
        guard LessonPhotoBoard.install(outline, in: &base), base.objects.values.contains(where: {
            [.line, .poly, .chain, .circle, .arc, .ring, .rect, .path].contains($0.kind)
        }) else { return false }
        state.source = base.source
        state.originalPoints = base.originalPoints
        state.readOnlyPointNames.formUnion(base.readOnlyPointNames)
        state.visiblePoints.merge(base.originalPoints) { old, _ in old }
        state.objects = base.objects
        state.objectOrder = base.objectOrder
        return true
    }

    public static func rewindVectorBoard(in state: inout LessonState, to index: Int) {
        guard state.source.photoLayout == .vectorBoard, state.plan.steps.indices.contains(index) else { return }
        rebuildDrawing(in: &state, before: index, resynchronize: false)
        let prefix = Set(state.plan.steps.prefix(index).map(\.stepID))
        state.shownHistory.removeAll { !prefix.contains($0.stepID) }
        state.lastCheckpoint = nil
    }

    private static func rebuildDrawing(in state: inout LessonState, before cursor: Int, resynchronize: Bool) {
        let steps = state.plan.steps
        let drawable: Set<LessonOpKind> = [.point, .line, .arrow, .circle, .ring, .arc, .right, .poly,
                                           .rect, .text, .let, .chain, .path]
        guard !steps.isEmpty, steps.allSatisfy({ $0.ops.allSatisfy { drawable.contains($0.op.kind) } }),
              state.partialInks.isEmpty || !resynchronize else { return }
        var work = state
        let operations = steps.flatMap(\.ops)
        let ids = Set(operations.compactMap { $0.objectID ?? state.receipts[$0.opID]?.objectID })
        work.objects = state.objects.filter { !ids.contains($0.key) || $0.value.origin != .aiTemporary }
        work.objectOrder.removeAll { work.objects[$0] == nil }
        if resynchronize { LessonDiagramReconciliation.removeOverlays(in: &work) }
        let activeNames = Set(steps.flatMap(\.anchors).map(\.name) + steps.flatMap(\.assignedVertices)
            .compactMap { $0 }.flatMap { $0.compactMap { $0 } })
        work.visiblePoints = work.visiblePoints.filter { !activeNames.contains($0.key) || work.originalPoints[$0.key] != nil }
        work.currentOpProgresses = []
        work.stepBaseObjects = nil
        work.stepBaseVisiblePoints = nil
        work.stepBaseSyncVisuals = nil
        work.shownHistory = []
        work.plan.steps = []
        work.persistentSyncVisuals = LessonDiagramCues.givenVisuals(in: work)
        work.activeTurnExpectedBaseRevision = work.sceneRevision
        // 后续步骤只在私有副本中计算。对外恢复到存档时真正已经公开的进度。
        var visible = work
        for (i, input) in steps.enumerated() {
            if !resynchronize && i >= cursor { break }
            work.currentStepIndex = i
            work.currentOpProgresses = []
            if resynchronize {
                _ = reduce(state: &work, event: .stepReceived(identity: work.identity, stepIndex: i,
                    step: input, baseRevision: work.activeTurnExpectedBaseRevision))
                guard work.plan.steps.count == i + 1 else { return }
            } else {
                work.plan.steps.append(input)
            }
            let bound = work.plan.steps[i]
            applyPlaybackProgress(state: &work, step: bound, stepProgress: 1,
                opProgresses: Array(repeating: 1, count: bound.ops.count))
            if i + 1 == cursor { visible = work }
        }
        if resynchronize {
            state.plan.steps = work.plan.steps
            if let current = state.currentStep, state.currentStepIndex < cursor {
                state.currentOpProgresses = Array(repeating: 1, count: current.ops.count)
            }
        }
        state.objects = visible.objects
        state.objectOrder = visible.objectOrder
        state.visiblePoints = visible.visiblePoints
        state.receipts = visible.receipts
    }
}
