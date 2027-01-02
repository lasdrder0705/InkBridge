import CoreGraphics
import Foundation
@testable import InkBridgeKit
import XCTest

final class InkBridgeTeachingAndUtilityUpgradeTests: XCTestCase {

    // MARK: - 1. 延长线虚线自动补齐（LessonDiagramReconciliation + LessonPrompts）

    private func makeRectangleRotationScene() throws -> LessonState {
        let statement = "2026·浙江·二模：在矩形 ABCD 中，点 E 在 BC 上，将线段 AE 绕点 A 逆时针旋转 90° 得到 AF，过点 F 作 FG⊥BG。"
        let a = LessonPoint(x: 100, y: 120)
        let b = LessonPoint(x: 100, y: 280)
        let c = LessonPoint(x: 320, y: 280)
        let d = LessonPoint(x: 320, y: 120)
        let e = LessonPoint(x: 250, y: 280)
        let f = LessonPoint(x: 380, y: 220)
        let points: [String: LessonPoint] = ["A": a, "B": b, "C": c, "D": d, "E": e, "F": f]

        var source = LessonSource(kind: .photoAttachment, summary: statement)
        source.photoLayout = .vectorBoard
        var state = LessonState(source: source)
        let draft = LessonStep(
            say: "",
            ops: [
                LessonStepOperation(op: .poly(
                    points: [.named("A"), .named("B"), .named("C"), .named("D")],
                    color: .defaultBlue,
                    dashed: false
                ))
            ],
            anchors: points.map { LessonAnchorSpec(name: $0.key, point: $0.value) },
            problemText: statement
        )
        XCTAssertTrue(LessonPhotoBoard.install(draft, in: &state))
        return state
    }

    private func extractDashedLineEndpoints(
        in step: LessonStep,
        points: [String: LessonPoint]
    ) -> [(LessonPoint, LessonPoint)] {
        var merged = points
        for anchor in step.anchors {
            merged[anchor.name] = anchor.point
        }
        var results: [(LessonPoint, LessonPoint)] = []
        for item in step.ops {
            switch item.op {
            case .define(let name, let expr), .point(let name, let expr, _, _, _):
                if case .success(let pt) = LessonPointEvaluator.evaluate(expr, points: merged) {
                    merged[name] = pt
                }
            case .line(let from, let to, _, let dashed) where dashed:
                if case .success(let p1) = LessonPointEvaluator.evaluate(from, points: merged),
                   case .success(let p2) = LessonPointEvaluator.evaluate(to, points: merged) {
                    results.append((p1, p2))
                }
            default:
                break
            }
        }
        return results
    }

    func testAutoAddsDashedExtensionLineForFootOnExtensionOfBC() throws {
        let scene = try makeRectangleRotationScene()
        // 2026·浙江·二模场景：F(380,220) 向 BC(y=280, x∈[100,320]) 作垂线，垂足 G=(380,280) 落在 BC 延长线上
        let step = LessonStep(
            say: "过点 F 向 BC 的延长线作垂线 FG，垂足为 G。",
            line: "过 F 作 FG⊥BG，垂足为 G",
            ops: [
                LessonStepOperation(op: .point(
                    name: "G",
                    at: .foot(point: .named("F"), lineA: .named("B"), lineB: .named("C")),
                    color: LessonColor(token: .orange),
                    dx: nil,
                    dy: nil
                )),
                LessonStepOperation(op: .line(
                    from: .named("F"),
                    to: .named("G"),
                    color: LessonColor(token: .orange),
                    dashed: false
                )),
                LessonStepOperation(op: .rightAngle(
                    p: .named("F"),
                    vertex: .named("G"),
                    q: .named("B"),
                    color: LessonColor(token: .orange),
                    size: 12
                ))
            ]
        )

        let aligned = LessonDiagramReconciliation.align(step, with: scene)
        let dashedLines = extractDashedLineEndpoints(in: aligned, points: scene.visiblePoints)
        let c = scene.visiblePoints["C"]!
        let g = LessonPoint(x: 380, y: 280)

        XCTAssertTrue(
            dashedLines.contains { (p1, p2) in
                (p1.distance(to: c) < 1.5 && p2.distance(to: g) < 1.5) ||
                (p1.distance(to: g) < 1.5 && p2.distance(to: c) < 1.5)
            },
            "垂足 G 落在 BC 延长线上时必须自动补齐虚线延长段 C -> G，实际虚线：\(dashedLines)"
        )
    }

