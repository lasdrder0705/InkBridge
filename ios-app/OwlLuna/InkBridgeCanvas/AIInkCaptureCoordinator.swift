import CoreGraphics
import Foundation
import InkBridgeKit
import Observation
import PencilKit
import SwiftUI
import UIKit
import WebKit

#if canImport(UIKit)
typealias PlatformInkColor = UIColor
#else
typealias PlatformInkColor = CGColor
#endif

// MARK: - 跨窗口共享 AI 配置同步通知

extension Notification.Name {
    /// 全局 AI 模型配置目录变更时发出，各窗口独立 `AIInkCaptureCoordinator` 同步配置而不干扰各自截图与重试态。
    static let inkBridgeAIConfigurationDidChange = Notification.Name("InkBridgeAIConfigurationDidChangeNotification")
    /// 全局「AI 助手开关」变更时发出，同步多窗口开关状态。
    static let inkBridgeAIEnabledDidChange = Notification.Name("InkBridgeAIEnabledDidChangeNotification")
}

// MARK: - AI 捕捉手势类别与会话结果模型

/// AI 开关开启后自动识别出的手写交互意图。
enum AICaptureGestureKind: String, Hashable, Sendable {
    /// 闭合画圈圈选已有题目或图形（基于 `LoopRecognizer.outline(_:)`）。
    case circleToSolve
    /// 连续手写公式、方程或函数表达式。
    case handwrittenExpression
    /// 用户主动框选或手动触发。
    case manualSelection

    var displayLabel: String {
        switch self {
        case .circleToSolve: return "圈选算题"
        case .handwrittenExpression: return "手写识别"
        case .manualSelection: return "框选解析"
        }
    }
}

/// 失败后可供「重新识别」直接复用的已合成提交载荷（与倒计时态 `pendingCaptureRect` 完全解耦，并绑定所属窗口 `ownerSessionID`）。
struct AIRetryableSubmission: Hashable, Sendable {
    var imagePNGData: Data
    var captureRectInViewport: CGRect
    var captureRectInContent: CGRect
    var captureKind: AICaptureGestureKind
    var highlightPolygon: [CGPoint]?
    var surroundingContext: String?
    var structuredContext: String? = nil
    var ownerSessionID: UUID? = nil
    var inkSources: [AIInkSource] = []
    var taskMode: AITaskMode = .concise
    var customInstruction: String? = nil
    var previousResultSummary: String? = nil
    /// 本次发给 AI 的手写墨迹所决定的界面明暗主题（黑/深色墨迹 -> `.light`，白/浅色墨迹 -> `.dark`）。
    var cardTheme: AIMathCardTheme = .light
    /// 本次识别在原笔记中的位置锚点（页码或 HTML `sceneKey`）。
    var anchor: NoteAIConversationAnchor? = nil
    /// 若为追问/模式重分析，指定追加到已有对话线程 ID。
    var targetThreadID: UUID? = nil
    var appendsToActiveThread: Bool = false
}

/// 单次 AI 视觉解题/函数绘图会话结果（可直接供 SwiftUI 展示或一键贴入画布）。
struct AIInkSessionResult: Identifiable, Hashable, Sendable {
    var id: UUID
    var createdAt: Date
    var captureKind: AICaptureGestureKind
    var captureRectInViewport: CGRect
    var captureRectInContent: CGRect
    var snapshotPNGData: Data
    var analysisResult: AIAnalysisResult
    /// 包含顶部卡片结构与底部操作栏的完整离线 HTML（供浮窗/侧边结果卡 `WKWebView` 渲染）。
    var renderedHTML: String
    /// 不含操作栏的纯净离线 HTML（供一键贴入画布后的 `PinnedAICardOverlay` 渲染）。
    var renderedPinHTML: String
    /// 指向 `Bundle.main.resourceURL`（让离线 `katex/` 与 `function-plot/` 零外网加载）。
    var assetBaseURL: URL?
    /// 产生该结果的窗口协调器会话标识，用于防止跨窗口误贴卡。
    var ownerSessionID: UUID? = nil
    var inkSources: [AIInkSource] = []
    /// 本次 AI 请求耗时（秒）。
    var elapsedSeconds: Double? = nil
    /// 本次结果由手写墨迹颜色锁定的明暗主题（彻底脱离系统深浅模式）。
    var cardTheme: AIMathCardTheme = .light
    /// 持久化所属线程与轮次标识及原始位置锚点。
    var threadID: UUID? = nil
    var turnID: UUID? = nil
    var anchor: NoteAIConversationAnchor? = nil
    var question: String? = nil

    var title: String {
        if let plotTitle = analysisResult.plotSpec?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plotTitle.isEmpty {
            return plotTitle
        }
        switch analysisResult.intent {
        case .solve: return "AI 解答"
        case .plot: return "AI 函数图像"
        case .both: return "AI 解题与图解"
        case .typeset: return "印刷公式"
        case .grade: return "批改反馈"
        case .practice: return "同型变式"
        }
    }
}

/// AI 捕捉与请求状态机（供 `ios-ui` 展示倒计时胶囊、加载态与结果卡片）。
enum AIInkAnalysisState: Equatable, Sendable {
    case idle
    case countingDown(
        remainingSeconds: Double,
        totalSeconds: Double,
        progress: Double,
        captureRect: CGRect,
        kind: AICaptureGestureKind
    )
    case awaitingManualTrigger(captureRect: CGRect, kind: AICaptureGestureKind)
    case capturing(captureRect: CGRect)
    case analyzing(captureRect: CGRect)
    case completed(AIInkSessionResult)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .capturing, .analyzing: return true
        default: return false
        }
    }

    var isCountingDown: Bool {
        if case .countingDown = self { return true }
        return false
    }

    var isAwaitingManualTrigger: Bool {
        if case .awaitingManualTrigger = self { return true }
        return false
    }
}

// MARK: - AIInkCaptureCoordinator

/// 「AI 助手开关」手写画图 / 圈选算题全自动调度引擎：
/// - 兼容 HTML 互动课件页与 OwlLuna 原生纸张/PDF 页。
/// - 直接复用 OwlLuna 现成 `LoopRecognizer.outline(_:)` 自动区分「画圈圈选」与「手写公式/函数」。
/// - 支持可配置停顿倒计时（读取 `AIConfiguration.autoTriggerDelaySeconds`，默认 `1.2s`）、续写重置、`triggerNow()` / `cancelPending()`。
/// - 合成高 DPI PNG 截图 -> 调用 `InkBridgeKit.AIVisionClient` + `AIKeychainStore` -> 输出离线 KaTeX / function-plot HTML -> 一键贴入画布。
@MainActor
@Observable
final class AIInkCaptureCoordinator {
    static let shared = AIInkCaptureCoordinator()

    /// 本实例专属的编辑窗口会话标识（配置全局共享，而截图回调、识别状态、重试载荷与结果严格按实例隔离）。
    let sessionID: UUID

