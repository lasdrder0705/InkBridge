import Foundation
import Testing
@testable import InkBridgeKit

@Suite("辅助点中点对齐、点表达式解码与运行期一致性")
struct LessonDiagramReconciliationTests {
    private typealias P = LessonPoint

    /// 与实测直三棱柱 ABC-A₁B₁C₁ 比例一致的矢量底图（A₁B₁ 宽 300，棱高 280，D/E 为题干中点）。
    private func prismBoard() throws -> LessonState {
        let statement = "如图，在直三棱柱 ABC-A₁B₁C₁ 中，∠ACB=90°，AC=BC，D，E分别为 AB，A₁C₁的中点。(1) 证明：DE// 平面 BCC₁B₁；(2) 设CC₁=2，直线 DE 与平面 ACC₁A₁ 所成的角为 45°，求直线 DE 到平面 BCC₁B₁ 的距离。"
        let points: [String: P] = [
            "A1": P(x: 125, y: 174), "B1": P(x: 425, y: 174), "C1": P(x: 325, y: 94),
            "A":  P(x: 125, y: 454), "B":  P(x: 425, y: 454), "C":  P(x: 325, y: 374),
            "D":  P(x: 275, y: 454), "E":  P(x: 225, y: 134)
        ]
        let ops: [LessonDrawOp] = [
            .poly(points: [.named("A1"), .named("B1"), .named("C1")], color: .defaultBlue, dashed: false),
            .poly(points: [.named("A"), .named("B"), .named("C")], color: .defaultBlue, dashed: false),
            .line(from: .named("A1"), to: .named("A"), color: .defaultBlue, dashed: false),
            .line(from: .named("B1"), to: .named("B"), color: .defaultBlue, dashed: false),
            .line(from: .named("C1"), to: .named("C"), color: .defaultBlue, dashed: false),
            .line(from: .named("D"), to: .named("E"), color: .defaultBlue, dashed: false)
        ]
        var source = LessonSource(kind: .photoAttachment, summary: statement)
        source.photoLayout = .vectorBoard
        var state = LessonState(source: source)
        let draft = LessonStep(
            say: "",
            ops: ops.map { .init(op: $0) },
            anchors: points.map { LessonAnchorSpec(name: $0.key, point: $0.value) },
            problemText: statement
        )
        try #require(LessonPhotoBoard.install(draft, in: &state))
        return state
    }

    @discardableResult
    private func enqueueAndPlay(_ raw: LessonStep, in state: inout LessonState) throws -> LessonStep {
        let index = state.plan.steps.count
        let aligned = LessonPhotoBoard.align(raw, to: state)
        _ = LessonReducer.reduce(
            state: &state,
            event: .stepReceived(
                identity: state.identity,
                stepIndex: index,
                step: aligned,
                baseRevision: state.activeTurnExpectedBaseRevision
            )
        )
        try #require(state.plan.steps.count == index + 1)
        let accepted = state.plan.steps[index]
        state.currentStepIndex = index
        LessonReducer.applyPlaybackProgress(
            state: &state,
            step: accepted,
            stepProgress: 1.0,
            opProgresses: Array(repeating: 1.0, count: accepted.ops.count)
        )
        return accepted
    }