    func testAutoAddsDashedExtensionLineForAlongAndDualLineFallbackWithoutFoot() throws {
        let scene = try makeRectangleRotationScene()
        // 1) .along(t > 1) 落在 BC 延长线上
        let alongStep = LessonStep(
            say: "延长 BC 至点 P。",
            line: "延长 BC 至 P",
            ops: [
                LessonStepOperation(op: .point(
                    name: "P",
                    at: .along(.named("B"), .named("C"), t: 1.35),
                    color: LessonColor(token: .orange),
                    dx: nil,
                    dy: nil
                ))
            ]
        )
        let alignedAlong = LessonDiagramReconciliation.align(alongStep, with: scene)
        let alongDashed = extractDashedLineEndpoints(in: alignedAlong, points: scene.visiblePoints)
        XCTAssertEqual(alongDashed.count, 1, ".along(t=1.35) 应自动补齐一条 C -> P 虚线延长段")

        // 2) 双重兜底：G 仅通过 anchors 给出（非 .foot 表达式），仅在 line/focus 提及 FG⊥BG
        let fallbackStep = LessonStep(
            say: "连接 FG 垂直 BG。",
            line: "FG⊥BG",
            ops: [
                LessonStepOperation(op: .line(
                    from: .named("F"),
                    to: .named("G"),
                    color: LessonColor(token: .orange),
                    dashed: false
                ))
            ],
            anchors: [LessonAnchorSpec(name: "G", point: LessonPoint(x: 380, y: 280))]
        )
        let alignedFallback = LessonDiagramReconciliation.align(fallbackStep, with: scene)
        let fallbackDashed = extractDashedLineEndpoints(in: alignedFallback, points: scene.visiblePoints)
        let c = scene.visiblePoints["C"]!
        let g = LessonPoint(x: 380, y: 280)
        let hasCGExtension = fallbackDashed.contains { pair in
            let forward = pair.0.distance(to: c) < 1.5 && pair.1.distance(to: g) < 1.5
            let reverse = pair.0.distance(to: g) < 1.5 && pair.1.distance(to: c) < 1.5
            return forward || reverse
        }
        XCTAssertTrue(
            hasCGExtension,
            "即使 G 非构造式声明，line 提及 FG⊥BG 时双重兜底仍须自动补齐虚线延长段 C -> G"
        )
    }

    func testDoesNotAddExtensionLineWhenFootInsideSegmentOrAlreadyConnected() throws {
        let scene = try makeRectangleRotationScene()
        // 1) 垂足落在实线段 BC 内部 (x=210 ∈ [100,320])，不应新增虚线
        var sceneWithInside = scene
        sceneWithInside.visiblePoints["Q"] = LessonPoint(x: 210, y: 180)
        let insideStep = LessonStep(
            say: "过 Q 作 QH⊥BC，垂足 H 在 BC 上。",
            line: "QH⊥BC",
            ops: [
                LessonStepOperation(op: .point(
                    name: "H",
                    at: .foot(point: .named("Q"), lineA: .named("B"), lineB: .named("C")),
                    color: LessonColor(token: .orange),
                    dx: nil,
                    dy: nil
                )),
                LessonStepOperation(op: .line(
                    from: .named("Q"),
                    to: .named("H"),
                    color: LessonColor(token: .orange),
                    dashed: false
                ))
            ]
        )
        let alignedInside = LessonDiagramReconciliation.align(insideStep, with: sceneWithInside)
        XCTAssertTrue(
            extractDashedLineEndpoints(in: alignedInside, points: sceneWithInside.visiblePoints).isEmpty,
            "垂足落在线段内部时不得多余补画延长虚线"
        )

        // 2) 步骤本身已画过虚线 C -> G，不得重复插入
        let alreadyDrawnStep = LessonStep(
            say: "延长 BC 至 G，使 FG⊥BG。",
            line: "FG⊥BG",
            ops: [
                LessonStepOperation(op: .point(
                    name: "G",
                    at: .foot(point: .named("F"), lineA: .named("B"), lineB: .named("C")),
                    color: LessonColor(token: .orange),
                    dx: nil,
                    dy: nil
                )),
                LessonStepOperation(op: .line(
                    from: .named("C"),
                    to: .named("G"),
                    color: LessonColor(token: .orange),
                    dashed: true
                )),
                LessonStepOperation(op: .line(
                    from: .named("F"),
                    to: .named("G"),
                    color: LessonColor(token: .orange),
                    dashed: false
                ))
            ]
        )
        let alignedAlready = LessonDiagramReconciliation.align(alreadyDrawnStep, with: scene)
        XCTAssertEqual(
            extractDashedLineEndpoints(in: alignedAlready, points: scene.visiblePoints).count,
            1,
            "已绘制 C -> G 虚线时不得重复插入"
        )
    }

