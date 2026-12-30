import Foundation
import Testing
@testable import InkBridgeKit

@Suite("答疑台板书与播放帧")
struct LessonPresentationTests {
    private typealias Formatter = LessonMathTextFormatter

    @Test("原图题用实际图框定位，千分坐标与归一化坐标等价，回放复用入队时的坐标")
    func photoTargetsFollowTheFittedImage() throws {
        let image = LessonRect(x: 24, y: 85.75, width: 502, height: 376.5)
        let source = LessonSource(kind: .photoAttachment, sourceImagePosition: image)
        var state = LessonState(source: source)
        var decoder = LessonStreamDecoder()
        let raw = #"{"speech":"看原图的两个焦点。","actions":[{"op":"draw_aux_line","zone":"zone_visual","target":"sourceUV:[0.78,0.46]->[0.9,0.46]","ephemeral":false},{"op":"temp_circle","zone":"zone_visual","target":"source1000:[900,460]"}]}"#
        let step = try #require(decoder.append(text: raw, final: true).compactMap { event -> LessonStep? in
            if case .stepValidated(_, let step) = event { return step }
            return nil
        }.first)
        #expect(step.syncActions.allSatisfy { $0.resolvedPoints.isEmpty })
        _ = LessonReducer.reduce(state: &state, event: .stepReceived(
            identity: state.identity, stepIndex: 0, step: step, baseRevision: state.sceneRevision
        ))
        let actions = try #require(state.currentStep?.syncActions)
        let focus = LessonPoint(x: 24 + 0.9 * 502, y: 85.75 + 0.46 * 376.5)
        #expect(actions.count == 2)
        #expect(actions.first?.resolvedPoints.last == focus)
        #expect(actions.last?.resolvedPoints == [focus])
        let restored = try JSONDecoder().decode(LessonPlan.self, from: JSONEncoder().encode(state.plan))
        let replay = LessonReducer.rebuildPersistentSyncVisuals(from: restored.steps, upToExclusive: 1)
        #expect(replay.first?.points.last == focus)
        #expect(!LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: true).sourceImageAsReference)
        let invalid = LessonSymbolicTargetResolver.resolve(
            target: "sourceUV:[1.4,0.5]", op: .tempCircle, zone: .zoneVisual, actionIndex: 0, sourceImagePosition: image
        )
        #expect(invalid.points.isEmpty && invalid.rect == nil)
        let endpoints = LessonSymbolicTargetResolver.resolve(
            target: "[554,552]->[599,580]", op: .drawSegment, zone: .zoneVisual, actionIndex: 0
        )
        #expect(endpoints.points == [LessonPoint(x: 554, y: 552), LessonPoint(x: 599, y: 580)])
    }

    @Test("原图标注保持对齐，独立几何主体与明确请求新图会启用参考图分区")
    func sourceDiagramPresentationSurvivesReplay() throws {
        let anchor = LessonPoint(x: 124, y: 234)
        var state = LessonState(source: LessonSource(kind: .photoAttachment, sourceImagePosition: .board550))
        state.originalPoints = ["O": anchor]
        state.objectOrder = ["circle"]
        state.objects["circle"] = LessonObject(
            objectID: "circle", kind: .circle, parents: ["O"],
            geometry: LessonObjectGeometry(points: [anchor], radius: 60), visibleFraction: 1, status: .completed
        )
        func snapshot() -> LessonPresentationSnapshot { LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: false) }
        #expect(!snapshot().sourceImageAsReference)
        state.objects["circle"]?.parents = ["P"]
        #expect(snapshot().sourceImageAsReference)
        // 从原图裁出的独立插图已与板书共用坐标，新画的圆默认是原图上的辅助作图。
        state.source.photoLayout = .extractedFigure
        #expect(snapshot().photoLayout == .extractedFigure)
        #expect(!snapshot().sourceImageAsReference)
        state.objects.removeAll()
        state.plan.steps = [LessonStep(say: "另作示意图。", view: .new)]
        let data = try JSONEncoder().encode(snapshot())
        let copied = try JSONDecoder().decode(LessonPresentationSnapshot.self, from: data)
        #expect(copied.sourceImageAsReference)
        #expect(copied.photoLayout == .extractedFigure)
        state.source = .blank()
        #expect(!snapshot().sourceImageAsReference)
    }

    private func fractions(_ text: String) -> [String] {
        Formatter.tokenizeLine(text).compactMap { segment in
            guard case .fraction(let numerator, let denominator) = segment else { return nil }
            return "\(numerator.text)|\(denominator.text)"
        }
    }

    @Test("带空格的线段比必须整行识别，并分别保留分子分母原始点击下标")
    func spacedRatiosWithIndependentHighlights() throws {
        let line = "📐 ② AC / BD = OA / OB = OC / OD"
        let ranges = ["AC", "BD", "OA", "OB", "OC", "OD"].map { label in
            let r = (line as NSString).range(of: label)
            return LessonLineHighlightRange(
                range: LessonUTF16Range(start: r.location, end: NSMaxRange(r)),
                colorHex: "#1565C0", referenceKey: label, label: label, isSelected: label == "BD"
            )
        }
        let segments = Formatter.tokenizeLine(line, highlights: ranges)
        #expect(Set(segments.map(\.id)).count == segments.count)
        let parts = segments.flatMap { segment -> [Formatter.Part] in
            if case .fraction(let num, let den) = segment { return [num, den] }
            return []
        }
        #expect(parts.map(\.text) == ranges.map(\.label))
        #expect(parts.map(\.tapOffset) == ranges.map(\.range.start))
        #expect(parts.compactMap(\.highlight) == ranges)
        #expect(fractions("AC/BD=OA/OB=OC/OD") == ["AC|BD", "OA|OB", "OC|OD"])
    }

    @Test("同步公式碎片使用原行下标，未揭示的分母与结论不提前显示")
    func revealedEquationUsesSourceOffsets() {
        let tokens = ["②", "AC", "/", "BD", "=", "OA", "/", "OB"]
        let line = "② AC/BD = OA / OB"
        #expect(Formatter.revealedTokenText(tokens, count: 0, sourceLine: line) == "")
        #expect(Formatter.revealedTokenText(tokens, count: 3, sourceLine: line) == "② AC/")
        let partial = Formatter.revealedTokenText(tokens, count: 4, sourceLine: line)
        #expect(partial == "② AC/BD")
        #expect(fractions(partial) == ["AC|BD"])
        #expect(Formatter.revealedTokenText(tokens, count: tokens.count, sourceLine: line) == line)
        #expect(fractions(Formatter.revealedTokenText(tokens, count: tokens.count, sourceLine: "另一个说明")) == ["AC|BD", "OA|OB"])
    }

    @Test("兼容数字、变量、括号、上下标和 LaTeX 分式，同时保留日期、网址、单位和页码")
    func commonFractions() {
        #expect(fractions("S=½mn·sinθ=b²·tan(θ/2)") == ["1|2", "θ|2"])
        #expect(fractions("¼、¾、⅔、⅞") == ["1|4", "3|4", "2|3", "7|8"])
        #expect(fractions("1/2AB + 3 / 4x + x／y + a⁄b") == ["1|2", "3|4", "x|y", "a|b"])
        #expect(fractions("x^2 / y_1 = (a+b)/(c-d)") == ["x²|y₁", "(a+b)|(c-d)"])
        #expect(fractions("2b² / a = 0.5x / 3.25") == ["2b²|a", "0.5x|3.25"])
        #expect(fractions(#"\frac{AC}{BD} = \dfrac {OA} {OB} = \tfrac{a^{2}}{b}"#) == ["AC|BD", "OA|OB", "a²|b"])
        #expect(fractions("第 1 / 3 步，2026/12/29，I/O、A/B 测试、m/s、km/h、https://example.org/1/2").isEmpty)
    }

    @Test("单次推进与纯预览画面一致，切步、暂停和已失效的回调均不可推进")
    func playbackCommitsExactlyThePreviewedFrame() throws {
        var decoder = LessonStreamDecoder()
        let json = #"{"say":"先画三角形 OAB。","line":"△OAB","anchors":[{"name":"O","x":245,"y":168},{"name":"A","x":90,"y":325},{"name":"B","x":392,"y":325}],"draw":{"type":"polygon","id":"tri","points":["O","A","B"],"color":"blue"}}"#
        let incoming = try #require(decoder.append(text: json, final: true).compactMap { event -> LessonStep? in
            if case .stepValidated(_, let step) = event { return step }
            return nil
        }.first)
        var state = LessonState(source: .blank())
        _ = LessonReducer.reduce(state: &state, event: .submitQuestion(question: "手拉手相似", newTurnID: UUID(), isBranch: false))
        _ = LessonReducer.reduce(state: &state, event: .stepReceived(identity: state.identity, stepIndex: 0, step: incoming, baseRevision: state.sceneRevision))
        let clip = LessonVoiceClip(sayText: incoming.say, duration: 2, timingQuality: .estimated)
        _ = LessonReducer.reduce(state: &state, event: .stepMediaPrepared(identity: state.identity, stepIndex: 0, clip: clip))
        let step = try #require(state.currentStep)
        let plan = LessonTimelineEngine.planStep(step, clip: clip)
        let token = state.playbackToken
        let cache = LessonVertexLayoutCache()
        for time in [0.0, 0.3, 0.85, 1.5, 2.0] {
            let before = state
            let preview = LessonTimelineEngine.frame(at: time, plan: plan, step: step, sceneState: state)
            #expect(state == before)
            let committed = LessonTimelineEngine.advancingFrame(
                at: time, plan: plan, playbackToken: token, sceneState: &state, vertexLayoutCache: cache
            )
            #expect(committed == preview)
            #expect(state.currentOpProgresses == preview.opProgresses)
            #expect(state.currentStepProgress == preview.normalizedProgress)
            #expect(preview.presentationSnapshot.visibleObjects == state.objectOrder.compactMap { state.objects[$0] })
        }
        #expect(state.objectOrder == ["tri"])
        let finished = state
        var differentPlan = plan
        differentPlan.stepID = "old-step"
        let different = LessonTimelineEngine.advancingFrame(at: 0, plan: differentPlan, playbackToken: token, sceneState: &state)
        let stale = LessonTimelineEngine.advancingFrame(at: 0, plan: plan, playbackToken: UUID(), sceneState: &state)
        #expect(different == nil && stale == nil && state == finished)
        state.phase = .paused
        let paused = LessonTimelineEngine.advancingFrame(at: 0, plan: plan, playbackToken: token, sceneState: &state)
        #expect(paused == nil && state.currentStepProgress == 1)
    }

    @Test("点选上一行分式，保留其原步骤编号且不推进正在播放的下一步")
    func earlierFractionKeepsItsStepIndex() {
        let ratio = LessonStep(say: "线段长度成比例", line: "AC / BD = OA / OB")
        let plan = LessonTimelineEngine.planStep(ratio, clip: nil)
        var state = LessonState(source: .blank())
        state.plan.steps = [ratio, LessonStep(say: "下一步", line: "另一个结论")]
        state.currentStepIndex = 1
        state.currentStepProgress = 0.25
        state.phase = .paused
        let preview = LessonTimelineEngine.frame(at: plan.duration, plan: plan, step: ratio, sceneState: state)
        #expect(preview.presentationSnapshot.revealedLines.first?.stepIndex == 0)
        #expect(state.currentStepProgress == 0.25 && state.currentStepIndex == 1)
    }

    @Test("相同场景版本内点位、高亮颜色和边的变化均刷新顶点布局")
    func layoutCacheTracksGeometryWithinASingleStep() {
        let cache = LessonVertexLayoutCache()
        var state = LessonState(source: .blank())
        state.visiblePoints = ["A": LessonPoint(x: 130, y: 160), "B": LessonPoint(x: 238, y: 216)]
        for i in 0...4 {
            if i == 2 { state.visiblePoints["B"] = LessonPoint(x: 400, y: 175) }
            if i == 3 {
                let segment = LessonObject(
                    objectID: "AB", origin: .aiTemporary, kind: .line,
                    geometry: LessonObjectGeometry(points: [LessonPoint(x: 130, y: 160), LessonPoint(x: 400, y: 175)]),
                    visibleFraction: 1, status: .completed
                )
                state.objects[segment.objectID] = segment
                state.objectOrder = [segment.objectID]
            }
            let colors = i == 4 ? ["A": "#EF2233"] : [:]
            let cached = LessonReducer.buildPresentationSnapshot(
                from: state, showSubtitles: true, vertexColorOverrides: colors, vertexLayoutCache: cache
            )
            let uncached = LessonReducer.buildPresentationSnapshot(
                from: state, showSubtitles: true, vertexColorOverrides: colors
            )
            #expect(cached == uncached)
            #expect(cached.visibleVertexLabels.count == 2)
        }
    }
}
