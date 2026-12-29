import CoreGraphics
import Foundation
import InkBridgeAuthoring
import InkBridgeKit
import PencilKit
import UIKit
import XCTest
@testable import OwlLuna

// MARK: - 测试用隔离网络拦截桩

private final class NoteAIConversationMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var recordedBodies: [String] = []
    nonisolated(unsafe) static var callCount: Int = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read > 0 {
                    collected.append(buffer, count: read)
                } else {
                    break
                }
            }
            bodyData = collected
        }
        if let bodyData, let text = String(data: bodyData, encoding: .utf8) {
            Self.recordedBodies.append(text)
        }

        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - NoteAIConversationTests

@MainActor
final class NoteAIConversationTests: XCTestCase {

    nonisolated(unsafe) private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("InkBridge-NoteAIConversationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        NoteAIConversationMockURLProtocol.recordedBodies.removeAll()
        NoteAIConversationMockURLProtocol.requestHandler = nil
        NoteAIConversationMockURLProtocol.callCount = 0
    }

    override func tearDownWithError() throws {
        NoteAIConversationMockURLProtocol.requestHandler = nil
        NoteAIConversationMockURLProtocol.recordedBodies.removeAll()
        NoteAIConversationMockURLProtocol.callCount = 0
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. 单笔记多对话持久化、搜索、置顶、重命名、删除与索引自动重建

    func testStorePersistenceSearchPinRenameDeleteAndIndexRebuild() throws {
        let noteID = UUID()
        let dir = tempRoot.appendingPathComponent("note-\(noteID.uuidString)", isDirectory: true)
        let store = NoteAIConversationStore(noteID: noteID, kind: .paperNotebook, storageDirectory: dir)

        let now = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!.addingTimeInterval(-3600)
        let tenDaysAgo = Calendar.current.date(byAdding: .day, value: -10, to: now)!

        let samplePNG = makeSolidPNG(size: CGSize(width: 240, height: 160), color: .systemBlue)

        let t1 = makeTurn(
            createdAt: tenDaysAgo,
            question: "二次函数顶点公式",
            recognized: "y = ax^2 + bx + c",
            answer: "x = -\\frac{b}{2a}",
            summary: "配方法求二次函数顶点",
            anchor: NoteAIConversationAnchor(sceneKey: nil, pageIndex: 0)
        )
        let saved1 = try store.appendTurn(t1, toThreadID: nil, suggestedTitle: "二次函数顶点", snapshotImageData: samplePNG)

        let t2 = makeTurn(
            createdAt: yesterday,
            question: "勾股定理证明",
            recognized: "a^2 + b^2 = c^2",
            answer: "c = \\sqrt{a^2 + b^2}",
            summary: "赵爽弦图面积证法",
            anchor: NoteAIConversationAnchor(sceneKey: nil, pageIndex: 2)
        )
        let saved2 = try store.appendTurn(t2, toThreadID: nil, suggestedTitle: "勾股定理", snapshotImageData: samplePNG)

        let t3 = makeTurn(
            createdAt: now,
            question: "定积分换元法",
            recognized: "\\int_0^1 x^2 dx",
            answer: "\\frac{1}{3}",
            summary: "牛顿-莱布尼茨公式求解",
            anchor: NoteAIConversationAnchor(sceneKey: nil, pageIndex: 4)
        )
        let saved3 = try store.appendTurn(t3, toThreadID: nil, suggestedTitle: "定积分求解", snapshotImageData: samplePNG)

        // 1) 验证默认按时间倒序与分组
        let initialIndex = store.loadIndex()
        XCTAssertEqual(initialIndex.map(\.id), [saved3.thread.id, saved2.thread.id, saved1.thread.id])
        let initialGroups = NoteAIConversationStore.groupSummaries(initialIndex, referenceDate: now)
        XCTAssertEqual(initialGroups.map(\.kind), [.today, .yesterday, .earlier])

        // 2) 置顶最旧对话 -> 置顶组排在最前
        let afterPin = try store.setPinned(id: saved1.thread.id, pinned: true)
        XCTAssertEqual(afterPin.first?.id, saved1.thread.id)
        XCTAssertTrue(afterPin.first?.pinned == true)
        let pinnedGroups = NoteAIConversationStore.groupSummaries(afterPin, referenceDate: now)
        XCTAssertEqual(pinnedGroups.first?.kind, .pinned)
        XCTAssertEqual(pinnedGroups.first?.items.map(\.id), [saved1.thread.id])

        // 3) 重命名并验证全文搜索同时覆盖自定义名称与轮次内容
        let afterRename = try store.renameThread(id: saved2.thread.id, customName: "期末必考几何专题")
        let renamedItem = afterRename.first(where: { $0.id == saved2.thread.id })
        XCTAssertEqual(renamedItem?.displayTitle, "期末必考几何专题")
        XCTAssertEqual(store.search(query: "期末必考").map(\.id), [saved2.thread.id])
        XCTAssertEqual(store.search(query: "弦图").map(\.id), [saved2.thread.id])
        XCTAssertEqual(store.search(query: "莱布尼茨").map(\.id), [saved3.thread.id])

        // 4) 模拟 index.json 丢失 -> 从 threads/*.json 无损重建
        try FileManager.default.removeItem(at: store.indexFileURL)
        let rebuilt = store.loadIndex()
        XCTAssertEqual(rebuilt.count, 3)
        XCTAssertEqual(rebuilt.first?.id, saved1.thread.id)
        XCTAssertEqual(rebuilt.first(where: { $0.id == saved2.thread.id })?.displayTitle, "期末必考几何专题")

        // 5) 删除对话 -> 同步清理线程文件与关联截图
        let snapFileToRemove = try XCTUnwrap(saved3.thread.turns.first?.snapshotFileName)
        let snapURL = store.snapshotFileURL(relativeFileName: snapFileToRemove)
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapURL.path))
        let afterDelete = try store.deleteThread(id: saved3.thread.id)
        XCTAssertEqual(afterDelete.count, 2)
        XCTAssertNil(store.loadThread(id: saved3.thread.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapURL.path))
    }

    // MARK: - 2. 截图压缩规格（<= 1600px / <= 420KB）与 LRU 淘汰策略

    func testScreenshotCompressionAndLRUEviction() throws {
        // 1) 超大尺寸图压缩验证：最长边 <= 1600px 且 <= 420KB
        let bigPNG = makeNoisyPNG(width: 2400, height: 1800, seed: 42)
        let compressed = NoteAIConversationStore.compressSnapshotJPEG(from: bigPNG)
        XCTAssertLessThanOrEqual(compressed.count, 420 * 1024)
        let decoded = try XCTUnwrap(UIImage(data: compressed))
        let longestEdge = max(decoded.size.width * decoded.scale, decoded.size.height * decoded.scale)
        XCTAssertLessThanOrEqual(longestEdge, 1600.5)

        // 2) 确定性 LRU 淘汰：把第 1 张截图读取一次刷新热度，写入后续截图超过配额后应保留第 1 张与最新张，淘汰中间最久未访问张
        let noteID = UUID()
        let dir = tempRoot.appendingPathComponent("lru-\(noteID.uuidString)", isDirectory: true)
        let sampleNoisy = makeNoisyPNG(width: 480, height: 320, seed: 7)
        let singleCompressedSize = NoteAIConversationStore.compressSnapshotJPEG(from: sampleNoisy).count
        // 允许容纳约 2.2 张截图，迫使写入第 3、4 张时触发 LRU 清理
        let budgetBytes = max(singleCompressedSize * 2 + 1024, 4096)
        let store = NoteAIConversationStore(
            noteID: noteID,
            kind: .htmlCourseware,
            storageDirectory: dir,
            maxScreenshotBytes: budgetBytes
        )

        let res1 = try store.appendTurn(
            makeTurn(createdAt: Date().addingTimeInterval(-300), question: "图1", recognized: "x", answer: "1", summary: "s1"),
            toThreadID: nil,
            suggestedTitle: "图1",
            snapshotImageData: makeNoisyPNG(width: 480, height: 320, seed: 1)
        )
        let snap1 = try XCTUnwrap(res1.thread.turns.first?.snapshotFileName)
        let url1 = store.snapshotFileURL(relativeFileName: snap1)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-300)], ofItemAtPath: url1.path)

        let res2 = try store.appendTurn(
            makeTurn(createdAt: Date().addingTimeInterval(-200), question: "图2", recognized: "y", answer: "2", summary: "s2"),
            toThreadID: nil,
            suggestedTitle: "图2",
            snapshotImageData: makeNoisyPNG(width: 480, height: 320, seed: 2)
        )
        let snap2 = try XCTUnwrap(res2.thread.turns.first?.snapshotFileName)
        let url2 = store.snapshotFileURL(relativeFileName: snap2)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-200)], ofItemAtPath: url2.path)

        // 读取图1 -> 刷新其访问/修改时间为最新，使其在 LRU 中比图2更热
        XCTAssertNotNil(store.loadSnapshotData(relativeFileName: snap1))

        let res3 = try store.appendTurn(
            makeTurn(createdAt: Date(), question: "图3", recognized: "z", answer: "3", summary: "s3"),
            toThreadID: nil,
            suggestedTitle: "图3",
            snapshotImageData: makeNoisyPNG(width: 480, height: 320, seed: 3)
        )
        let snap3 = try XCTUnwrap(res3.thread.turns.first?.snapshotFileName)
        let url3 = store.snapshotFileURL(relativeFileName: snap3)

        XCTAssertLessThanOrEqual(store.totalScreenshotBytes(), budgetBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url1.path), "刚访问过的热点截图不应被 LRU 淘汰")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url2.path), "最久未访问的冷截图应被 LRU 淘汰")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url3.path), "刚写入的新截图应受保护保留")
    }

    // MARK: - 3. Coordinator 追问续接同一 threadID、structuredContext 下发、切文档不清空磁盘历史与锚点回跳

    func testCoordinatorFollowUpThreadContinuityStructuredContextAndSwitchPreservation() async throws {
        let noteID = UUID()
        let storageDir = tempRoot.appendingPathComponent("coord-\(noteID.uuidString)", isDirectory: true)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoteAIConversationMockURLProtocol.self]
        let mockClient = AIVisionClient(session: URLSession(configuration: config))
        let keychain = InMemoryAIKeychainStore()

        let preset = AIConfiguration(
            presetName: "测试视觉模型",
            provider: .openAICompatible,
            baseURL: "https://mock.local/v1",
            model: "mock-vision"
        )
        try keychain.saveAPIKey("sk-test-key", for: preset.keychainAccount)

        NoteAIConversationMockURLProtocol.requestHandler = { request in
            NoteAIConversationMockURLProtocol.callCount += 1
            let currentCall = NoteAIConversationMockURLProtocol.callCount
            let answerJSON: String
            if currentCall == 1 {
                answerJSON = #"{"intent":"solve","recognizedExpression":"\\int_0^1 x^2\\,dx","finalAnswerLatex":"\\frac{1}{3}","summary":"幂函数定积分基础结论","steps":[{"title":"求原函数","latex":"\\frac{1}{3}x^3","explanation":"代入上下限得 1/3"}]}"#
            } else {
                answerJSON = #"{"intent":"solve","recognizedExpression":"\\int_0^1 x^2\\,dx","finalAnswerLatex":"单调递增","summary":"被积函数在[0,1]非负","steps":[{"title":"导数判断","latex":"f'(x)=2x\\ge 0","explanation":"在[0,1]上单调递增"}]}"#
            }
            let envelope: [String: Any] = [
                "choices": [
                    ["message": ["content": answerJSON]]
                ]
            ]
            let data = try JSONSerialization.data(withJSONObject: envelope)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }

        let coordinator = AIInkCaptureCoordinator(client: mockClient, keychain: keychain)
        coordinator.upsertConfiguration(preset, select: true)

        var navigatedAnchors: [NoteAIConversationAnchor] = []
        coordinator.bindDocument(
            noteID: noteID,
            kind: .htmlCourseware,
            storageDirectory: storageDir,
            onNavigateToAnchor: { anchor in
                navigatedAnchors.append(anchor)
            }
        )

        let fakePNG = makeSolidPNG(size: CGSize(width: 200, height: 120), color: .white)
        coordinator.snapshotProvider = { _, _ in fakePNG }
        coordinator.currentAnchorProvider = { NoteAIConversationAnchor(sceneKey: "slide:s2", pageIndex: 2) }
        coordinator.structuredContextProvider = { _ in
            ##"{"kind":"htmlCourseware","htmlContext":{"targetElements":[{"selector":"#q2 .formula","latex":"\\int_0^1 x^2\\,dx"}]}}"##
        }

        // 第 1 轮：手动触发识别 -> 校验 structuredContext 注入请求，且创建新 threadID
        coordinator.triggerForManualRect(CGRect(x: 20, y: 20, width: 160, height: 80), viewportBounds: CGRect(x: 0, y: 0, width: 800, height: 600))
        try await waitUntil {
            if case .completed = coordinator.state { return true }
            return false
        }

        let firstThreadID = try XCTUnwrap(coordinator.activeThreadID)
        XCTAssertEqual(coordinator.activeThread?.turns.count, 1)
        XCTAssertEqual(coordinator.conversations.count, 1)
        XCTAssertEqual(coordinator.activeThread?.anchor, NoteAIConversationAnchor(sceneKey: "slide:s2", pageIndex: 2))
        XCTAssertTrue(NoteAIConversationMockURLProtocol.recordedBodies.first?.contains("#q2 .formula") == true)

        // 第 2 轮：追问 -> 必须追加到同一个 threadID 且携带第 1 轮摘要上下文
        coordinator.reanalyzeLatest(with: .detailed, customInstruction: "请补充单调性分析")
        try await waitUntil {
            coordinator.activeThread?.turns.count == 2
        }

        XCTAssertEqual(coordinator.activeThreadID, firstThreadID)
        XCTAssertEqual(coordinator.conversations.count, 1)
        XCTAssertEqual(coordinator.activeThread?.turns.count, 2)
        let secondBody = try XCTUnwrap(NoteAIConversationMockURLProtocol.recordedBodies.last)
        XCTAssertTrue(secondBody.contains("第1轮"), "追问请求应携带最近多轮对话摘要")
        XCTAssertTrue(secondBody.contains("请补充单调性分析"))

        // 切文档 resetForDocumentSwitch() 不得清除磁盘持久化历史！
        coordinator.resetForDocumentSwitch()
        XCTAssertEqual(coordinator.state, .idle)

        // 模拟重新打开同一篇笔记：新建 coordinator 实例绑定同一目录，自动加载多对话并恢复最近对话与锚点回跳
        let reopened = AIInkCaptureCoordinator(client: mockClient, keychain: keychain)
        reopened.bindDocument(
            noteID: noteID,
            kind: .htmlCourseware,
            storageDirectory: storageDir,
            onNavigateToAnchor: { anchor in
                navigatedAnchors.append(anchor)
            }
        )
        XCTAssertEqual(reopened.conversations.count, 1)
        XCTAssertEqual(reopened.activeThreadID, firstThreadID)
        XCTAssertEqual(reopened.activeThread?.turns.count, 2)
        XCTAssertNotNil(reopened.latestResult)

        reopened.selectConversation(id: firstThreadID, navigateToAnchor: true)
        XCTAssertEqual(navigatedAnchors.last, NoteAIConversationAnchor(sceneKey: "slide:s2", pageIndex: 2))
    }

    // MARK: - 4. UnifiedNoteContextExtractor 几何提取、框内文字归属、箭头连线与 PaperCanvasAuthoringProvider

    func testUnifiedExtractorShapesContainedTextArrowLinksAndPaperProvider() async throws {
        let pageSize = CGSize(width: 800, height: 600)
        let referenceRect = CGRect(origin: .zero, size: pageSize)

        // 1) 构造 2 个规整矩形 + 1 条从左框指向右框的箭头 + 1 个红色闭合圆 + 1 条黄色荧光笔高亮
        let leftBoxCorners = [
            CGPoint(x: 60, y: 120),
            CGPoint(x: 260, y: 120),
            CGPoint(x: 260, y: 240),
            CGPoint(x: 60, y: 240)
        ]
        let rightBoxCorners = [
            CGPoint(x: 480, y: 120),
            CGPoint(x: 700, y: 120),
            CGPoint(x: 700, y: 240),
            CGPoint(x: 480, y: 240)
        ]
        let rect1Stroke = makeSnappedStroke(.polygon(leftBoxCorners), color: .black)
        let rect2Stroke = makeSnappedStroke(.polygon(rightBoxCorners), color: .black)
        let arrowStroke = makeSnappedStroke(
            .arrow(CGPoint(x: 268, y: 180), CGPoint(x: 472, y: 180), head: 24),
            color: UIColor(red: 0.12, green: 0.31, blue: 0.72, alpha: 1)
        )
        let redCircleStroke = makeSnappedStroke(
            .ellipse(center: CGPoint(x: 180, y: 420), radii: CGSize(width: 60, height: 60), rotation: 0),
            color: UIColor(red: 0.85, green: 0.25, blue: 0.23, alpha: 1)
        )
        let highlightStroke = makeFreehandStroke(
            points: [CGPoint(x: 460, y: 400), CGPoint(x: 640, y: 400)],
            inkType: .marker,
            color: .yellow
        )

        let drawing = PKDrawing(strokes: [rect1Stroke, rect2Stroke, arrowStroke, redCircleStroke, highlightStroke])
        let textBlocks = [
            UnifiedOCRTextBlock(
                id: "tb0",
                text: "输入参数面板",
                bounds: UnifiedNormRect(rect: CGRect(x: 90, y: 160, width: 140, height: 36), in: referenceRect),
                source: "textBox"
            ),
            UnifiedOCRTextBlock(
                id: "tb1",
                text: "函数图像区",
                bounds: UnifiedNormRect(rect: CGRect(x: 520, y: 160, width: 140, height: 36), in: referenceRect),
                source: "textBox"
            )
        ]

        let extracted = UnifiedNoteContextExtractor.extractShapesAndLinks(
            from: drawing,
            in: referenceRect,
            textBlocks: textBlocks
        )

        let kinds = extracted.shapes.map(\.kind)
        XCTAssertEqual(kinds.filter { $0 == "rectangle" }.count, 2)
        XCTAssertTrue(kinds.contains("arrow"))
        XCTAssertTrue(kinds.contains("circle"))
        XCTAssertTrue(kinds.contains("highlight"))

        let leftRectShape = try XCTUnwrap(extracted.shapes.first(where: { $0.kind == "rectangle" && $0.bounds.x < 0.2 }))
        let rightRectShape = try XCTUnwrap(extracted.shapes.first(where: { $0.kind == "rectangle" && $0.bounds.x > 0.5 }))
        XCTAssertEqual(leftRectShape.containedTextIds, ["tb0"])
        XCTAssertEqual(rightRectShape.containedTextIds, ["tb1"])

        let link = try XCTUnwrap(extracted.arrowLinks.first)
        XCTAssertEqual(link.fromShapeId, leftRectShape.id)
        XCTAssertEqual(link.toShapeId, rightRectShape.id)
        XCTAssertEqual(link.fromTextIds, ["tb0"])
        XCTAssertEqual(link.toTextIds, ["tb1"])

        let redCircle = try XCTUnwrap(extracted.shapes.first(where: { $0.kind == "circle" }))
        XCTAssertEqual(redCircle.color, "#D9403B")

        // 2) 验证 PaperCanvasAuthoringProvider（listNotePages + readNoteCanvas + importNoteImage）
        let assetsDir = tempRoot.appendingPathComponent("paper-assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let imgFileName = "hero.png"
        let imgData = makeSolidPNG(size: CGSize(width: 120, height: 80), color: .systemGreen)
        try imgData.write(to: assetsDir.appendingPathComponent(imgFileName))

        let imageItemID = UUID()
        var page = NotebookPage(background: .template(.grid), paperColor: .white, size: pageSize)
        page.items = [
            PageItem(
                content: .text(TextBox(string: "顶栏标题：交互物理实验")),
                center: CGPoint(x: 160, y: 180),
                size: CGSize(width: 180, height: 40)
            ),
            PageItem(
                id: imageItemID,
                content: .image(file: imgFileName),
                center: CGPoint(x: 590, y: 180),
                size: CGSize(width: 120, height: 80)
            )
        ]

        let noteID = UUID()
        let provider = PaperCanvasAuthoringProvider(
            noteID: noteID,
            noteTitle: { "交互实验线框图" },
            currentPageIndex: { 0 },
            pageCount: { 1 },
            pageProvider: { idx in idx == 0 ? page : nil },
            inkProvider: { _ in drawing },
            assetsRootURL: { assetsDir },
            viewportSnapshot: { nil },
            selectionSnapshot: { nil },
            revisionProvider: { _ in "rev-42" }
        )

        XCTAssertEqual(provider.canvasNoteID, noteID)
        XCTAssertEqual(provider.canvasNoteTitle, "交互实验线框图")
        XCTAssertEqual(provider.canvasKind, "paper")

        let pages = try await provider.listNotePages()
        XCTAssertEqual(pages.count, 1)
        XCTAssertTrue(pages[0].hasInk)
        XCTAssertTrue(pages[0].textPreview.contains("交互物理实验"))

        let snapshot = try await provider.readNoteCanvas(
            scope: "whole_page",
            pageIndex: 0,
            includeImage: true,
            includeOCR: false,
            includeShapes: true
        )
        XCTAssertEqual(snapshot.revision, "rev-42")
        XCTAssertEqual(snapshot.kind, "paper")
        XCTAssertTrue(snapshot.imageDataURL?.hasPrefix("data:image/jpeg;base64,") == true)

        let parsed = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(snapshot.structuredJSON.utf8)) as? [String: Any]
        )
        XCTAssertEqual(parsed["strokeCount"] as? Int, 5)
        let parsedImages = try XCTUnwrap(parsed["images"] as? [[String: Any]])
        XCTAssertEqual(parsedImages.first?["itemID"] as? String, imageItemID.uuidString)

        let imported = try await provider.importNoteImage(itemID: imageItemID.uuidString)
        XCTAssertEqual(imported.name, imgFileName)
        XCTAssertEqual(imported.mime, "image/png")
        XCTAssertEqual(Data(base64Encoded: imported.dataBase64), imgData)
    }

    // MARK: - 5. 纯笔迹 OCR 缓存验证

    func testPureInkOCRCacheReadsTextAndReusesCachedEntry() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 180), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 180))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 48),
                .foregroundColor: UIColor.black
            ]
            ("HELLO INKBRIDGE" as NSString).draw(at: CGPoint(x: 40, y: 60), withAttributes: attrs)
        }

        let cacheKey = "unit-test-ocr-\(UUID().uuidString)"
        let first = await UnifiedNoteOCRCache.shared.recognizeAndCache(image: image, forKey: cacheKey)
        let cached = await UnifiedNoteOCRCache.shared.cached(forKey: cacheKey)
        XCTAssertEqual(cached, first)
        if !first.isEmpty {
            XCTAssertTrue(first.map(\.text).joined(separator: " ").uppercased().contains("HELLO"))
        }
    }

    // MARK: - 测试辅助构造方法

    private func makeTurn(
        createdAt: Date,
        question: String,
        recognized: String,
        answer: String,
        summary: String,
        anchor: NoteAIConversationAnchor? = nil
    ) -> NoteAIConversationTurn {
        let result = AIAnalysisResult(
            intent: .solve,
            recognizedExpression: recognized,
            steps: [AISolutionStep(title: "步骤1", latex: answer, explanation: summary)],
            finalAnswerLatex: answer,
            summary: summary,
            taskMode: .detailed
        )
        return NoteAIConversationTurn(
            createdAt: createdAt,
            question: question,
            taskMode: .detailed,
            captureKindRaw: AICaptureGestureKind.circleToSolve.rawValue,
            anchor: anchor,
            captureRectInViewport: CGRect(x: 10, y: 10, width: 120, height: 80),
            captureRectInContent: CGRect(x: 10, y: 10, width: 120, height: 80),
            snapshotFileName: nil,
            analysisResult: result,
            renderedHTML: "<html><body>\(answer)</body></html>",
            renderedPinHTML: "<html><body>\(answer)</body></html>",
            elapsedSeconds: 0.42,
            cardTheme: .light
        )
    }

    private func makeSnappedStroke(_ shape: SnappedShape, color: UIColor) -> PKStroke {
        let pts = shape.controlPoints(startingNear: .zero)
        let strokePoints = pts.enumerated().map { idx, pt in
            PKStrokePoint(
                location: pt,
                timeOffset: Double(idx) * 0.01,
                size: CGSize(width: 4, height: 4),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        return PKStroke(
            ink: PKInk(.pen, color: color),
            path: PKStrokePath(controlPoints: strokePoints, creationDate: Date())
        )
    }

    private func makeFreehandStroke(points: [CGPoint], inkType: PKInk.InkType, color: UIColor) -> PKStroke {
        let strokePoints = points.enumerated().map { idx, pt in
            PKStrokePoint(
                location: pt,
                timeOffset: Double(idx) * 0.01,
                size: CGSize(width: 14, height: 14),
                opacity: 0.6,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        return PKStroke(
            ink: PKInk(inkType, color: color),
            path: PKStrokePath(controlPoints: strokePoints, creationDate: Date())
        )
    }

    private func makeSolidPNG(size: CGSize, color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return img.pngData() ?? Data()
    }

    private func makeNoisyPNG(width: Int, height: Int, seed: UInt64) -> Data {
        var state = seed
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            bytes[i] = UInt8((state >> 24) & 0xFF)
            bytes[i + 1] = UInt8((state >> 16) & 0xFF)
            bytes[i + 2] = UInt8((state >> 8) & 0xFF)
            bytes[i + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return makeSolidPNG(size: CGSize(width: width, height: height), color: .gray)
        }
        return UIImage(cgImage: cgImage).pngData() ?? Data()
    }

    private func waitUntil(timeoutSeconds: TimeInterval = 5.0, condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() {
            if Date() > deadline {
                XCTFail("等待异步条件超时")
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