    func testPromptsContainExtensionLineRule() {
        XCTAssertTrue(LessonPrompts.teacherSystemZhHans.contains("延长线"))
        XCTAssertTrue(LessonPrompts.teacherSystemZhHans.contains("虚线"))
        XCTAssertTrue(LessonPrompts.syncBeatDirectorSystemZhHans.contains("延长线"))
        XCTAssertTrue(LessonPrompts.syncBeatDirectorSystemZhHans.contains("虚线"))
    }

    // MARK: - 2. 学段知识边界与防超纲负面清单（LessonGradeBoundaryPolicy + LessonPrompts + AIVisionClient）

    func testGradeBoundaryAutoDetectionAndExplicitOverride() {
        let elem = LessonGradeBoundaryPolicy.resolve(
            explicit: .auto,
            problemText: "经典的鸡兔同笼问题：笼子里有若干只鸡和兔，共 35 个头、94 只脚，求鸡和兔各几只？"
        )
        XCTAssertEqual(elem.gradeLevel, .elementary)
        XCTAssertTrue(elem.isInferred)

        let middle = LessonGradeBoundaryPolicy.resolve(
            explicit: .auto,
            problemText: "2026·浙江·二模：在矩形 ABCD 中，将线段 AE 绕点 A 逆时针旋转 90°，求证 FG⊥BG。"
        )
        XCTAssertEqual(middle.gradeLevel, .middle)
        XCTAssertTrue(middle.isInferred)

        let high = LessonGradeBoundaryPolicy.resolve(
            explicit: .auto,
            problemText: "已知椭圆焦点三角形周长为 12，结合导数讨论单调区间并求离心率。"
        )
        XCTAssertEqual(high.gradeLevel, .high)
        XCTAssertTrue(high.isInferred)

        let unknown = LessonGradeBoundaryPolicy.resolve(explicit: .auto, problemText: "计算 12 + 34。")
        XCTAssertEqual(unknown.gradeLevel, .auto)
        XCTAssertFalse(unknown.isInferred)

        // 显式选择必须覆盖自动识别
        let overridden = LessonGradeBoundaryPolicy.resolve(
            explicit: .elementary,
            problemText: "2026·浙江·二模 矩形 ABCD 旋转 90°"
        )
        XCTAssertEqual(overridden.gradeLevel, .elementary)
        XCTAssertFalse(overridden.isInferred)
    }

    func testPromptsAndVisionClientInjectGradeBoundaryNegativeList() throws {
        let middlePrompt = LessonPrompts.buildSystemPrompt(
            outputProtocol: .jsonlStream,
            capabilities: LessonProviderCapabilities(),
            teachingStyle: .detailed,
            gradeLevel: .auto,
            problemText: "2026·浙江·二模：矩形 ABCD 中点 E 在 BC 上，旋转 90° 求证。"
        )
        XCTAssertTrue(middlePrompt.contains("学段知识边界硬约束：初中（严禁超纲）"))
        XCTAssertTrue(middlePrompt.contains("正弦定理"))
        XCTAssertTrue(middlePrompt.contains("余弦定理"))
        XCTAssertTrue(middlePrompt.contains("导数"))

        let visionClient = AIVisionClient()
        let config = AIConfiguration(
            presetName: "TestOpenAI",
            provider: .openAICompatible,
            baseURL: "https://api.example.com/v1",
            model: "gpt-4o",
            protocolKind: .openai
        )
        let payload = AIVisionRequestPayload(
            imagePNGData: Data([0x89, 0x50, 0x4E, 0x47]),
            userInstruction: "请讲解这道中考矩形旋转求证题",
            gradeLevel: .auto
        )
        let request = try visionClient.buildVisionURLRequest(
            configuration: config,
            apiKey: "test-key",
            payload: payload
        )
        let bodyText = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(bodyText.contains("学段知识边界硬约束：初中（严禁超纲）"))
        XCTAssertTrue(bodyText.contains("正弦定理"))
    }

