import CoreGraphics
import Foundation
import ImageIO
import InkBridgeKit
import SwiftUI
import UIKit
import XCTest
@testable import OwlLuna

@MainActor
final class InkBridgeTeachingAppTests: XCTestCase {

    // MARK: - 隔离测试环境与可控 Mock Transport

    private final class MockAppLessonTransport: LessonModelTransport, @unchecked Sendable {
        typealias TurnHandler = @Sendable (LessonModelRequest) -> [LessonTransportEvent]
        typealias StreamHandler = @Sendable (LessonModelRequest, AsyncThrowingStream<LessonTransportEvent, Error>.Continuation) -> Void

        private let lock = NSLock()
        private var queuedHandlers: [StreamHandler] = []
        private var _recordedRequests: [LessonModelRequest] = []
        private var _cancelledTurnIDs: [UUID] = []
        private var warmups = 0

        var preconnectCount: Int { lock.withLock { warmups } }

        func preconnect(endpoint: LessonEndpointConfig) async {
            lock.withLock { warmups += 1 }
        }

        var recordedRequests: [LessonModelRequest] {
            lock.withLock { _recordedRequests }
        }

        var cancelledTurnIDs: [UUID] {
            lock.withLock { _cancelledTurnIDs }
        }

        func enqueueTurn(_ handler: @escaping TurnHandler) {
            enqueueStreamTurn { req, continuation in
                for event in handler(req) {
                    continuation.yield(event)
                }
                continuation.finish()
            }
        }

        func enqueueStreamTurn(_ handler: @escaping StreamHandler) {
            lock.withLock {
                queuedHandlers.append(handler)
            }
        }

        func streamTurn(_ request: LessonModelRequest) -> AsyncThrowingStream<LessonTransportEvent, Error> {
            let handler: StreamHandler? = lock.withLock {
                _recordedRequests.append(request)
                if queuedHandlers.isEmpty { return nil }
                return queuedHandlers.removeFirst()
            }
            return AsyncThrowingStream { continuation in
                if let handler {
                    handler(request, continuation)
                } else {
                    continuation.yield(.accepted(identity: request.identity, baseRevision: request.contextPayload.baseRevision))
                    continuation.yield(.completed(identity: request.identity, totalSteps: 0))
                    continuation.finish()
                }
            }
        }

        func cancelTurn(turnID: UUID) async {
            lock.withLock {
                _cancelledTurnIDs.append(turnID)
            }
        }
    }

    /// 模拟安全服务迟迟不回包。若误用主线程，记录错误而不挂死测试宿主。
    private final class DelayedLessonKeys: AIKeychainStoring, @unchecked Sendable {
        private let storage = InMemoryAIKeychainStore()
        private let lock = NSLock()
        private let gate = DispatchSemaphore(value: 0)
        private var blockNext = false
        private var reads = 0
        private var mainReads = 0
        private var finished = 0
        var readCount: Int { lock.withLock { reads } }
        var mainReadCount: Int { lock.withLock { mainReads } }
        var completed: Int { lock.withLock { finished } }

        func reset(blocking: Bool = false) {
            lock.withLock { reads = 0; mainReads = 0; finished = 0; blockNext = blocking }
        }
        func release() { gate.signal() }
        func saveAPIKey(_ apiKey: String, for account: String) throws {
            try storage.saveAPIKey(apiKey, for: account)
        }
        func deleteAPIKey(for account: String) throws {
            try storage.deleteAPIKey(for: account)
        }
        func loadAPIKey(for account: String) throws -> String? {
            let wait = lock.withLock {
                reads += 1
                if Thread.isMainThread { mainReads += 1 }
                defer { blockNext = false }
                return blockNext && !Thread.isMainThread
            }
            defer { lock.withLock { finished += 1 } }
            if wait && gate.wait(timeout: .now() + 5) == .timedOut {
                throw AIKeychainError.unexpectedStatus(-1)
            }
            return try storage.loadAPIKey(for: account)
        }
    }

    private struct IsolatedTeachingEnv {
        let tempDir: URL
        let serviceStore: UnifiedAIServiceStore
        let historyStore: LessonHistoryStore
        let transport: MockAppLessonTransport
        let profile: AIServiceProfile
    }

    private func makeIsolatedEnvironment(
        confirmMaterialBeforeSend: Bool = true,
        allowPaidCloudTTS: Bool = false,
        autoContinueAfterBranch: Bool = false,
        keychain: any AIKeychainStoring = InMemoryAIKeychainStore()
    ) throws -> IsolatedTeachingEnv {
        let suiteName = "InkBridgeTeachingAppTests-\(UUID().uuidString)"
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
            Task { @MainActor in
                LessonExternalProjectionHub.shared.clearAll()
            }
        }

        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let legacyKC = InMemoryAIKeychainStore()
        let serviceStore = UnifiedAIServiceStore(
            storageURL: tempDir.appendingPathComponent("UnifiedAIProfiles.v1.json"),
            unifiedKeychain: keychain,
            legacyRecognitionKeychain: legacyKC,
            legacyRecognitionDefaults: defaults,
            legacyRecognitionBackupURL: tempDir.appendingPathComponent("RecognitionProfiles.json")
        )

        let profile = AIServiceProfile(
            name: "测试讲题模型",
            provider: .openai,
            baseURL: "https://mock-teaching.example.com/v1",
            defaultModel: "gpt-4o",
            cachedModels: ["gpt-4o"]
        )
        try serviceStore.upsertProfile(profile, apiKey: "sk-test-isolated-teaching-001")
        serviceStore.updateTeachingBinding { binding in
            binding.profileID = profile.id
            binding.modelOverride = "gpt-4o"
            binding.confirmMaterialBeforeSend = confirmMaterialBeforeSend
            binding.autoContinueAfterBranch = autoContinueAfterBranch
            binding.isDynamicGeometryEnabled = true
            binding.showSubtitlesOnExternalDisplay = true
        }
        serviceStore.updateRealtimeVoiceBinding { voice in
            voice.allowPaidCloudTTS = allowPaidCloudTTS
        }

        let historyDir = tempDir.appendingPathComponent("TeachingHistory", isDirectory: true)
        let historyStore = LessonHistoryStore(baseDirectory: historyDir)
        let transport = MockAppLessonTransport()