    @Test("直三棱柱：盲猜 F 绝对坐标（纯 anchors 步 + 后续 DF/EF 连线）自动对齐到 A₁B₁ 精确中点")
    func prismAnchorOnlyMidpointAlignment() throws {
        var state = try prismBoard()
        let wrongF = P(x: 400, y: 200)
        let expectedF = P(x: 275, y: 174) // mid(A1=(125,174), B1=(425,174))

        let step2 = try enqueueAndPlay(
            LessonStep(
                say: "先取点 F 为 A₁B₁ 的中点。",
                line: "取 F 为 A₁B₁ 中点",
                anchors: [.init(name: "F", point: wrongF)],
                syncActions: [.init(op: .pointerTap, zone: .zoneVisual, target: "F", resolvedPoints: [wrongF])]
            ),
            in: &state
        )
        #expect(step2.anchors.first?.point == expectedF)
        #expect(state.visiblePoints["F"] == expectedF)
        #expect(step2.syncActions.first { $0.target == "F" }?.resolvedPoints == [expectedF])

        _ = try enqueueAndPlay(
            LessonStep(
                say: "连接 D F，它平行于 B B₁。",
                line: "DF ∥ BB₁",
                ops: [.init(objectID: "aux_DF", op: .line(from: .named("D"), to: .named("F"), color: LessonColor(token: .orange), dashed: true))]
            ),
            in: &state
        )
        _ = try enqueueAndPlay(
            LessonStep(
                say: "再连接 E F，它平行于 B₁C₁。",
                line: "EF ∥ B₁C₁",
                ops: [.init(objectID: "aux_EF", op: .line(from: .named("E"), to: .named("F"), color: LessonColor(token: .orange), dashed: true))]
            ),
            in: &state
        )

        let dfPts = try #require(state.objects["aux_DF"]?.geometry.points)
        let efPts = try #require(state.objects["aux_EF"]?.geometry.points)
        #expect(dfPts == [P(x: 275, y: 454), expectedF]) // 严格竖直平行 BB₁
        #expect(efPts == [P(x: 225, y: 134), expectedF]) // 向量 (50, 40) 与 B₁C₁ (-100, -80) 严格平行
    }

    @Test("仅用 point 绝对坐标或硬编码线段坐标引入中点时同样精确对齐")
    func pointOpAndHardcodedCoordMidpointAlignment() throws {
        var state1 = try prismBoard()
        let wrongF = P(x: 400, y: 200)
        let expectedF = P(x: 275, y: 174)
        _ = try enqueueAndPlay(
            LessonStep(
                say: "作线段 A₁B₁ 的中点 F，并连接 D F。",
                line: "取 A₁B₁ 中点 F",
                ops: [
                    .init(op: .point(name: "F", at: .coordinate(wrongF), color: LessonColor(token: .orange), dx: nil, dy: nil)),
                    .init(objectID: "aux_DF", op: .line(from: .named("D"), to: .coordinate(wrongF), color: LessonColor(token: .orange), dashed: true))
                ]
            ),
            in: &state1
        )
        #expect(state1.visiblePoints["F"] == expectedF)
        #expect(state1.objects["aux_DF"]?.geometry.points == [P(x: 275, y: 454), expectedF])

        // 口播“A 一 B 一”、含“非常”与“边中点”及同拍链式中点（F = mid(A1,B1), G = mid(F,B1)）
        var state2 = try prismBoard()
        _ = try enqueueAndPlay(
            LessonStep(
                say: "我们非常自然地取 A 一 B 一 边中点 F，再取 G 为 FB₁ 的中点。",
                line: "",
                anchors: [.init(name: "F", point: wrongF), .init(name: "G", point: P(x: 410, y: 220))]
            ),
            in: &state2
        )
        #expect(state2.visiblePoints["F"] == expectedF)
        #expect(state2.visiblePoints["G"] == P(x: 350, y: 174)) // mid(F=(275,174), B1=(425,174))
    }