    // MARK: - 3. HTML 滚动容器 JS 探测精准过滤与 isHidden 兼容

    func testHTMLBridgeScrollRegionCodableAndBridgeScriptScrollFiltering() throws {
        // 新格式编解码 isHidden = true
        let region = HTMLBridgeScrollRegion(
            containerId: "panel-left",
            containerRect: CGRect(x: 0, y: 0, width: 480, height: 720),
            scrollX: 0,
            scrollY: 120,
            isHidden: true
        )
        let encoded = try JSONEncoder().encode(region)
        let decoded = try JSONDecoder().decode(HTMLBridgeScrollRegion.self, from: encoded)
        XCTAssertTrue(decoded.isHidden)

        // 旧格式 JSON 缺省 isHidden 时兼容默认为 false
        let legacyJSON = """
        {"containerId":"main","containerRect":{"x":0,"y":0,"width":500,"height":800},"scrollX":0,"scrollY":40}
        """
        let legacyDecoded = try JSONDecoder().decode(HTMLBridgeScrollRegion.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacyDecoded.isHidden)
        XCTAssertEqual(legacyDecoded.containerRect, CGRect(x: 0, y: 0, width: 500, height: 800))

        // JS 源码具备真实可滚动容器过滤、剔除 canvas/媒体、保留分屏固定视觉兄弟栏、4px 溢出阈值、去动态态类与 isHidden 标记
        let js = InkHTMLBridgeScript.source
        XCTAssertTrue(js.contains("isNonScrollableMediaOrCanvas"))
        XCTAssertTrue(js.contains("isEligibleSplitSiblingPane"))
        XCTAssertTrue(js.contains("> el.clientHeight + 4"))
        XCTAssertTrue(js.contains("> el.clientWidth + 4"))
        XCTAssertTrue(js.contains("isHidden: true"))
        XCTAssertTrue(js.contains("is-dragging|scrolling|is-scrolling"))
        XCTAssertFalse(js.contains(".setAttribute("))
        XCTAssertFalse(js.contains(".appendChild("))
        XCTAssertFalse(js.contains(".classList.add("))
    }

    // MARK: - 4. HTML 可见文本纯文本提取（HTMLVisibleTextExtractor）