    // 每个编辑窗口独立维护识别状态，所有窗口共用同一份持久化方案和稳定的钥匙串账号。
    private static let profiles: AIRecognitionProfiles = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("InkBridgeSettings/RecognitionProfiles.json")
        let profiles = AIRecognitionProfiles(defaults: .standard, backupURL: url)
        let keys = AIKeychainStore()
        if let existing = try? keys.savedProfiles() {
            profiles.recoverKnownProfiles(existing, keychain: keys)
        }
        return profiles
    }()
    @ObservationIgnored private let profileStore: AIRecognitionProfiles?
    var matchedProfileIDs: Set<UUID> { profileStore?.restoredIDs ?? [] }

    func unlinkedProfiles() throws -> [UUID: Date] {
        guard profileStore != nil, let keys = keychain as? AIKeychainStore else { return [:] }
        let linked = Set(configurationCatalog.presets.map(\.id))
        return try keys.savedProfiles().filter { !linked.contains($0.key) }
    }

    private static let enabledDefaultsKey = "inkbridge.ai.switchEnabled.v1"

    /// `Bundle.main` 中已打包的离线前端资源路径（收敛统一至 `AIMathCardAssetPaths.appBundle`，含 KaTeX / function-plot / JSXGraph）。
    static let bundledAssetPaths = AIMathCardAssetPaths.appBundle

    // MARK: 可观察公开状态（供 ios-ui 直接绑定）

    /// 工具栏「AI 助手开关」总开关（跨窗口同步开关配置，同时各窗口独立取消自身倒计时）。
    var isAIEnabled: Bool {
        didSet {
            guard isAIEnabled != oldValue else { return }
            if !isAIEnabled {
                cancelPending()
            }
            guard !isApplyingSharedSync, profileStore != nil else { return }
            UserDefaults.standard.set(isAIEnabled, forKey: Self.enabledDefaultsKey)
            NotificationCenter.default.post(
                name: .inkBridgeAIEnabledDidChange,
                object: nil,
                userInfo: [
                    "senderSessionID": sessionID,
                    "enabled": isAIEnabled
                ]
            )
        }
    }

    /// 当前手写墨迹决定的 AI 界面明暗主题（不再绑定系统深浅模式，默认 `.light` 白底黑字）。
    var cardTheme: AIMathCardTheme = .light

    /// 当前应展示的权威 AI 卡片主题：完成态严格遵循该次结果的墨迹主题，加载/倒计时/空闲态遵循当前捕捉墨迹主题。
    var activeCardTheme: AIMathCardTheme {
        if case .completed(let result) = state {
            return result.cardTheme
        }
        return cardTheme
    }

    /// 当前选中的 AI 任务意图模式（默认取当前配置的 `defaultTaskMode`，即极简直出 `.concise`）。
    var selectedTaskMode: AITaskMode = .concise

    /// 多模型配置目录（不含明文 API Key；密钥由 `AIKeychainStore` 托管）。
    private(set) var configurationCatalog: AIConfigurationCatalog

    /// 当前激活的模型配置。
    var activeConfiguration: AIConfiguration {
        configurationCatalog.activeConfiguration ?? AIConfiguration()
    }

    /// 实时状态机。
    private(set) var state: AIInkAnalysisState = .idle
    /// 倒计时进度（`0.0 ... 1.0`，供倒计时胶囊圆环/进度条绑定）。
    private(set) var countdownProgress: Double = 0
    /// 距离自动发送剩余秒数。
    private(set) var remainingSeconds: Double = 0
    /// 当前待捕捉的视口框（供画布绘制 AI 青蓝高亮识别框）。
    private(set) var pendingCaptureRect: CGRect?
    /// 当前待捕捉的圈选闭合轮廓点（用于绘制圈选高亮光晕）。
    private(set) var pendingHighlightPolygon: [CGPoint]?
    /// 当前待捕捉的手势意图。
    private(set) var pendingCaptureKind: AICaptureGestureKind?
    /// 最近一次成功解析的结果。
    private(set) var latestResult: AIInkSessionResult?
    /// 本次会话内的历史解析结果（最新在前，最多保留 24 条）。
    private(set) var history: [AIInkSessionResult] = []
    /// 上一次已提交、可供「重新识别」直接复用的高清截图与上下文（独立于倒计时 `pendingCaptureRect`，失败时保留）。
    private(set) var lastRetryableSubmission: AIRetryableSubmission?

    // MARK: 单笔记持久化多历史对话状态

    /// 当前绑定的笔记标识与文档类型。
    private(set) var boundNoteID: UUID?
    private(set) var boundNoteKind: NoteAIConversationKind?
    /// 当前笔记磁盘持久化中的全部历史对话摘要列表（置顶优先，按更新时间倒序）。
    private(set) var conversations: [NoteAIConversationSummary] = []
    /// 当前正在查看或续聊的对话线程 ID。
    private(set) var activeThreadID: UUID?
    /// 当前活跃对话线程的完整多轮内容。
    private(set) var activeThread: NoteAIConversationThread?
    /// 当前结果卡正在展示的轮次 ID。
    private(set) var activeTurnID: UUID?
    /// 控制「本笔记对话」管理抽屉是否展开。
    var isConversationDrawerOpen: Bool = false
    /// 正在执行跨页/跨章节历史锚点回跳时置位，防止切场景副作用误关闭正在浏览的结果卡。
    @ObservationIgnored private(set) var isNavigatingToAnchor: Bool = false

    /// 当前是否具备可重新提交的上一次识别输入。
    var canRetryLastAnalysis: Bool {
        lastRetryableSubmission != nil || lastFailedCaptureTarget != nil
    }

    // MARK: 画布接入桥接闭包（HTML 课件页 & OwlLuna 纸张/PDF 页通用）

    /// 由当前活跃画布注入：按给定视口矩形与可选圈选多边形合成高清 PNG 二进制截图。
    @ObservationIgnored var snapshotProvider: (@MainActor (_ viewportRect: CGRect, _ highlightPolygon: [CGPoint]?) async -> Data?)?
    /// 由当前活跃画布注入：提供当前场景标题/上下文文本辅助 AI 理解题目。
    @ObservationIgnored var sourceProvider: (@MainActor (CGRect) -> AIInkSource?)?
    @ObservationIgnored var surroundingContextProvider: (@MainActor () -> String?)?
    /// 由当前活跃画布注入：异步抽取统一双向结构化上下文（HTML DOM/LaTeX/交互态 + 手写 OCR/几何对齐）。
    @ObservationIgnored var structuredContextProvider: (@MainActor (_ captureViewportRect: CGRect?) async -> String?)?
    /// 由当前活跃画布注入：提供当前页面/章节锚点，用于记录到对话轮次以便一键回跳。
    @ObservationIgnored var currentAnchorProvider: (@MainActor () -> NoteAIConversationAnchor?)?
    /// 由当前活跃画布注入：将视口矩形换算为文档内容锚定矩形（供贴入画布定位）。
    @ObservationIgnored var viewportToContentRectConverter: (@MainActor (_ viewportRect: CGRect) -> CGRect)?
    /// 由当前活跃画布注入：按给定视口矩形提取区域内实际手写笔迹的代表墨水颜色（用于决定 AI 界面明暗主题）。
    @ObservationIgnored var inkColorProvider: (@MainActor (_ viewportRect: CGRect) -> PlatformInkColor?)?
    /// 由当前活跃画布注入：当选区内无手写笔迹（如直接圈选印刷体）时的当前画笔颜色回退。
    @ObservationIgnored var fallbackInkColorProvider: (@MainActor () -> PlatformInkColor?)?
    /// 解析完成后回调（供画布自动展示结果浮窗或高亮反馈）。
    @ObservationIgnored var onAnalysisCompleted: ((AIInkSessionResult) -> Void)?
    /// 用户确认贴入画布后的回调（供画布将 `PinnedAICard` 写入当前图层）。
    @ObservationIgnored var onPinCardRequested: ((PinnedAICard) -> Void)?
    /// 点击某历史轮次锚点时触发的跳转回调（切页或切 HTML 章节）。
    @ObservationIgnored var onNavigateToAnchor: (@MainActor (NoteAIConversationAnchor) -> Void)?
    @ObservationIgnored private var conversationStore: NoteAIConversationStore?

    // MARK: 内部依赖与调度状态

    @ObservationIgnored let client: AIVisionClient
    @ObservationIgnored let keychain: any AIKeychainStoring
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    /// 单调递增选区代次：每次新题落笔/更新选区/取消/重置时递增，防止旧题识别完成误清正在倒计时的新题选区（修复 N7b）。
    @ObservationIgnored private var captureGeneration: UInt64 = 0
    /// 当前唯一活跃识别请求标识：每次新请求、重试、重置或清空时更新，拦截所有晚到旧异步回调（修复 N7a）。
    @ObservationIgnored private var activeAnalysisRequestID: UUID?
    @ObservationIgnored private var pendingHandwritingUnionRect: CGRect?
    @ObservationIgnored private var pendingStrokeCount: Int = 0
    @ObservationIgnored private var pendingGroupInkColors: [PlatformInkColor] = []
    @ObservationIgnored private var lastCircleStrokeInkColor: PlatformInkColor?
    @ObservationIgnored private var lastViewportBounds: CGRect = .zero
    @ObservationIgnored private var lastFailedCaptureTarget: (rect: CGRect, kind: AICaptureGestureKind, polygon: [CGPoint]?)?
    @ObservationIgnored private var isApplyingSharedSync: Bool = false
    @ObservationIgnored nonisolated(unsafe) private var configObservers: [NSObjectProtocol] = []

    init(
        sessionID: UUID = UUID(),
        client: AIVisionClient = AIVisionClient(),
        keychain: any AIKeychainStoring = AIKeychainStore()
    ) {
        self.sessionID = sessionID
        self.client = client
        let testing = LaunchOptions.usesTestStorage || NSClassFromString("XCTestCase") != nil
        let useLiveStore = !testing && (keychain as? AIKeychainStore)?.service == "com.inkbridge.ai.credentials"
        self.keychain = testing && keychain is AIKeychainStore ? InMemoryAIKeychainStore() : keychain
        let profiles = useLiveStore ? Self.profiles : nil
        self.profileStore = profiles
        self.isAIEnabled = useLiveStore && UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        self.configurationCatalog = profiles?.catalog ?? AIConfigurationCatalog()
        self.selectedTaskMode = self.configurationCatalog.activeConfiguration?.defaultTaskMode ?? .concise
        if useLiveStore { installSharedConfigurationObservers() }
    }

    deinit {
        for token in configObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func installSharedConfigurationObservers() {
        let center = NotificationCenter.default
        let catalogToken = center.addObserver(
            forName: .inkBridgeAIConfigurationDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let senderID = notification.userInfo?["senderSessionID"] as? UUID
            MainActor.assumeIsolated {
                guard let self, senderID != self.sessionID, let decoded = self.profileStore?.catalog,
                      decoded != self.configurationCatalog else { return }
                let oldDefaultMode = self.activeConfiguration.defaultTaskMode
                self.isApplyingSharedSync = true
                self.configurationCatalog = decoded
                let newDefaultMode = self.activeConfiguration.defaultTaskMode
                if newDefaultMode != oldDefaultMode || self.selectedTaskMode == oldDefaultMode {
                    self.selectedTaskMode = newDefaultMode
                }
                self.isApplyingSharedSync = false
            }
        }
        let enabledToken = center.addObserver(
            forName: .inkBridgeAIEnabledDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let senderID = notification.userInfo?["senderSessionID"] as? UUID
            let enabled = notification.userInfo?["enabled"] as? Bool
            Task { @MainActor [weak self] in
                guard let self, senderID != self.sessionID, let enabled else { return }
                self.isApplyingSharedSync = true
                self.isAIEnabled = enabled
                self.isApplyingSharedSync = false
            }
        }
        configObservers = [catalogToken, enabledToken]
    }

    // MARK: - 配置与 Keychain 管理 API（供设置页调用，自动跨窗口同步配置）

    func updateCatalog(_ catalog: AIConfigurationCatalog, keyPresetID: UUID? = nil) {
        let oldDefaultMode = activeConfiguration.defaultTaskMode
        configurationCatalog = catalog
        let newDefaultMode = activeConfiguration.defaultTaskMode
        if newDefaultMode != oldDefaultMode || selectedTaskMode == oldDefaultMode {
            selectedTaskMode = newDefaultMode
        }
        guard let profileStore, !isApplyingSharedSync else { return }
        if profileStore.catalog != catalog { profileStore.save(catalog) }
        var info: [AnyHashable: Any] = ["senderSessionID": sessionID]
        if let keyPresetID { info["keyPresetID"] = keyPresetID }
        NotificationCenter.default.post(
            name: .inkBridgeAIConfigurationDidChange,
            object: nil,
            userInfo: info
        )
    }

    func upsertConfiguration(_ configuration: AIConfiguration, select: Bool = false) {
        var next = configurationCatalog
        next.upsert(configuration, select: select)
        updateCatalog(next)
    }

    func selectConfiguration(id: UUID) {
        var next = configurationCatalog
        next.select(id: id)
        updateCatalog(next)
    }

    func removeConfiguration(id: UUID) {
        var next = configurationCatalog
        next.remove(id: id)
        updateCatalog(next)
    }

    func saveAPIKey(_ apiKey: String, for configuration: AIConfiguration) throws {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try keychain.saveAPIKey(apiKey, for: configuration.keychainAccount)
        var next = configurationCatalog
        next.upsert(configuration)
        updateCatalog(next, keyPresetID: configuration.id)
    }

    func deleteAPIKey(for configuration: AIConfiguration) throws {
        try keychain.deleteAPIKey(for: configuration.keychainAccount)
        updateCatalog(configurationCatalog, keyPresetID: configuration.id)
    }

    func loadAPIKey(for configuration: AIConfiguration) throws -> String? {
        try keychain.loadAPIKey(for: configuration.keychainAccount)
    }

    func hasAPIKey(for configuration: AIConfiguration) -> Bool {
        guard let key = try? keychain.loadAPIKey(for: configuration.keychainAccount) else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func testActiveConnection() async -> AIConnectionTestResult {
        let config = activeConfiguration
        let apiKey = (try? keychain.loadAPIKey(for: config.keychainAccount)) ?? ""
        return await client.testConnection(configuration: config, apiKey: apiKey)
    }

    // MARK: - 墨迹颜色 -> AI 界面主题判定（彻底脱离系统深浅模式）

    /// 通过 sRGB 色彩空间安全提取任意墨迹颜色（兼容 Display P3 / Grayscale / 动态 `UIColor`）的 `(r, g, b)` 分量。
    static func sRGBComponents(of color: PlatformInkColor) -> (r: Double, g: Double, b: Double)? {
        #if canImport(UIKit)
        let resolved = color.resolvedColor(with: UITraitCollection.current)
        if let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = resolved.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
           let comps = converted.components,
           converted.numberOfComponents >= 3 {
            return (Double(comps[0]), Double(comps[1]), Double(comps[2]))
        }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return (Double(r), Double(g), Double(b))
        }
        var white: CGFloat = 0
        if resolved.getWhite(&white, alpha: &a) {
            let w = Double(white)
            return (w, w, w)
        }
        return nil
        #else
        if let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
           let comps = converted.components,
           converted.numberOfComponents >= 3 {
            return (Double(comps[0]), Double(comps[1]), Double(comps[2]))
        }
        if let comps = color.components, !comps.isEmpty {
            if comps.count >= 3 {
                return (Double(comps[0]), Double(comps[1]), Double(comps[2]))
            }
            let w = Double(comps[0])
            return (w, w, w)
        }
        return nil
        #endif
    }

    /// 按手写墨迹相对亮度返回 AI 界面主题：深色字（黑/蓝/红等，`L < 0.55`）-> `.light`（黑字+白底）；浅色/白色字（`L >= 0.55`）-> `.dark`（白字+深色底）。
    static func theme(forInkColor color: PlatformInkColor) -> AIMathCardTheme {
        guard let rgb = sRGBComponents(of: color) else { return .light }
        return AIMathCardTheme.forInkColor(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    /// 计算加权笔迹颜色集合的 sRGB 均值代表色（按笔点数加权，消除单笔噪点干扰）。
    static func averageInkColor(from weightedColors: [(color: PlatformInkColor, weight: Double)]) -> PlatformInkColor? {
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var totalWeight = 0.0
        for item in weightedColors {
            let w = max(item.weight, 1.0)
            guard let rgb = sRGBComponents(of: item.color) else { continue }
            sumR += rgb.r * w
            sumG += rgb.g * w
            sumB += rgb.b * w
            totalWeight += w
        }
        guard totalWeight > 0 else { return nil }
        let avgR = sumR / totalWeight
        let avgG = sumG / totalWeight
        let avgB = sumB / totalWeight
        #if canImport(UIKit)
        return UIColor(red: avgR, green: avgG, blue: avgB, alpha: 1.0)
        #else
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGColor(colorSpace: srgb, components: [CGFloat(avgR), CGFloat(avgG), CGFloat(avgB), 1.0])
        #endif
    }

    /// 按捕捉意图与视口区域解析本次应锁定的 AI 卡片明暗主题。
    private func resolveTheme(
        forCaptureRect captureRect: CGRect,
        kind: AICaptureGestureKind,
        preferredInkColor: PlatformInkColor? = nil
    ) -> AIMathCardTheme {
        switch kind {
        case .handwrittenExpression:
            if !pendingGroupInkColors.isEmpty,
               let avg = Self.averageInkColor(from: pendingGroupInkColors.map { ($0, 1.0) }) {
                return Self.theme(forInkColor: avg)
            }
            if let sampled = inkColorProvider?(captureRect) {
                return Self.theme(forInkColor: sampled)
            }
            if let fallback = preferredInkColor ?? fallbackInkColorProvider?() {
                return Self.theme(forInkColor: fallback)
            }
            return .light

        case .circleToSolve:
            // 优先取圈选区域内实际手写笔迹的均值颜色；若直接圈选印刷体无手写笔迹，再退回圈选笔色或当前画笔色
            if let sampled = inkColorProvider?(captureRect) {
                return Self.theme(forInkColor: sampled)
            }
            if let fallback = preferredInkColor ?? lastCircleStrokeInkColor ?? fallbackInkColorProvider?() {
                return Self.theme(forInkColor: fallback)
            }
            return .light

        case .manualSelection:
            if let sampled = inkColorProvider?(captureRect) {
                return Self.theme(forInkColor: sampled)
            }
            if let fallback = preferredInkColor ?? fallbackInkColorProvider?() {
                return Self.theme(forInkColor: fallback)
            }
            return .light
        }
    }

    // MARK: - 核心笔迹调度入口（区分画圈圈选 vs 手写公式/函数）

    /// 当用户开始写新的一笔时调用：暂停倒计时流逝防止书写中途误发。
    func notifyStrokeBegan() {
        guard isAIEnabled else { return }
        countdownTask?.cancel()
        countdownTask = nil
    }

    /// 每完成一笔手写后调用：直接复用 OwlLuna `LoopRecognizer.outline(_:)` 判断「画圈圈选」或「手写公式/函数」，并同步按墨迹颜色确定 AI 界面主题。
    func handleCompletedStroke(
        screenPoints: [CGPoint],
        viewportBounds: CGRect,
        inkColor: PlatformInkColor? = nil
    ) {
        guard isAIEnabled else { return }
        guard screenPoints.count >= 2, viewportBounds.width > 10, viewportBounds.height > 10 else { return }
        lastViewportBounds = viewportBounds

        let rawBounds = ShapeRecognizer.bounds(of: screenPoints)
        let diagonal = hypot(rawBounds.width, rawBounds.height)

        // 1. 直接复用 OwlLuna LoopRecognizer.outline(_:) 识别画圈圈选（Circle-to-Solve）
        if let loopOutline = LoopRecognizer.outline(screenPoints),
           diagonal >= 36,
           rawBounds.width >= 26,
           rawBounds.height >= 22 {
            // 新一次圈选覆盖旧的重试输入
            lastRetryableSubmission = nil
            lastFailedCaptureTarget = nil
            // 画圈圈选：包围盒外扩安全边距并裁剪到视口内
            let padded = expandedSafeRect(from: rawBounds, padding: 26, minSize: CGSize(width: 96, height: 64), in: viewportBounds)
            captureGeneration &+= 1
            pendingHandwritingUnionRect = nil
            pendingStrokeCount = 0
            pendingGroupInkColors.removeAll(keepingCapacity: true)
            lastCircleStrokeInkColor = inkColor
            pendingCaptureRect = padded
            pendingHighlightPolygon = loopOutline
            pendingCaptureKind = .circleToSolve
            cardTheme = resolveTheme(forCaptureRect: padded, kind: .circleToSolve, preferredInkColor: inkColor)
            scheduleOrArmTrigger(captureRect: padded, kind: .circleToSolve, isCircleGesture: true)
            return
        }

        // 新一次手写输入开启时清除上一次旧的重试载荷
        lastRetryableSubmission = nil
        lastFailedCaptureTarget = nil
        lastCircleStrokeInkColor = nil

        // 2. 手写公式 / 函数表达式（Write-to-Plot / Compute）：聚合连续手写笔迹群的联合包围盒与墨色
        let strokeBox = rawBounds.insetBy(dx: -4, dy: -4)
        let merged: CGRect
        if let existing = pendingHandwritingUnionRect {
            // 若新笔迹距离上一手写群较远（超过 280pt），开启新的手写分组避免截入过多无关空白
            let gapX = max(existing.minX - strokeBox.maxX, strokeBox.minX - existing.maxX, 0)
            let gapY = max(existing.minY - strokeBox.maxY, strokeBox.minY - existing.maxY, 0)
            if hypot(gapX, gapY) > 280 {
                merged = strokeBox
                pendingStrokeCount = 1
                pendingGroupInkColors.removeAll(keepingCapacity: true)
            } else {
                merged = existing.union(strokeBox)
                pendingStrokeCount += 1
            }
        } else {
            merged = strokeBox
            pendingStrokeCount = 1
            pendingGroupInkColors.removeAll(keepingCapacity: true)
        }
        pendingHandwritingUnionRect = merged
        if let inkColor {
            pendingGroupInkColors.append(inkColor)
        }

        let padded = expandedSafeRect(from: merged, padding: 36, minSize: CGSize(width: 140, height: 84), in: viewportBounds)
        captureGeneration &+= 1
        pendingCaptureRect = padded
        pendingHighlightPolygon = nil
        pendingCaptureKind = .handwrittenExpression
        cardTheme = resolveTheme(forCaptureRect: padded, kind: .handwrittenExpression, preferredInkColor: inkColor)
        scheduleOrArmTrigger(captureRect: padded, kind: .handwrittenExpression, isCircleGesture: false)
    }

    func reportIncompleteLasso() {
        clearResult()
        state = .failed("选中的笔迹未完整显示，请将笔迹滚动到可见区域后重新圈选。")
    }

    /// A lasso is an explicit request. Capture the selection now and discard any older armed rectangle.
    func triggerForLasso(_ capture: AILassoCapture, mode: AITaskMode) {
        clearResult()
        guard let data = capture.imageData(), let first = capture.sources.first else {
            state = .failed("无法读取选中的手写笔迹，请重新圈选。")
            return
        }
        let rect = capture.viewportRect
        let theme = resolveTheme(forCaptureRect: rect, kind: .manualSelection)
        cardTheme = theme
        let submission = AIRetryableSubmission(
            imagePNGData: data,
            captureRectInViewport: rect,
            captureRectInContent: first.bounds,
            captureKind: .manualSelection,
            highlightPolygon: nil,
            surroundingContext: surroundingContextProvider?(),
            structuredContext: nil,
            ownerSessionID: sessionID,
            inkSources: capture.sources,
            taskMode: mode,
            cardTheme: theme,
            anchor: currentAnchorProvider?(),
            targetThreadID: nil,
            appendsToActiveThread: false
        )
        lastRetryableSubmission = submission
        retryLastAnalysis()
    }

    /// 手动指定某个视口框（例如来自套索框选发送 AI）并立即触发识别。
    func triggerForManualRect(_ viewportRect: CGRect, viewportBounds: CGRect, taskModeOverride: AITaskMode? = nil) {
        guard viewportBounds.width > 10, viewportBounds.height > 10 else { return }
        lastViewportBounds = viewportBounds
        lastRetryableSubmission = nil
        lastFailedCaptureTarget = nil
        let padded = expandedSafeRect(from: viewportRect, padding: 24, minSize: CGSize(width: 96, height: 64), in: viewportBounds)
        captureGeneration &+= 1
        pendingHandwritingUnionRect = nil
        pendingGroupInkColors.removeAll(keepingCapacity: true)
        lastCircleStrokeInkColor = nil
        pendingCaptureRect = padded
        pendingHighlightPolygon = nil
        pendingCaptureKind = .manualSelection
        cardTheme = resolveTheme(forCaptureRect: padded, kind: .manualSelection)
        triggerNow(taskModeOverride: taskModeOverride)
    }

    /// 方形框选「含背景 HTML/PDF + 笔迹」精确区域直发 AI：
    /// - 严格保留用户框选的精确范围（仅做边界钳制，不额外大幅外扩以免误带相邻题目）；
    /// - 即使框内 0 条笔迹也正常触发背景 + 笔迹高清合成与 HTML/DOM 结构化上下文识别。
    func triggerForRegionSelection(_ viewportRect: CGRect, viewportBounds: CGRect, taskModeOverride: AITaskMode? = nil) {
        guard viewportBounds.width > 10, viewportBounds.height > 10 else { return }
        let clamped = viewportRect.intersection(viewportBounds)
        guard !clamped.isNull, clamped.width >= 8, clamped.height >= 8 else { return }
        lastViewportBounds = viewportBounds
        lastRetryableSubmission = nil
        lastFailedCaptureTarget = nil
        captureGeneration &+= 1
        pendingHandwritingUnionRect = nil
        pendingGroupInkColors.removeAll(keepingCapacity: true)
        lastCircleStrokeInkColor = nil
        pendingCaptureRect = clamped
        pendingHighlightPolygon = nil
        pendingCaptureKind = .manualSelection
        if let taskModeOverride {
            selectedTaskMode = taskModeOverride
        }
        cardTheme = resolveTheme(forCaptureRect: clamped, kind: .manualSelection)
        triggerNow(taskModeOverride: taskModeOverride)
    }

    /// 面向套索浮条的一键指定模式识别（如「转公式」`.typeset` 或「发给 AI」当前模式）。
    func triggerAnalysisForLassoRect(_ screenRect: CGRect, mode: AITaskMode) {
        selectedTaskMode = mode
        let bounds: CGRect
        if lastViewportBounds.width > 10 && lastViewportBounds.height > 10 {
            bounds = lastViewportBounds
        } else {
            bounds = CGRect(
                x: 0,
                y: 0,
                width: max(screenRect.maxX + 60, 360),
                height: max(screenRect.maxY + 60, 480)
            )
        }
        triggerForManualRect(screenRect, viewportBounds: bounds, taskModeOverride: mode)
    }

    /// 复用最近一次高清截图与上下文，按指定 `AITaskMode`（或追问指令）重新分析；受 `activeAnalysisRequestID`（N7a）保护并自动入历史。
    func reanalyzeLatest(with mode: AITaskMode, customInstruction: String? = nil) {
        countdownTask?.cancel()
        countdownTask = nil

        let baseSubmission: AIRetryableSubmission?
        if let existing = lastRetryableSubmission {
            guard existing.ownerSessionID == nil || existing.ownerSessionID == sessionID else { return }
            baseSubmission = existing
        } else if let latest = latestResult {
            guard latest.ownerSessionID == nil || latest.ownerSessionID == sessionID else { return }
            baseSubmission = AIRetryableSubmission(
                imagePNGData: latest.snapshotPNGData,
                captureRectInViewport: latest.captureRectInViewport,
                captureRectInContent: latest.captureRectInContent,
                captureKind: latest.captureKind,
                highlightPolygon: nil,
                surroundingContext: surroundingContextProvider?(),
                ownerSessionID: latest.ownerSessionID ?? sessionID,
                inkSources: latest.inkSources,
                taskMode: mode,
                cardTheme: latest.cardTheme
            )
        } else {
            baseSubmission = nil
        }

        guard var submission = baseSubmission else { return }
        selectedTaskMode = mode
        cardTheme = submission.cardTheme
        submission.taskMode = mode
        let trimmedCustom = customInstruction?.trimmingCharacters(in: .whitespacesAndNewlines)
        submission.customInstruction = (trimmedCustom?.isEmpty == false) ? trimmedCustom : nil

        // 追问/切换模式重分析：真正追加到当前活跃对话线程，并携带最近多轮上下文摘要
        let resolvedThreadID = activeThreadID ?? latestResult?.threadID
        submission.targetThreadID = resolvedThreadID
        submission.appendsToActiveThread = true
        if submission.anchor == nil {
            submission.anchor = latestResult?.anchor ?? currentAnchorProvider?()
        }

        if let threadDigest = activeThread?.recentContextDigest(maxTurns: 4), !threadDigest.isEmpty {
            submission.previousResultSummary = threadDigest
        } else if let prev = latestResult?.analysisResult {
            let summaryPieces = [
                prev.recognizedExpression.isEmpty ? nil : "原识别式：\(prev.recognizedExpression)",
                prev.finalAnswerLatex.isEmpty ? nil : "原结论：\(prev.finalAnswerLatex)",
                prev.summary.isEmpty ? nil : "原要点：\(prev.summary)"
            ].compactMap { $0 }
            submission.previousResultSummary = summaryPieces.isEmpty ? nil : summaryPieces.joined(separator: "；")
        }
        lastRetryableSubmission = submission

        let genAtTrigger = captureGeneration
        let requestID = UUID()
        activeAnalysisRequestID = requestID
        analysisTask?.cancel()
        analysisTask = Task { [weak self] in
            await self?.executeAnalysis(
                using: submission,
                requestID: requestID,
                genAtTrigger: genAtTrigger
            )
        }
    }

    /// 从 24 条最近识别历史中一键恢复指定结果（取消当前倒计时并同步可追问载荷）。
    func restoreFromHistory(_ item: AIInkSessionResult) {
        guard item.ownerSessionID == nil || item.ownerSessionID == sessionID else { return }
        if let threadID = item.threadID,
           let store = conversationStore,
           let loadedThread = store.loadThread(id: threadID) {
            selectConversation(id: threadID, turnID: item.turnID ?? item.id, navigateToAnchor: false)
            if activeThread == nil {
                activeThread = loadedThread
                activeThreadID = loadedThread.id
            }
            return
        }
        lastFailedCaptureTarget = nil
        countdownTask?.cancel()
        countdownTask = nil
        activeAnalysisRequestID = nil
        analysisTask?.cancel()
        analysisTask = nil
        captureGeneration &+= 1
        pendingHandwritingUnionRect = nil
        pendingStrokeCount = 0
        pendingGroupInkColors.removeAll(keepingCapacity: true)
        lastCircleStrokeInkColor = nil
        pendingCaptureRect = nil
        pendingHighlightPolygon = nil
        pendingCaptureKind = nil
        countdownProgress = 0
        remainingSeconds = 0

        latestResult = item
        activeTurnID = item.turnID ?? item.id
        if let tid = item.threadID {
            activeThreadID = tid
        }
        cardTheme = item.cardTheme
        if let mode = item.analysisResult.taskMode {
            selectedTaskMode = mode
        }
        lastRetryableSubmission = AIRetryableSubmission(
            imagePNGData: item.snapshotPNGData,
            captureRectInViewport: item.captureRectInViewport,
            captureRectInContent: item.captureRectInContent,
            captureKind: item.captureKind,
            highlightPolygon: nil,
            surroundingContext: surroundingContextProvider?(),
            structuredContext: nil,
            ownerSessionID: item.ownerSessionID ?? sessionID,
            inkSources: item.inkSources,
            taskMode: item.analysisResult.taskMode ?? selectedTaskMode,
            cardTheme: item.cardTheme,
            anchor: item.anchor,
            targetThreadID: item.threadID ?? activeThreadID,
            appendsToActiveThread: true
        )
        state = .completed(item)
    }

    // MARK: - 单笔记多历史对话持久化绑定与管理（冻结接口契约）

    func bindDocument(
        noteID: UUID,
        kind: NoteAIConversationKind,
        storageDirectory: URL,
        onNavigateToAnchor: (@MainActor (NoteAIConversationAnchor) -> Void)? = nil
    ) {
        let sameDocument = (boundNoteID == noteID && conversationStore?.rootDirectory == storageDirectory)
        self.onNavigateToAnchor = onNavigateToAnchor

        if !sameDocument {
            resetTransientCaptureState()
            boundNoteID = noteID
            boundNoteKind = kind
            conversationStore = NoteAIConversationStore(
                noteID: noteID,
                kind: kind,
                storageDirectory: storageDirectory
            )
            activeThreadID = nil
            activeThread = nil
            activeTurnID = nil
            latestResult = nil
            lastRetryableSubmission = nil
            history.removeAll()
        }

        reloadPersistedConversations(restoreMostRecentIfUnselected: true)
    }

    /// 供单元测试注入自定义截图配额（如 50KB）检验 LRU 清理策略。
    func bindDocumentForTesting(
        noteID: UUID,
        kind: NoteAIConversationKind,
        storageDirectory: URL,
        maxScreenshotBytes: Int,
        onNavigateToAnchor: (@MainActor (NoteAIConversationAnchor) -> Void)? = nil
    ) {
        resetTransientCaptureState()
        self.onNavigateToAnchor = onNavigateToAnchor
        boundNoteID = noteID
        boundNoteKind = kind
        conversationStore = NoteAIConversationStore(
            noteID: noteID,
            kind: kind,
            storageDirectory: storageDirectory,
            maxScreenshotBytes: maxScreenshotBytes
        )
        activeThreadID = nil
        activeThread = nil
        activeTurnID = nil
        latestResult = nil
        lastRetryableSubmission = nil
        history.removeAll()
        reloadPersistedConversations(restoreMostRecentIfUnselected: true)
    }

    func reloadPersistedConversations(restoreMostRecentIfUnselected: Bool = false) {
        guard let store = conversationStore else {
            conversations = []
            return
        }
        let loaded = store.loadIndex()
        conversations = loaded

        if let currentID = activeThreadID, let refreshed = store.loadThread(id: currentID) {
            activeThread = refreshed
            syncInMemoryHistory(from: refreshed, store: store)
            return
        }

        guard restoreMostRecentIfUnselected, let first = loaded.first,
              let restored = store.loadThread(id: first.id) else {
            if activeThreadID != nil && !loaded.contains(where: { $0.id == activeThreadID }) {
                activeThreadID = nil
                activeThread = nil
                activeTurnID = nil
            }
            return
        }

        activeThreadID = restored.id
        activeThread = restored
        syncInMemoryHistory(from: restored, store: store)
        if let latestTurn = restored.turns.last {
            let sessionItem = makeSessionResult(from: latestTurn, threadID: restored.id, store: store)
            activeTurnID = latestTurn.id
            latestResult = sessionItem
            cardTheme = sessionItem.cardTheme
            selectedTaskMode = latestTurn.taskMode
            lastRetryableSubmission = AIRetryableSubmission(
                imagePNGData: sessionItem.snapshotPNGData,
                captureRectInViewport: latestTurn.captureRectInViewport,
                captureRectInContent: latestTurn.captureRectInContent,
                captureKind: sessionItem.captureKind,
                highlightPolygon: nil,
                surroundingContext: surroundingContextProvider?(),
                structuredContext: nil,
                ownerSessionID: sessionID,
                inkSources: [],
                taskMode: latestTurn.taskMode,
                cardTheme: latestTurn.cardTheme,
                anchor: latestTurn.anchor ?? restored.anchor,
                targetThreadID: restored.id,
                appendsToActiveThread: true
            )
        }
    }

    /// 新建一条空白对话（不清空磁盘历史，仅将当前活跃线程置空，下一次识别将创建新 threadID）。
    func startNewConversation() {
        resetTransientCaptureState()
        activeThreadID = nil
        activeThread = nil
        activeTurnID = nil
        latestResult = nil
        lastRetryableSubmission = nil
        state = .idle
        isConversationDrawerOpen = false
    }

    /// 切换到本笔记中的某条历史对话（可选定位到特定轮次，并按需跳回提问锚点）。
    func selectConversation(id: UUID, turnID: UUID? = nil, navigateToAnchor: Bool = false) {
        guard let store = conversationStore, let thread = store.loadThread(id: id) else { return }
        resetTransientCaptureState()
        activeThreadID = thread.id
        activeThread = thread
        syncInMemoryHistory(from: thread, store: store)

        let targetTurn: NoteAIConversationTurn? = {
            if let turnID, let matched = thread.turns.first(where: { $0.id == turnID }) {
                return matched
            }
            return thread.turns.last
        }()

        guard let targetTurn else {
            activeTurnID = nil
            latestResult = nil
            lastRetryableSubmission = nil
            state = .idle
            return
        }

        applySelectedTurn(targetTurn, in: thread, store: store, navigateToAnchor: navigateToAnchor)
    }

    func selectTurn(
        _ turn: NoteAIConversationTurn,
        in thread: NoteAIConversationThread,
        navigateToAnchor: Bool = false
    ) {
        guard let store = conversationStore else { return }
        resetTransientCaptureState()
        activeThreadID = thread.id
        activeThread = thread
        applySelectedTurn(turn, in: thread, store: store, navigateToAnchor: navigateToAnchor)
    }

    func navigateToAnchor(_ anchor: NoteAIConversationAnchor) {
        isNavigatingToAnchor = true
        defer { isNavigatingToAnchor = false }
        onNavigateToAnchor?(anchor)
    }

    func renameConversation(id: UUID, customName: String?) {
        guard let store = conversationStore else { return }
        if let updated = try? store.renameThread(id: id, customName: customName) {
            conversations = updated
        }
        if activeThreadID == id, let reloaded = store.loadThread(id: id) {
            activeThread = reloaded
        }
    }

    func setConversationPinned(id: UUID, pinned: Bool) {
        guard let store = conversationStore else { return }
        if let updated = try? store.setPinned(id: id, pinned: pinned) {
            conversations = updated
        }
        if activeThreadID == id, let reloaded = store.loadThread(id: id) {
            activeThread = reloaded
        }
    }

    func togglePinConversation(id: UUID) {
        let current = conversations.first(where: { $0.id == id })?.pinned ?? (activeThreadID == id ? (activeThread?.pinned ?? false) : false)
        setConversationPinned(id: id, pinned: !current)
    }

    func deleteConversation(id: UUID) {
        guard let store = conversationStore else { return }
        if let updated = try? store.deleteThread(id: id) {
            conversations = updated
        }
        if activeThreadID == id {
            activeThreadID = nil
            activeThread = nil
            activeTurnID = nil
            latestResult = nil
            lastRetryableSubmission = nil
            history.removeAll()
            if let next = conversations.first {
                selectConversation(id: next.id, navigateToAnchor: false)
            } else {
                state = .idle
            }
        }
    }

    func filteredConversations(query: String) -> [NoteAIConversationSummary] {
        guard let store = conversationStore else { return conversations }
        return store.search(query: query, in: conversations)
    }

    func groupedConversations(query: String, referenceDate: Date = Date()) -> [NoteAIConversationSection] {
        let filtered = filteredConversations(query: query)
        return NoteAIConversationStore.groupSummaries(filtered, referenceDate: referenceDate)
    }

    func openConversationDrawer() {
        reloadPersistedConversations(restoreMostRecentIfUnselected: activeThread == nil)
        if case .idle = state, let latest = latestResult {
            state = .completed(latest)
        }
        isConversationDrawerOpen = true
    }

    func closeConversationDrawer() {
        isConversationDrawerOpen = false
    }

    private func applySelectedTurn(
        _ turn: NoteAIConversationTurn,
        in thread: NoteAIConversationThread,
        store: NoteAIConversationStore,
        navigateToAnchor: Bool
    ) {
        let sessionItem = makeSessionResult(from: turn, threadID: thread.id, store: store)
        activeTurnID = turn.id
        latestResult = sessionItem
        cardTheme = sessionItem.cardTheme
        selectedTaskMode = turn.taskMode
        lastRetryableSubmission = AIRetryableSubmission(
            imagePNGData: sessionItem.snapshotPNGData,
            captureRectInViewport: turn.captureRectInViewport,
            captureRectInContent: turn.captureRectInContent,
            captureKind: sessionItem.captureKind,
            highlightPolygon: nil,
            surroundingContext: surroundingContextProvider?(),
            structuredContext: nil,
            ownerSessionID: sessionID,
            inkSources: [],
            taskMode: turn.taskMode,
            cardTheme: turn.cardTheme,
            anchor: turn.anchor ?? thread.anchor,
            targetThreadID: thread.id,
            appendsToActiveThread: true
        )
        state = .completed(sessionItem)
        if navigateToAnchor, let anchor = turn.anchor ?? thread.anchor {
            self.navigateToAnchor(anchor)
        }
    }

    private func makeSessionResult(
        from turn: NoteAIConversationTurn,
        threadID: UUID,
        store: NoteAIConversationStore
    ) -> AIInkSessionResult {
        let imageData: Data = {
            if let file = turn.snapshotFileName, let loaded = store.loadSnapshotData(relativeFileName: file) {
                return loaded
            }
            return Data()
        }()
        let rendered = turn.renderedHTML.isEmpty
            ? AIMathCardRenderer.renderHTML(
                result: turn.analysisResult,
                assetPaths: Self.bundledAssetPaths,
                theme: turn.cardTheme,
                includeActionBar: true,
                includeCardHeader: false
            )
            : turn.renderedHTML
        let renderedPin = turn.renderedPinHTML.isEmpty
            ? AIMathCardRenderer.renderHTML(
                result: turn.analysisResult,
                assetPaths: Self.bundledAssetPaths,
                theme: turn.cardTheme,
                includeActionBar: false,
                includeCardHeader: false
            )
            : turn.renderedPinHTML

        return AIInkSessionResult(
            id: turn.id,
            createdAt: turn.createdAt,
            captureKind: AICaptureGestureKind(rawValue: turn.captureKindRaw) ?? .handwrittenExpression,
            captureRectInViewport: turn.captureRectInViewport,
            captureRectInContent: turn.captureRectInContent,
            snapshotPNGData: imageData,
            analysisResult: turn.analysisResult,
            renderedHTML: rendered,
            renderedPinHTML: renderedPin,
            assetBaseURL: Bundle.main.resourceURL,
            ownerSessionID: sessionID,
            inkSources: [],
            elapsedSeconds: turn.elapsedSeconds,
            cardTheme: turn.cardTheme,
            threadID: threadID,
            turnID: turn.id,
            anchor: turn.anchor,
            question: turn.question
        )
    }

    private func syncInMemoryHistory(from thread: NoteAIConversationThread, store: NoteAIConversationStore) {
        let turns = thread.turns.reversed().prefix(24)
        history = turns.map { makeSessionResult(from: $0, threadID: thread.id, store: store) }
    }

    private func resetTransientCaptureState() {
        activeAnalysisRequestID = nil
        captureGeneration &+= 1
        analysisTask?.cancel()
        analysisTask = nil
        cancelPending()
        lastFailedCaptureTarget = nil
    }

    /// 立即跳过倒计时，马上合成高 DPI 截图并发送给 AI 模型！
    /// 若当前无待发送选区但存在上一次失败的可重试提交载荷（`lastRetryableSubmission`），自动复用并真实重新发起请求。
    func triggerNow(taskModeOverride: AITaskMode? = nil) {
        countdownTask?.cancel()
        countdownTask = nil
        guard let captureRect = pendingCaptureRect else {
            if canRetryLastAnalysis {
                retryLastAnalysis()
            }
            return
        }
        let kind = pendingCaptureKind ?? .handwrittenExpression
        let polygon = pendingHighlightPolygon
        let genAtTrigger = captureGeneration
        let requestID = UUID()
        let effectiveMode = taskModeOverride ?? selectedTaskMode
        let lockedTheme = resolveTheme(forCaptureRect: captureRect, kind: kind)
        cardTheme = lockedTheme
        activeAnalysisRequestID = requestID

        // 重置待写群组以便用户可继续书写下一道题
        pendingHandwritingUnionRect = nil
        pendingStrokeCount = 0
        pendingGroupInkColors.removeAll(keepingCapacity: true)
        lastCircleStrokeInkColor = nil
        countdownProgress = 1.0
        remainingSeconds = 0

        analysisTask?.cancel()
        analysisTask = Task { [weak self] in
            await self?.executeCaptureAndAnalyze(
                captureRect: captureRect,
                kind: kind,
                highlightPolygon: polygon,
                taskMode: effectiveMode,
                lockedTheme: lockedTheme,
                requestID: requestID,
                genAtTrigger: genAtTrigger
            )
        }
    }

    /// 失败后直接复用上一次合成的高清截图与上下文再次提交 AI 识别（无需重新框选，并校验会话归属防跨窗口串扰）。
    func retryLastAnalysis() {
        countdownTask?.cancel()
        countdownTask = nil

        if let submission = lastRetryableSubmission {
            guard submission.ownerSessionID == nil || submission.ownerSessionID == sessionID else {
                lastRetryableSubmission = nil
                return
            }
            let genAtTrigger = captureGeneration
            let requestID = UUID()
            activeAnalysisRequestID = requestID
            analysisTask?.cancel()
            analysisTask = Task { [weak self] in
                await self?.executeAnalysis(
                    using: submission,
                    requestID: requestID,
                    genAtTrigger: genAtTrigger
                )
            }
            return
        }

        if let target = lastFailedCaptureTarget {
            let genAtTrigger = captureGeneration
            let requestID = UUID()
            activeAnalysisRequestID = requestID
            let effectiveMode = selectedTaskMode
            let lockedTheme = resolveTheme(forCaptureRect: target.rect, kind: target.kind)
            cardTheme = lockedTheme
            analysisTask?.cancel()
            analysisTask = Task { [weak self] in
                await self?.executeCaptureAndAnalyze(
                    captureRect: target.rect,
                    kind: target.kind,
                    highlightPolygon: target.polygon,
                    taskMode: effectiveMode,
                    lockedTheme: lockedTheme,
                    requestID: requestID,
                    genAtTrigger: genAtTrigger
                )
            }
        }
    }

    /// 绑定当前持有 AI 协调器的编辑会话标识（防止多窗口场景下关闭窗口 B 时误清空窗口 A 的活跃识别任务）。
    @ObservationIgnored var activeSessionToken: UUID?

    /// 切换文档或离开编辑器时仅清理瞬态捕捉/倒计时/进行中任务，**绝不清空磁盘已持久化的单笔记历史对话**。
    func resetForDocumentSwitch() {
        resetTransientCaptureState()
        isConversationDrawerOpen = false
        lastRetryableSubmission = nil
        latestResult = nil
        if conversationStore == nil {
            history.removeAll()
        }
        state = .idle
    }

    /// 仅当当前 AI 协调器仍归属于指定编辑会话时才执行文档切换重置。
    func resetForDocumentSwitch(ifSessionMatches token: UUID) {
        guard activeSessionToken == token else { return }
        activeSessionToken = nil
        resetForDocumentSwitch()
    }

    /// A viewport rectangle is meaningful only on the page and at the scroll position that armed it.
    func invalidatePendingViewport() {
        if case .analyzing = state { return }
        guard pendingCaptureRect != nil || lastFailedCaptureTarget != nil else { return }
        clearResult()
    }

    /// 取消当前待触发倒计时并清除识别框高亮。
    func cancelPending() {
        captureGeneration &+= 1
        countdownTask?.cancel()
        countdownTask = nil
        pendingHandwritingUnionRect = nil
        pendingStrokeCount = 0
        pendingGroupInkColors.removeAll(keepingCapacity: true)
        lastCircleStrokeInkColor = nil
        pendingCaptureRect = nil
        pendingHighlightPolygon = nil
        pendingCaptureKind = nil
        countdownProgress = 0
        remainingSeconds = 0
        if !state.isBusy {
            state = .idle
        }
    }

    /// 关闭当前展示的 AI 结果并回到空闲态（同时清除上一次可重试载荷）。
    func clearResult() {
        activeAnalysisRequestID = nil
        captureGeneration &+= 1
        analysisTask?.cancel()
        analysisTask = nil
        cancelPending()
        lastRetryableSubmission = nil
        lastFailedCaptureTarget = nil
        latestResult = nil
        state = .idle
    }

    // MARK: - 仅取材不触发二次识别辅助（供实时讲题核对与多图取材复用）

    /// 供实时讲题核对使用的纯取材结果（不改动当前分析状态机、不触发 `reanalyzeLatest` 或二次识别计费）。
    struct CapturedTeachingMaterial: Sendable {
        var imageData: Data?
        var captureRectInViewport: CGRect
        var captureRectInContent: CGRect
        var surroundingContext: String?
        var structuredContext: String?
        var anchor: NoteAIConversationAnchor?
        var inkSources: [AIInkSource]
        var cardTheme: AIMathCardTheme
    }

    /// 仅抓取指定视口区域的图像、笔迹来源与上下文，绝不触发 `.reanalyzeLatest`、不改写 `state` 或产生网络计费。
    func captureMaterialOnly(
        viewportRect: CGRect,
        highlightPolygon: [CGPoint]? = nil,
        includeStructuredContext: Bool = true
    ) async -> CapturedTeachingMaterial {
        let contentRect = viewportToContentRectConverter?(viewportRect) ?? viewportRect
        let sources = sourceProvider?(contentRect).map { [$0] } ?? []
        let surrounding = surroundingContextProvider?()
        let anchor = currentAnchorProvider?()
        let resolvedTheme = resolveTheme(forCaptureRect: viewportRect, kind: .manualSelection)
        let structured: String?
        if includeStructuredContext, let provider = structuredContextProvider {
            structured = await provider(viewportRect)
        } else {
            structured = nil
        }
        let imageData: Data?
        if let provider = snapshotProvider {
            imageData = await provider(viewportRect, highlightPolygon)
        } else {
            imageData = nil
        }
        return CapturedTeachingMaterial(
            imageData: imageData,
            captureRectInViewport: viewportRect,
            captureRectInContent: contentRect,
            surroundingContext: surrounding,
            structuredContext: structured,
            anchor: anchor,
            inkSources: sources,
            cardTheme: resolvedTheme
        )
    }

    /// 读取已持久化的单条历史对话线程（供历史抽屉触发「继续讲解」时直接复用，不重新识别）。
    func loadPersistedThread(id: UUID) -> NoteAIConversationThread? {
        conversationStore?.loadThread(id: id)
    }

    /// 读取某历史轮次对应的压缩截图二进制数据（不触发二次截图）。
    func loadPersistedSnapshotData(for turn: NoteAIConversationTurn) -> Data? {
        guard let file = turn.snapshotFileName else { return nil }
        return conversationStore?.loadSnapshotData(relativeFileName: file)
    }

    /// 将实时讲题检查点关联写入当前笔记对话线程，供历史抽屉直接「继续讲解」。
    func attachLessonCheckpointToActiveThread(recordID: UUID, summary: String?) {
        guard let store = conversationStore, let threadID = activeThreadID else { return }
        if let updated = try? store.attachLessonCheckpoint(
            recordID: recordID,
            summary: summary,
            toThreadID: threadID,
            turnID: activeTurnID
        ) {
            conversations = updated
            if let reloaded = store.loadThread(id: threadID) {
                activeThread = reloaded
            }
        }
    }

    // MARK: - 一键贴回画布（PinnedAICard 生成）

    /// 将 `AIInkSessionResult` 转换为可持久化并随页面/章节锚定的 `PinnedAICard`（完整保留动态二维几何规格、状态与静态 SVG 兜底）。
    func makePinnedAICard(
        from sessionResult: AIInkSessionResult,
        preferredContentRect: CGRect? = nil,
        geometryState: GeometryState? = nil
    ) -> PinnedAICard {
        let cardWidth: CGFloat = 360
        let hasPlot = sessionResult.analysisResult.plotSpec?.hasRenderableContent == true
        let estimatedHeight: CGFloat = hasPlot ? 460 : min(max(CGFloat(220 + sessionResult.analysisResult.steps.count * 64), 240), 460)

        let targetRect: CGRect
        if let preferredContentRect {
            targetRect = preferredContentRect
        } else {
            let anchor = sessionResult.captureRectInContent
            targetRect = CGRect(
                x: max(16, anchor.minX),
                y: anchor.maxY + 14,
                width: cardWidth,
                height: estimatedHeight
            )
        }

        let resolvedGeoSpec = sessionResult.analysisResult.plotSpec?.geometrySpec
        let resolvedGeoState = geometryState ?? resolvedGeoSpec?.makeInitialState()
        let resolvedGeoStaticSVG: String? = {
            guard let spec = resolvedGeoSpec else { return nil }
            let state = resolvedGeoState ?? spec.makeInitialState()
            if case .success(let evaluation) = GeometryEvaluator.evaluate(spec: spec, state: state) {
                return GeometryStaticSVGRenderer.renderSVG(
                    evaluation: evaluation,
                    width: max(Double(targetRect.width), 240),
                    height: max(Double(min(targetRect.height, 340)), 180),
                    theme: sessionResult.cardTheme
                )
            }
            return sessionResult.analysisResult.plotSpec?.svgMarkup
        }()

        return PinnedAICard(
            id: UUID(),
            rect: targetRect,
            title: sessionResult.title,
            recognizedExpressionLatex: sessionResult.analysisResult.recognizedExpression,
            finalAnswerLatex: sessionResult.analysisResult.finalAnswerLatex,
            renderedHTML: sessionResult.renderedPinHTML,
            isCollapsed: false,
            createdAt: sessionResult.createdAt,
            plotSpec: sessionResult.analysisResult.plotSpec,
            parameterValues: sessionResult.analysisResult.plotSpec?.defaultParameterValues,
            cardTheme: sessionResult.cardTheme,
            geometrySpec: resolvedGeoSpec,
            geometryState: resolvedGeoState,
            geometryStaticSVG: resolvedGeoStaticSVG
        )
    }

    /// 一键触发「将当前 AI 结果贴回画布」请求（校验会话归属，防止把其他窗口的结果误贴到当前画布）。
    @discardableResult
    func pinToCanvas(
        _ sessionResult: AIInkSessionResult,
        preferredContentRect: CGRect? = nil,
        geometryState: GeometryState? = nil
    ) -> PinnedAICard {
        let card = makePinnedAICard(
            from: sessionResult,
            preferredContentRect: preferredContentRect,
            geometryState: geometryState
        )
        if sessionResult.ownerSessionID == nil || sessionResult.ownerSessionID == sessionID {
            onPinCardRequested?(card)
        }
        return card
    }

    /// 将 AI 生成的独立图像 / 动态二维几何 / SVG 图示 / 表格 / 透明印刷公式 / 变式卡封装为轻量 `PinnedAICard`（`displayMode == .standaloneAsset`），完整透传 `plotSpec`、参数值与动态几何 `geometrySpec`/`geometryState`/`geometryStaticSVG`。
    func makeStandalonePinnedAICard(
        from sessionResult: AIInkSessionResult,
        asset: AIStandaloneAsset,
        preferredContentRect: CGRect? = nil,
        geometryState: GeometryState? = nil
    ) -> PinnedAICard {
        let minW: Double = (asset.kind == .formulaBlock) ? 140 : 220
        let minH: Double = (asset.kind == .formulaBlock) ? 64 : 140
        let width = CGFloat(min(max(asset.preferredWidth, minW), 760))
        let height = CGFloat(min(max(asset.preferredHeight, minH), 760))

        let targetRect: CGRect
        if let preferredContentRect {
            targetRect = preferredContentRect
        } else {
            let anchor = sessionResult.captureRectInContent
            targetRect = CGRect(
                x: max(16, anchor.minX),
                y: anchor.maxY + 14,
                width: width,
                height: height
            )
        }

        let resolvedGeoSpec = asset.geometrySpec ?? asset.plotSpec?.geometrySpec
        let resolvedGeoState = geometryState ?? asset.geometryState ?? resolvedGeoSpec?.makeInitialState()
        let resolvedGeoStaticSVG: String? = {
            if let existing = asset.geometryStaticSVG?.trimmingCharacters(in: .whitespacesAndNewlines),
               !existing.isEmpty {
                return existing
            }
            guard let spec = resolvedGeoSpec else { return nil }
            let state = resolvedGeoState ?? spec.makeInitialState()
            if case .success(let evaluation) = GeometryEvaluator.evaluate(spec: spec, state: state) {
                return GeometryStaticSVGRenderer.renderSVG(
                    evaluation: evaluation,
                    width: max(Double(width), 240),
                    height: max(Double(height), 180),
                    theme: sessionResult.cardTheme
                )
            }
            return nil
        }()

        let resolvedTitle = asset.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return PinnedAICard(
            id: UUID(),
            rect: targetRect,
            title: resolvedTitle.isEmpty ? sessionResult.title : resolvedTitle,
            recognizedExpressionLatex: asset.sourceLatex ?? sessionResult.analysisResult.recognizedExpression,
            finalAnswerLatex: sessionResult.analysisResult.finalAnswerLatex,
            renderedHTML: asset.renderedHTML,
            isCollapsed: false,
            createdAt: sessionResult.createdAt,
            displayMode: .standaloneAsset,
            assetKind: asset.kind.rawValue,
            plotSpec: asset.plotSpec,
            parameterValues: asset.parameterValues ?? asset.plotSpec?.defaultParameterValues,
            cardTheme: sessionResult.cardTheme,
            geometrySpec: resolvedGeoSpec,
            geometryState: resolvedGeoState,
            geometryStaticSVG: resolvedGeoStaticSVG
        )
    }

    /// 将指定独立 AI 资产（函数图像 / 动态二维几何 / SVG / 表格）单独放置到当前画布（严格校验会话归属）。
    @discardableResult
    func pinStandaloneAssetToCanvas(
        _ asset: AIStandaloneAsset,
        from sessionResult: AIInkSessionResult,
        preferredContentRect: CGRect? = nil,
        geometryState: GeometryState? = nil
    ) -> PinnedAICard {
        let card = makeStandalonePinnedAICard(
            from: sessionResult,
            asset: asset,
            preferredContentRect: preferredContentRect,
            geometryState: geometryState
        )
        if sessionResult.ownerSessionID == nil || sessionResult.ownerSessionID == sessionID {
            onPinCardRequested?(card)
        }
        return card
    }

    // MARK: - 倒计时与异步分析流水线

    private func scheduleOrArmTrigger(
        captureRect: CGRect,
        kind: AICaptureGestureKind,
        isCircleGesture: Bool
    ) {
        countdownTask?.cancel()
        countdownTask = nil

        let expectedGeneration = captureGeneration
        let config = activeConfiguration
        if config.triggerMode == .manualOnly {
            countdownProgress = 0
            remainingSeconds = 0
            state = .awaitingManualTrigger(captureRect: captureRect, kind: kind)
            return
        }

        let configuredDelay = AIConfiguration.clampAutoTriggerDelay(config.autoTriggerDelaySeconds)
        // 画圈圈选节奏更干脆（上限 0.8s），手写公式严格采用配置的停顿秒数（默认 1.2s）
        let totalDelay = isCircleGesture ? min(configuredDelay, 0.8) : configuredDelay
        remainingSeconds = totalDelay
        countdownProgress = 0
        state = .countingDown(
            remainingSeconds: totalDelay,
            totalSeconds: totalDelay,
            progress: 0,
            captureRect: captureRect,
            kind: kind
        )

        let clock = ContinuousClock()
        let start = clock.now
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let self, self.captureGeneration == expectedGeneration else { return }
                let elapsed = start.duration(to: clock.now)
                let elapsedSec = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                let remain = max(0, totalDelay - elapsedSec)
                let progress = min(max(elapsedSec / max(totalDelay, 0.05), 0), 1)
                self.remainingSeconds = remain
                self.countdownProgress = progress
                self.state = .countingDown(
                    remainingSeconds: remain,
                    totalSeconds: totalDelay,
                    progress: progress,
                    captureRect: captureRect,
                    kind: kind
                )
                if remain <= 0.005 {
                    guard self.captureGeneration == expectedGeneration else { return }
                    self.triggerNow()
                    return
                }
            }
        }
    }

    private func clearPendingCaptureIfMatches(generation genAtTrigger: UInt64) {
        guard captureGeneration == genAtTrigger else { return }
        pendingCaptureRect = nil
        pendingHighlightPolygon = nil
        pendingCaptureKind = nil
    }

    private func executeCaptureAndAnalyze(
        captureRect: CGRect,
        kind: AICaptureGestureKind,
        highlightPolygon: [CGPoint]?,
        taskMode: AITaskMode,
        lockedTheme: AIMathCardTheme,
        requestID: UUID,
        genAtTrigger: UInt64
    ) async {
        guard !Task.isCancelled, activeAnalysisRequestID == requestID else { return }
        lastFailedCaptureTarget = (captureRect, kind, highlightPolygon)
        if captureGeneration == genAtTrigger {
            cardTheme = lockedTheme
            state = .capturing(captureRect: captureRect)
        }

        let contentRect = viewportToContentRectConverter?(captureRect) ?? captureRect
        let sources = sourceProvider?(contentRect).map { [$0] } ?? []
        let context = surroundingContextProvider?()
        let anchor = currentAnchorProvider?()
        let structuredContext = await structuredContextProvider?(captureRect)
        let capturedData: Data?
        if let provider = snapshotProvider {
            capturedData = await provider(captureRect, highlightPolygon)
        } else {
            capturedData = nil
        }

        // 修复 N7a：所有异步截图返回后（包含返回 nil 的失败分支）必须先核验取消态与请求 ID，严禁旧任务覆盖新结果！
        guard !Task.isCancelled, activeAnalysisRequestID == requestID else { return }

        guard let pngData = capturedData, !pngData.isEmpty else {
            clearPendingCaptureIfMatches(generation: genAtTrigger)
            if captureGeneration == genAtTrigger || !state.isCountingDown {
                state = .failed("无法截取当前画布区域图像，请稍后重试。")
            }
            return
        }

        let submission = AIRetryableSubmission(
            imagePNGData: pngData,
            captureRectInViewport: captureRect,
            captureRectInContent: contentRect,
            captureKind: kind,
            highlightPolygon: highlightPolygon,
            surroundingContext: context,
            structuredContext: structuredContext,
            ownerSessionID: sessionID,
            inkSources: sources,
            taskMode: taskMode,
            cardTheme: lockedTheme,
            anchor: anchor,
            targetThreadID: nil,
            appendsToActiveThread: false
        )
        // 缓存可重试载荷：即便后续网络/模型返回 HTTP 503 或超时，点「重新识别」仍可直接复用本次截图重发
        if captureGeneration == genAtTrigger {
            lastRetryableSubmission = submission
            lastFailedCaptureTarget = nil
        }

        await executeAnalysis(using: submission, requestID: requestID, genAtTrigger: genAtTrigger)
    }

    private func executeAnalysis(
        using submission: AIRetryableSubmission,
        requestID: UUID,
        genAtTrigger: UInt64
    ) async {
        guard !Task.isCancelled, activeAnalysisRequestID == requestID else { return }
        let captureRect = submission.captureRectInViewport
        let resolvedTheme = submission.cardTheme
        if captureGeneration == genAtTrigger {
            cardTheme = resolvedTheme
            state = .analyzing(captureRect: captureRect)
        }

        let config = activeConfiguration
        let apiKey: String
        do {
            apiKey = try keychain.loadAPIKey(for: config.keychainAccount) ?? ""
        } catch {
            guard !Task.isCancelled, activeAnalysisRequestID == requestID else { return }
            clearPendingCaptureIfMatches(generation: genAtTrigger)
            if captureGeneration == genAtTrigger || !state.isCountingDown {
                state = .failed("读取 Keychain 密钥失败：\(error.localizedDescription)")
            }
            return
        }

        let captureHint: String
        switch submission.captureKind {
        case .circleToSolve:
            captureHint = "图中青色圈线标出了关注重点。"
        case .handwrittenExpression:
            captureHint = "图中为用户手写的数学表达式或公式。"
        case .manualSelection:
            captureHint = "图中为用户框选的数学内容。"
        }
        let userInstruction: String
        if let custom = submission.customInstruction, !custom.isEmpty {
            userInstruction = "\(captureHint) 补充要求：\(custom)"
        } else {
            userInstruction = captureHint
        }

        let preferredIntent: AIAnalysisIntent?
        switch submission.taskMode {
        case .concise:
            preferredIntent = nil
        case .plotOnly:
            preferredIntent = .plot
        case .detailed:
            preferredIntent = .solve
        case .grade:
            preferredIntent = .grade
        case .practice:
            preferredIntent = .practice
        case .typeset:
            preferredIntent = .typeset
        }

        var resolvedStructuredContext = submission.structuredContext
        if resolvedStructuredContext == nil, let provider = structuredContextProvider {
            resolvedStructuredContext = await provider(submission.captureRectInViewport)
            guard !Task.isCancelled, activeAnalysisRequestID == requestID else { return }
        }

        let payload = AIVisionRequestPayload(
            imagePNGData: submission.imagePNGData,
            userInstruction: userInstruction,
            preferredIntent: preferredIntent,
            surroundingContext: submission.surroundingContext,
            taskMode: submission.taskMode,
            previousResultSummary: submission.previousResultSummary,
            structuredContext: resolvedStructuredContext
        )

        let startedClock = ContinuousClock().now
        do {
            let analysis = try await client.analyze(configuration: config, apiKey: apiKey, payload: payload)
            guard !Task.isCancelled, activeAnalysisRequestID == requestID else { return }

            let elapsedDur = startedClock.duration(to: ContinuousClock().now)
            let elapsedSec = Double(elapsedDur.components.seconds) + Double(elapsedDur.components.attoseconds) / 1e18

            let renderedHTML = AIMathCardRenderer.renderHTML(
                result: analysis,
                assetPaths: Self.bundledAssetPaths,
                theme: resolvedTheme,
                includeActionBar: true,
                includeCardHeader: false
            )
            let renderedPinHTML = AIMathCardRenderer.renderHTML(
                result: analysis,
                assetPaths: Self.bundledAssetPaths,
                theme: resolvedTheme,
                includeActionBar: false,
                includeCardHeader: false
            )

            let turnID = UUID()
            let now = Date()
            let effectiveAnchor = submission.anchor ?? currentAnchorProvider?()
            let questionLabel: String = {
                if let custom = submission.customInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                    return custom
                }
                let rec = analysis.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rec.isEmpty { return rec }
                return "\(submission.captureKind.displayLabel) · \(submission.taskMode.capsuleLabel)"
            }()

            var persistedThreadID: UUID? = submission.appendsToActiveThread ? (submission.targetThreadID ?? activeThreadID) : nil

            if let store = conversationStore {
                let suggestedTitle: String = {
                    if let plotTitle = analysis.plotSpec?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !plotTitle.isEmpty {
                        return plotTitle
                    }
                    let sum = analysis.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sum.isEmpty { return String(sum.prefix(28)) }
                    let rec = analysis.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rec.isEmpty { return String(rec.prefix(28)) }
                    return questionLabel
                }()

                let turn = NoteAIConversationTurn(
                    id: turnID,
                    createdAt: now,
                    question: questionLabel,
                    taskMode: submission.taskMode,
                    captureKindRaw: submission.captureKind.rawValue,
                    anchor: effectiveAnchor,
                    captureRectInViewport: submission.captureRectInViewport,
                    captureRectInContent: submission.captureRectInContent,
                    snapshotFileName: nil,
                    analysisResult: analysis,
                    renderedHTML: renderedHTML,
                    renderedPinHTML: renderedPinHTML,
                    elapsedSeconds: elapsedSec,
                    cardTheme: resolvedTheme
                )
                if let saved = try? store.appendTurn(
                    turn,
                    toThreadID: persistedThreadID,
                    suggestedTitle: suggestedTitle,
                    snapshotImageData: submission.imagePNGData
                ) {
                    persistedThreadID = saved.thread.id
                    activeThreadID = saved.thread.id
                    activeThread = saved.thread
                    activeTurnID = turnID
                    conversations = saved.index
                }
            }

            let sessionResult = AIInkSessionResult(
                id: turnID,
                createdAt: now,
                captureKind: submission.captureKind,
                captureRectInViewport: submission.captureRectInViewport,
                captureRectInContent: submission.captureRectInContent,
                snapshotPNGData: submission.imagePNGData,
                analysisResult: analysis,
                renderedHTML: renderedHTML,
                renderedPinHTML: renderedPinHTML,
                assetBaseURL: Bundle.main.resourceURL,
                ownerSessionID: submission.ownerSessionID ?? sessionID,
                inkSources: submission.inkSources,
                elapsedSeconds: elapsedSec,
                cardTheme: resolvedTheme,
                threadID: persistedThreadID,
                turnID: turnID,
                anchor: effectiveAnchor,
                question: questionLabel
            )

            latestResult = sessionResult
            if var updatedRetry = lastRetryableSubmission {
                updatedRetry.structuredContext = resolvedStructuredContext
                updatedRetry.anchor = effectiveAnchor
                updatedRetry.targetThreadID = persistedThreadID
                lastRetryableSubmission = updatedRetry
            }
            history.insert(sessionResult, at: 0)
            if history.count > 24 {
                history.removeLast(history.count - 24)
            }
            // 修复 N7b：仅当待捕捉代次未前进时才清理选区，绝不抹除用户在等待期间新写的下一道题选区！
            clearPendingCaptureIfMatches(generation: genAtTrigger)
            if captureGeneration == genAtTrigger || !state.isCountingDown {
                state = .completed(sessionResult)
            }
            onAnalysisCompleted?(sessionResult)
        } catch {
            guard !Task.isCancelled, activeAnalysisRequestID == requestID else { return }
            // 仅当未开启新题时清空旧选区高亮，保留 lastRetryableSubmission 供用户一键「重新识别」
            clearPendingCaptureIfMatches(generation: genAtTrigger)
            if captureGeneration == genAtTrigger || !state.isCountingDown {
                state = .failed(error.localizedDescription)
            }
        }
    }

    private func expandedSafeRect(
        from rect: CGRect,
        padding: CGFloat,
        minSize: CGSize,
        in bounds: CGRect
    ) -> CGRect {
        var expanded = rect.insetBy(dx: -padding, dy: -padding)
        if expanded.width < minSize.width {
            let extra = (minSize.width - expanded.width) * 0.5
            expanded = expanded.insetBy(dx: -extra, dy: 0)
        }
        if expanded.height < minSize.height {
            let extra = (minSize.height - expanded.height) * 0.5
            expanded = expanded.insetBy(dx: 0, dy: -extra)
        }
        let clamped = expanded.intersection(bounds)
        return clamped.isNull || clamped.isEmpty ? bounds : clamped
    }

    // MARK: - 高 DPI 合成截图工具（支持 WKWebView HTML 课件与 OwlLuna 纸张/PDF 页）

    /// 将底层 `WKWebView` 截图 + 固定 AI 卡片 + 上层 `PKDrawing` 笔迹 + 记忆胶带 + 文本框 + 圈选高亮合成为高 DPI PNG（默认 2x）。
    static func compositeHTMLSnapshot(
        webView: WKWebView,
        drawing: PKDrawing,
        scrollLayout: CoursewareScrollLayout? = nil,
        anchorTransform: InkAnchorTransform,
        captureViewportRect: CGRect,
        highlightPolygon: [CGPoint]? = nil,
        tapes: [TapeAnnotation] = [],
        textBoxes: [TextAnnotation] = [],
        pinnedCardLayerView: UIView? = nil,
        scale: CGFloat = 2.0
    ) async -> Data? {
        // 圈选和墨迹在画布坐标，WKSnapshot 的裁切框在缩放前的网页局部坐标。
        let validRect = captureViewportRect.intersection(webView.frame)
        guard !validRect.isNull, validRect.width >= 4, validRect.height >= 4 else { return nil }

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = webView.convert(validRect, from: webView.superview).intersection(webView.bounds)
        snapConfig.snapshotWidth = NSNumber(value: Double(validRect.width * scale))

        let webImage: UIImage?
        do {
            webImage = try await webView.takeSnapshot(configuration: snapConfig)
        } catch {
            webImage = nil
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: validRect.size, format: format)
        let composed = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: validRect.size))

            // 1. 底层 HTML 课件高清画面
            webImage?.draw(in: CGRect(origin: .zero, size: validRect.size))

            // 1.5 固定 AI 卡片层（位于笔迹之下）
            if let pinnedCardLayerView, !pinnedCardLayerView.subviews.isEmpty {
                ctx.cgContext.saveGState()
                ctx.cgContext.translateBy(x: -validRect.minX, y: -validRect.minY)
                pinnedCardLayerView.drawHierarchy(in: pinnedCardLayerView.bounds, afterScreenUpdates: false)
                ctx.cgContext.restoreGState()
            }

            // 2. 上层单引擎同源矢量笔迹（转换到视口坐标系再对齐至裁切原点，与书写时 100% 同源不发淡）
            if !drawing.strokes.isEmpty {
                let shiftedTransform = anchorTransform.contentToScreen.concatenating(
                    CGAffineTransform(translationX: -validRect.minX, y: -validRect.minY)
                )
                UnifiedInkRenderer.draw(
                    drawing: drawing,
                    transform: shiftedTransform,
                    visibleRect: CGRect(origin: .zero, size: validRect.size),
                    in: ctx.cgContext,
                    scrollLayout: scrollLayout
                )
            }

            // 2.5 记忆胶带与文本框批注
            let targetBounds = CGRect(origin: .zero, size: validRect.size)
            for tape in tapes {
                let projectedRect = scrollLayout?.displayed(tape.rect, id: tape.id) ?? tape.rect
                let shifted = projectedRect.applying(anchorTransform.contentToScreen)
                    .offsetBy(dx: -validRect.minX, dy: -validRect.minY)
                guard shifted.intersects(targetBounds) else { continue }
                ctx.cgContext.saveGState()
                if let clip = scrollLayout?.clip(for: tape.id) {
                    guard !clip.isEmpty else { ctx.cgContext.restoreGState(); continue }
                    ctx.cgContext.clip(to: clip.applying(anchorTransform.contentToScreen).offsetBy(dx: -validRect.minX, dy: -validRect.minY))
                }
                TapeStyleRenderer.draw(style: tape.style, isRevealed: tape.isRevealed, in: ctx.cgContext, rect: shifted)
                ctx.cgContext.restoreGState()
            }

            let canvasZoom = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
            for box in textBoxes {
                let projectedRect = scrollLayout?.displayed(box.rect, id: box.id) ?? box.rect
                let shifted = projectedRect.applying(anchorTransform.contentToScreen)
                    .offsetBy(dx: -validRect.minX, dy: -validRect.minY)
                guard shifted.intersects(targetBounds) else { continue }
                ctx.cgContext.saveGState()
                if let clip = scrollLayout?.clip(for: box.id) {
                    guard !clip.isEmpty else { ctx.cgContext.restoreGState(); continue }
                    ctx.cgContext.clip(to: clip.applying(anchorTransform.contentToScreen).offsetBy(dx: -validRect.minX, dy: -validRect.minY))
                }
                let cardPath = UIBezierPath(roundedRect: shifted, cornerRadius: 8)
                if let bg = box.backgroundColor {
                    bg.uiColor.setFill()
                    cardPath.fill()
                }
                let scaledFontSize = max(8, CGFloat(box.fontSize) * canvasZoom)
                let font: UIFont = box.isBold
                    ? .boldSystemFont(ofSize: scaledFontSize)
                    : .systemFont(ofSize: scaledFontSize)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byWordWrapping
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: box.textColor.uiColor,
                    .paragraphStyle: paragraph
                ]
                (box.text as NSString).draw(in: shifted.insetBy(dx: 8, dy: 6), withAttributes: attrs)
                ctx.cgContext.restoreGState()
            }

            // 3. 若为画圈圈选，绘制柔和青蓝圈选提示线帮助视觉大模型聚焦重点
            if let polygon = highlightPolygon, polygon.count >= 3 {
                ctx.cgContext.saveGState()
                let path = UIBezierPath()
                for (index, pt) in polygon.enumerated() {
                    let local = CGPoint(x: pt.x - validRect.minX, y: pt.y - validRect.minY)
                    if index == 0 { path.move(to: local) } else { path.addLine(to: local) }
                }
                path.close()
                UIColor(red: 0.07, green: 0.72, blue: 0.84, alpha: 0.55).setStroke()
                path.lineWidth = 2.5
                path.setLineDash([6, 4], count: 2, phase: 0)
                path.stroke()
                ctx.cgContext.restoreGState()
            }
        }
        return composed.pngData()
    }

    /// 兼容 OwlLuna 原生纸张 / PDF 页面视图的高 DPI 合成截图工具。
    static func compositeNativeViewSnapshot(
        sourceView: UIView,
        extraDrawing: PKDrawing? = nil,
        captureViewportRect: CGRect,
        highlightPolygon: [CGPoint]? = nil,
        scale: CGFloat = 2.0
    ) -> Data? {
        let validRect = captureViewportRect.intersection(sourceView.bounds)
        guard !validRect.isNull, validRect.width >= 4, validRect.height >= 4 else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: validRect.size, format: format)
        let composed = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: validRect.size))

            ctx.cgContext.saveGState()
            ctx.cgContext.translateBy(x: -validRect.minX, y: -validRect.minY)
            sourceView.drawHierarchy(in: sourceView.bounds, afterScreenUpdates: false)
            ctx.cgContext.restoreGState()

            if let extraDrawing, !extraDrawing.strokes.isEmpty {
                let inkImg = extraDrawing.image(from: validRect, scale: scale)
                inkImg.draw(in: CGRect(origin: .zero, size: validRect.size))
            }

            if let polygon = highlightPolygon, polygon.count >= 3 {
                let path = UIBezierPath()
                for (index, pt) in polygon.enumerated() {
                    let local = CGPoint(x: pt.x - validRect.minX, y: pt.y - validRect.minY)
                    if index == 0 { path.move(to: local) } else { path.addLine(to: local) }
                }
                path.close()
                UIColor(red: 0.07, green: 0.72, blue: 0.84, alpha: 0.55).setStroke()
                path.lineWidth = 2.5
                path.setLineDash([6, 4], count: 2, phase: 0)
                path.stroke()
            }
        }
        return composed.pngData()
    }

    /// 离线将独立 AI 函数图像 / 动态二维几何 / SVG 图示 / 表格 HTML 光栅化为高清 `UIImage`（供纸张/PDF 编辑器直接贴入页面；几何卡等待同版 `frameReady` 并支持静态兜底绝不贴白图）。
    func renderHTMLToImage(
        html: String,
        targetWidth: CGFloat = 380,
        maxHeight: CGFloat = 680,
        geometrySpec: GeometrySpec? = nil,
        geometryState: GeometryState? = nil,
        theme: AIMathCardTheme? = nil
    ) async -> UIImage? {
        let rasterizer = AICardSnapshotRasterizer()
        return await rasterizer.renderToImage(
            html: html,
            baseURL: Bundle.main.resourceURL,
            width: max(targetWidth, 220),
            maxHeight: max(maxHeight, 160),
            timeoutSeconds: 6.0,
            expectedGeometryRevision: geometryState?.revision ?? (geometrySpec != nil ? 0 : nil),
            fallbackGeometrySpec: geometrySpec,
            fallbackGeometryState: geometryState,
            theme: theme ?? activeCardTheme
        )
    }
}

