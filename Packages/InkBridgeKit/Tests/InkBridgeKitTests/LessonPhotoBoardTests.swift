import Foundation
import Testing
@testable import InkBridgeKit

@Suite("拍题先备图、再讲解")
struct LessonPhotoBoardTests {
    @Test("同一张底图可用于讲解与追问，备图本身不产生语音、过程或播放步骤")
    func preparedDiagramAndAlignedSolution() throws {
        var source = LessonSource(kind: .photoAttachment)
        source.photoLayout = .textOnly
        var state = LessonState(source: source)
        _ = LessonReducer.reduce(state: &state, event: .submitQuestion(
            question: "怎样证明", newTurnID: UUID(), isBranch: false))
        let board = LessonStep(say: "备图内容不可播报", line: "不可作为步骤", ops: [
            .init(objectID: "original", op: .poly(points: [.named("A"), .named("B"), .named("C")], color: nil, dashed: false)),
            .init(op: .text(at: .coordinate(.init(x: 100, y: 150)), text: "5", color: nil, size: 20)),
            .init(op: .text(at: .coordinate(.init(x: 120, y: 180)), text: "答案为7", color: nil, size: 20)),
            .init(op: .clearAI)
        ], anchors: [
            .init(name: "A", point: .init(x: 100, y: 100)), .init(name: "B", point: .init(x: 100, y: 380)),
            .init(name: "C", point: .init(x: 400, y: 380))
        ], problemText: "已知 △ABC 中，AB=5，求 BC。")
        #expect(LessonPhotoBoard.install(board, in: &state))
        #expect(state.plan.steps.isEmpty)
        #expect(state.shownHistory.isEmpty)
        #expect(state.speechPreviews.isEmpty)
        #expect(state.objects.count == 2)
        #expect(state.objects.values.allSatisfy { $0.origin == .problem && $0.visibleFraction == 1 })
        #expect(state.visiblePoints["A"] == LessonPoint(x: 100, y: 100))
        let answer = LessonStep(say: "从 A 向 BC 作垂线。", line: "AD ⊥ BC", view: .base, ops: [
            .init(op: .clearAI),
            .init(op: .line(from: .named("A"), to: .named("D"), color: nil, dashed: true))
        ], anchors: [.init(name: "A", point: .init(x: 270, y: 10)), .init(name: "D", point: .init(x: 200, y: 380))],
           syncActions: [.init(op: .clearAI), .init(op: .drawAuxLine, target: "A->D",
               resolvedPoints: [.init(x: 270, y: 10), .init(x: 200, y: 380)])], problemText: "第一步")
        let aligned = LessonPhotoBoard.align(answer, to: state)
        #expect(aligned.view == .keep)
        #expect(aligned.anchors.map(\.name) == ["D"])
        #expect(aligned.ops.count == 1)
        #expect(aligned.syncActions.count == 1)
        #expect(aligned.syncActions.first?.resolvedPoints.isEmpty == true)
        _ = LessonReducer.reduce(state: &state, event: .stepReceived(
            identity: state.identity, stepIndex: 0, step: aligned, baseRevision: state.activeTurnExpectedBaseRevision))
        let step = try #require(state.currentStep)
        #expect(step.syncActions.first?.resolvedPoints.first == LessonPoint(x: 100, y: 100))
        LessonReducer.applyPlaybackProgress(state: &state, step: step, stepProgress: 1, opProgresses: [1])
        let rendered = LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: true)
        #expect(rendered.visibleObjects.count == 3)
        #expect(rendered.visibleObjects.last?.geometry.points.first == LessonPoint(x: 100, y: 100))
        #expect(rendered.problemText == board.problemText)
        #expect(rendered.revealedLines.allSatisfy { !$0.visibleText.contains("不可作为步骤") })
        #expect(!LessonPhotoBoard.install(board, in: &state))
    }

    @Test("原照坐标写入请求，人工锚点保护，超出裁图区域的点忽略")
    func cropAndProtectedPoint() throws {
        var source = LessonSource(kind: .photoAttachment, sourceImagePosition: .init(x: 24, y: 80, width: 502, height: 388),
            anchors: [.init(name: "A", boardPoint: .init(x: 40, y: 120), origin: .userConfirmed)])
        source.photoLayout = .extractedFigure
        source.photoFigureUV = .init(x: 0.65, y: 0.2, width: 0.3, height: 0.25)
        var state = LessonState(source: source)
        let board = LessonStep(say: "", anchors: [
            .init(name: "A", point: .init(x: 250, y: 240)),
            .init(name: "B", point: .init(x: 275, y: 274)),
            .init(name: "C", point: .init(x: 20, y: 40))
        ])
        #expect(LessonPhotoBoard.install(board, in: &state))
        #expect(state.visiblePoints["A"] == LessonPoint(x: 40, y: 120))
        #expect(state.visiblePoints["C"] == nil)
        let imagePoint = try #require(state.source.anchors.first(where: { $0.name == "B" })?.sourceUV)
        #expect(imagePoint == LessonPoint(x: 0.5, y: 0.5))
        let restored = try JSONDecoder().decode(LessonSource.self, from: JSONEncoder().encode(state.source))
        #expect(restored.photoFigureUV == source.photoFigureUV)
        #expect(restored.photoLayout == .extractedFigure)
        var regular = LessonState(source: .blank())
        #expect(!LessonPhotoBoard.install(board, in: &regular))
        #expect(LessonPhotoBoard.align(board, to: regular) == board)
    }
}