    func testHTMLVisibleTextExtractorStripsHiddenBlocksAttributesAndDecodesEntities() {
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <title>不应被检索到的隐藏标题</title>
          <style>.hero { content: "样式关键字"; color: #111; }</style>
          <script>const hiddenVar = "脚本关键字"; console.log("二次函数秘密");</script>
        </head>
        <body>
          <!-- HTML 注释内容不应出现 -->
          <noscript>无脚本兜底隐藏提示</noscript>
          <template><div>模板隐藏节点</div></template>
          <main data-secret="属性隐藏词">
            <h1>二次函数与几何变换</h1>
            <p>已知 &ang;ABC = 90&#176;&nbsp;且 FG &perp; BG，验证 &#x2220;EFG &amp; A&lt;B。</p>
          </main>
          <script>var unclosedTrailing = "尾部未闭合脚本";
        """

        let visible = HTMLVisibleTextExtractor.extractVisibleText(fromHTML: html)
        XCTAssertTrue(visible.contains("二次函数与几何变换"))
        XCTAssertTrue(visible.contains("∠ABC = 90° 且 FG ⊥ BG，验证 ∠EFG & A<B。"))
        XCTAssertFalse(visible.contains("不应被检索到的隐藏标题"))
        XCTAssertFalse(visible.contains("样式关键字"))
        XCTAssertFalse(visible.contains("脚本关键字"))
        XCTAssertFalse(visible.contains("二次函数秘密"))
        XCTAssertFalse(visible.contains("注释内容"))
        XCTAssertFalse(visible.contains("无脚本兜底"))
        XCTAssertFalse(visible.contains("模板隐藏节点"))
        XCTAssertFalse(visible.contains("属性隐藏词"))
        XCTAssertFalse(visible.contains("尾部未闭合脚本"))
        XCTAssertEqual(HTMLVisibleTextExtractor.extractVisibleText(fromHTML: ""), "")
    }

    // MARK: - 5. 局域网同伴批量互传与页码范围解析（LANPeerTransferOptions + LANPeerDiscoveryService）

    func testLANPeerTransferPageRangeParsing() {
        XCTAssertEqual(LANPeerTransferOptions.parsePageIndices(nil, totalPages: 4), [0, 1, 2, 3])
        XCTAssertEqual(LANPeerTransferOptions.parsePageIndices("   ", totalPages: 3), [0, 1, 2])
        XCTAssertEqual(LANPeerTransferOptions.parsePageIndices("1-3, 5", totalPages: 6), [0, 1, 2, 4])
        XCTAssertEqual(LANPeerTransferOptions.parsePageIndices("1－2，4、6", totalPages: 6), [0, 1, 3, 5])
        XCTAssertEqual(LANPeerTransferOptions.parsePageIndices("3, 1-2, 2", totalPages: 5), [0, 1, 2])

        // 非法或越界输入
        XCTAssertNil(LANPeerTransferOptions.parsePageIndices("0", totalPages: 5))
        XCTAssertNil(LANPeerTransferOptions.parsePageIndices("4-2", totalPages: 5))
        XCTAssertNil(LANPeerTransferOptions.parsePageIndices("9", totalPages: 5))
        XCTAssertNil(LANPeerTransferOptions.parsePageIndices("abc", totalPages: 5))
        XCTAssertEqual(LANPeerTransferOptions.parsePageIndices("1", totalPages: 0), [])
    }

    func testLANPeerDiscoveryServiceProbeAndBatchSendEndToEnd() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-lan-peer-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        actor ReceiptCollector {
            var titles: [String] = []
            func append(_ title: String) { titles.append(title) }
            func snapshot() -> [String] { titles }
        }
        let collector = ReceiptCollector()

        let server = LANReceiverServer(
            configuration: LANReceiverConfiguration(
                port: 0,
                deviceName: "测试墨页 iPad",
                subjects: ["数学"],
                storageRootURL: tempDir
            ),
            onCoursewareReceived: { pkg in
                await collector.append(pkg.title)
            }
        )
        let boundPort = try await server.start()
        defer {
            Task { await server.stop() }
        }

        let peer = await MainActor.run { LANPeerDiscoveryService() }
        let probed = try await peer.probePeer(host: "127.0.0.1", port: boundPort, timeout: 5)
        XCTAssertEqual(probed.name, "测试墨页 iPad")
        XCTAssertEqual(probed.port, boundPort)
        XCTAssertEqual(probed.host, "127.0.0.1")

        let item1 = LANPeerTransferItem(
            data: Data("<!DOCTYPE html><html><body><h1>二次函数</h1></body></html>".utf8),
            filename: "lesson-1.html",
            title: "二次函数专题",
            subject: "数学",
            options: LANPeerTransferOptions(includeHTMLHandwriting: true)
        )
        let item2 = LANPeerTransferItem(
            data: Data("<!DOCTYPE html><html><body><h1>矩形旋转</h1></body></html>".utf8),
            filename: "lesson-2.html",
            title: "矩形旋转证明",
            subject: "数学",
            options: LANPeerTransferOptions(pdfPageRangeExpression: "1-2", includePDFHandwriting: false)
        )

        let progressBox = await MainActor.run { ProgressBox() }
        let batchResult = await peer.sendBatch(
            items: [item1, item2],
            toBaseURL: probed.baseURLString,
            timeout: 10,
            onProgress: { done, total, name in
                progressBox.record((done, total, name))
            }
        )

        XCTAssertEqual(batchResult.succeededCount, 2)
        XCTAssertEqual(batchResult.failedCount, 0)
        let progressCount = await MainActor.run { progressBox.entries.count }
        XCTAssertEqual(progressCount, 3) // 0/2, 1/2, 2/2

        let receivedTitles = await collector.snapshot()
        XCTAssertEqual(receivedTitles, ["二次函数专题", "矩形旋转证明"])

        // 无效地址应优雅返回失败列表而不崩溃
        let invalidResult = await peer.sendBatch(items: [item1], toBaseURL: "   ")
        XCTAssertEqual(invalidResult.succeededCount, 0)
        XCTAssertEqual(invalidResult.failedCount, 1)
    }

    // MARK: - 7. 全局有界环形诊断日志引擎（4 × 1.5 MB = 6 MB）

    func testDiagnosticLoggerHardwareMetricsBoundedRingRotationAndExport() throws {
        XCTAssertEqual(InkBridgeDiagnosticLogger.maxSegmentBytes, 1_500_000)
        XCTAssertEqual(InkBridgeDiagnosticLogger.maxSegmentCount, 4)
        XCTAssertEqual(InkBridgeDiagnosticLogger.maxTotalDiskBytes, 6_000_000)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-diag-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let segLimit = 16_384
        let segCount = 4
        let maxCap = segLimit * segCount
        let logger = InkBridgeDiagnosticLogger(
            directoryURL: tempDir,
            maxSegmentBytes: segLimit,
            maxSegmentCount: segCount
        )

        logger.log(.teaching, action: "start_lesson", detail: "2026·浙江·二模 矩形旋转", includeHardwareMetrics: true)
        logger.recordFrameHitch(durationMs: 48.5)

        let snapshot = logger.currentHardwareMetrics()
        XCTAssertGreaterThanOrEqual(snapshot.cpuUsagePercent, 0)
        XCTAssertGreaterThan(snapshot.memoryUsedMB, 0)
        XCTAssertGreaterThan(snapshot.memoryTotalMB, 0)
        XCTAssertGreaterThanOrEqual(snapshot.gpuAllocatedMB, 0)
        XCTAssertFalse(snapshot.thermalState.isEmpty)
        XCTAssertEqual(snapshot.hitchCount, 1)

        // 写入约 140 KB 日志，远超 64 KB 有界环形上限，验证严格轮转覆盖最旧分段
        let filler = String(repeating: "墨", count: 140)
        for i in 0..<280 {
            logger.log(.canvas, action: "stroke_commit_\(i)", detail: filler)
        }

        let diskUsed = logger.totalDiskBytesUsed
        XCTAssertGreaterThan(diskUsed, 0)
        XCTAssertLessThanOrEqual(diskUsed, maxCap, "磁盘占用 \(diskUsed) 必须严格 <= \(maxCap)")

        let segmentFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("inkbridge-diag-") }
        XCTAssertLessThanOrEqual(segmentFiles.count, segCount, "分段数量必须 <= \(segCount)")

        let recent = logger.recentEvents(limit: 5)
        XCTAssertEqual(recent.first?.action, "stroke_commit_279")

        // 重新实例化同目录 logger，验证落盘分段可恢复
        let reloaded = InkBridgeDiagnosticLogger(
            directoryURL: tempDir,
            maxSegmentBytes: segLimit,
            maxSegmentCount: segCount
        )
        XCTAssertFalse(reloaded.recentEvents(limit: 10).isEmpty)

        // 导出 JSON 归档
        let archiveData = logger.exportLogsArchiveData()
        let jsonObject = try JSONSerialization.jsonObject(with: archiveData) as? [String: Any]
        XCTAssertEqual(jsonObject?["app"] as? String, "墨页 InkBridge")
        XCTAssertNotNil(jsonObject?["currentHardware"])
        let exportedEvents = jsonObject?["events"] as? [[String: Any]] ?? []
        XCTAssertFalse(exportedEvents.isEmpty)

        // 一键清空
        logger.clearAllLogs()
        XCTAssertEqual(logger.totalDiskBytesUsed, 0)
        XCTAssertTrue(logger.recentEvents(limit: 10).isEmpty)
        XCTAssertEqual(logger.currentHardwareMetrics().hitchCount, 0)
    }
}

@MainActor
private final class ProgressBox {
    var entries: [(Int, Int, String)] = []
    func record(_ entry: (Int, Int, String)) {
        entries.append(entry)
    }
}