    @Test("成对与多项中点声明（先后顺序、全角逗号、顿号、下划线下标）严格一一对应")
    func pairedMidpointDeclarations() throws {
        let expectedF = P(x: 275, y: 174) // mid(A1, B1)
        let expectedH = P(x: 225, y: 414) // mid(A, C)
        let wrongF = P(x: 400, y: 200)
        let wrongH = P(x: 110, y: 400)

        let cases: [(say: String, line: String)] = [
            ("取 F、H 分别为 A₁B₁、AC 的中点。", "取 F、H 分别为 A₁B₁、AC 中点"),
            ("设 F，H 分别是 A_1B_1，AC 的中点。", "F，H 分别是 A_{1}B_{1}，AC 的中点"),
            ("取 A₁B₁、AC 的中点 F、H。", "取 A₁B₁、AC 的中点 F、H"),
            ("取 A₁B₁，AC 的中点 F，H。", "取 A₁B₁，AC 的中点 F，H"),
            ("取 A₁B₁，AC 的中点为 F，H。", ""),
            ("记线段 A₁B₁ 和 AC 的中点分别为 F 和 H。", "")
        ]
        for pair in cases {
            var state = try prismBoard()
            _ = try enqueueAndPlay(
                LessonStep(
                    say: pair.say,
                    line: pair.line,
                    anchors: [.init(name: "F", point: wrongF), .init(name: "H", point: wrongH)]
                ),
                in: &state
            )
            #expect(state.visiblePoints["F"] == expectedF, "用例失败：\(pair.say)")
            #expect(state.visiblePoints["H"] == expectedH, "用例失败：\(pair.say)")
        }

        // “连接 A₁B₁ 的中点 F 和 D”：只对齐 F，绝不触碰已知点 D
        var connectState = try prismBoard()
        _ = try enqueueAndPlay(
            LessonStep(
                say: "连接 A₁B₁ 的中点 F 和 D。",
                line: "连接 DF",
                ops: [.init(objectID: "aux_DF", op: .line(from: .named("F"), to: .named("D"), color: nil, dashed: true))],
                anchors: [.init(name: "F", point: wrongF)]
            ),
            in: &connectState
        )
        #expect(connectState.visiblePoints["F"] == expectedF)
        #expect(connectState.visiblePoints["D"] == P(x: 275, y: 454))
    }

    @Test("同拍 anchors 与 let/point 相对构造共存时不覆写精确结果、不误报 readOnlyObject")
    func symbolicConstructionWinsOverNumericAnchor() throws {
        let wrongF = P(x: 400, y: 200)
        let expectedF = P(x: 275, y: 174)

        // 1. JSON 解码：anchors + let mid + line（不依赖文本纠偏，故文案刻意不含“中点”二字）
        let rawLet: [String: Any] = [
            "say": "构造辅助点并连线。",
            "line": "DF",
            "anchors": ["F": [400, 200]],
            "ops": [
                ["let", "F", ["mid", "A1", "B1"]],
                ["id", "aux_DF", ["line", "D", "F", "orange", "dash"]]
            ]
        ]
        guard case .validated(let decodedLet) = LessonStepNormalizer.normalizeStepDictionary(rawLet) else {
            Issue.record("let + anchors 步骤应解码通过")
            return
        }
        #expect(decodedLet.anchors.isEmpty)
        var state1 = try prismBoard()
        _ = try enqueueAndPlay(decodedLet, in: &state1)
        #expect(state1.visiblePoints["F"] == expectedF)
        #expect(state1.objects["aux_DF"]?.geometry.points == [P(x: 275, y: 454), expectedF])

        // 2. 直接构造带冲突 anchor 的 LessonStep（绕过 JSON 解码），测试 applyStepOpsProgress 与 validateStepAgainstScene
        var state2 = try prismBoard()
        let directPointStep = LessonStep(
            say: "标出辅助点并连线。",
            line: "DF",
            ops: [
                .init(op: .point(name: "F", at: .mid(.named("A1"), .named("B1")), color: LessonColor(token: .orange), dx: nil, dy: nil)),
                .init(objectID: "aux_DF", op: .line(from: .named("D"), to: .named("F"), color: LessonColor(token: .orange), dashed: true))
            ],
            anchors: [.init(name: "F", point: wrongF)]
        )
        let valDirect = LessonStepNormalizer.validateStepAgainstScene(
            directPointStep,
            knownPoints: state2.visiblePoints,
            readOnlyPointNames: state2.readOnlyPointNames,
            existingObjects: state2.objects,
            baseRevision: state2.sceneRevision,
            expectedRevision: state2.sceneRevision
        )
        if case .failure(let rej) = valDirect {
            Issue.record("同拍 point 相对构造不应被误拒：\(rej.detail)")
        }
        _ = try enqueueAndPlay(directPointStep, in: &state2)
        #expect(state2.visiblePoints["F"] == expectedF)
        #expect(state2.objects["aux_DF"]?.geometry.points == [P(x: 275, y: 454), expectedF])

        // 3. 纯运行期防御：即使直接调用 applyPlaybackProgress 且保留了旧 anchor，后续 line 也不被 anchor 覆盖；
        // 且若前置图元先引用了 F 再由 .point 重定义，校验必须拒绝防同拍跳变。
        var state3 = try prismBoard()
        var directLetStep = LessonStep(
            say: "测试运行期顺序。",
            ops: [
                .init(op: .define(name: "F", expr: .mid(.named("A1"), .named("B1")))),
                .init(objectID: "aux_DF", op: .line(from: .named("D"), to: .named("F"), color: nil, dashed: true))
            ],
            anchors: [.init(name: "F", point: wrongF)]
        )
        _ = VertexLabelAllocator.assignVertices(for: &directLetStep, knownPoints: state3.visiblePoints)
        LessonReducer.applyPlaybackProgress(state: &state3, step: directLetStep, stepProgress: 1.0, opProgresses: [1.0, 1.0])
        #expect(state3.visiblePoints["F"] == expectedF)
        #expect(state3.objects["aux_DF"]?.geometry.points == [P(x: 275, y: 454), expectedF])

        let reorderedConflictStep = LessonStep(
            say: "先连线再重定义不应通过校验。",
            ops: [
                .init(objectID: "aux_DF", op: .line(from: .named("D"), to: .named("F"), color: nil, dashed: true)),
                .init(op: .point(name: "F", at: .mid(.named("A1"), .named("B1")), color: nil, dx: nil, dy: nil))
            ],
            anchors: [.init(name: "F", point: wrongF)]
        )
        let reorderedVal = LessonStepNormalizer.validateStepAgainstScene(
            reorderedConflictStep,
            knownPoints: state3.originalPoints,
            readOnlyPointNames: state3.readOnlyPointNames,
            existingObjects: [:],
            baseRevision: state3.sceneRevision,
            expectedRevision: state3.sceneRevision
        )
        guard case .failure(let reorderedErr) = reorderedVal else {
            Issue.record("前置引用后再由 point 重定义临时锚点必须被拒绝")
            return
        }
        #expect(reorderedErr.errorCode == .readOnlyObject)
    }