        return IsolatedTeachingEnv(
            tempDir: tempDir,
            serviceStore: serviceStore,
            historyStore: historyStore,
            transport: transport,
            profile: profile
        )
    }

    private func makeSolidPNGData(color: UIColor, size: CGSize) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setStroke()
            ctx.cgContext.setLineWidth(2)
            ctx.cgContext.stroke(CGRect(x: 8, y: 8, width: max(4, size.width - 16), height: max(4, size.height - 16)))
        }
        return try XCTUnwrap(image.pngData())
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval = 3.0,
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    private func makeIsoscelesGeometrySpec() -> GeometrySpec {
        GeometrySpec(
            sceneID: "geo_isosceles_test",
            title: "等腰三角形三线合一",
            givens: [
                GeometryGiven(
                    id: "g_ab_eq_ac",
                    relation: .equalLength,
                    source: .problemText,
                    segments: [["A", "B"], ["A", "C"]],
                    description: "AB = AC"
                )
            ],
            goal: GeometryGoal(
                id: "goal_perp",
                relation: .perpendicular,
                lines: [["A", "D"], ["B", "C"]],
                description: "证明 AD 垂直于 BC"
            ),
            objects: [
                GeometryObjectSpec(id: "B", kind: .fixedPoint, label: "B", xy: GeometryPoint2D(-3, 0)),
                GeometryObjectSpec(id: "C", kind: .fixedPoint, label: "C", xy: GeometryPoint2D(3, 0)),
                GeometryObjectSpec(
                    id: "A",
                    kind: .equidistantPoint,
                    label: "A",
                    parents: ["B", "C"],
                    driver: "h",
                    branch: "aboveBC",
                    draggable: true
                ),
                GeometryObjectSpec(id: "D", kind: .midpoint, label: "D", parents: ["B", "C"]),
                GeometryObjectSpec(id: "seg_AB", kind: .segment, parents: ["A", "B"]),
                GeometryObjectSpec(id: "seg_AC", kind: .segment, parents: ["A", "C"]),
                GeometryObjectSpec(id: "seg_BC", kind: .segment, parents: ["B", "C"]),
                GeometryObjectSpec(id: "seg_AD", kind: .segment, parents: ["A", "D"], revealAt: "s2")
            ],
            initialState: GeometryInitialState(
                drivers: ["h": 3.0],
                branch: "aboveBC",
                viewport: GeometryViewport(minX: -5, maxX: 5, minY: -2, maxY: 6)
            ),
            limits: [
                "h": GeometryDriverLimit(min: 1.0, max: 5.0)
            ],
            viewport: GeometryViewport(minX: -5, maxX: 5, minY: -2, maxY: 6)
        )
    }

    private struct EditorRefreshProbe: View {
        @StateObject var owner: HTMLCoursewareEditorOwner
        let revision: Int
        let didRender: (Int, String) -> Void

        var body: some View {
            Color.clear.onChange(of: revision, initial: true) {
                didRender(revision, owner.controller.windowID)
            }
        }
    }

    func testHTMLWindowRefreshKeepsLessonOwnerUntilCourseChanges() async throws {
        let env = try makeIsolatedEnvironment()
        let store = CoursewareStore(rootURL: env.tempDir.appendingPathComponent("courses"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: env.tempDir.lastPathComponent))
        let prefs = InkBridgePreferencesStore(defaults: defaults)
        let first = HTMLCoursewareItem(title: "同一课件", kind: .htmlBundle)
        let second = HTMLCoursewareItem(title: "另一个课件", kind: .htmlBundle)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var rendered = [Int: String]()
        func view(_ item: HTMLCoursewareItem, _ revision: Int) -> some View {
            EditorRefreshProbe(
                owner: HTMLCoursewareEditorOwner(item: item, store: store, authoringTasks: nil,
                                                 aiCoordinator: nil, prefs: prefs),
                revision: revision, didRender: { rendered[$0] = $1 }
            ).id(item.id)
        }
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: view(first, 0))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        for revision in 0...6 {
            if revision > 0 {
                NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
                host.rootView = view(revision == 6 ? second : first, revision)
            }
            host.view.layoutIfNeeded()
            let refreshed = await waitUntil { rendered[revision] != nil }
            guard refreshed else { return XCTFail("切换或刷新课件时未完成渲染") }
            if revision < 6 { XCTAssertEqual(rendered[revision], rendered[0]) }
        }
        XCTAssertNotEqual(rendered[6], rendered[0])
    }

    func testSceneRefreshWithoutTeachingDoesNotReadCredentialsConnectOrTakeOverProjection() async throws {
        let keys = DelayedLessonKeys()
        let env = try makeIsolatedEnvironment(keychain: keys)
        env.serviceStore.updateTeachingBinding { $0.followMode = .followRealtimeVoice }
        env.serviceStore.updateRealtimeVoiceBinding { $0.profileID = nil }
        let active = LessonSessionController(windowID: "active-window", transport: env.transport,
            serviceStore: env.serviceStore, historyStore: env.historyStore)
        let hub = LessonExternalProjectionHub.shared
        hub.update(windowID: "active-window", snapshot: active.currentSnapshot, showSubtitles: true)
        let lastUpdate = hub.updatedAt
        keys.reset()
        for i in 0..<24 {
            let transient = LessonSessionController(windowID: "refresh-\(i)", transport: env.transport,
                serviceStore: env.serviceStore, historyStore: env.historyStore)
            transient.showSubtitles = false
            XCTAssertTrue(HomeQADeskView.modelSummary(in: env.serviceStore).configured)
            transient.endSession()
        }
        XCTAssertEqual(hub.activeWindowID, "active-window")
        XCTAssertEqual(hub.updatedAt, lastUpdate)
        active.startBlankSession()
        active.endSession()
        let ended = active.state.identity
        active.endSession()
        XCTAssertEqual(active.state.identity, ended)
        await Task.yield()
        XCTAssertEqual(keys.readCount, 0)
        XCTAssertEqual(env.transport.preconnectCount, 0)
        XCTAssertTrue(env.transport.recordedRequests.isEmpty)
    }

    func testSlowAccessDoesNotBlockEditingOrSubmitAfterExit() async throws {
        let keys = DelayedLessonKeys()
        let env = try makeIsolatedEnvironment(keychain: keys)
        let session = LessonSessionController(windowID: "pending-exit", transport: env.transport,
            serviceStore: env.serviceStore, historyStore: env.historyStore)
        session.startBlankSession()
        keys.reset(blocking: true)
        defer { keys.release() }
        session.draftQuestionText = "解释原理"
        session.submitTextQuestion(session.draftQuestionText)
        let started = await waitUntil { keys.readCount > 0 }
        XCTAssertTrue(started)
        XCTAssertEqual(keys.mainReadCount, 0)
        XCTAssertEqual(keys.completed, 0)
        session.draftQuestionText = "编辑中的另一条问题"
        session.endSession()
        XCTAssertFalse(session.isSessionActive)
        XCTAssertEqual(keys.completed, 0)
        keys.release()
        let finished = await waitUntil { keys.completed > 0 }
        XCTAssertTrue(finished)
        await Task.yield()
        XCTAssertTrue(env.transport.recordedRequests.isEmpty)
        XCTAssertEqual(session.state.phase, .ended)
        XCTAssertFalse(session.needsModelSetup)
    }

    func testChangedServiceDuringAccessPreservesDraftAndAllowsNextRequest() async throws {
        let keys = DelayedLessonKeys()
        let env = try makeIsolatedEnvironment(keychain: keys)
        let session = LessonSessionController(windowID: "pending-switch", transport: env.transport,
            serviceStore: env.serviceStore, historyStore: env.historyStore)
        session.startBlankSession()
        keys.reset(blocking: true)
        defer { keys.release(); session.endSession() }
        session.draftQuestionText = "旧问题"
        session.submitTextQuestion(session.draftQuestionText)
        let started = await waitUntil { keys.readCount > 0 }
        XCTAssertTrue(started)
        env.serviceStore.updateTeachingBinding { $0.modelOverride = "gpt-4o-mini" }
        keys.release()
        let ready = await waitUntil { session.statusMessage.contains("重新发送") }
        XCTAssertTrue(ready)
        XCTAssertEqual(session.draftQuestionText, "旧问题")
        XCTAssertTrue(env.transport.recordedRequests.isEmpty)
        session.submitTextQuestion("新问题")
        session.draftQuestionText = "正在编辑"
        let sent = await waitUntil { !env.transport.recordedRequests.isEmpty }
        XCTAssertTrue(sent)
        XCTAssertEqual(env.transport.recordedRequests.map(\.contextPayload.question), ["新问题"])
        XCTAssertEqual(session.draftQuestionText, "正在编辑")
        XCTAssertEqual(keys.mainReadCount, 0)
    }

    // MARK: - 1. LessonSessionController：4 种取材模式切换确认 / 已有解答 0 网络 / 半笔 42% 打断分支回主线

    func testMaterialDraftFourAttachModesSwitchConfirmAndAttachments() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: true)
        let compositePNG = try makeSolidPNGData(color: .systemYellow, size: CGSize(width: 120, height: 100))
        let inkOnlyPNG = try makeSolidPNGData(color: .systemTeal, size: CGSize(width: 140, height: 100))
        let backdropPNG = try makeSolidPNGData(color: .systemGray5, size: CGSize(width: 160, height: 100))
        let fullViewportPNG = try makeSolidPNGData(color: .systemIndigo, size: CGSize(width: 180, height: 100))

        let source = LessonSource(
            kind: .htmlLassoWithBackdrop,
            courseID: "course-01",
            sceneKey: "slide-2",
            layerKey: "ink-main",
            summary: "已知 AB = AC，证明 AD 垂直于 BC"
        )
        let draft = LessonMaterialDraft(
            source: source,
            compositeImageData: compositePNG,
            inkOnlyImageData: inkOnlyPNG,
            backdropImageData: backdropPNG,
            fullViewportImageData: fullViewportPNG,
            preferredMode: .composite,
            existingSummary: "已知 AB = AC"
        )

        XCTAssertEqual(
            draft.availableAttachModes,
            [.composite, .inkOnly, .fullViewport, .dualAttachments],
            "四种取材模式均应可用"
        )

        let controller = LessonSessionController(
            windowID: "win-attach-modes",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true

        // 1) 送入核对条，确认前绝不发起任何网络请求
        controller.prepare(material: draft, skipConfirmation: false)
        XCTAssertTrue(controller.isConfirmingMaterial)
        XCTAssertEqual(controller.uiStatus, .awaitingMaterial)
        XCTAssertEqual(controller.stagingAttachMode, .composite)
        XCTAssertEqual(controller.activeBackdropImage?.size, CGSize(width: 120, height: 100))
        XCTAssertTrue(env.transport.recordedRequests.isEmpty)

        // 2) 依次切换 4 种取材模式并核验预览底图切换
        controller.selectStagingAttachMode(.inkOnly)
        XCTAssertEqual(controller.stagingAttachMode, .inkOnly)
        XCTAssertEqual(controller.activeBackdropImage?.size, CGSize(width: 140, height: 100))

        controller.selectStagingAttachMode(.fullViewport)
        XCTAssertEqual(controller.stagingAttachMode, .fullViewport)
        XCTAssertEqual(controller.activeBackdropImage?.size, CGSize(width: 180, height: 100))

        controller.selectStagingAttachMode(.composite)
        XCTAssertEqual(controller.stagingAttachMode, .composite)
        XCTAssertEqual(controller.activeBackdropImage?.size, CGSize(width: 120, height: 100))

        controller.selectStagingAttachMode(.dualAttachments)
        XCTAssertEqual(controller.stagingAttachMode, .dualAttachments)
        XCTAssertNotNil(controller.activeBackdropImage)

        // 3) 确认分离双图模式并发起首轮讲解：应发送 2 张独立图（inkOnly + htmlBackdrop）
        env.transport.enqueueTurn { req in
            let step = LessonStep(say: "我们对照手写与页面底图来看。", line: "双图核对完成")
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .stepValidated(identity: req.identity, index: 0, step: step),
                .completed(identity: req.identity, totalSteps: 1)
            ]
        }
        controller.confirmMaterialAndProceed(startVoice: false)
        XCTAssertFalse(controller.isConfirmingMaterial)

        let dualSent = await waitUntil { env.transport.recordedRequests.count == 1 }
        XCTAssertTrue(dualSent)
        let dualReq = try XCTUnwrap(env.transport.recordedRequests.first)
        XCTAssertTrue(dualReq.requiresVision)
        XCTAssertEqual(dualReq.attachments.map(\.role), ["inkOnly", "htmlBackdrop"])

        // 4) 核验其余 3 种单图模式确认后均发出对应角色的单图附件
        let expectedSingleModes: [(LessonMaterialAttachMode, String)] = [
            (.composite, "composite"),
            (.inkOnly, "inkOnly"),
            (.fullViewport, "fullViewport")
        ]
        for (idx, pair) in expectedSingleModes.enumerated() {
            let (mode, expectedRole) = pair
            env.transport.enqueueTurn { req in
                let step = LessonStep(say: "已收到图片。", line: expectedRole)
                return [
                    .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                    .stepValidated(identity: req.identity, index: 0, step: step),
                    .completed(identity: req.identity, totalSteps: 1)
                ]
            }
            var singleDraft = draft
            singleDraft.preferredMode = mode
            controller.prepare(material: singleDraft, skipConfirmation: false)
            XCTAssertTrue(controller.isConfirmingMaterial)
            controller.confirmMaterialAndProceed(startVoice: false)
            let expectedCount = idx + 2
            let sent = await waitUntil { env.transport.recordedRequests.count == expectedCount }
            XCTAssertTrue(sent)
            XCTAssertEqual(env.transport.recordedRequests[expectedCount - 1].attachments.map(\.role), [expectedRole])
        }

        controller.endSession()
    }

    func testPhotoUsesOnlyVectorBoardWhilePreservingConfirmedAnchorsAndOriginalPhoto() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)
        let controller = LessonSessionController(
            windowID: "photo-layout", transport: env.transport, serviceStore: env.serviceStore, historyStore: env.historyStore
        )
        defer { controller.endSession() }
        let uv = LessonPoint(x: 0.90, y: 0.46)
        let source = LessonSource(kind: .photoAttachment, anchors: [
            .init(name: "F2", boardPoint: .init(x: 0, y: 0), sourceUV: uv)
        ])
        let photo = try makeSolidPNGData(color: .white, size: CGSize(width: 400, height: 300))
        let draft = LessonMaterialDraft(source: source, compositeImageData: photo)
        controller.prepare(material: draft, skipConfirmation: true)
        XCTAssertEqual(controller.originalQuestionImage?.size, CGSize(width: 400, height: 300))
        XCTAssertEqual(controller.state.source.photoLayout, .vectorBoard)
        XCTAssertEqual(controller.state.source.directPhoto, true)
        XCTAssertFalse(controller.isRecognizingAnchors)
        XCTAssertNil(controller.stagingAnchorResult)
        XCTAssertNil(controller.activeBackdropBoardRect)
        XCTAssertNil(controller.activeBackdropImage)
        XCTAssertNil(controller.questionTextImage)
        XCTAssertNil(controller.state.source.sourceImagePosition)
        XCTAssertNil(LessonExternalProjectionHub.shared.authorizedBackdropRect)
        XCTAssertNil(LessonExternalProjectionHub.shared.authorizedBackdropPNGData)
        let point = try XCTUnwrap(controller.state.originalPoints["F2"])
        XCTAssertEqual(point.x, 24 + 0.9 * 502, accuracy: 0.001)
        XCTAssertEqual(point.y, 85.75 + 0.46 * 376.5, accuracy: 0.001)
        controller.tapBoardPoint(point)
        XCTAssertEqual(controller.pointingAtTargets, ["F2"])
        let layout = LessonDiagramLayout(size: CGSize(width: 610, height: 780), snapshot: controller.currentSnapshot, imageRect: nil)
        XCTAssertNil(layout.imageFrame)
        controller.submitTextQuestion("看题图")
        let sent = await waitUntil { env.transport.recordedRequests.count == 2 }
        XCTAssertTrue(sent)
        let request = try XCTUnwrap(env.transport.recordedRequests.first)
        XCTAssertNil(request.contextPayload.sourceImage)
        XCTAssertEqual(request.attachments.count, 1)
        XCTAssertNil(request.attachments.first?.boardPosition)
        XCTAssertEqual(request.contextPayload.originalPoints["F2"], [point.x, point.y])
        let tall = try makeSolidPNGData(color: .white, size: CGSize(width: 300, height: 400))
        controller.attachTemporaryImage(tall, label: "另一张图片")
        XCTAssertEqual(controller.originalQuestionImage?.size, CGSize(width: 300, height: 400))
        XCTAssertNil(controller.state.source.sourceImagePosition)
        XCTAssertNil(controller.state.originalPoints["F2"])
        XCTAssertNil(LessonExternalProjectionHub.shared.authorizedBackdropRect)
    }

    func testPhotoConfirmationAndRotationNeverRunRecognitionOrReuseStaleMaterial() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: true)
        let controller = LessonSessionController(windowID: "direct-photo", transport: env.transport,
            serviceStore: env.serviceStore, historyStore: env.historyStore)
        defer { controller.endSession() }
        controller.isSoundMuted = true
        let old = try makeSolidPNGData(color: .red, size: CGSize(width: 80, height: 80))
        let original = try makeSolidPNGData(color: .white, size: CGSize(width: 340, height: 230))
        let polluted = LessonSource(kind: .photoAttachment, summary: "旧识别 MNIIPQ", ocrText: "旧识别 MNIIPQ",
                                    anchors: [.init(name: "I", boardPoint: .init(x: 12, y: 12), origin: .ocr)])
        controller.prepare(material: LessonMaterialDraft(source: polluted, compositeImageData: old, inkOnlyImageData: old))
        XCTAssertTrue(controller.isConfirmingMaterial)
        XCTAssertFalse(controller.isRecognizingAnchors)
        XCTAssertEqual(controller.stagingEditedSummary, "")
        XCTAssertNil(controller.stagingDraft?.source.ocrText)
        XCTAssertTrue(controller.stagingDraft?.source.anchors.isEmpty == true)
        controller.attachTemporaryImage(original, label: "不应发送的图片文件名")
        XCTAssertNil(controller.stagingDraft?.inkOnlyImageData)
        XCTAssertTrue(controller.stagingExtraAttachments.isEmpty)
        XCTAssertTrue(controller.stagingEditedSummary.isEmpty)
        controller.rotateStagingImage()
        controller.selectStagingAttachMode(.composite)
        XCTAssertFalse(controller.isRecognizingAnchors)
        controller.stagingEditedSummary = "只看第二小问"
        let handler: MockAppLessonTransport.TurnHandler = { req in
            let isBoard = req.systemPrompt == LessonPhotoBoard.preparationPrompt
            let step = LessonStep(say: isBoard ? "" : "从已知条件开始。", problemText: "求 1+2。", hasFigure: false)
            return [.stepValidated(identity: req.identity, index: 0, step: step),
                    .completed(identity: req.identity, totalSteps: 1)]
        }
        env.transport.enqueueTurn(handler)
        env.transport.enqueueTurn(handler)
        controller.submitTextQuestion("请讲图中的题。")
        let sent = await waitUntil { env.transport.recordedRequests.count >= 2 }
        XCTAssertTrue(sent)
        XCTAssertFalse(controller.isRecognizingAnchors)
        XCTAssertNil(controller.stagingAnchorResult)
        XCTAssertNil(controller.state.source.ocrText)
        XCTAssertTrue(controller.stagingEditableAnchors.isEmpty)
        let requests = env.transport.recordedRequests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?.attachments, requests.last?.attachments)
        for request in requests {
            XCTAssertTrue(request.requiresOriginalPhoto)
            XCTAssertEqual(request.contextPayload.material, "只看第二小问")
            XCTAssertTrue(request.contextPayload.originalPoints.isEmpty)
            XCTAssertEqual(request.attachments.count, 1)
            let attachment = try XCTUnwrap(request.attachments.first)
            XCTAssertNotEqual(attachment.data, old)
            let image = try XCTUnwrap(UIImage(data: attachment.data))
            XCTAssertEqual(image.size.width / image.size.height, 230.0 / 340.0, accuracy: 0.01)
            XCTAssertNil(attachment.boardPosition)
        }
    }

    func testPhotoFirstTurnPreparesBoardBeforeAnswerAndFollowUpReusesIt() async throws {
        let keys = DelayedLessonKeys()
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false, keychain: keys)
        keys.reset()
        let controller = LessonSessionController(windowID: "photo-turn", transport: env.transport,
            serviceStore: env.serviceStore, historyStore: env.historyStore)
        defer { controller.endSession() }
        controller.isSoundMuted = true
        let original = try makeSolidPNGData(color: .white, size: CGSize(width: 400, height: 300))
        controller.prepare(material: LessonMaterialDraft(
            source: LessonSource(kind: .photoAttachment, summary: "拍照题图"), compositeImageData: original),
            skipConfirmation: true)
        let handler: MockAppLessonTransport.StreamHandler = { req, stream in
            let prep = req.systemPrompt == LessonPhotoBoard.preparationPrompt
            let step = prep
                ? LessonStep(say: "绝不能播报的准备内容", line: "准备过程", ops: [
                    .init(op: .line(from: .named("A"), to: .named("B"), color: nil, dashed: false))
                ], anchors: [.init(name: "A", point: .init(x: 100, y: 120)),
                             .init(name: "B", point: .init(x: 280, y: 180))],
                  problemText: "已知 AB = 5，求中点到 A 的距离。")
                : LessonStep(say: "先看线段。", line: "AB = 5", view: .base,
                             ops: [.init(op: .clearAI)], anchors: [.init(name: "A", point: .init(x: 101, y: 240))])
            Task {
                stream.yield(.accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision))
                if prep { try? await Task.sleep(for: .milliseconds(150)) }
                stream.yield(.stepValidated(identity: req.identity, index: 0, step: step))
                stream.yield(.completed(identity: req.identity, totalSteps: 1))
                stream.finish()
            }
        }
        env.transport.enqueueStreamTurn(handler)
        env.transport.enqueueStreamTurn(handler)
        controller.submitTextQuestion("这道题怎么做？")
        let started = await waitUntil { env.transport.recordedRequests.count == 2 }
        XCTAssertTrue(started)
        XCTAssertEqual(keys.readCount, 1)
        for request in env.transport.recordedRequests {
            XCTAssertTrue(request.requiresVision && request.requiresOriginalPhoto)
            XCTAssertEqual(request.attachments.first?.data, original)
            XCTAssertEqual(request.attachments.first?.mimeType, "image/png")
            XCTAssertEqual(request.contextPayload.material, "")
        }
        XCTAssertTrue(controller.state.plan.steps.isEmpty)
        let received = await waitUntil(timeoutSeconds: 5) { !controller.state.plan.steps.isEmpty }
        XCTAssertTrue(received, controller.statusMessage)
        XCTAssertEqual(controller.state.plan.steps.map(\.line), ["AB = 5"])
        XCTAssertEqual(controller.state.plan.steps.first?.view, .keep)
        XCTAssertEqual(controller.state.plan.steps.first?.ops.count, 0)
        XCTAssertEqual(controller.state.originalPoints["A"], LessonPoint(x: 100, y: 120))
        XCTAssertEqual(controller.state.problemText, "已知 AB = 5，求中点到 A 的距离。")
        let base = try XCTUnwrap(controller.currentSnapshot.visibleObjects.first(where: { $0.kind == .line }))
        XCTAssertEqual(base.kind, .line)
        XCTAssertEqual(base.origin, .problem)
        XCTAssertEqual(base.visibleFraction, 1)
        XCTAssertEqual(controller.currentSnapshot.photoLayout, .vectorBoard)
        XCTAssertNil(controller.activeBackdropImage)
        XCTAssertNil(controller.questionTextImage)
        XCTAssertTrue(controller.currentSnapshot.revealedLines.allSatisfy { !$0.visibleText.contains("准备过程") })
        env.transport.enqueueStreamTurn(handler)
        controller.submitTextQuestion("为什么？")
        let sent = await waitUntil { env.transport.recordedRequests.count >= 3 }
        XCTAssertTrue(sent)
        XCTAssertEqual(env.transport.recordedRequests.count, 3)
        XCTAssertEqual(keys.readCount, 2)
        XCTAssertEqual(keys.mainReadCount, 0)
        let followUp = try XCTUnwrap(env.transport.recordedRequests.last)
        XCTAssertNotEqual(followUp.systemPrompt, LessonPhotoBoard.preparationPrompt)
        XCTAssertTrue(followUp.requiresOriginalPhoto)
        XCTAssertEqual(followUp.attachments.first?.data, original)
        XCTAssertTrue(followUp.contextPayload.originalPoints.keys.contains("A"))
        XCTAssertTrue(followUp.contextPayload.objectIds.contains(base.objectID))
        XCTAssertTrue(followUp.contextPayload.lastOps.contains { $0.contains("line (100.0,120.0) (280.0,180.0)") })
    }

    func testDirectPhotoDrawsOnlyNineModelPointsAndHighlightsDBN() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)
        let session = LessonSessionController(windowID: "direct-photo-angle", transport: env.transport,
            serviceStore: env.serviceStore, historyStore: env.historyStore)
        defer { session.endSession() }
        session.isSoundMuted = true
        let original = try makeSolidPNGData(color: .white, size: CGSize(width: 980, height: 700))
        let oldOCR = "MNIIPQ，LDBN，LACE，点 I、L"
        session.prepare(material: LessonMaterialDraft(source:
            LessonSource(kind: .photoAttachment, summary: oldOCR, ocrText: oldOCR),
            compositeImageData: original), skipConfirmation: true)
        // 模拟模型对整图的回包，空白测试图片不能提供任何本机可识别的几何条件。
        let question = """
        如图，已知直线 MN∥PQ，点 B 在 MN 上，点 C 在 PQ 上，点 A、D 在 MN 上方，点 E 在射线 DB 的延长线上且位于 MN 与 PQ 之间，连接 EC。
        若 ∠ABD∶∠DBN = 4∶1，∠ACE∶∠ECP = 4∶1。
        （1）若 ∠BAC = α，用含 α 的式子表示 ∠E。
        （2）当 α = 50° 时，求 ∠E 的度数。
        """
        let points: [String: [Double]] = [
            "M": [45,265], "N": [505,265], "P": [45,395], "Q": [505,395],
            "A": [285.58,163.41], "B": [322.56,265], "C": [151.87,395],
            "D": [458.69,210], "E": [80,363]
        ]
        let ops = [["M","N"],["P","Q"],["A","B"],["A","C"],["D","E"],["E","C"]].map {
            ["line", $0[0], $0[1], "blue"]
        }
        guard case .validated(let base) = LessonStepNormalizer.normalizeStepDictionary([
            "problem_text": question, "has_figure": true, "anchors": points, "ops": ops
        ], isPhotoPreparation: true) else { return XCTFail("无声备图未通过解码") }
        let spoken = LessonStep(say: "先看角 DBN，把这个角记作 x。", line: "设 ∠DBN = x",
                                focus: [.init(target: "∠DBN", cue: "DBN")], hasFigure: true)
        let handler: MockAppLessonTransport.TurnHandler = { request in
            let board = request.systemPrompt == LessonPhotoBoard.preparationPrompt
            return [.accepted(identity: request.identity, baseRevision: request.contextPayload.baseRevision),
                    .stepValidated(identity: request.identity, index: 0, step: board ? base : spoken),
                    .completed(identity: request.identity, totalSteps: 1)]
        }
        env.transport.enqueueTurn(handler)
        env.transport.enqueueTurn(handler)
        session.startTeaching()
        let played = await waitUntil(timeoutSeconds: 6) { session.currentTimelinePlan != nil }
        XCTAssertTrue(played, session.bannerErrorMessage ?? session.statusMessage)
        XCTAssertEqual(env.transport.recordedRequests.count, 2)
        for request in env.transport.recordedRequests {
            XCTAssertEqual(request.attachments.first?.data, original)
            XCTAssertTrue(request.contextPayload.material.isEmpty)
        }
        XCTAssertNil(session.activeBackdropImage)
        XCTAssertNil(session.state.source.ocrText)
        XCTAssertTrue(session.state.renderingErrors.isEmpty)
        XCTAssertEqual(Set(session.state.originalPoints.keys), Set(points.keys))
        XCTAssertEqual(session.currentSnapshot.visibleObjects.filter { $0.kind == .line }.count, 6)
        let step = try XCTUnwrap(session.state.currentStep)
        let plan = try XCTUnwrap(session.currentTimelinePlan)
        let arc = try XCTUnwrap(plan.syncActionSchedules.first {
            $0.action.zone == .zoneVisual && $0.action.target?.contains("DBN") == true && !$0.action.resolvedPoints.isEmpty
        })
        let frame = LessonTimelineEngine.frame(at: arc.endTime - 0.001, plan: plan, step: step, sceneState: session.state)
        let active = try XCTUnwrap(frame.presentationSnapshot.activeSyncVisuals.first { $0.id == arc.action.id })
        XCTAssertGreaterThan(active.progress, 0.9)
        XCTAssertEqual(active.points, arc.action.resolvedPoints)
        try await inspectProjection(frame.presentationSnapshot, title: "direct-photo-angle-DBN")
    }

    func testPhotographedFocalChordRebuildsBeforeSpeakingTracksSegmentsAndRestores() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)
        let session = LessonSessionController(windowID: "focal-chord", transport: env.transport,
            serviceStore: env.serviceStore, historyStore: env.historyStore)
        defer { session.endSession() }
        session.isSoundMuted = true
        let problem = #"如图，已知椭圆 \frac{x^2}{25}+\frac{y^2}{9}=1 的焦点分别为 F₁ 和 F₂，经过左焦点 F₁ 的直线与椭圆相交于 A、B 两点，则 △ABF₂ 的周长为____。"#
        let speech = "把AB分成AF一和BF一，再利用AB经过左焦点。"
        // 第一次只有题干，补图由视觉模型提供显式坐标和图元。解题路试图在首句清板。
        let incomplete = LessonStep(say: "", problemText: problem, hasFigure: true)
        let outline: [[Any]] = [
            ["arrow", [32, 260], [518, 260], "black"], ["arrow", [275, 470], [275, 50], "black"],
            ["ring", "O", 200, 120, "blue"], ["line", "A", "B", "blue"],
            ["line", "A", "F2", "blue"], ["line", "B", "F2", "blue"]
        ]
        guard case .validated(let board) = LessonStepNormalizer.normalizeStepDictionary([
            "say": "题面已准备好", "problem_text": problem, "has_figure": true,
            "anchors": ["O": [275, 260], "A": [115, 188], "B": [115, 332], "F1": [115, 260], "F2": [435, 260]],
            "ops": outline
        ]), case .validated(let answer) = LessonStepNormalizer.normalizeStepDictionary([
            "speech": speech, "line": "AB = AF₁ + BF₁", "anchors": ["F1": [45, 85]],
            "ops": [["clear_ai"]], "view": "base", "stage": "derive"
        ]) else { return XCTFail("真实讲题协议未能解码") }
        let original = try makeSolidPNGData(color: .magenta, size: CGSize(width: 600, height: 400))
        session.prepare(material: LessonMaterialDraft(
            source: LessonSource(kind: .photoAttachment, summary: "拍照题图"), compositeImageData: original),
            skipConfirmation: true)
        let handler: MockAppLessonTransport.TurnHandler = { request in
            let preparing = request.systemPrompt == LessonPhotoBoard.preparationPrompt
            return [
                .accepted(identity: request.identity, baseRevision: request.contextPayload.baseRevision),
                .stepValidated(identity: request.identity, index: 0, step: preparing ? (request.repairMessage == nil ? incomplete : board) : answer),
                .completed(identity: request.identity, totalSteps: 1)
            ]
        }
        env.transport.enqueueTurn(handler)
        env.transport.enqueueTurn(handler)
        env.transport.enqueueTurn(handler)
        session.submitTextQuestion("请讲这道题。")
        if !UIAccessibility.isReduceMotionEnabled {
            let stroke = await waitUntil {
                session.currentSnapshot.visibleObjects.contains { $0.origin == .problem && $0.status == .drawing }
            }
            XCTAssertTrue(stroke, session.statusMessage)
            XCTAssertTrue(session.state.plan.steps.isEmpty)
            XCTAssertNil(session.currentTimelinePlan)
            XCTAssertEqual(session.currentSnapshot.problemText, problem)
            XCTAssertNil(session.currentSnapshot.publicSubtitle)
            XCTAssertNil(LessonExternalProjectionHub.shared.authorizedBackdropPNGData)
        }
        let playing = await waitUntil(timeoutSeconds: 5) { session.currentTimelinePlan != nil }
        XCTAssertTrue(playing, session.statusMessage)
        XCTAssertEqual(env.transport.recordedRequests.count, 3)
        for request in env.transport.recordedRequests {
            XCTAssertTrue(request.requiresOriginalPhoto)
            XCTAssertEqual(request.attachments.first?.data, original)
        }
        let plan = try XCTUnwrap(session.currentTimelinePlan)
        let step = try XCTUnwrap(session.state.currentStep)
        XCTAssertEqual(step.say, speech)
        XCTAssertFalse(step.ops.contains(where: { $0.op.kind == .clearAI }))
        let snapshot = session.currentSnapshot
        XCTAssertEqual(snapshot.photoLayout, .vectorBoard)
        XCTAssertTrue(snapshot.visibleObjects.contains { $0.kind == .ring })
        XCTAssertTrue(snapshot.visibleObjects.allSatisfy { $0.origin == .problem && $0.visibleFraction == 1 })
        XCTAssertTrue(Set(["A", "B", "F1", "F2"]).isSubset(of: Set(snapshot.visibleVertexLabels.map(\.name))))
        XCTAssertNil(session.activeBackdropImage)
        XCTAssertNil(session.questionTextImage)
        let a = try XCTUnwrap(session.state.originalPoints["A"])
        let b = try XCTUnwrap(session.state.originalPoints["B"])
        let f = try XCTUnwrap(session.state.originalPoints["F1"])
        XCTAssertNotEqual(f, .init(x: 45, y: 85))
        XCTAssertEqual(a.distance(to: f) + b.distance(to: f), a.distance(to: b), accuracy: 1e-7)
        let schedule = plan.syncActionSchedules.filter { $0.action.zone == .zoneVisual }
        XCTAssertEqual(schedule.map(\.action.resolvedPoints), [[a,b],[a,f],[b,f],[a,b],[f]])
        guard schedule.count == 5 else { return }
        for (i, cue) in schedule.enumerated() {
            let elapsed = cue.endTime - 0.001
            let frame = LessonTimelineEngine.frame(at: elapsed, plan: plan, step: step,
                sceneState: session.state, showSubtitles: true)
            let visual = try XCTUnwrap(frame.presentationSnapshot.activeSyncVisuals.first { $0.id == cue.action.id })
            XCTAssertTrue(frame.presentationSnapshot.activeHighlights.isEmpty, "指向局部时不能再用整行板书把 AB 全部染色")
            XCTAssertEqual(visual.points, cue.action.resolvedPoints)
            XCTAssertGreaterThan(visual.progress, 0.97)
            XCTAssertGreaterThan(visual.opacity, 0.9)
            XCTAssertTrue(visual.ephemeral)
            if i == 1 || i == 2 || i == 4 {
                try await inspectProjection(frame.presentationSnapshot, title: "focal-chord-\(i)")
            }
        }
        let axis = LessonDiagramCues.synchronize(.init(say: "由方程可知，长半轴a等于五。", line: "a² = 25 ⇒ a = 5"),
                                                  in: session.state)
        let axisPlan = LessonTimelineEngine.planStep(axis)
        let badge = try XCTUnwrap(axisPlan.syncActionSchedules.first { $0.action.op == .badgeTag })
        XCTAssertEqual(badge.action.contentText, "a=5")
        XCTAssertEqual(badge.anchorUTF16Offset, (axis.say as NSString).range(of: "五").location)
        let early = LessonTimelineEngine.frame(at: badge.triggerTime - 0.02, plan: axisPlan, step: axis,
                                               sceneState: session.state)
        XCTAssertFalse(early.presentationSnapshot.activeSyncVisuals.contains { $0.op == .badgeTag })
        let marked = LessonTimelineEngine.frame(at: axisPlan.duration, plan: axisPlan, step: axis,
                                                sceneState: session.state)
        XCTAssertTrue(marked.presentationSnapshot.activeSyncVisuals.contains { $0.op == .badgeTag && !$0.ephemeral })
        try await inspectProjection(marked.presentationSnapshot, title: "focal-chord-length")
        session.finishActiveStepPlaybackForTesting()
        XCTAssertFalse(session.currentSnapshot.activeSyncVisuals.contains(where: \.ephemeral))
        session.endSession()
        let record = try XCTUnwrap(env.historyStore.entries.first)
        session.restoreFromHistory(recordID: record.id)
        XCTAssertEqual(session.currentSnapshot.problemText, problem)
        XCTAssertEqual(session.state.originalPoints["F1"], f)
        XCTAssertNil(session.activeBackdropImage)
        XCTAssertNotNil(session.originalQuestionImage)
        XCTAssertNil(LessonExternalProjectionHub.shared.authorizedBackdropPNGData)
        XCTAssertFalse(session.currentSnapshot.activeSyncVisuals.contains(where: \.ephemeral))
        XCTAssertEqual(env.transport.recordedRequests.count, 3)
    }

    func testReplacingPhotoMidStrokeDropsOldSolutionAndUsesNewTriangleForSpokenAngle() async throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "关闭动画时无中途换题窗口")
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)
        let session = LessonSessionController(windowID: "replace-photo", transport: env.transport,
            serviceStore: env.serviceStore, historyStore: env.historyStore)
        defer { session.endSession() }
        session.isSoundMuted = true
        let photo = try makeSolidPNGData(color: .white, size: CGSize(width: 600, height: 400))
        session.prepare(material: LessonMaterialDraft(source: LessonSource(kind: .photoAttachment, summary: "第一题"),
            compositeImageData: photo), skipConfirmation: true)
        guard case .validated(let first) = LessonStepNormalizer.normalizeStepDictionary([
            "say": "题面已准备好", "problem_text": "求圆 O 的周长。", "anchors": ["O": [270, 244]],
            "ops": [["circle", "O", 152, "blue"]]
        ]), case .validated(let second) = LessonStepNormalizer.normalizeStepDictionary([
            "say": "题面已准备好", "problem_text": "在△ABC中，已知AB垂直BC，求∠ABC。",
            "anchors": ["A": [120, 85], "B": [120, 396], "C": [435, 396]],
            "ops": [["poly", ["A", "B", "C"], "blue"]]
        ]) else { return XCTFail("备图协议未能解码") }
        func enqueue(_ board: LessonStep, _ solution: LessonStep) {
            let handler: MockAppLessonTransport.TurnHandler = { req in
                let step = req.systemPrompt == LessonPhotoBoard.preparationPrompt ? board : solution
                return [
                    .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                    .stepValidated(identity: req.identity, index: 0, step: step),
                    .completed(identity: req.identity, totalSteps: 1)
                ]
            }
            env.transport.enqueueTurn(handler)
            env.transport.enqueueTurn(handler)
        }
        enqueue(first, LessonStep(say: "上一题的解答。", line: "2πr"))
        session.submitTextQuestion("讲圆的周长。")
        let drawing = await waitUntil { session.currentSnapshot.visibleObjects.contains { $0.status == .drawing } }
        XCTAssertTrue(drawing)
        let old = session.state.identity.lessonID
        let newPhoto = try makeSolidPNGData(color: .yellow, size: CGSize(width: 560, height: 320))
        session.attachTemporaryImage(newPhoto, label: "第二题")
        XCTAssertNotEqual(old, session.state.identity.lessonID)
        XCTAssertTrue(session.currentSnapshot.visibleObjects.isEmpty)
        let answer = LessonStep(say: "先看三角形ABC。两边互相垂直，所以角ABC等于九十度。", line: "∠ABC = 90°")
        enqueue(second, answer)
        session.submitTextQuestion("再讲这个角。")
        let played = await waitUntil(timeoutSeconds: 5) { session.currentTimelinePlan != nil }
        XCTAssertTrue(played, session.statusMessage)
        let plan = try XCTUnwrap(session.currentTimelinePlan)
        let step = try XCTUnwrap(session.state.currentStep)
        XCTAssertEqual(step.say, answer.say)
        XCTAssertEqual(env.transport.recordedRequests.count, 4)
        XCTAssertNil(session.state.originalPoints["O"])
        XCTAssertFalse(session.currentSnapshot.visibleObjects.contains { $0.kind == .circle })
        let box = try XCTUnwrap(plan.syncActionSchedules.first { $0.action.op == .badgeTag })
        XCTAssertEqual(box.action.contentText, "90°")
        let contours = plan.syncActionSchedules.filter { $0.action.op == .highlighterStroke }
        XCTAssertEqual(contours.first?.action.resolvedPoints.count, 4)
        let arc = try XCTUnwrap(contours.last)
        let vertex = try XCTUnwrap(session.state.originalPoints["B"])
        for point in arc.action.resolvedPoints { XCTAssertEqual(point.distance(to: vertex), 26, accuracy: 1e-6) }
        for (name, time) in [("triangle", contours.first!.endTime), ("angle", arc.endTime), ("badge", box.endTime)] {
            let frame = LessonTimelineEngine.frame(at: time, plan: plan, step: step, sceneState: session.state)
            try await inspectProjection(frame.presentationSnapshot, title: "focal-chord-\(name)")
        }
    }

    private func inspectProjection(_ snapshot: LessonPresentationSnapshot, title: String) async throws {
        let board = LessonProjectedPhotoBoard(
            snapshot: snapshot, backdrop: nil, imageRect: nil, questionTextImage: nil
        ).frame(width: 1376, height: 824)
        // ScrollView 由 UIKit 实现，直接用 ImageRenderer 会得到空白右栏。
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: board.ignoresSafeArea())
        let size = CGSize(width: 1376, height: 824)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(90))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let origin = CGPoint(x: (size.width - host.view.bounds.width) / 2,
                                 y: (size.height - host.view.bounds.height) / 2)
            host.view.drawHierarchy(in: CGRect(origin: origin, size: host.view.bounds.size), afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
        let stem = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(x: 712, y: 12, width: 628, height: 100)))
        XCTAssertTrue(imageHasNonUniformForegroundPixels(UIImage(cgImage: stem)))
    }

    func testPhotoCropKeepsMathOriginalAndRebasesAnchorsAfterRestore() throws {
        let data = try makeSolidPNGData(color: .white, size: CGSize(width: 1200, height: 900))
        let photo = try XCTUnwrap(UIImage(data: data))
        var source = LessonSource(kind: .photoAttachment)
        source.photoLayout = .extractedFigure
        source.photoFigureUV = .init(x: 0.70, y: 0.3, width: 0.25, height: 0.30)
        source.photoProblemUV = .init(x: 0.05, y: 0.3, width: 0.6, height: 0.25)
        let board = LessonPhotoPresentation(original: photo, source: source)
        XCTAssertEqual(board.layout, .extractedFigure)
        XCTAssertEqual(board.figure?.size, CGSize(width: 300, height: 270))
        XCTAssertEqual(board.statement?.size, CGSize(width: 720, height: 225))
        XCTAssertEqual(photo.size, CGSize(width: 1200, height: 900))
        let center = try XCTUnwrap(board.localPoint(LessonPoint(x: 0.825, y: 0.45)))
        XCTAssertEqual(center.x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(center.y, 0.5, accuracy: 1e-6)
        XCTAssertNil(board.localPoint(.init(x: 0.35, y: 0.4)))
        source.photoLayout = .textOnly
        source.photoFigureUV = nil
        let restored = LessonPhotoPresentation(original: photo, source: source)
        XCTAssertNil(restored.figure)
        XCTAssertNotNil(restored.statement)
        XCTAssertNil(restored.localPoint(.init(x: 0.5, y: 0.5)))
    }

    func testDiagramPhotoAndEdgeMarksStayVisibleOnTabletAndProjection() throws {
        let source = LessonRect(x: 24, y: 85.75, width: 502, height: 376.5)
        let edge = LessonObject(
            objectID: "ring", kind: .ring,
            geometry: LessonObjectGeometry(points: [LessonPoint(x: 558, y: 543)], rx: 23, ry: 19),
            style: LessonObjectStyle(colorHex: "#E53522"), visibleFraction: 1, status: .completed
        )
        let point = LessonPoint(x: 24 + 0.90 * 502, y: 85.75 + 0.46 * 376.5)
        let visual = LessonActiveSyncVisual(
            id: "focus", beatID: 1, stepIndex: 0, op: .tempCircle, zone: .zoneVisual,
            points: [point], targetText: "sourceUV:[0.9,0.46]"
        )
        var snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 1, visibleObjects: [edge], activeSyncVisuals: [visual]
        )
        var opening = snapshot
        opening.visibleObjects = []
        opening.sourceImageAsReference = true
        opening.photoLayout = .extractedFigure
        for size in [CGSize(width: 688, height: 824), CGSize(width: 480, height: 1040), CGSize(width: 810, height: 335)] {
            var prepared = edge
            prepared.origin = .problem
            opening.visibleObjects = [prepared]
            let initial = LessonDiagramLayout(size: size, snapshot: opening, imageRect: source)
            XCTAssertFalse(initial.separate, "尚未开始独立作图时，原题标注不应让左图提前缩小")
            for separate in [false, true] {
                snapshot.sourceImageAsReference = separate
                let layout = LessonDiagramLayout(size: size, snapshot: snapshot, imageRect: source)
                let image = try XCTUnwrap(layout.imageFrame)
                let canvas = CGRect(origin: .zero, size: size)
                XCTAssertTrue(canvas.contains(image))
                XCTAssertEqual(image.width / image.height, 4.0 / 3.0, accuracy: 0.001)
                XCTAssertEqual(!image.intersects(layout.drawingFrame), separate)
                let focus = CGPoint(x: image.minX + image.width * 0.90, y: image.minY + image.height * 0.46)
                let photoScale = layout.sourceBoardFrame.width / 550
                XCTAssertEqual(focus.x, layout.sourceBoardFrame.minX + point.x * photoScale, accuracy: 0.001)
                XCTAssertEqual(focus.y, layout.sourceBoardFrame.minY + point.y * photoScale, accuracy: 0.001)
                let uv = try XCTUnwrap(layout.sourceUV(at: focus))
                XCTAssertEqual(uv.x, 0.90, accuracy: 0.001)
                XCTAssertEqual(uv.y, 0.46, accuracy: 0.001)
                if separate { XCTAssertNil(layout.boardPoint(at: focus)) }
                let scale = layout.boardFrame.width / 550
                let ellipse = CGRect(
                    x: layout.boardFrame.minX + 535 * scale, y: layout.boardFrame.minY + 524 * scale,
                    width: 46 * scale, height: 38 * scale
                )
                XCTAssertTrue(layout.drawingFrame.contains(ellipse))
                XCTAssertTrue(canvas.contains(ellipse))
                let tap = try XCTUnwrap(layout.boardPoint(at: CGPoint(x: ellipse.midX, y: ellipse.midY)))
                XCTAssertEqual(tap.x, 558, accuracy: 0.001)
                XCTAssertEqual(tap.y, 543, accuracy: 0.001)
                let original = LessonDiagramLayout(size: size, snapshot: snapshot, imageRect: source, sourceOnly: true)
                XCTAssertFalse(original.separate)
            }
        }
        let photo = try XCTUnwrap(UIImage(data: makeSolidPNGData(color: .white, size: CGSize(width: 400, height: 300))))
        let surface = LessonProjectedDiagram(snapshot: snapshot, backdrop: photo, imageRect: source)
            .frame(width: 688, height: 824)
        let rendered = try XCTUnwrap(ImageRenderer(content: surface).uiImage)
        let bitmap = try XCTUnwrap(rendered.cgImage)
        let layout = LessonDiagramLayout(size: rendered.size, snapshot: snapshot, imageRect: source)
        let drawing = try XCTUnwrap(bitmap.cropping(to: layout.drawingFrame))
        XCTAssertTrue(imageHasNonUniformForegroundPixels(UIImage(cgImage: drawing)), "投屏独立绘图区必须有完整可见的 AI 标记")
    }

    func testPhotoQuestionColumnKeepsCroppedStemAboveTheWorkingArea() throws {
        let snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 1, photoLayout: .extractedFigure,
            problemText: String(repeating: "裁片可靠时不重复展示 OCR 题干。", count: 30)
        )
        func pixel(_ bitmap: CGImage, fractionY: CGFloat) throws -> [UInt8] {
            let rect = CGRect(x: bitmap.width / 2, y: Int(CGFloat(bitmap.height) * fractionY), width: 1, height: 1)
            let sample = try XCTUnwrap(bitmap.cropping(to: rect))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return rgba
        }
        for height in [100, 750] {
            let image = try XCTUnwrap(UIImage(data: makeSolidPNGData(color: .red, size: CGSize(width: 500, height: height))))
            let column = LessonPhotoQuestionColumn(snapshot: snapshot, questionTextImage: image, onExternalDisplay: true) {
                Color.blue
            }.frame(width: 500, height: 600)
            let bitmap = try XCTUnwrap(ImageRenderer(content: column).cgImage)
            let stem = try pixel(bitmap, fractionY: 0.10)
            let work = try pixel(bitmap, fractionY: height == 100 ? 0.25 : 0.50)
            XCTAssertGreaterThan(stem[0], 220)
            XCTAssertLessThan(stem[2], 40)
            XCTAssertGreaterThan(work[2], 220)
            XCTAssertLessThan(work[0], 40)
        }
    }

    func testExistingResultStepsBuildsPlayableStepsWithZeroNetworkRequests() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: true)
        let step1 = AISolutionStep(title: "找相等腰", latex: "AB = AC", explanation: "题干已经给出两腰相等。")
        let step2 = AISolutionStep(title: "取中点", latex: "BD = DC", explanation: "D 是底边 BC 的中点。")
        let step3 = AISolutionStep(title: "得垂直", latex: "AD \\perp BC", explanation: "由等腰三角形三线合一得出垂直。")

        let source = LessonSource(kind: .pinnedCard, summary: "等腰三角形详解卡")
        let draft = LessonMaterialDraft(
            source: source,
            compositeImageData: try makeSolidPNGData(color: .white, size: CGSize(width: 120, height: 120)),
            preferredMode: .composite,
            existingResultSteps: [step1, step2, step3],
            existingSummary: "已有详解卡步骤"
        )

        let controller = LessonSessionController(
            windowID: "win-existing-steps",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true

        controller.prepare(material: draft, skipConfirmation: false)

        let prepared = await waitUntil {
            controller.currentTimelinePlan != nil && controller.state.plan.steps.count == 3
        }
        XCTAssertTrue(prepared, "已有解答卡步骤应直接形成可播时间轴")
        XCTAssertTrue(env.transport.recordedRequests.isEmpty, "传入 existingResultSteps 时必须 0 次网络请求")
        XCTAssertFalse(controller.isConfirmingMaterial)
        XCTAssertEqual(controller.state.plan.steps.count, 3)
        XCTAssertEqual(controller.state.plan.steps[0].parentSolutionStepID, step1.id.uuidString)
        XCTAssertEqual(controller.state.plan.steps[1].parentSolutionStepID, step2.id.uuidString)
        XCTAssertEqual(controller.state.plan.steps[2].parentSolutionStepID, step3.id.uuidString)

        controller.endSession()
    }

    func testStreamingHalfStroke42PercentInterruptBranchAndMainlineNoRedrawOrLeak() async throws {
        let env = try makeIsolatedEnvironment(
            confirmMaterialBeforeSend: false,
            autoContinueAfterBranch: false
        )

        let pA = LessonPoint(x: 275, y: 80)
        let pB = LessonPoint(x: 95, y: 380)
        let pC = LessonPoint(x: 455, y: 380)
        let pD = LessonPoint(x: 275, y: 380)
        let source = LessonSource(
            kind: .paperRegion,
            summary: "已知 AB = AC，D 是 BC 中点，求证 AD 垂直 BC",
            anchors: [
                InkBridgeKit.LessonAnchorCandidate(name: "A", boardPoint: pA, origin: .problem),
                InkBridgeKit.LessonAnchorCandidate(name: "B", boardPoint: pB, origin: .problem),
                InkBridgeKit.LessonAnchorCandidate(name: "C", boardPoint: pC, origin: .problem),
                InkBridgeKit.LessonAnchorCandidate(name: "D", boardPoint: pD, origin: .problem)
            ]
        )

        let secretFinalLine = "最终未公开答案：∠ADB = 90°"
        let secretFinalSay = "由此立得最终未公开答案角 A D B 等于九十度。"

        // 主线轮：第 0 步连 AD，第 1 步是未公开最终答案与直角符号
        env.transport.enqueueTurn { req in
            let step0 = LessonStep(
                say: "现在连接 A D 构造两个三角形。",
                line: "连接 AD",
                cue: "连接",
                ops: [
                    LessonStepOperation(
                        objectID: "aux_AD",
                        op: .line(from: .named("A"), to: .named("D"), color: LessonColor(token: .orange), dashed: false)
                    )
                ],
                focus: [LessonFocusSpec(target: "AD")]
            )
            let step1 = LessonStep(
                say: secretFinalSay,
                line: secretFinalLine,
                cue: "九十度",
                ops: [
                    LessonStepOperation(
                        objectID: "right_ADB",
                        op: .rightAngle(p: .named("B"), vertex: .named("D"), q: .named("A"), color: LessonColor(token: .green), size: nil)
                    )
                ]
            )
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .stepValidated(identity: req.identity, index: 0, step: step0),
                .stepValidated(identity: req.identity, index: 1, step: step1),
                .completed(identity: req.identity, totalSteps: 2)
            ]
        }

        // 分支轮：解释为什么连 AD，并使用 complete 续画原对象 aux_AD，绝不画第二条线
        env.transport.enqueueTurn { req in
            let branchStep = LessonStep(
                say: "因为需要一条公共边来证全等，接着把 A D 连完。",
                line: "补完公共边 AD",
                cue: "接着",
                ops: [
                    LessonStepOperation(objectID: "aux_AD", op: .complete(id: "aux_AD"))
                ]
            )
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .stepValidated(identity: req.identity, index: 0, step: branchStep),
                .completed(identity: req.identity, totalSteps: 1)
            ]
        }

        let windowID = "win-half-stroke-42"
        let controller = LessonSessionController(
            windowID: windowID,
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true
        controller.prepare(material: LessonMaterialDraft(source: source), skipConfirmation: true)

        // 1) 发起主线流式请求并等待第 0 步准备完成
        controller.submitTextQuestion("请一步步讲这道题")
        let mainlineReady = await waitUntil {
            controller.state.plan.steps.count == 2
                && controller.state.currentStep != nil
                && controller.currentTimelinePlan?.stepID == controller.state.currentStep?.stepID
        }
        XCTAssertTrue(mainlineReady, "主线流式两步应校验入队并准备第 0 步时间轴")

        // 2) 精准推进到 aux_AD 刚画到 42% 的媒体时刻
        let plan0 = try XCTUnwrap(controller.currentTimelinePlan)
        let stroke0 = try XCTUnwrap(plan0.strokes.first)
        let t42 = stroke0.startTime + 0.42 * (stroke0.endTime - stroke0.startTime)
        let frameAt42 = try XCTUnwrap(controller.advanceActiveStepMediaTimeForTesting(t42))
        XCTAssertEqual(frameAt42.opProgresses.first ?? 0, 0.42, accuracy: 0.02)

        // 确认播放中途绝不泄露第 1 步未公开答案与直角符号
        let midExternal = try XCTUnwrap(LessonExternalProjectionHub.shared.activeSnapshot)
        XCTAssertFalse(midExternal.revealedLines.contains(where: { $0.visibleText.contains("最终未公开答案") || $0.visibleText == secretFinalLine }))
        XCTAssertNil(midExternal.visibleObjects.first(where: { $0.objectID == "right_ADB" }))

        // 3) 42% 半笔打断：先本机冻结并剥离笔尖，记录 partialInk
        controller.interrupt(reason: "学生语音插话")
        let frozenPartial = try XCTUnwrap(controller.state.partialInks["aux_AD"])
        XCTAssertEqual(frozenPartial.progress, 0.42, accuracy: 0.02)
        XCTAssertEqual(controller.state.objects["aux_AD"]?.status, .pausedPartial)
        XCTAssertTrue(controller.currentSnapshot.penTips.isEmpty, "冻结帧不得保留瞬时笔尖")
        XCTAssertFalse(
            controller.currentSnapshot.revealedLines.contains(where: { $0.visibleText.contains("最终未公开答案") }),
            "打断冻结画面不得泄露后续未公开步骤"
        )

        // 4) 发起分支追问：上下文携带 42% 半笔状态且不含未公开步骤
        controller.submitTextQuestion("为什么要连 AD？")
        let branchReady = await waitUntil {
            env.transport.recordedRequests.count == 2
                && controller.state.branchStack.count == 1
                && controller.state.currentStep != nil
                && controller.currentTimelinePlan?.stepID == controller.state.currentStep?.stepID
        }
        XCTAssertTrue(branchReady, "分支追问应压栈主线并准备好分支播放")

        let branchReq = env.transport.recordedRequests[1]
        let sentPartial = try XCTUnwrap(branchReq.contextPayload.partialInk.first(where: { $0.objectID == "aux_AD" }))
        XCTAssertEqual(sentPartial.progress, 0.42, accuracy: 0.02)
        XCTAssertFalse(branchReq.contextPayload.shown.contains(where: { $0.line.contains("最终未公开答案") }))

        // 分支完成 complete aux_AD：原对象续画至 100%，全图仍仅有一条 aux_AD
        controller.finishActiveStepPlaybackForTesting()
        XCTAssertEqual(controller.state.objects["aux_AD"]?.status, .completed)
        XCTAssertEqual(controller.state.objects["aux_AD"]?.visibleFraction ?? 0, 1.0, accuracy: 1e-6)
        XCTAssertNil(controller.state.partialInks["aux_AD"])
        XCTAssertEqual(controller.state.objectOrder.filter { $0 == "aux_AD" }.count, 1)

        // 5) 回主线：已补完的 aux_AD 跳过重画，且游标推进至第 1 步暂停态但仍不提前泄露第 1 步答案
        controller.returnToMainline()
        XCTAssertTrue(controller.state.branchStack.isEmpty)
        XCTAssertEqual(controller.state.phase, .paused)
        XCTAssertEqual(controller.state.currentStepIndex, 1, "第 0 步动作已在分支补完，回主线不应重画第 0 步")
        XCTAssertEqual(controller.state.currentStepProgress, 0, accuracy: 1e-6)
        XCTAssertEqual(controller.state.objectOrder.filter { $0 == "aux_AD" }.count, 1, "回主线绝不生成重复 AD")
        XCTAssertEqual(controller.state.objects["aux_AD"]?.visibleFraction ?? 0, 1.0, accuracy: 1e-6)

        // 严格验证主控快照与外屏快照均不泄露第 1 步未公开答案和直角记号
        XCTAssertFalse(controller.currentSnapshot.revealedLines.contains(where: { $0.visibleText.contains("最终未公开答案") }))
        XCTAssertNil(controller.currentSnapshot.visibleObjects.first(where: { $0.objectID == "right_ADB" }))
        let externalAfterReturn = try XCTUnwrap(LessonExternalProjectionHub.shared.activeSnapshot)
        XCTAssertFalse(externalAfterReturn.revealedLines.contains(where: { $0.visibleText.contains("最终未公开答案") }))
        XCTAssertNil(externalAfterReturn.visibleObjects.first(where: { $0.objectID == "right_ADB" }))

        controller.endSession()
    }

    func testUncompletedBranchPreserves42PercentHalfStrokeOnReturnToMainline() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false, autoContinueAfterBranch: false)
        let source = LessonSource(
            kind: .blank,
            anchors: [
                InkBridgeKit.LessonAnchorCandidate(name: "A", boardPoint: LessonPoint(x: 100, y: 120), origin: .problem),
                InkBridgeKit.LessonAnchorCandidate(name: "B", boardPoint: LessonPoint(x: 340, y: 120), origin: .problem)
            ]
        )

        // 主线画 aux_AB
        env.transport.enqueueTurn { req in
            let step0 = LessonStep(
                say: "现在连接 A B。",
                line: "连接 AB",
                cue: "连接",
                ops: [
                    LessonStepOperation(
                        objectID: "aux_AB",
                        op: .line(from: .named("A"), to: .named("B"), color: LessonColor(token: .orange), dashed: false)
                    )
                ]
            )
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .stepValidated(identity: req.identity, index: 0, step: step0),
                .completed(identity: req.identity, totalSteps: 1)
            ]
        }
        // 分支仅口头解释，不补完 aux_AB
        env.transport.enqueueTurn { req in
            let branchStep = LessonStep(say: "线段 AB 是底边。", line: "AB 为底边")
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .stepValidated(identity: req.identity, index: 0, step: branchStep),
                .completed(identity: req.identity, totalSteps: 1)
            ]
        }

        let controller = LessonSessionController(
            windowID: "win-uncompleted-branch",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true
        controller.prepare(material: LessonMaterialDraft(source: source), skipConfirmation: true)
        controller.submitTextQuestion("连接 AB")

        let ready = await waitUntil { controller.currentTimelinePlan != nil }
        XCTAssertTrue(ready)
        let stroke = try XCTUnwrap(controller.currentTimelinePlan?.strokes.first)
        let t42 = stroke.startTime + 0.42 * (stroke.endTime - stroke.startTime)
        _ = controller.advanceActiveStepMediaTimeForTesting(t42)
        controller.interrupt(reason: "学生语音插话")

        controller.submitTextQuestion("AB 是什么边？")
        let branchDone = await waitUntil {
            env.transport.recordedRequests.count == 2
                && controller.state.branchStack.count == 1
                && controller.state.currentStep != nil
                && controller.currentTimelinePlan?.stepID == controller.state.currentStep?.stepID
        }
        XCTAssertTrue(branchDone)
        controller.finishActiveStepPlaybackForTesting()

        controller.returnToMainline()
        XCTAssertTrue(controller.state.branchStack.isEmpty)
        XCTAssertEqual(controller.state.currentStepIndex, 0)
        XCTAssertEqual(controller.state.plan.steps.first?.line, "连接 AB")
        XCTAssertEqual(controller.state.objects["aux_AB"]?.visibleFraction ?? 0, 0.42, accuracy: 0.02, "分支未补完时回主线应保留 42% 进度不退回 0")
        XCTAssertEqual(controller.state.objectOrder.filter { $0 == "aux_AB" }.count, 1)

        controller.endSession()
    }

    // MARK: - 2. LessonHistoryStore：隔离目录原子保存 / 重读 / 默认暂停且不开麦不联网 / 单条删除清理

    func testHistoryStoreAtomicPersistenceReloadPausedRestoreAndSingleDelete() throws {
        let env = try makeIsolatedEnvironment()
        let historyRoot = env.tempDir.appendingPathComponent("IsolatedHistoryCheck", isDirectory: true)
        let store1 = LessonHistoryStore(baseDirectory: historyRoot)

        let recordID = UUID()
        let lessonID = UUID()
        let source = LessonSource(kind: .paperSelection, documentID: "doc-geo-1", summary: "全等三角形专题")
        let step0 = LessonStep(say: "先标记 AB 等于 AC。", line: "AB = AC", syncActions: [
            .init(id: "completed-line", op: .drawSegment, target: "[100,100]->[300,200]", ephemeral: false),
            .init(id: "temporary-ring", op: .tempCircle, target: "[100,100]", ephemeral: true)
        ])
        let step1 = LessonStep(say: "再连接 AD。", line: "连接 AD")
        let plan = LessonPlan(planRevision: 1, steps: [step0, step1])
        let drawnObj = LessonObject(
            objectID: "aux_line_1",
            origin: .aiTemporary,
            kind: .line,
            geometry: LessonObjectGeometry(points: [LessonPoint(x: 100, y: 100), LessonPoint(x: 300, y: 200)]),
            visibleFraction: 1.0,
            status: .completed
        )
        let checkpoint = LessonCheckpoint(
            lessonID: lessonID,
            source: source,
            planRevision: 1,
            sceneRevision: 3,
            mainCursor: 0,
            branchStack: [],
            opProgresses: [1.0],
            objects: [drawnObj],
            visiblePoints: ["A": LessonPoint(x: 100, y: 100), "B": LessonPoint(x: 300, y: 200)],
            shownHistory: [LessonShownEntry(stepID: step0.stepID, say: step0.say, line: step0.line, percent: 100)],
            partialInks: [],
            receipts: [:]
        )

        let v1 = LessonHistoryRecord(
            id: recordID,
            title: "全等三角形第 1 版",
            summary: "第一版摘要",
            checkpoint: checkpoint,
            plan: plan,
            teachingStyle: .hintsOnly,
            geometrySpec: makeIsoscelesGeometrySpec(),
            staticSVGBackup: "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>",
            questionHistory: ["怎么证全等？"]
        )
        store1.saveRecord(v1)

        let primaryRecordFile = historyRoot
            .appendingPathComponent("records", isDirectory: true)
            .appendingPathComponent("\(recordID.uuidString.lowercased()).json")
        let backupRecordFile = primaryRecordFile.appendingPathExtension("bak")
        let indexFile = historyRoot.appendingPathComponent("index.json")
        let indexBackupFile = indexFile.appendingPathExtension("bak")

        XCTAssertTrue(FileManager.default.fileExists(atPath: primaryRecordFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexFile.path))

        // 第二次覆盖写入，应生成 .bak 双版本备份保障异常中断可回退
        var v2 = v1
        v2.title = "全等三角形第 2 版"
        v2.updatedAt = Date().addingTimeInterval(2)
        store1.saveRecord(v2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupRecordFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexBackupFile.path))

        // 重新构造独立 Store 读取磁盘，校验原子重读一致性
        let store2 = LessonHistoryStore(baseDirectory: historyRoot)
        XCTAssertEqual(store2.entries.count, 1)
        XCTAssertEqual(store2.entries.first?.id, recordID)
        XCTAssertEqual(store2.entries.first?.title, "全等三角形第 2 版")
        XCTAssertEqual(store2.entries.first?.hasDynamicGeometry, true)
        XCTAssertEqual(store2.records(forDocumentID: "doc-geo-1", courseID: nil).count, 1)

        let loaded = try XCTUnwrap(store2.loadRecord(id: recordID))
        XCTAssertEqual(loaded.title, "全等三角形第 2 版")
        XCTAssertEqual(loaded.teachingStyle, .hintsOnly)
        XCTAssertEqual(loaded.checkpoint.objects.count, 1)
        XCTAssertEqual(loaded.plan.steps.count, 2)

        // 恢复至控制器：默认暂停、绝不自动开麦、绝不发起任何网络请求
        let controller = LessonSessionController(
            windowID: "win-history-restore",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: store2
        )
        controller.isSoundMuted = true
        controller.restoreFromHistory(recordID: recordID)

        XCTAssertEqual(controller.currentSnapshot.activeSyncVisuals.map(\.id), ["completed-line"])
        XCTAssertEqual(controller.currentSnapshot.activeSyncVisuals.first?.points, [
            LessonPoint(x: 100, y: 100), LessonPoint(x: 300, y: 200)
        ])
        XCTAssertEqual(controller.state.phase, .paused)
        XCTAssertEqual(controller.uiStatus, .paused)
        XCTAssertFalse(controller.isListening, "恢复历史记录时绝不自动开麦")
        XCTAssertTrue(env.transport.recordedRequests.isEmpty, "恢复历史记录时绝不自动联网")
        XCTAssertEqual(controller.state.objects["aux_line_1"]?.status, .completed)
        XCTAssertEqual(controller.state.shownHistory.count, 1)
        XCTAssertNotNil(controller.geometryCoordinator)

        // 单条删除：彻底清理主文件与 .bak 文件，同时更新索引
        store2.deleteRecord(id: recordID)
        XCTAssertTrue(store2.entries.isEmpty)
        XCTAssertNil(store2.loadRecord(id: recordID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryRecordFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupRecordFile.path))

        let store3 = LessonHistoryStore(baseDirectory: historyRoot)
        XCTAssertTrue(store3.entries.isEmpty)

        controller.endSession()
    }

    // MARK: - 3. LessonExternalProjectionHub：外屏隐私隔离与 clear(windowID:)

    func testExternalProjectionHubIsolatesUnpublishedAndClearsStrictlyByWindowID() throws {
        let hub = LessonExternalProjectionHub.shared
        hub.clearAll()

        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)
        let winA = "win-proj-A"
        let winB = "win-proj-B"

        let controller = LessonSessionController(
            windowID: winA,
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true
        controller.draftQuestionText = "教师私密草稿：等下提醒学生注意全等"

        let step0 = LessonStep(say: "第一步先看已知边。", line: "已知 AB = AC")
        let secretStep1 = LessonStep(say: "未公开第二步保密答案。", line: "保密答案：∠C = 60°")
        let pubObj = LessonObject(
            objectID: "obj_pub",
            origin: .aiTemporary,
            kind: .line,
            geometry: LessonObjectGeometry(points: [LessonPoint(x: 50, y: 50), LessonPoint(x: 200, y: 50)]),
            visibleFraction: 1.0,
            status: .completed
        )

        let publicSnapshot = LessonPresentationSnapshot(
            lessonID: controller.state.identity.lessonID,
            sceneRevision: 2,
            title: "等腰三角形讲解",
            visibleObjects: [pubObj],
            visibleVertexLabels: [],
            penTips: [],
            activeHighlights: [],
            revealedLines: [
                LessonRevealedBoardLine(
                    stepID: step0.stepID,
                    stepIndex: 0,
                    fullTextLength: step0.line.utf16.count,
                    visibleText: step0.line,
                    revealFraction: 1.0
                )
            ],
            publicSubtitle: "第一步先看已知边。"
        )
        let backdropPNG = try makeSolidPNGData(color: .white, size: CGSize(width: 80, height: 80))
        let backdropRect = LessonRect(x: 20, y: 20, width: 510, height: 500)

        hub.update(windowID: winA, snapshot: publicSnapshot, showSubtitles: true)
        hub.updateBackdrop(windowID: winA, pngData: backdropPNG, boardRect: backdropRect)
        let stem = try XCTUnwrap(UIImage(data: backdropPNG))
        hub.updateQuestionTextImage(windowID: winA, image: stem)
        hub.updateQuestionTextImage(windowID: winB, image: nil)
        XCTAssertTrue(hub.questionTextImage === stem)

        // 验证外屏快照仅含公开数据，绝不含教师私密草稿或未公开步骤
        let encoded = String(data: try JSONEncoder().encode(try XCTUnwrap(hub.activeSnapshot)), encoding: .utf8) ?? ""
        XCTAssertTrue(encoded.contains("已知 AB = AC"))
        XCTAssertFalse(encoded.contains("教师私密草稿"))
        XCTAssertFalse(encoded.contains(secretStep1.line))
        XCTAssertFalse(encoded.contains(secretStep1.say))
        XCTAssertEqual(hub.activeWindowID, winA)
        XCTAssertNotNil(hub.authorizedBackdropPNGData)
        XCTAssertEqual(hub.authorizedBackdropRect, backdropRect)

        // 其他窗口调用 clear 不会误伤当前正在投屏的 winA
        hub.clear(windowID: winB)
        XCTAssertNotNil(hub.activeSnapshot)
        XCTAssertEqual(hub.activeWindowID, winA)

        // 归属窗口 clear(windowID:) 必须彻底清空快照、窗口标识与授权底图
        hub.clear(windowID: winA)
        XCTAssertNil(hub.activeSnapshot)
        XCTAssertNil(hub.activeWindowID)
        XCTAssertNil(hub.authorizedBackdropPNGData)
        XCTAssertNil(hub.authorizedBackdropRect)
        XCTAssertNil(hub.questionTextImage)
    }

    // MARK: - 4. LessonGeometryBridgeCoordinator：消息归属/序号拦截、零网络复位与非白兜底图

    func testGeometryBridgeCoordinatorMessageValidationResetAndNonBlankFallbackImage() throws {
        let spec = makeIsoscelesGeometrySpec()
        let coordinator = try XCTUnwrap(LessonGeometryBridgeCoordinator(cardID: "card-geo-01", spec: spec))
        let validInstance = coordinator.instanceID

        func encodeMessage(_ msg: GeometryBridgeMessage) throws -> Data {
            try JSONEncoder().encode(msg)
        }

        // 1) 有效消息（匹配 cardID / instanceID / sceneID 且 seq 单调递增）应放行
        let validMsg = GeometryBridgeMessage(
            cardID: "card-geo-01",
            instanceID: validInstance,
            sceneID: spec.sceneID,
            baseRevision: coordinator.confirmedState.revision,
            type: .frameReady,
            seq: 1,
            payload: GeometryBridgePayload(revision: 0)
        )
        let accepted = LessonGeometryBridgeCoordinator.parseAndValidateBridgeMessage(
            body: try encodeMessage(validMsg),
            expectedCardID: "card-geo-01",
            expectedInstanceID: validInstance,
            expectedSceneID: spec.sceneID,
            currentRevision: 0,
            lastAcceptedSeq: 0
        )
        XCTAssertNotNil(accepted)
        XCTAssertEqual(accepted?.seq, 1)

        // 2) 过期 instanceID 必须拦截
        var staleInstanceMsg = validMsg
        staleInstanceMsg.instanceID = UUID().uuidString
        staleInstanceMsg.seq = 2
        XCTAssertNil(
            LessonGeometryBridgeCoordinator.parseAndValidateBridgeMessage(
                body: try encodeMessage(staleInstanceMsg),
                expectedCardID: "card-geo-01",
                expectedInstanceID: validInstance,
                expectedSceneID: spec.sceneID,
                currentRevision: 0,
                lastAcceptedSeq: 1
            ),
            "不同 instanceID 的迟到消息必须拦截"
        )

        // 3) 过期或重复 seq 必须拦截
        var staleSeqMsg = validMsg
        staleSeqMsg.seq = 1
        XCTAssertNil(
            LessonGeometryBridgeCoordinator.parseAndValidateBridgeMessage(
                body: try encodeMessage(staleSeqMsg),
                expectedCardID: "card-geo-01",
                expectedInstanceID: validInstance,
                expectedSceneID: spec.sceneID,
                currentRevision: 0,
                lastAcceptedSeq: 1
            ),
            "seq <= lastAcceptedSeq 的乱序/重放消息必须拦截"
        )

        // 4) 过期 baseRevision 的 frameReady / geometryStateChanged 必须拦截
        var staleRevMsg = validMsg
        staleRevMsg.seq = 5
        staleRevMsg.baseRevision = 1
        XCTAssertNil(
            LessonGeometryBridgeCoordinator.parseAndValidateBridgeMessage(
                body: try encodeMessage(staleRevMsg),
                expectedCardID: "card-geo-01",
                expectedInstanceID: validInstance,
                expectedSceneID: spec.sceneID,
                currentRevision: 3,
                lastAcceptedSeq: 4
            ),
            "baseRevision < currentRevision 的过期渲染确认必须拦截"
        )

        // 5) 非法非有限数值必须拦截
        let nanDict: [String: Any] = [
            "schemaVersion": 1,
            "cardID": "card-geo-01",
            "instanceID": validInstance,
            "sceneID": spec.sceneID,
            "baseRevision": 0,
            "type": "layoutChanged",
            "seq": 6,
            "payload": ["width": -10.0]
        ]
        XCTAssertNil(
            LessonGeometryBridgeCoordinator.parseAndValidateBridgeMessage(
                body: nanDict,
                expectedCardID: "card-geo-01",
                expectedInstanceID: validInstance,
                expectedSceneID: spec.sceneID,
                currentRevision: 0,
                lastAcceptedSeq: 5
            )
        )

        // 6) 修改驱动参数偏离原题，再执行 resetToOriginal()：纯本地零网络精准复位并递增修订号
        var divergedState = coordinator.confirmedState
        divergedState.drivers["h"] = 4.6
        divergedState.revision = 1
        coordinator.mountOrRestore(state: divergedState, isMount: false)
        XCTAssertEqual(coordinator.confirmedState.drivers["h"] ?? 0, 4.6, accuracy: 1e-6)
        XCTAssertTrue(coordinator.isExplorationDiverged)

        let revBeforeReset = coordinator.confirmedState.revision
        coordinator.resetToOriginal()
        XCTAssertEqual(coordinator.confirmedState.drivers["h"] ?? 0, 3.0, accuracy: 1e-6)
        XCTAssertFalse(coordinator.isExplorationDiverged)
        XCTAssertEqual(coordinator.confirmedState.revision, revBeforeReset + 1)

        // 7) renderStaticFallbackImage 必须输出非空且包含真实几何墨迹像素（非白图）
        let lightImage = coordinator.renderStaticFallbackImage(size: CGSize(width: 440, height: 320), theme: .light)
        XCTAssertGreaterThanOrEqual(lightImage.size.width, 440)
        XCTAssertGreaterThanOrEqual(lightImage.size.height, 320)
        let lightPNG = try XCTUnwrap(lightImage.pngData())
        XCTAssertGreaterThan(lightPNG.count, 500)
        XCTAssertTrue(imageHasNonUniformForegroundPixels(lightImage), "亮色离线兜底几何图不得为空白纯色图")

        let darkImage = coordinator.renderStaticFallbackImage(size: CGSize(width: 440, height: 320), theme: .dark)
        XCTAssertTrue(imageHasNonUniformForegroundPixels(darkImage), "暗色离线兜底几何图不得为空白纯色图")
    }

    private func imageHasNonUniformForegroundPixels(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return false }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        let bgR = Int(rgba[0])
        let bgG = Int(rgba[1])
        let bgB = Int(rgba[2])
        var distinctPixels = 0
        for idx in stride(from: 0, to: rgba.count, by: 16) {
            let diff = abs(Int(rgba[idx]) - bgR) + abs(Int(rgba[idx + 1]) - bgG) + abs(Int(rgba[idx + 2]) - bgB)
            if diff > 36 {
                distinctPixels += 1
                if distinctPixels >= 40 {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - 5. LessonAnchorRecognizer：Vision Y 轴翻转、EXIF 方向映射与磁吸校验

    func testAnchorRecognizerVisionUVFlipOrientationMappingAndSnap() {
        // 1) Vision 左下原点 -> sourceUV 左上原点翻转
        let uv1 = LessonAnchorRecognizer.visionBoundingBoxToSourceUV(CGRect(x: 0.15, y: 0.20, width: 0.30, height: 0.25))
        XCTAssertEqual(uv1.origin.x, 0.15, accuracy: 1e-6)
        XCTAssertEqual(uv1.origin.y, 0.55, accuracy: 1e-6)
        XCTAssertEqual(uv1.size.width, 0.30, accuracy: 1e-6)
        XCTAssertEqual(uv1.size.height, 0.25, accuracy: 1e-6)

        // Vision 贴顶 -> sourceUV y == 0
        let topUV = LessonAnchorRecognizer.visionBoundingBoxToSourceUV(CGRect(x: 0.10, y: 0.80, width: 0.20, height: 0.20))
        XCTAssertEqual(topUV.origin.y, 0.0, accuracy: 1e-6)

        // Vision 贴底 -> sourceUV y == 1 - height
        let bottomUV = LessonAnchorRecognizer.visionBoundingBoxToSourceUV(CGRect(x: 0.40, y: 0.0, width: 0.20, height: 0.15))
        XCTAssertEqual(bottomUV.origin.y, 0.85, accuracy: 1e-6)

        // 越界输入钳制到 0...1
        let clampedUV = LessonAnchorRecognizer.visionBoundingBoxToSourceUV(CGRect(x: -0.25, y: 0.95, width: 0.50, height: 0.30))
        XCTAssertGreaterThanOrEqual(clampedUV.minX, 0)
        XCTAssertGreaterThanOrEqual(clampedUV.minY, 0)
        XCTAssertLessThanOrEqual(clampedUV.maxX, 1)
        XCTAssertLessThanOrEqual(clampedUV.maxY, 1)

        // 2) 全量 8 种 UIImage.Orientation -> CGImagePropertyOrientation 映射
        let orientationPairs: [(UIImage.Orientation, CGImagePropertyOrientation)] = [
            (.up, .up),
            (.down, .down),
            (.left, .left),
            (.right, .right),
            (.upMirrored, .upMirrored),
            (.downMirrored, .downMirrored),
            (.leftMirrored, .leftMirrored),
            (.rightMirrored, .rightMirrored)
        ]
        for (uiOri, expectedCG) in orientationPairs {
            XCTAssertEqual(LessonAnchorRecognizer.cgImageOrientation(for: uiOri), expectedCG)
        }

        // 3) 唯一清晰顶点磁吸成功，歧义近双顶点拒绝乱吸
        let geom = LessonDetectedPhotoGeometry(
            imagePixelSize: CGSize(width: 550, height: 550),
            candidateVerticesUV: [
                CGPoint(x: 0.20, y: 0.30),
                CGPoint(x: 0.70, y: 0.70),
                CGPoint(x: 0.705, y: 0.702)
            ]
        )
        let snapped = LessonAnchorRecognizer.snap(pointUV: CGPoint(x: 0.206, y: 0.296), in: geom)
        XCTAssertEqual(snapped?.x ?? -1, 0.20, accuracy: 1e-6)
        XCTAssertEqual(snapped?.y ?? -1, 0.30, accuracy: 1e-6)

        let ambiguous = LessonAnchorRecognizer.snap(pointUV: CGPoint(x: 0.702, y: 0.701), in: geom)
        XCTAssertNil(ambiguous, "相邻歧义双交点不得错误吸附")
    }

    // MARK: - 6. LessonAudioPlaybackEngine：extractWordMarks 换算/单调性与 allowPaidCloudTTS 边界

    func testBoardSpacedRatiosHaveTheSameStackedHeightAsCompactFractions() {
        func height(_ text: String) -> CGFloat {
            let line = LessonMathRichLineView(text: text, baseInkColor: .red, fontSize: 19)
            return UIHostingController(rootView: line).sizeThatFits(in: CGSize(width: 820, height: 200)).height
        }
        let ordinary = height("AC + BD")
        let stacked = height("AC/BD")
        XCTAssertGreaterThan(ordinary, 0)
        XCTAssertGreaterThan(stacked, ordinary * 1.35)
        XCTAssertEqual(height("AC / BD"), stacked, accuracy: 1)
        XCTAssertEqual(height("② AC / BD = OA / OB = OC / OD"), stacked, accuracy: 1)
    }

    func testBoardClockAdvancesWhenPlaybackIsBusyOrActivationFails() async throws {
        enum ActivationFailure: Error { case unavailable }
        let owner = AudioSessionOwner { use in
            if use == .playback { throw ActivationFailure.unavailable }
        }
        let recorder = LessonAudioPlaybackEngine(audioSessionOwner: owner)
        let recording = try await owner.claimRecording(for: recorder)
        XCTAssertTrue(recording)
        let engine = LessonAudioPlaybackEngine(audioSessionOwner: owner)
        defer {
            engine.stop()
            owner.releaseRecording(by: recorder)
        }
        let clip = LessonAudioClip(
            cacheKey: LessonAudioCacheKey(spokenText: "画三角形", voiceIdentifier: "test", language: "zh-CN",
                                        playbackRate: 1, sessionID: UUID(), epoch: 0),
            originalText: "画三角形", spokenText: "画三角形", pcm16Data: Data(),
            sampleRate: 24_000, frameCount: 0, nativeBytesPerFrame: 2, duration: 2,
            wordMarks: [], timingQuality: .estimated, voiceDisplayTitle: "本地测试"
        )
        do {
            try await engine.play(clip: clip)
            XCTFail("未启用板书时钟的声音试听应向调用方报告占用")
        } catch LessonAudioPlaybackEngine.PlaybackError.audioSessionBusy {}

        var fallbackCount = 0
        var silentTicks: [Double] = []
        engine.onSilentBoardFallback = { fallbackCount += 1 }
        engine.onMediaTimeTick = { _, time, _, quality in
            if quality == .silent { silentTicks.append(time) }
        }
        try await engine.play(clip: clip)
        XCTAssertEqual(silentTicks.first, 0)
        XCTAssertFalse(engine.isAudiblyPlaying)
        XCTAssertTrue(owner.isRecording(recorder))
        engine.pause()
        XCTAssertGreaterThan(engine.currentMediaTime, 0)

        owner.releaseRecording(by: recorder)
        try await engine.play(clip: clip, startAt: 0.75)
        XCTAssertEqual(silentTicks.last, 0.75)
        XCTAssertEqual(fallbackCount, 2)
        XCTAssertTrue(engine.isSoundEnabled)
        XCTAssertFalse(owner.isPlaying(engine))
        engine.pause()
        XCTAssertGreaterThan(engine.currentMediaTime, 0.75)
    }

    func testAudioPlaybackEngineExtractWordMarksMonotonicityAndPaidCloudTTSBoundary() async throws {
        // 构造 2.0s 单声道 24kHz Int16 PCM（48,000 帧 = 96,000 字节），含真实语音振幅与词末静音段
        let sampleRate = 24_000.0
        let totalFrames = 48_000
        var pcmSamples = [Int16](repeating: 0, count: totalFrames)
        // 词 1 活跃区间：[0.0s, 0.35s)，随后静音至 0.50s
        for i in 0..<8_400 { pcmSamples[i] = 6000 }
        // 词 2 活跃区间：[0.50s, 0.85s)，随后静音至 1.10s
        for i in 12_000..<20_400 { pcmSamples[i] = 6000 }
        // 词 3 活跃区间：[1.10s, 1.50s)，随后静音至 2.00s
        for i in 26_400..<36_000 { pcmSamples[i] = 6000 }

        let pcmData = pcmSamples.withUnsafeBytes { Data($0) }
        let spokenText = "现在，连接 A B。"

        // 原始回调为 Float32（nativeBytesPerFrame = 4），刻意不同于 Int16 的 2 字节宽度！
        let nativeBytesPerFrame = 4
        let rawMarkers: [LessonAudioPlaybackEngine.RawWordMarker] = [
            // 故意乱序输入
            .init(utf16Start: 6, utf16End: 9, byteSampleOffset: 26_400 * nativeBytesPerFrame), // "A B" -> 1.100s
            .init(utf16Start: 0, utf16End: 3, byteSampleOffset: 0),                             // "现在，" -> 裁尾逗号 -> 0.000s
            // 非法对齐（不可被 nativeBytesPerFrame=4 整除）-> 必须忽略
            .init(utf16Start: 3, utf16End: 5, byteSampleOffset: 12_000 * nativeBytesPerFrame + 2),
            // 合法 "连接" -> 12,000 帧 -> 0.500s（若错用 2 字节换算会错成 1.000s！）
            .init(utf16Start: 3, utf16End: 5, byteSampleOffset: 12_000 * nativeBytesPerFrame),
            // 重叠区间重复标记 -> 必须忽略
            .init(utf16Start: 4, utf16End: 6, byteSampleOffset: 18_000 * nativeBytesPerFrame),
            // 越界偏移 -> 必须忽略
            .init(utf16Start: 6, utf16End: 9, byteSampleOffset: (totalFrames + 100) * nativeBytesPerFrame)
        ]

        let marks = LessonAudioPlaybackEngine.extractWordMarks(
            for: spokenText,
            rawMarkers: rawMarkers,
            nativeBytesPerFrame: nativeBytesPerFrame,
            sampleRate: sampleRate,
            pcm16Data: pcmData
        )

        XCTAssertEqual(marks.count, 3)
        // 验证精确按 nativeBytesPerFrame=4 换算
        XCTAssertEqual(marks[0].time, 0.000, accuracy: 1e-6)
        XCTAssertEqual(marks[1].time, 0.500, accuracy: 1e-6)
        XCTAssertEqual(marks[2].time, 1.100, accuracy: 1e-6)

        // 验证逗号边缘裁剪："现在，" -> "现在" (UTF-16 0..<2)
        let nsSpoken = spokenText as NSString
        XCTAssertEqual(nsSpoken.substring(with: NSRange(location: marks[0].utf16Start, length: marks[0].utf16End - marks[0].utf16Start)), "现在")
        XCTAssertEqual(nsSpoken.substring(with: NSRange(location: marks[1].utf16Start, length: marks[1].utf16End - marks[1].utf16Start)), "连接")
        XCTAssertEqual(nsSpoken.substring(with: NSRange(location: marks[2].utf16Start, length: marks[2].utf16End - marks[2].utf16Start)), "A B")

        // 验证严格单调递增与静音终点裁剪（until 位于实际发声尾而非下一词起音）
        for i in 1..<marks.count {
            XCTAssertGreaterThan(marks[i].time, marks[i - 1].time)
            XCTAssertGreaterThanOrEqual(marks[i].utf16Start, marks[i - 1].utf16End)
        }
        let until1 = try XCTUnwrap(marks[1].until)
        XCTAssertGreaterThanOrEqual(until1, 0.84)
        XCTAssertLessThan(until1, 0.92, "词末静音扫描应将有效发声终点裁剪到静音前")

        // 2) allowPaidCloudTTS == false 边界校验
        let engine = LessonAudioPlaybackEngine()
        XCTAssertFalse(engine.allowPaidCloudTTS, "默认必须关闭付费云 TTS")
        engine.setSoundEnabled(false)
        let silentClip = await engine.prepareClip(
            originalText: "连接 AB",
            sessionID: UUID(),
            epoch: 0
        )
        XCTAssertFalse(silentClip.usedPaidCloudTTS)
        XCTAssertEqual(silentClip.timingQuality, .silent)

        // 验证控制器严格继承隔离 store 的 allowPaidCloudTTS == false 到引擎与请求端点配置
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false, allowPaidCloudTTS: false)
        env.transport.enqueueTurn { req in
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .completed(identity: req.identity, totalSteps: 0)
            ]
        }
        let controller = LessonSessionController(
            windowID: "win-cloud-tts-boundary",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true
        XCTAssertFalse(controller.audioEngineForTesting.allowPaidCloudTTS)
        controller.submitTextQuestion("测试付费语音边界")
        let reqSent = await waitUntil { env.transport.recordedRequests.count == 1 }
        XCTAssertTrue(reqSent)
        XCTAssertFalse(try XCTUnwrap(env.transport.recordedRequests.first).endpoint.allowPaidCloudTTS)
        controller.endSession()
    }

    // MARK: - 7. 多步 6 步连续自动播放推进（含晚到流式步无缝续播、.auto -> .jsonlStream 与 toastMessage）

    func testSixStepContinuousAutoAdvanceIncludingLateStreamingStepAndToast() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)

        final class ContinuationHolder: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: AsyncThrowingStream<LessonTransportEvent, Error>.Continuation?
            private var reqIdentity: LessonSessionIdentity?
            func store(cont: AsyncThrowingStream<LessonTransportEvent, Error>.Continuation, identity: LessonSessionIdentity) {
                lock.withLock {
                    self.cont = cont
                    self.reqIdentity = identity
                }
            }
            func yieldStep(index: Int, step: LessonStep) {
                let pair = lock.withLock { (cont, reqIdentity) }
                if let c = pair.0, let id = pair.1 {
                    c.yield(.stepValidated(identity: id, index: index, step: step))
                }
            }
            func finish(total: Int) {
                let pair = lock.withLock { (cont, reqIdentity) }
                if let c = pair.0, let id = pair.1 {
                    c.yield(.completed(identity: id, totalSteps: total))
                    c.finish()
                }
            }
        }

        let holder = ContinuationHolder()
        let steps: [LessonStep] = [
            LessonStep(
                say: "第一步画等腰三角形 A B C。",
                line: "△ABC",
                cue: "画",
                ops: [
                    LessonStepOperation(op: .poly(points: [.named("A"), .named("B"), .named("C")], color: LessonColor(token: .blue), dashed: false)),
                    LessonStepOperation(op: .define(name: "D", expr: .mid(.named("B"), .named("C"))))
                ],
                anchors: [
                    .init(name: "A", point: LessonPoint(x: 275, y: 86)),
                    .init(name: "B", point: LessonPoint(x: 95, y: 386)),
                    .init(name: "C", point: LessonPoint(x: 455, y: 386))
                ]
            ),
            LessonStep(
                say: "第二步标出中点 D。",
                line: "BD = DC",
                cue: "标出",
                ops: [LessonStepOperation(op: .point(name: "D", at: .named("D"), color: LessonColor(token: .red), dx: nil, dy: nil))]
            ),
            LessonStep(
                say: "第三步连接 A D。",
                line: "连接 AD",
                cue: "连接",
                ops: [LessonStepOperation(objectID: "aux_AD", op: .line(from: .named("A"), to: .named("D"), color: LessonColor(token: .orange), dashed: false))]
            ),
            LessonStep(say: "第四步两边与公共边分别相等。", line: "△ABD ≌ △ACD"),
            LessonStep(
                say: "第五步两角相等且互补为九十度。",
                line: "∠ADB = 90°",
                cue: "九十度",
                ops: [LessonStepOperation(op: .rightAngle(p: .named("B"), vertex: .named("D"), q: .named("A"), color: LessonColor(token: .green), size: nil))]
            ),
            LessonStep(say: "第六步结论 A D 垂直于 B C。", line: "AD ⟂ BC")
        ]

        env.transport.enqueueStreamTurn { req, cont in
            holder.store(cont: cont, identity: req.identity)
            cont.yield(.accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision))
            // 先流式送达前 3 步（0, 1, 2），保持连接开启模拟后 3 步稍晚到达
            for i in 0..<3 {
                cont.yield(.stepValidated(identity: req.identity, index: i, step: steps[i]))
            }
        }

        let controller = LessonSessionController(
            windowID: "win-six-step-auto",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true
        controller.startBlankSession()
        controller.submitTextQuestion("一步步画图证明等腰三角形三线合一")

        // 校验默认协议为 .jsonlStream
        let sentFirst = await waitUntil { env.transport.recordedRequests.count == 1 }
        XCTAssertTrue(sentFirst)
        XCTAssertEqual(env.transport.recordedRequests.first?.endpoint.resolvedOutputProtocol, .jsonlStream)

        // 连续自动播完第 0、1、2 步（第 1、2 步引用了第 0 步定义的 A,B,C,D，绝不出现 missingPoint 截停）
        for idx in 0..<3 {
            let stepReady = await waitUntil {
                controller.state.currentStepIndex == idx
                    && controller.currentTimelinePlan?.stepID == steps[idx].stepID
            }
            XCTAssertTrue(stepReady, "第 \(idx) 步应自动就绪并准备播放")
            controller.finishActiveStepPlaybackForTesting()
        }

        // 第 2 步播完时后 3 步尚未到达 -> 状态提示「正在生成下一步…」
        XCTAssertEqual(controller.state.phase, .waiting)
        XCTAssertEqual(controller.statusMessage, "正在生成下一步…")

        // 晚到的第 3、4、5 步在流中送达 -> 必须立刻自动续播第 3 -> 4 -> 5 步
        for i in 3..<6 {
            holder.yieldStep(index: i, step: steps[i])
        }
        holder.finish(total: 6)

        for idx in 3..<6 {
            let stepReady = await waitUntil {
                controller.state.currentStepIndex == idx
                    && controller.currentTimelinePlan?.stepID == steps[idx].stepID
            }
            XCTAssertTrue(stepReady, "晚到的第 \(idx) 步应无缝自动续播")
            controller.finishActiveStepPlaybackForTesting()
        }

        XCTAssertEqual(controller.state.shownHistory.count, 6, "6 步应全部完整递进播完")
        XCTAssertEqual(controller.state.objects["aux_AD"]?.status, .completed)

        // 验证轻量悬浮提示可正常展示（含内联操作按钮）与手动关闭
        var toastTriggered = false
        controller.showToast("音频路由已切换，已自动继续", actionTitle: "知道了", action: { toastTriggered = true }, autoHideAfter: 5.0)
        XCTAssertEqual(controller.toastMessage, "音频路由已切换，已自动继续")
        XCTAssertEqual(controller.toastActionTitle, "知道了")
        controller.onToastAction?()
        XCTAssertTrue(toastTriggered)
        controller.dismissToast()
        XCTAssertNil(controller.toastMessage)
        XCTAssertNil(controller.toastActionTitle)

        controller.endSession()
    }

    func testSyncBeatControllerLiveCharacterRangeCalibrationAndFourZoneState() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)
        env.serviceStore.updateTeachingBinding { binding in
            binding.defaultGradeLevel = .elementary
            binding.canvasTheme = .blackboardDark
        }

        let beat1 = LessonStep(
            say: "先看小明有60元，再看小红少20元。",
            line: "小明60元，小红少20元",
            beatID: 1,
            stage: .readProblem,
            syncMode: .ephemeralFocus,
            speechAnchors: [
                LessonSpeechAnchorMark(anchorID: "a1", utf16Offset: 2),
                LessonSpeechAnchorMark(anchorID: "a2", utf16Offset: 11)
            ],
            syncActions: [
                LessonSyncBeatAction(
                    id: "sb_1_0",
                    anchor: "a1",
                    op: .laserSweep,
                    zone: .zoneProblem,
                    target: "row_1(x:0->60%)",
                    colorRole: .focus,
                    ephemeral: true,
                    durationMs: 600,
                    resolvedPoints: [LessonPoint(x: 58, y: 148), LessonPoint(x: 318, y: 148)]
                ),
                LessonSyncBeatAction(
                    id: "sb_1_1",
                    anchor: "a2",
                    op: .drawSegment,
                    zone: .zoneVisual,
                    target: "row_1(x:0->60%)",
                    contentText: "小明 60元",
                    colorRole: .default,
                    ephemeral: false,
                    durationMs: 500,
                    resolvedPoints: [LessonPoint(x: 58, y: 148), LessonPoint(x: 318, y: 148)]
                )
            ],
            pauseAfterMs: 600,
            problemText: "小明有60元，小红比小明少20元，两人一共多少元？",
            gradeLevel: .elementary,
            formulaDockText: "总数 = 小明 + 小红"
        )

        env.transport.enqueueTurn { req in
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .stepValidated(identity: req.identity, index: 0, step: beat1),
                .completed(identity: req.identity, totalSteps: 1)
            ]
        }

        let controller = LessonSessionController(
            windowID: "win-sync-beat-live",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true
        XCTAssertEqual(controller.gradeLevel, .elementary)
        XCTAssertEqual(controller.canvasTheme, .blackboardDark)

        controller.startBlankSession()
        controller.submitTextQuestion("小明有60元，小红比小明少20元，一共多少元？")

        let ready = await waitUntil {
            controller.state.currentStep?.stepID == beat1.stepID
                && controller.currentTimelinePlan?.stepID == beat1.stepID
        }
        XCTAssertTrue(ready)
        XCTAssertEqual(controller.problemZoneText, "小明有60元，小红比小明少20元，两人一共多少元？")
        XCTAssertEqual(controller.formulaDockItems, ["总数 = 小明 + 小红"])
        XCTAssertTrue(controller.canPauseOrResume)

        // 模拟实时字符级回调（t_mark = 0.30s 抵达 #a1），校验 Audio-Lead (+150ms -> 0.45s)
        controller.deliverSpokenCharacterRangeForTesting(utf16Location: 0, length: 4, mediaTime: 0.30)
        let recalibrated = try XCTUnwrap(controller.currentTimelinePlan)
        XCTAssertEqual(recalibrated.syncActionSchedules[0].triggerTime, 0.45, accuracy: 0.01)
        XCTAssertTrue(recalibrated.syncActionSchedules[0].isLockedByLiveSpeech)

        // 播完第 1 拍后持久态线段保留，瞬态激光自动跳过
        controller.finishActiveStepPlaybackForTesting()
        XCTAssertEqual(controller.state.persistentSyncVisuals.count, 1)
        XCTAssertEqual(controller.state.persistentSyncVisuals.first?.id, "sb_1_1")
        XCTAssertFalse(controller.state.persistentSyncVisuals.contains(where: \.ephemeral))

        controller.endSession()
    }

    // MARK: - 8. #73 实时流式字符草稿生命周期、thinkingEffort 透传、clear_ai 留档与多轮右栏编号严格对齐

    func testStreamingSpeechDeltaLiveDraftLifecycleAndThinkingEffortPropagation() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)
        env.serviceStore.updateTeachingBinding { binding in
            binding.thinkingEffort = .low
        }

        final class StreamBox: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: AsyncThrowingStream<LessonTransportEvent, Error>.Continuation?
            private var identity: LessonSessionIdentity?
            func set(_ c: AsyncThrowingStream<LessonTransportEvent, Error>.Continuation, _ id: LessonSessionIdentity) {
                lock.withLock { cont = c; identity = id }
            }
            func emit(_ builder: (LessonSessionIdentity) -> LessonTransportEvent) {
                let pair = lock.withLock { (cont, identity) }
                if let c = pair.0, let id = pair.1 { c.yield(builder(id)) }
            }
            func finish() {
                let c = lock.withLock { cont }
                c?.finish()
            }
        }

        let box = StreamBox()
        env.transport.enqueueStreamTurn { req, cont in
            box.set(cont, req.identity)
            cont.yield(.accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision))
            cont.yield(.streamingSpeechDelta(identity: req.identity, index: 0, partialSay: "我们先画一条辅助线"))
        }

        let controller = LessonSessionController(
            windowID: "win-live-draft",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true
        controller.startBlankSession()
        controller.submitTextQuestion("怎么证明全等？")

        let sawLiveDraft = await waitUntil {
            controller.isStreamingNextBeat && controller.liveStreamingDraftText == "我们先画一条辅助线"
        }
        XCTAssertTrue(sawLiveDraft, "首拍 JSON 闭合前应实时流出字符级草稿")
        XCTAssertEqual(env.transport.recordedRequests.first?.endpoint.thinkingEffort, .low, "讲题绑定的思考深度必须透传至端点请求")

        // 流式增量续字
        box.emit { .streamingSpeechDelta(identity: $0, index: 0, partialSay: "我们先画一条辅助线连接中点。") }
        let updatedDraft = await waitUntil { controller.liveStreamingDraftText == "我们先画一条辅助线连接中点。" }
        XCTAssertTrue(updatedDraft)

        // 正式步骤闭合落盘并结束流 -> liveStreamingDraftText 与 isStreamingNextBeat 清零
        let formalStep = LessonStep(say: "我们先画一条辅助线连接中点。", line: "连接中点")
        box.emit { .stepValidated(identity: $0, index: 0, step: formalStep) }
        box.emit { .completed(identity: $0, totalSteps: 1) }
        box.finish()

        let finished = await waitUntil {
            !controller.isStreamingNextBeat
                && controller.liveStreamingDraftText.isEmpty
                && controller.state.plan.steps.count == 1
        }
        XCTAssertTrue(finished)

        controller.endSession()
    }

    func testCanvasClearAIArchiveLassoOverlayAndMultiTurnRightColumnAlignment() async throws {
        let env = try makeIsolatedEnvironment(confirmMaterialBeforeSend: false)

        // 第 1 轮：2 步，画一条 AI 临时线段 ai_seg_1
        env.transport.enqueueTurn { req in
            let s0 = LessonStep(
                say: "第一轮先画线段 A B。",
                line: "轮1-步骤1",
                ops: [
                    LessonStepOperation(objectID: "ai_seg_1", op: .line(from: .named("A"), to: .named("B"), color: LessonColor(token: .blue), dashed: false))
                ],
                anchors: [
                    .init(name: "A", point: LessonPoint(x: 100, y: 200)),
                    .init(name: "B", point: LessonPoint(x: 240, y: 200))
                ]
            )
            let s1 = LessonStep(say: "第一轮第二步总结。", line: "轮1-步骤2")
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .stepValidated(identity: req.identity, index: 0, step: s0),
                .stepValidated(identity: req.identity, index: 1, step: s1),
                .completed(identity: req.identity, totalSteps: 2)
            ]
        }

        // 第 2 轮：先套索平移 ai_seg_1，再 clear_ai 清空 AI 临时层（绝不删用户手写）
        env.transport.enqueueTurn { req in
            let s0 = LessonStep(
                say: "把线段向右平移展示对称性。",
                line: "轮2-平移",
                ops: [
                    LessonStepOperation(op: .lassoGroup(groupID: "g1", targetIDs: ["ai_seg_1"], rect: nil)),
                    LessonStepOperation(op: .translate(groupID: "g1", targetIDs: [], dx: 80, dy: 0))
                ]
            )
            let s1 = LessonStep(
                say: "清空临时演示层，保留用户原笔迹。",
                line: "轮2-清板",
                ops: [
                    LessonStepOperation(op: .clearAI)
                ]
            )
            return [
                .accepted(identity: req.identity, baseRevision: req.contextPayload.baseRevision),
                .stepValidated(identity: req.identity, index: 0, step: s0),
                .stepValidated(identity: req.identity, index: 1, step: s1),
                .completed(identity: req.identity, totalSteps: 2)
            ]
        }

        let controller = LessonSessionController(
            windowID: "win-canvas-tools-app",
            transport: env.transport,
            serviceStore: env.serviceStore,
            historyStore: env.historyStore
        )
        controller.isSoundMuted = true
        controller.showingOriginalSourceOnly = true
        controller.startBlankSession()
        XCTAssertFalse(controller.showingOriginalSourceOnly, "空白答疑没有原题切换键，不能沿用上一次隐藏演示图的状态")

        // 注入一条用户手写只读对象
        let userObj = LessonObject(
            objectID: "user_handwriting_1",
            origin: .user,
            kind: .line,
            geometry: LessonObjectGeometry(points: [LessonPoint(x: 30, y: 30), LessonPoint(x: 80, y: 30)]),
            visibleFraction: 1.0,
            status: .retained
        )
        _ = LessonReducer.reduce(state: &controller.state, event: .addUserObject(userObj))

        // 跑完第 1 轮两步
        controller.showingOriginalSourceOnly = true
        controller.submitTextQuestion("第一轮讲题")
        XCTAssertFalse(controller.showingOriginalSourceOnly)
        for idx in 0..<2 {
            let ready = await waitUntil {
                controller.state.currentStepIndex == idx
                    && controller.state.plan.steps.indices.contains(idx)
                    && controller.currentTimelinePlan?.stepID == controller.state.plan.steps[idx].stepID
            }
            XCTAssertTrue(ready)
            if idx == 0 {
                let stroke = try XCTUnwrap(controller.currentTimelinePlan?.strokes.first)
                let mediaTime = (stroke.startTime + stroke.endTime) / 2
                let frame = try XCTUnwrap(controller.advanceActiveStepMediaTimeForTesting(mediaTime))
                let segment = try XCTUnwrap(frame.presentationSnapshot.visibleObjects.first { $0.objectID == "ai_seg_1" })
                XCTAssertEqual(segment, controller.state.objects[segment.objectID])
                XCTAssertEqual(segment.visibleFraction, 0.5, accuracy: 0.01)
            }
            controller.finishActiveStepPlaybackForTesting()
        }
        XCTAssertEqual(controller.currentSnapshot.revealedLines.count, 2)

        // 第 1 轮已 100% 播完（phase == .waiting），此时直接提出新问题应作为新顶层轮次，自动归档上一板而不误压分支栈
        controller.submitTextQuestion("第二轮套索平移并清板")

        let t2Step0Ready = await waitUntil {
            controller.state.plan.steps.first?.line == "轮2-平移"
                && controller.currentTimelinePlan?.stepID == controller.state.plan.steps.first?.stepID
        }
        XCTAssertTrue(t2Step0Ready)
        XCTAssertFalse(controller.previousBoardStates.isEmpty, "切入新顶层轮次应自动归档上一板至 previousBoardStates")

        // 精准推进到 translate 动作中点，核验 activeLassoOverlay 非空
        let plan0 = try XCTUnwrap(controller.currentTimelinePlan)
        XCTAssertEqual(plan0.strokes.count, 2)
        let translateStroke = plan0.strokes[1]
        let tMidTranslate = translateStroke.startTime + 0.5 * (translateStroke.endTime - translateStroke.startTime)
        let midFrame = try XCTUnwrap(controller.advanceActiveStepMediaTimeForTesting(tMidTranslate))
        XCTAssertNotNil(midFrame.presentationSnapshot.activeLassoOverlay, "平移动画进行中应输出套索虚线框反馈")
        controller.finishActiveStepPlaybackForTesting()

        // 播放第 2 步 clear_ai
        let t2Step1Ready = await waitUntil {
            controller.state.currentStepIndex == 1
                && controller.state.plan.steps.indices.contains(1)
                && controller.state.plan.steps[1].line == "轮2-清板"
                && controller.currentTimelinePlan?.stepID == controller.state.plan.steps[1].stepID
        }
        XCTAssertTrue(t2Step1Ready)
        controller.finishActiveStepPlaybackForTesting()

        XCTAssertTrue(controller.state.objects.values.filter { $0.origin == .aiTemporary }.isEmpty, "clear_ai 后 AI 临时图元应全部清空")
        XCTAssertEqual(controller.state.objects["user_handwriting_1"]?.origin, .user, "clear_ai 绝不得删除用户手写")
        XCTAssertEqual(controller.currentSnapshot.revealedLines.count, 2, "右栏行应严格对齐第 2 轮 2 步，绝不累加第 1 轮历史行")
        XCTAssertEqual(controller.currentSnapshot.revealedLines.map(\.visibleText), ["轮2-平移", "轮2-清板"])

        controller.endSession()
    }
}