// MARK: - 离线 AI 卡片高清光栅化器（将离线 KaTeX / function-plot / JSXGraph HTML 渲染为高清 UIImage）

private final class WeakRasterScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// 离屏渲染 `AIMathCardRenderer` / `GeometryRuntimeTemplate` 生成的离线 HTML 为高清 Retina `UIImage`（供贴入 PDF/纸张笔记或导出使用）。
/// 每次调用均分配独立单次会话（支持安全并发/重入），对动态二维几何卡严格等待同版本 `frameReady` 后再截帧，并在超时/进程退出/离线资源缺失时回退静态矢量渲染，绝不贴白图。
@MainActor
final class AICardSnapshotRasterizer: NSObject {
    private var activeSessions: [UUID: SingleCardRasterSession] = [:]

    func renderToImage(
        html: String,
        baseURL: URL? = Bundle.main.resourceURL,
        width: CGFloat = 360,
        maxHeight: CGFloat = 1400,
        timeoutSeconds: TimeInterval = 5.0,
        expectedGeometryRevision: Int? = nil,
        fallbackGeometrySpec: GeometrySpec? = nil,
        fallbackGeometryState: GeometryState? = nil,
        theme: AIMathCardTheme = .light
    ) async -> UIImage? {
        let sessionID = UUID()
        let session = SingleCardRasterSession(
            width: max(width, 220),
            maxHeight: max(maxHeight, 160),
            timeoutSeconds: max(timeoutSeconds, 1.0),
            expectedGeometryRevision: expectedGeometryRevision,
            fallbackGeometrySpec: fallbackGeometrySpec,
            fallbackGeometryState: fallbackGeometryState,
            theme: theme
        )
        activeSessions[sessionID] = session
        defer { activeSessions.removeValue(forKey: sessionID) }

        return await withTaskCancellationHandler {
            await session.run(html: html, baseURL: baseURL)
        } onCancel: {
            Task { @MainActor in
                session.cancel()
            }
        }
    }
}