    @Test("无符号或数值坐标 target 的 syncActions 原地修正坐标，不丢失同步高亮也不回退旧坐标")
    func syncActionsInPlaceCoordinateUpdate() throws {
        var state = try prismBoard()
        let wrongF = P(x: 400, y: 200)
        let expectedF = P(x: 275, y: 174)
        let pointD = P(x: 275, y: 454)

        let step = try enqueueAndPlay(
            LessonStep(
                say: "取 F 为 A₁B₁ 的中点。",
                line: "取 F 为 A₁B₁ 中点",
                anchors: [.init(name: "F", point: wrongF)],
                syncActions: [
                    .init(op: .pointerTap, zone: .zoneVisual, target: nil, resolvedPoints: [wrongF],
                          resolvedRect: LessonRect(x: 376, y: 176, width: 48, height: 48)),
                    .init(op: .badgeTag, zone: .zoneVisual, target: "中点", contentText: "中点", resolvedPoints: [wrongF]),
                    .init(op: .drawAuxLine, zone: .zoneVisual, target: "[275,454]->[400,200]", resolvedPoints: [pointD, wrongF],
                          resolvedRect: LessonRect(x: 259, y: 184, width: 157, height: 286)),
                    .init(op: .pointerTap, zone: .zoneVisual, target: "F", resolvedPoints: [wrongF])
                ]
            ),
            in: &state
        )

        let nilTarget = try #require(step.syncActions.first { $0.op == .pointerTap && $0.target == nil })
        #expect(nilTarget.resolvedPoints == [expectedF])
        #expect(nilTarget.resolvedRect == LessonRect(x: expectedF.x - 24, y: expectedF.y - 24, width: 48, height: 48))

        let chineseTarget = try #require(step.syncActions.first { $0.op == .badgeTag && $0.target == "中点" })
        #expect(chineseTarget.resolvedPoints == [expectedF])

        let coordAux = try #require(step.syncActions.first { $0.op == .drawAuxLine })
        #expect(coordAux.resolvedPoints == [pointD, expectedF])
        #expect(coordAux.target == "[275,454]->[275,174]")

        let namedTap = try #require(step.syncActions.first { $0.op == .pointerTap && $0.target == "F" })
        #expect(namedTap.resolvedPoints == [expectedF])
    }

    @Test("逆序与多级链式中点收敛无脏残留：原已准确的下级点在收敛后不被首轮脏值误改")
    func multiLevelReverseOrderChainedMidpoints() throws {
        // 1. 逆序链且 H 原先恰好就在真中点 (350, 174)，M 原先画错 (400, 200)；
        // 字典序先算 H 时首轮会得到脏中点 (412.5, 187)，次轮 M 修正为 (275, 174) 后 H 必须清掉脏值恢复原准确坐标。
        var state1 = try prismBoard()
        let exactM = P(x: 275, y: 174) // mid(A1, B1)
        let exactH = P(x: 350, y: 174) // mid(M, B1)
        let step1 = try enqueueAndPlay(
            LessonStep(
                say: "取 M 为 A₁B₁ 的中点，再取 H 为 MB₁ 的中点。",
                anchors: [.init(name: "M", point: P(x: 400, y: 200)), .init(name: "H", point: exactH)]
            ),
            in: &state1
        )
        #expect(step1.anchors.first { $0.name == "M" }?.point == exactM)
        #expect(step1.anchors.first { $0.name == "H" }?.point == exactH)
        #expect(state1.visiblePoints["M"] == exactM)
        #expect(state1.visiblePoints["H"] == exactH)

        // 2. 三级逆序链：Z=mid(A1,B1)=(275,174) -> Y=mid(Z,B1)=(350,174) -> X=mid(Y,B1)=(387.5,174)
        var state2 = try prismBoard()
        _ = try enqueueAndPlay(
            LessonStep(
                say: "取 Z 为 A₁B₁ 中点，取 Y 为 ZB₁ 中点，取 X 为 YB₁ 中点。",
                anchors: [
                    .init(name: "Z", point: P(x: 400, y: 200)),
                    .init(name: "Y", point: P(x: 410, y: 220)),
                    .init(name: "X", point: P(x: 420, y: 240))
                ]
            ),
            in: &state2
        )
        #expect(state2.visiblePoints["Z"] == P(x: 275, y: 174))
        #expect(state2.visiblePoints["Y"] == P(x: 350, y: 174))
        #expect(state2.visiblePoints["X"] == P(x: 387.5, y: 174))
    }

    @Test("LaTeX 花括号下标点名 A_{1}/B_{1} 正常解析不静默丢弃，非法标识符仍被拒绝")
    func bracedSubscriptIdentifiers() throws {
        let raw: [String: Any] = [
            "say": "构造点并连线。",
            "line": "DF",
            "ops": [
                ["let", "F", ["mid", "A_{1}", "B_{1}"]],
                ["id", "aux_DF", ["line", "D", "F", "orange", "dash"]]
            ]
        ]
        guard case .validated(let step) = LessonStepNormalizer.normalizeStepDictionary(raw) else {
            Issue.record("含 A_{1}/B_{1} 的 mid 表达式应解析成功")
            return
        }
        #expect(step.skippedOpCount == 0)
        #expect(step.ops.count == 2)
        var state = try prismBoard()
        _ = try enqueueAndPlay(step, in: &state)
        #expect(state.visiblePoints["F"] == P(x: 275, y: 174))
        #expect(state.objects["aux_DF"]?.geometry.points == [P(x: 275, y: 454), P(x: 275, y: 174)])

        // 非法标识符仍被严格拦截
        for bad in ["__proto__", "../A1", "A_{abc}", "A_{123}", "a_{1}"] {
            let norm = LessonSafetyValidator.normalizedPointIdentifier(bad)
            #expect(!LessonSafetyValidator.isValidIdentifier(norm), "非法点名不应通过：\(bad)")
        }
    }