@MainActor
private final class SingleCardRasterSession: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private static let aiCardHandlerName = "inkBridgeAICard"

    private let targetWidth: CGFloat
    private let maxHeight: CGFloat
    private let timeoutSeconds: TimeInterval
    private let expectedGeometryRevision: Int?
    private let fallbackGeometrySpec: GeometrySpec?
    private let fallbackGeometryState: GeometryState?
    private let theme: AIMathCardTheme

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var didFinish = false
    private var expectsGeometryFrameReady = false
    private var hasReceivedGeometryFrameReady = false
    private var latestGeometryFrameRevision: Int = -1
    private var frameReadyWaiters: [CheckedContinuation<Bool, Never>] = []
    private var hasRegisteredHandlers = false

    init(
        width: CGFloat,
        maxHeight: CGFloat = 1400,
        timeoutSeconds: TimeInterval,
        expectedGeometryRevision: Int? = nil,
        fallbackGeometrySpec: GeometrySpec? = nil,
        fallbackGeometryState: GeometryState? = nil,
        theme: AIMathCardTheme = .light
    ) {
        self.targetWidth = width
        self.maxHeight = maxHeight
        self.timeoutSeconds = timeoutSeconds
        self.expectedGeometryRevision = expectedGeometryRevision
        self.fallbackGeometrySpec = fallbackGeometrySpec
        self.fallbackGeometryState = fallbackGeometryState
        self.theme = theme
        super.init()
    }

    func run(html: String, baseURL: URL?) async -> UIImage? {
        if Task.isCancelled { return nil }
        expectsGeometryFrameReady = fallbackGeometrySpec != nil
            || expectedGeometryRevision != nil
            || html.contains("InkBridgeGeometryRuntime")
            || html.contains("inkBridgeGeometry")

        // 若为几何卡且离线 JSXGraph 资源缺失，直接静态矢量兜底渲染，绝不访问 CDN 或贴白图
        if expectsGeometryFrameReady,
           !LessonGeometryBridgeCoordinator.hasBundledJSXGraphAssets(),
           let fallback = makeStaticGeometryFallbackImage() {
            return fallback
        }

        return await withCheckedContinuation { continuation in
            if didFinish {
                continuation.resume(returning: nil)
                return
            }
            self.continuation = continuation

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = true
            let proxy = WeakRasterScriptMessageProxy(target: self)
            config.userContentController.add(proxy, name: Self.aiCardHandlerName)
            config.userContentController.add(proxy, name: LessonGeometryBridgeCoordinator.sharedMessageHandlerName)
            hasRegisteredHandlers = true

            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: targetWidth, height: min(600, maxHeight)), configuration: config)
            wv.navigationDelegate = self
            wv.overrideUserInterfaceStyle = (theme == .dark ? .dark : .light)
            wv.isOpaque = false
            wv.backgroundColor = .clear
            self.webView = wv

            let timeoutMs = Int(timeoutSeconds * 1000)
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(timeoutMs))
                guard !Task.isCancelled, let self else { return }
                self.finish(with: self.makeStaticGeometryFallbackImage())
            }

            wv.loadHTMLString(html, baseURL: baseURL)
        }
    }

    func cancel() {
        finish(with: nil)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let activeWebView = webView, message.webView === activeWebView, message.frameInfo.isMainFrame else {
            return
        }
        if message.name == LessonGeometryBridgeCoordinator.sharedMessageHandlerName {
            handleGeometryBridgeMessage(body: message.body)
            return
        }
        guard message.name == Self.aiCardHandlerName, let dict = message.body as? [String: Any] else { return }
        if (dict["source"] as? String) == "InkBridgeGeometry" {
            handleGeometryBridgeMessage(body: dict)
            return
        }
        let action = (dict["action"] as? String) ?? ""
        if action == "frameReady" || action == "resizeSettled" {
            let rev = (dict["revision"] as? NSNumber)?.intValue ?? latestGeometryFrameRevision
            markFrameReady(revision: rev)
        }
    }

    private func handleGeometryBridgeMessage(body: Any) {
        let dict: [String: Any]
        if let rawDict = body as? [String: Any] {
            dict = rawDict
        } else if let str = body as? String,
                  let data = str.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            dict = obj
        } else {
            return
        }
        let msgType = (dict["type"] as? String) ?? ""
        guard msgType == GeometryBridgeMessageType.frameReady.rawValue else { return }
        let payload = dict["payload"] as? [String: Any]
        let rev = (payload?["revision"] as? NSNumber)?.intValue
            ?? (dict["baseRevision"] as? NSNumber)?.intValue
            ?? 0
        markFrameReady(revision: rev)
    }

    private func markFrameReady(revision: Int) {
        let requiredRevision = expectedGeometryRevision ?? 0
        guard revision >= requiredRevision else { return }
        latestGeometryFrameRevision = max(latestGeometryFrameRevision, revision)
        hasReceivedGeometryFrameReady = true
        let waiters = frameReadyWaiters
        frameReadyWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    private func waitForGeometryFrameReady(timeoutMs: Int) async -> Bool {
        if hasReceivedGeometryFrameReady {
            return true
        }
        return await withCheckedContinuation { continuation in
            frameReadyWaiters.append(continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(timeoutMs))
                guard let self else { return }
                let waiters = self.frameReadyWaiters
                self.frameReadyWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume(returning: self.hasReceivedGeometryFrameReady)
                }
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "file" || scheme == "about" || scheme == "data" || scheme == "blob" {
            return .allow
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !didFinish else { return }
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            guard let self, let wv = self.webView else { return }
            if self.expectsGeometryFrameReady {
                // 动态几何卡：等待首次同版 frameReady（最多 1.8s）
                _ = await self.waitForGeometryFrameReady(timeoutMs: 1800)
            } else {
                // 留出 180ms 给离线 KaTeX 与 function-plot SVG 排版渲染完成
                try? await Task.sleep(for: .milliseconds(180))
            }
            guard !Task.isCancelled, !self.didFinish else { return }

            let rawHeight = (try? await wv.evaluateJavaScript("Math.ceil(Math.max(document.documentElement.scrollHeight, document.body.scrollHeight))") as? Double) ?? 320
            guard !Task.isCancelled, !self.didFinish else { return }
            let height = CGFloat(min(max(rawHeight, 140), Double(self.maxHeight)))
            wv.frame = CGRect(x: 0, y: 0, width: self.targetWidth, height: height)
            wv.layoutIfNeeded()

            if self.expectsGeometryFrameReady {
                // 调整到最终尺寸后重置 frameReady 标记，等待同一版本二次重排完成再截图
                self.hasReceivedGeometryFrameReady = false
                let resizeArgs: [String: Any] = ["w": Int(self.targetWidth.rounded()), "h": Int(height.rounded())]
                let resizeScript = """
                if (typeof window.__inkBridgeGeometryCommitResize === 'function') {
                  window.__inkBridgeGeometryCommitResize(w, h);
                } else if (typeof window.__inkBridgePlotCommitResize === 'function') {
                  window.__inkBridgePlotCommitResize(w, h);
                } else {
                  window.dispatchEvent(new Event('resize'));
                }
                """
                wv.callAsyncJavaScript(resizeScript, arguments: resizeArgs, in: nil, in: .page, completionHandler: nil)
                let frameConfirmed = await self.waitForGeometryFrameReady(timeoutMs: 1400)
                guard !Task.isCancelled, !self.didFinish else { return }
                if !frameConfirmed, let fallback = self.makeStaticGeometryFallbackImage(height: height) {
                    self.finish(with: fallback)
                    return
                }
            } else {
                _ = try? await wv.evaluateJavaScript("window.dispatchEvent(new Event('resize'));")
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled, !self.didFinish else { return }
            }

            let snapConfig = WKSnapshotConfiguration()
            snapConfig.rect = CGRect(x: 0, y: 0, width: self.targetWidth, height: height)
            snapConfig.snapshotWidth = NSNumber(value: Double(self.targetWidth * 2.0))
            snapConfig.afterScreenUpdates = true
            let image = try? await wv.takeSnapshot(configuration: snapConfig)
            if let image, image.size.width > 1, image.size.height > 1 {
                self.finish(with: image)
            } else {
                self.finish(with: self.makeStaticGeometryFallbackImage(height: height))
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(with: makeStaticGeometryFallbackImage())
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(with: makeStaticGeometryFallbackImage())
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(with: makeStaticGeometryFallbackImage())
    }

    private func makeStaticGeometryFallbackImage(height: CGFloat? = nil) -> UIImage? {
        guard let spec = fallbackGeometrySpec,
              let bridge = LessonGeometryBridgeCoordinator(
                cardID: "raster-fallback",
                spec: spec,
                initialState: fallbackGeometryState
              ) else {
            return nil
        }
        let h = min(max(height ?? 320, 180), maxHeight)
        return bridge.renderStaticFallbackImage(size: CGSize(width: targetWidth, height: h), theme: theme)
    }

    private func finish(with image: UIImage?) {
        guard !didFinish else { return }
        didFinish = true
        timeoutTask?.cancel()
        timeoutTask = nil
        settleTask?.cancel()
        settleTask = nil
        let waiters = frameReadyWaiters
        frameReadyWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: false)
        }
        if let wv = webView {
            wv.callAsyncJavaScript(
                "if (typeof window.__inkBridgeGeometryDestroy === 'function') { window.__inkBridgeGeometryDestroy(); }",
                arguments: [:],
                in: nil,
                in: .page
            ) { _ in }
            if hasRegisteredHandlers {
                hasRegisteredHandlers = false
                wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.aiCardHandlerName)
                wv.configuration.userContentController.removeScriptMessageHandler(forName: LessonGeometryBridgeCoordinator.sharedMessageHandlerName)
            }
            wv.stopLoading()
            wv.navigationDelegate = nil
        }
        webView = nil
        let cont = continuation
        continuation = nil
        cont?.resume(returning: image)
    }
}