    @Test("绝不误伤：非中点、只读点、已有相对构造、否定/求证句式、数量不匹配及冲突声明")
    func safetyAbstainCases() throws {
        let arbitrary = P(x: 400, y: 200)

        // 1. 普通非中点辅助点
        var s1 = try prismBoard()
        _ = try enqueueAndPlay(
            LessonStep(say: "在 A₁B₁ 上任取一点 F。", line: "F ∈ A₁B₁", anchors: [.init(name: "F", point: arbitrary)]),
            in: &s1
        )
        #expect(s1.visiblePoints["F"] == arbitrary)

        // 2. 否定、假设、证明、提问句式（含句尾 ？/?/吗/呢）
        for text in [
            "点 F 不是 A₁B₁ 中点。",
            "证明 F 为 A₁B₁ 中点。",
            "求证 F 是 A₁B₁ 的中点。",
            "判断 F 是否为 A₁B₁ 中点。",
            "假设 F 为 A₁B₁ 中点。",
            "点 F 是 A₁B₁ 的中点吗？",
            "F 为 A₁B₁ 的中点？",
            "点 F 是 A₁B₁ 中点吗，请想一想。",
            "点 F 是 A₁B₁ 的中点呢？"
        ] {
            var s = try prismBoard()
            _ = try enqueueAndPlay(
                LessonStep(say: text, line: text, anchors: [.init(name: "F", point: arbitrary)]),
                in: &s
            )
            #expect(s.visiblePoints["F"] == arbitrary, "不应触发纠偏：\(text)")
        }

        // 3. 数量不匹配（2 点配 1 边）与 line/say 冲突
        var sMismatch = try prismBoard()
        _ = try enqueueAndPlay(
            LessonStep(
                say: "取 F、H 为 A₁B₁ 的中点。",
                anchors: [.init(name: "F", point: arbitrary), .init(name: "H", point: P(x: 110, y: 400))]
            ),
            in: &sMismatch
        )
        #expect(sMismatch.visiblePoints["F"] == arbitrary)
        #expect(sMismatch.visiblePoints["H"] == P(x: 110, y: 400))

        var sConflict = try prismBoard()
        _ = try enqueueAndPlay(
            LessonStep(
                say: "取 F 为 B₁C₁ 的中点。",
                line: "取 F 为 A₁B₁ 中点",
                anchors: [.init(name: "F", point: arbitrary)]
            ),
            in: &sConflict
        )
        #expect(sConflict.visiblePoints["F"] == arbitrary)

        // 4. 已有显式相对构造（along 0.25）不被中点文案覆盖
        var sAlong = try prismBoard()
        _ = try enqueueAndPlay(
            LessonStep(
                say: "取 F 为 A₁B₁ 的中点。",
                ops: [.init(op: .define(name: "F", expr: .along(.named("A1"), .named("B1"), t: 0.25)))]
            ),
            in: &sAlong
        )
        #expect(sAlong.visiblePoints["F"] == P(x: 200, y: 174))

        // 5. 只读点绝不被改写（即便底图把只读点 D 放在非中点位置）
        var sRO = try prismBoard()
        sRO.originalPoints["D"] = P(x: 200, y: 454)
        sRO.visiblePoints["D"] = P(x: 200, y: 454)
        _ = try enqueueAndPlay(
            LessonStep(say: "已知 D 为 AB 中点。", line: "D 为 AB 中点"),
            in: &sRO
        )
        #expect(sRO.visiblePoints["D"] == P(x: 200, y: 454))
    }

    @Test("多图分小问时按当前图号作用域对齐中点，不混用到图 1")
    func multiFigureScopedMidpoint() throws {
        let points: [String: P] = [
            "A": P(x: 40, y: 400), "B": P(x: 220, y: 400), "C": P(x: 130, y: 260),
            "A2": P(x: 310, y: 400), "B2": P(x: 490, y: 400), "C2": P(x: 400, y: 260)
        ]
        let text = "（1）如图1，已知 △ABC；（2）如图2，已知 △ABC。"
        var source = LessonSource(kind: .photoAttachment, summary: text)
        source.photoLayout = .vectorBoard
        var state = LessonState(source: source)
        let draft = LessonStep(
            say: "",
            ops: ["", "2"].map { suffix in
                .init(op: .poly(points: ["A", "B", "C"].map { .named($0 + suffix) }, color: .defaultBlue, dashed: false))
            },
            anchors: points.map { LessonAnchorSpec(name: $0.key, point: $0.value) },
            problemText: text
        )
        try #require(LessonPhotoBoard.install(draft, in: &state))

        _ = try enqueueAndPlay(
            LessonStep(
                say: "看图2，取 F 为 AB 的中点。",
                line: "图2：取 F 为 AB 中点",
                anchors: [.init(name: "F", point: P(x: 130, y: 350))]
            ),
            in: &state
        )
        #expect(state.visiblePoints["F"] == P(x: 400, y: 400)) // mid(A2, B2)，不是 mid(A, B)=(130,400)
    }

    @Test("旧矢量历史回放迁移时自动修复错位中点 F 及其关联辅助线")
    func legacyHistoryReplayFixesMidpointF() throws {
        var state = try prismBoard()
        let wrongF = P(x: 400, y: 200)
        let expectedF = P(x: 275, y: 174)

        let legacyStep2 = LessonStep(
            say: "取 F 为 A₁B₁ 的中点。",
            line: "取 F 为 A₁B₁ 中点",
            anchors: [.init(name: "F", point: wrongF)]
        )
        let legacyStep3 = LessonStep(
            say: "连接 D F。",
            line: "DF ∥ BB₁",
            ops: [.init(objectID: "aux_DF", op: .line(from: .named("D"), to: .named("F"), color: LessonColor(token: .orange), dashed: true))]
        )
        let legacyStep4 = LessonStep(
            say: "连接 E F。",
            line: "EF ∥ B₁C₁",
            ops: [.init(objectID: "aux_EF", op: .line(from: .named("E"), to: .named("F"), color: LessonColor(token: .orange), dashed: true))]
        )
        state.plan.steps = [legacyStep2, legacyStep3, legacyStep4]
        state.currentStepIndex = 2
        state.visiblePoints["F"] = wrongF
        state.objects["aux_DF"] = LessonObject(
            objectID: "aux_DF", origin: .aiTemporary, kind: .line, parents: ["D", "F"],
            geometry: .init(points: [P(x: 275, y: 454), wrongF], vertexNames: ["D", "F"]),
            visibleFraction: 1, status: .completed, stepIndex: 1, opIndex: 0
        )
        state.objectOrder.append("aux_DF")
        state.shownHistory = state.plan.steps.map { .init(stepID: $0.stepID, say: $0.say, line: $0.line, percent: 100) }

        LessonReducer.restoreVectorBoard(in: &state, before: 3, migrateLegacy: true)
        #expect(state.visiblePoints["F"] == expectedF)
        #expect(state.objects["aux_DF"]?.geometry.points == [P(x: 275, y: 454), expectedF])
        #expect(state.objects["aux_EF"]?.geometry.points == [P(x: 225, y: 134), expectedF])
    }

    @Test("提示词明确引导使用相对点表达式构造辅助点")
    func promptsEncourageRelativePointExpressions() {
        let jsonl = LessonPrompts.buildSystemPrompt(
            outputProtocol: .jsonlStream,
            capabilities: LessonProviderCapabilities()
        )
        #expect(jsonl.contains(#"["mid","A1","B1"]"#))
        #expect(jsonl.contains(#"["point","M",["mid","P","Q"],"orange"]"#))
    }
}