// MARK: - SwiftUI 离线 AI 数学解析卡片视图（自动桥接 inkBridgeAICard 按钮动作）

/// 卡片内操作按钮回调动作（与 `AIMathCardRenderer` 内置操作栏严格对齐）。
enum AIMathCardWebAction: Hashable, Sendable {
    case pin
    case copy(latex: String)
    case close
}

/// 供 `ios-ui` 直接嵌入浮窗/侧边面板的离线 KaTeX + function-plot 高清数学卡片 SwiftUI 视图。
struct OfflineMathCardWebView: UIViewRepresentable {
    let html: String
    var baseURL: URL? = Bundle.main.resourceURL
    var onAction: ((AIMathCardWebAction) -> Void)?

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var loadedHTMLHash: Int = 0
        var onAction: ((AIMathCardWebAction) -> Void)?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "inkBridgeAICard",
                  let dict = message.body as? [String: Any],
                  let action = dict["action"] as? String else { return }
            switch action {
            case "pin":
                onAction?(.pin)
            case "copy":
                let latex = (dict["latex"] as? String) ?? ""
                UIPasteboard.general.string = latex
                onAction?(.copy(latex: latex))
            case "close":
                onAction?(.close)
            default:
                break
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.onAction = onAction
        return coordinator
    }

    func makeUIView(context: Context) -> WKWebView {
        let ucc = WKUserContentController()
        ucc.add(context.coordinator, name: "inkBridgeAICard")
        let config = WKWebViewConfiguration()
        config.userContentController = ucc
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onAction = onAction
        let nextHash = html.hashValue
        guard context.coordinator.loadedHTMLHash != nextHash else { return }
        context.coordinator.loadedHTMLHash = nextHash
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "inkBridgeAICard")
    }
}
