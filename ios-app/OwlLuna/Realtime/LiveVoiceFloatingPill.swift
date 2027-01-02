import InkBridgeKit
import SwiftUI
import UIKit

// MARK: - 悬浮微囊状态语义解析（纯函数，确保静音绝不遮蔽在途思考/落笔/播报状态）

enum LiveVoicePillStatusTone: Equatable, Sendable {
    case accent
    case danger
    case warning
    case aiCyan
    case neutral
}

struct LiveVoicePillStatusPresentation: Equatable, Sendable {
    let label: String
    let tone: LiveVoicePillStatusTone
    let showsActiveMeter: Bool

    static func resolve(
        isTextOnlySession: Bool,
        isMuted: Bool,
        isWritingInk: Bool,
        isSpeechDetected: Bool,
        state: RealtimeConnectionState,
        isPushToTalkMode: Bool = false,
        isPushToTalkActive: Bool = false,
        isPushToTalkCancelling: Bool = false
    ) -> LiveVoicePillStatusPresentation {
        if isPushToTalkActive {
            return isPushToTalkCancelling
                ? .init(label: "松开取消", tone: .danger, showsActiveMeter: false)
                : .init(label: "松开发送", tone: .aiCyan, showsActiveMeter: true)
        }
        if isTextOnlySession {
            if state == .thinking {
                return .init(label: "思考中", tone: .accent, showsActiveMeter: true)
            }
            if isWritingInk {
                return .init(label: "落笔中", tone: .accent, showsActiveMeter: true)
            }
            return .init(label: "文字模式", tone: .accent, showsActiveMeter: false)
        }
        // 在途落笔、思考、播报优先级高于麦克风静音提示：静音只停收新麦，绝不掩盖正在运行的任务。
        if isWritingInk {
            return .init(label: "落笔中", tone: .accent, showsActiveMeter: true)
        }
        switch state {
        case .connecting, .reconnecting:
            return .init(label: "连接中", tone: .warning, showsActiveMeter: true)
        case .thinking:
            return .init(label: "思考中", tone: .accent, showsActiveMeter: true)
        case .speaking:
            return .init(label: "播报中", tone: .aiCyan, showsActiveMeter: true)
        case .connected, .listening:
            if isPushToTalkMode && isMuted {
                return .init(label: "按住说话", tone: .neutral, showsActiveMeter: false)
            }
            if isMuted {
                return .init(label: "已静音", tone: .danger, showsActiveMeter: false)
            }
            return .init(label: isSpeechDetected ? "识别中" : "聆听中", tone: .aiCyan, showsActiveMeter: true)
        case .failed:
            return .init(label: "实时语音", tone: .danger, showsActiveMeter: false)
        case .idle, .disconnected:
            return .init(label: "实时语音", tone: .neutral, showsActiveMeter: false)
        }
    }
}

// MARK: - 微信式「按住说话，松手发送 / 上滑 >= 48pt 取消」纯函数状态机

struct LiveVoicePushToTalkGestureStateMachine: Equatable, Sendable {
    /// 上滑取消阈值（48pt）。
    static let cancelSlideThreshold: CGFloat = 48.0
    /// 闲置胶囊区分“轻点展开控制条”与“按住说话”的最小按住时长（秒）。
    static let idleHoldMinDuration: TimeInterval = 0.16

    enum ReleaseOutcome: Equatable, Sendable {
        case none
        case send
        case cancel
        case shortTap
    }

    private(set) var isPressing: Bool = false
    private(set) var isCancelling: Bool = false
    private(set) var startedAt: Date?

    mutating func begin(now: Date = Date()) {
        isPressing = true
        isCancelling = false
        startedAt = now
    }

    /// 根据垂直拖拽位移（向上为负值）实时更新取消态；返回是否跨越 48pt 阈值。
    @discardableResult
    mutating func updateVerticalTranslation(_ dy: CGFloat) -> Bool {
        guard isPressing else { return false }
        let nextCancelling = dy <= -Self.cancelSlideThreshold
        let changed = (nextCancelling != isCancelling)
        isCancelling = nextCancelling
        return changed
    }

    mutating func finish(
        allowShortTap: Bool = false,
        now: Date = Date()
    ) -> ReleaseOutcome {
        guard isPressing else { return .none }
        let wasCancelling = isCancelling
        let elapsed = startedAt.map { now.timeIntervalSince($0) } ?? 0
        isPressing = false
        isCancelling = false
        startedAt = nil
        if wasCancelling {
            return .cancel
        }
        if allowShortTap && elapsed < Self.idleHoldMinDuration {
            return .shortTap
        }
        return .send
    }
}

// MARK: - 悬浮微囊自由拖动位置模型、安全区几何钳制、持久化与长按手势状态机

/// 归一化胶囊位置（相对安全可移动区域 `[0, 1] × [0, 1]`，默认左下角 `(0, 1)`）。
struct LiveVoicePillNormalizedPosition: Codable, Equatable, Sendable {
    var rx: Double
    var ry: Double

    static let defaultBottomLeading = LiveVoicePillNormalizedPosition(rx: 0.0, ry: 1.0)

    init(rx: Double, ry: Double) {
        self.rx = rx
        self.ry = ry
    }

    func clamped() -> LiveVoicePillNormalizedPosition {
        let safeX = rx.isFinite ? min(1.0, max(0.0, rx)) : Self.defaultBottomLeading.rx
        let safeY = ry.isFinite ? min(1.0, max(0.0, ry)) : Self.defaultBottomLeading.ry
        return LiveVoicePillNormalizedPosition(rx: safeX, ry: safeY)
    }

    func isNearDefault(tolerance: Double = 0.008) -> Bool {
        let c = clamped()
        return abs(c.rx - Self.defaultBottomLeading.rx) <= tolerance
            && abs(c.ry - Self.defaultBottomLeading.ry) <= tolerance
    }
}

/// 纯函数安全区几何计算器：兼容横竖屏、iPad 分屏 / Stage Manager、外接投屏裁剪与胶囊动态伸缩。
enum LiveVoicePillPlacementGeometry {
    static let defaultEdgePadding = EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16)
    static let snapToDefaultRadius: CGFloat = 22

    /// 计算主胶囊左上角在当前舞台安全区内的合法活动矩形（绝不裁切、绝不遮挡顶部系统状态栏或底部 Home Indicator）。
    static func movableOriginRect(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        pillSize: CGSize,
        edgePadding: EdgeInsets = defaultEdgePadding
    ) -> CGRect {
        let safeW = max(0, containerSize.width)
        let safeH = max(0, containerSize.height)
        let clampedPillW = max(0, pillSize.width)
        let clampedPillH = max(0, pillSize.height)

        let minX = max(0, safeAreaInsets.leading + edgePadding.leading)
        let maxX = max(minX, safeW - safeAreaInsets.trailing - edgePadding.trailing - clampedPillW)
        let minY = max(0, safeAreaInsets.top + edgePadding.top)
        let maxY = max(minY, safeH - safeAreaInsets.bottom - edgePadding.bottom - clampedPillH)

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 由归一化位置还原为当前容器内严格安全钳制的左上角坐标。
    static func resolvedOrigin(
        for normalized: LiveVoicePillNormalizedPosition,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        pillSize: CGSize,
        edgePadding: EdgeInsets = defaultEdgePadding
    ) -> CGPoint {
        let c = normalized.clamped()
        let rect = movableOriginRect(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            pillSize: pillSize,
            edgePadding: edgePadding
        )
        return CGPoint(
            x: rect.minX + CGFloat(c.rx) * rect.width,
            y: rect.minY + CGFloat(c.ry) * rect.height
        )
    }

    /// 将任意拖动中的左上角坐标钳制在安全区合法活动矩形内。
    static func clampedOrigin(
        _ origin: CGPoint,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        pillSize: CGSize,
        edgePadding: EdgeInsets = defaultEdgePadding
    ) -> CGPoint {
        let rect = movableOriginRect(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            pillSize: pillSize,
            edgePadding: edgePadding
        )
        let x = origin.x.isFinite ? min(rect.maxX, max(rect.minX, origin.x)) : rect.minX
        let y = origin.y.isFinite ? min(rect.maxY, max(rect.minY, origin.y)) : rect.maxY
        return CGPoint(x: x, y: y)
    }

    /// 将当前安全区内左上角坐标反算为归一化位置 `(rx, ry)`，供跨横竖屏/分屏/投屏尺寸持久化记忆。
    static func normalizedPosition(
        fromOrigin origin: CGPoint,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        pillSize: CGSize,
        edgePadding: EdgeInsets = defaultEdgePadding
    ) -> LiveVoicePillNormalizedPosition {
        let rect = movableOriginRect(
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            pillSize: pillSize,
            edgePadding: edgePadding
        )
        let clamped = clampedOrigin(
            origin,
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            pillSize: pillSize,
            edgePadding: edgePadding
        )
        let rx: Double = rect.width > 0.5 ? Double((clamped.x - rect.minX) / rect.width) : 0.0
        let ry: Double = rect.height > 0.5 ? Double((clamped.y - rect.minY) / rect.height) : 1.0
        return LiveVoicePillNormalizedPosition(rx: rx, ry: ry).clamped()
    }

    /// 判断当前拖动位置是否已进入左下角默认归位磁吸半径。
    static func snapsToDefault(
        origin: CGPoint,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        pillSize: CGSize,
        edgePadding: EdgeInsets = defaultEdgePadding,
        snapRadius: CGFloat = snapToDefaultRadius
    ) -> Bool {
        let defaultOrigin = resolvedOrigin(
            for: .defaultBottomLeading,
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            pillSize: pillSize,
            edgePadding: edgePadding
        )
        return hypot(origin.x - defaultOrigin.x, origin.y - defaultOrigin.y) <= max(0, snapRadius)
    }

    /// 根据水平位置自动决定副条（字幕/进度/快捷输入）对齐边，靠右时向左延展防溢出。
    static func auxiliaryAlignment(for normalized: LiveVoicePillNormalizedPosition) -> HorizontalAlignment {
        normalized.clamped().rx > 0.62 ? .trailing : .leading
    }

    /// 当胶囊位于上半屏靠顶区域时，副条自动改为向主胶囊下方展开，防止顶出顶部安全区。
    static func expandsAuxiliaryBelow(for normalized: LiveVoicePillNormalizedPosition) -> Bool {
        normalized.clamped().ry < 0.34
    }

    /// 在保持主胶囊视觉位置严格锚定于 `capsuleOrigin` 的前提下，计算包含上方/下方副条在内的整个 VStack 左上角坐标，并做安全边界防裁切保护。
    static func resolvedStackOrigin(
        capsuleOrigin: CGPoint,
        capsuleSize: CGSize,
        totalStackSize: CGSize,
        auxiliaryAlignment: HorizontalAlignment,
        expandsBelow: Bool,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        edgePadding: EdgeInsets = defaultEdgePadding
    ) -> CGPoint {
        let extraW = max(0, totalStackSize.width - capsuleSize.width)
        let extraH = max(0, totalStackSize.height - capsuleSize.height)
        let rawX = (auxiliaryAlignment == .trailing) ? (capsuleOrigin.x - extraW) : capsuleOrigin.x
        let rawY = expandsBelow ? capsuleOrigin.y : (capsuleOrigin.y - extraH)
        return clampedOrigin(
            CGPoint(x: rawX, y: rawY),
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            pillSize: totalStackSize,
            edgePadding: edgePadding
        )
    }
}

/// HTML 课件页 Skydive 悬浮胶囊位置 `UserDefaults` 持久化仓库。
struct LiveVoicePillPositionStore {
    static let htmlStorageKey = "inkbridge.liveVoice.pillPosition.html.v1"

    let defaults: UserDefaults
    let storageKey: String

    init(defaults: UserDefaults = .standard, storageKey: String = htmlStorageKey) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    func load() -> LiveVoicePillNormalizedPosition {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(LiveVoicePillNormalizedPosition.self, from: data),
              decoded.rx.isFinite,
              decoded.ry.isFinite else {
            return .defaultBottomLeading
        }
        return decoded.clamped()
    }

    func hasCustomPosition() -> Bool {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(LiveVoicePillNormalizedPosition.self, from: data),
              decoded.rx.isFinite,
              decoded.ry.isFinite else {
            return false
        }
        return !decoded.isNearDefault()
    }

    func save(_ position: LiveVoicePillNormalizedPosition) {
        let clamped = position.clamped()
        if clamped.isNearDefault() {
            reset()
            return
        }
        if let data = try? JSONEncoder().encode(clamped) {
            defaults.set(data, forKey: storageKey)
        }
    }

    func reset() {
        defaults.removeObject(forKey: storageKey)
    }
}

/// 长按拖动与短按按钮防误触纯状态机（支持完整自动化单元测试覆盖）。
struct LiveVoicePillDragStateMachine: Equatable, Sendable {
    static let defaultLongPressDuration: TimeInterval = 0.32
    static let preActivationMaxMovement: CGFloat = 10.0
    static let postDragTapCooldown: TimeInterval = 0.18

    enum Phase: Equatable, Sendable {
        case idle
        case pressing(startedAt: Date, initialPoint: CGPoint)
        case dragging(startOrigin: CGPoint, currentOrigin: CGPoint)
    }

    let longPressDuration: TimeInterval
    let preActivationMaxMovement: CGFloat
    let postDragTapCooldown: TimeInterval

    private(set) var phase: Phase = .idle
    private(set) var suppressButtonTapsUntil: Date = .distantPast

    init(
        longPressDuration: TimeInterval = defaultLongPressDuration,
        preActivationMaxMovement: CGFloat = preActivationMaxMovement,
        postDragTapCooldown: TimeInterval = postDragTapCooldown
    ) {
        self.longPressDuration = max(0.05, longPressDuration)
        self.preActivationMaxMovement = max(1.0, preActivationMaxMovement)
        self.postDragTapCooldown = max(0.0, postDragTapCooldown)
    }

    var isDragging: Bool {
        if case .dragging = phase { return true }
        return false
    }

    var activeDragOrigin: CGPoint? {
        if case .dragging(_, let current) = phase { return current }
        return nil
    }

    func blocksButtonTap(at now: Date = Date()) -> Bool {
        isDragging || now < suppressButtonTapsUntil
    }

    mutating func beginPress(at point: CGPoint, now: Date = Date()) {
        phase = .pressing(startedAt: now, initialPoint: point)
    }

    /// 长按尚未激活前若手指偏移超过容差则取消长按，防止正常点击微晃误入拖动。
    @discardableResult
    mutating func updatePreActivationMove(to point: CGPoint) -> Bool {
        guard case .pressing(_, let initial) = phase else { return false }
        if hypot(point.x - initial.x, point.y - initial.y) > preActivationMaxMovement {
            phase = .idle
            return true
        }
        return false
    }

    /// 长按时长达标时正式切入自由拖动模式（返回值 `true` 时宿主应触发 `.medium` 触感反馈与 1.04x 抬升）。
    @discardableResult
    mutating func activateLongPressIfReady(currentOrigin: CGPoint, now: Date = Date()) -> Bool {
        guard case .pressing(let startedAt, _) = phase else { return false }
        guard now.timeIntervalSince(startedAt) >= longPressDuration else { return false }
        phase = .dragging(startOrigin: currentOrigin, currentOrigin: currentOrigin)
        return true
    }

    /// 直接进入自由拖动（供 SwiftUI `LongPressGesture(minimumDuration: 0.32)` 触发后同步状态）。
    mutating func activateDrag(fromOrigin origin: CGPoint) {
        phase = .dragging(startOrigin: origin, currentOrigin: origin)
    }

    /// 拖动过程中实时按安全区钳制更新位置。
    @discardableResult
    mutating func updateDrag(
        translation: CGSize,
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        pillSize: CGSize,
        edgePadding: EdgeInsets = LiveVoicePillPlacementGeometry.defaultEdgePadding
    ) -> CGPoint? {
        guard case .dragging(let startOrigin, _) = phase else { return nil }
        let candidate = CGPoint(
            x: startOrigin.x + translation.width,
            y: startOrigin.y + translation.height
        )
        let clamped = LiveVoicePillPlacementGeometry.clampedOrigin(
            candidate,
            containerSize: containerSize,
            safeAreaInsets: safeAreaInsets,
            pillSize: pillSize,
            edgePadding: edgePadding
        )
        phase = .dragging(startOrigin: startOrigin, currentOrigin: clamped)
        return clamped
    }

    /// 结束触控：
    /// - 若未满长按阈值（短按），静默返回 `nil` 且**不设置**点击冷却，保障按钮短按 100% 灵敏无延迟；
    /// - 若处于自由拖动，返回钳制后的归一化位置（落入左下角磁吸区自动归位默认），并开启 180ms 防误触冷却拦截松手残余 tap。
    mutating func endInteraction(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        pillSize: CGSize,
        edgePadding: EdgeInsets = LiveVoicePillPlacementGeometry.defaultEdgePadding,
        snapRadius: CGFloat = LiveVoicePillPlacementGeometry.snapToDefaultRadius,
        now: Date = Date()
    ) -> LiveVoicePillNormalizedPosition? {
        switch phase {
        case .idle:
            return nil
        case .pressing:
            phase = .idle
            return nil
        case .dragging(_, let currentOrigin):
            phase = .idle
            suppressButtonTapsUntil = now.addingTimeInterval(postDragTapCooldown)
            if LiveVoicePillPlacementGeometry.snapsToDefault(
                origin: currentOrigin,
                containerSize: containerSize,
                safeAreaInsets: safeAreaInsets,
                pillSize: pillSize,
                edgePadding: edgePadding,
                snapRadius: snapRadius
            ) {
                return .defaultBottomLeading
            }
            return LiveVoicePillPlacementGeometry.normalizedPosition(
                fromOrigin: currentOrigin,
                containerSize: containerSize,
                safeAreaInsets: safeAreaInsets,
                pillSize: pillSize,
                edgePadding: edgePadding
            )
        }
    }

    mutating func cancelInteraction(now: Date = Date()) {
        let wasDragging = isDragging
        phase = .idle
        if wasDragging {
            suppressButtonTapsUntil = now.addingTimeInterval(postDragTapCooldown)
        }
    }
}

// MARK: - 供 HTML 课件页一行接入的长按拖动安全区容器（空白区 100% 透传，绝不泄入外接投屏）

/// 可复用的全舞台自由定位 Skydive 悬浮微囊容器：
/// - 默认精确停靠左下角（与原 `.overlay(alignment: .bottomLeading).padding(16)` 逐像素一致）；
/// - 长按主胶囊 0.32s 触发中度轻触感与 1.04x 柔影抬升，可在安全区内任意自由拖动，松手自动钳制并持久化归一化位置 `(rx, ry)`；
/// - 适配横竖屏切换、iPad 分屏缩窄、外接投屏裁剪与胶囊动态伸缩；
/// - 拖回左下角磁吸锚点或双击胶囊左侧微点握把即可平滑复位回左下角；
/// - 正常短按按钮 0 延迟灵敏响应，拖动期间与松手瞬间彻底屏蔽按钮误触；舞台空白区域 100% 透传点击与 Apple Pencil 书写。
struct DraggableLiveVoicePillOverlay: View {
    @Bindable var controller: LiveVoiceSessionController
    var compact: Bool = false
    var storageKey: String = LiveVoicePillPositionStore.htmlStorageKey
    var edgePadding: EdgeInsets = LiveVoicePillPlacementGeometry.defaultEdgePadding
    var defaults: UserDefaults = .standard
    var includeMountProbe: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var normalizedPosition: LiveVoicePillNormalizedPosition = .defaultBottomLeading
    @State private var dragMachine = LiveVoicePillDragStateMachine()
    @State private var isHoveringDefaultSnap = false
    @State private var measuredCapsuleSize: CGSize = CGSize(width: 118, height: 36)
    @State private var measuredTotalStackSize: CGSize = CGSize(width: 118, height: 36)
    @State private var hasLoadedPersistedPosition = false

    private static let stageCoordinateSpaceName = "inkbridge.liveVoice.dragStage"

    private var store: LiveVoicePillPositionStore {
        LiveVoicePillPositionStore(defaults: defaults, storageKey: storageKey)
    }

    var body: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size
            let safeInsets = proxy.safeAreaInsets
            let defaultOrigin = LiveVoicePillPlacementGeometry.resolvedOrigin(
                for: .defaultBottomLeading,
                containerSize: containerSize,
                safeAreaInsets: safeInsets,
                pillSize: measuredCapsuleSize,
                edgePadding: edgePadding
            )
            let capsuleOrigin = dragMachine.activeDragOrigin
                ?? LiveVoicePillPlacementGeometry.resolvedOrigin(
                    for: normalizedPosition,
                    containerSize: containerSize,
                    safeAreaInsets: safeInsets,
                    pillSize: measuredCapsuleSize,
                    edgePadding: edgePadding
                )
            let liveNormalized = dragMachine.isDragging
                ? LiveVoicePillPlacementGeometry.normalizedPosition(
                    fromOrigin: capsuleOrigin,
                    containerSize: containerSize,
                    safeAreaInsets: safeInsets,
                    pillSize: measuredCapsuleSize,
                    edgePadding: edgePadding
                )
                : normalizedPosition
            let auxiliaryAlignment = LiveVoicePillPlacementGeometry.auxiliaryAlignment(for: liveNormalized)
            let expandsBelow = LiveVoicePillPlacementGeometry.expandsAuxiliaryBelow(for: liveNormalized)
            let stackOrigin = LiveVoicePillPlacementGeometry.resolvedStackOrigin(
                capsuleOrigin: capsuleOrigin,
                capsuleSize: measuredCapsuleSize,
                totalStackSize: measuredTotalStackSize,
                auxiliaryAlignment: auxiliaryAlignment,
                expandsBelow: expandsBelow,
                containerSize: containerSize,
                safeAreaInsets: safeInsets,
                edgePadding: edgePadding
            )

            ZStack(alignment: .topLeading) {
                // 拖动且已偏离默认左下角时，在左下角淡现极克制虚线归位锚点（零文字、零 emoji、透传点击）
                if dragMachine.isDragging && !normalizedPosition.isNearDefault() || isHoveringDefaultSnap {
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isHoveringDefaultSnap ? IBColor.accent : IBColor.line,
                            style: StrokeStyle(lineWidth: isHoveringDefaultSnap ? 1.5 : 1.0, dash: [4, 4])
                        )
                        .background(
                            Capsule(style: .continuous)
                                .fill(isHoveringDefaultSnap ? IBColor.accentSoft.opacity(0.65) : IBColor.surface.opacity(0.28))
                        )
                        .frame(width: measuredCapsuleSize.width, height: measuredCapsuleSize.height)
                        .offset(x: defaultOrigin.x, y: defaultOrigin.y)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                LiveVoiceFloatingPill(
                    controller: controller,
                    compact: compact,
                    showsDragHandle: true,
                    isBeingDragged: dragMachine.isDragging,
                    auxiliaryAlignment: auxiliaryAlignment,
                    expandsAuxiliaryBelow: expandsBelow,
                    includeMountProbe: includeMountProbe,
                    shouldSuppressButtonTap: { dragMachine.blocksButtonTap() },
                    onDoubleTapResetPosition: {
                        resetToDefaultPosition()
                    },
                    onCapsuleSizeChange: { size in
                        if size.width > 10 && size.height > 10 {
                            measuredCapsuleSize = size
                        }
                    },
                    capsuleDragCoordinator: .init(
                        coordinateSpaceName: Self.stageCoordinateSpaceName,
                        longPressDuration: LiveVoicePillDragStateMachine.defaultLongPressDuration,
                        onLongPressActivated: {
                            guard !dragMachine.isDragging, !controller.isPushToTalkActive else { return }
                            let startOrigin = LiveVoicePillPlacementGeometry.resolvedOrigin(
                                for: normalizedPosition,
                                containerSize: containerSize,
                                safeAreaInsets: safeInsets,
                                pillSize: measuredCapsuleSize,
                                edgePadding: edgePadding
                            )
                            let generator = UIImpactFeedbackGenerator(style: .medium)
                            generator.prepare()
                            generator.impactOccurred()
                            withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                                dragMachine.activateDrag(fromOrigin: startOrigin)
                            }
                        },
                        onDragChanged: { translation in
                            guard dragMachine.isDragging else { return }
                            if let updated = dragMachine.updateDrag(
                                translation: translation,
                                containerSize: containerSize,
                                safeAreaInsets: safeInsets,
                                pillSize: measuredCapsuleSize,
                                edgePadding: edgePadding
                            ) {
                                let hovering = LiveVoicePillPlacementGeometry.snapsToDefault(
                                    origin: updated,
                                    containerSize: containerSize,
                                    safeAreaInsets: safeInsets,
                                    pillSize: measuredCapsuleSize,
                                    edgePadding: edgePadding
                                )
                                if hovering != isHoveringDefaultSnap {
                                    isHoveringDefaultSnap = hovering
                                    if hovering {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                    }
                                }
                            }
                        },
                        onDragEnded: {
                            let finalNormalized = dragMachine.endInteraction(
                                containerSize: containerSize,
                                safeAreaInsets: safeInsets,
                                pillSize: measuredCapsuleSize,
                                edgePadding: edgePadding
                            )
                            isHoveringDefaultSnap = false
                            if let finalNormalized {
                                store.save(finalNormalized)
                                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                                    normalizedPosition = finalNormalized
                                }
                            }
                        }
                    )
                )
                .onGeometryChange(for: CGSize.self) { itemProxy in
                    itemProxy.size
                } action: { newSize in
                    if newSize.width > 10 && newSize.height > 10 {
                        measuredTotalStackSize = newSize
                    }
                }
                .offset(x: stackOrigin.x, y: stackOrigin.y)
            }
            .coordinateSpace(name: Self.stageCoordinateSpaceName)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            if !hasLoadedPersistedPosition {
                hasLoadedPersistedPosition = true
                normalizedPosition = store.load()
            }
        }
    }

    private func resetToDefaultPosition() {
        guard !normalizedPosition.isNearDefault() else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        store.reset()
        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
            normalizedPosition = .defaultBottomLeading
        }
    }
}

// MARK: - 克制纸墨液态玻璃实时语音悬浮微囊（零无意义 HUD、零 emoji、零焦点抢占）

/// 编辑器左下角常驻极简语音入口与实时协同微囊：
/// - 闲置态：单枚 36pt 清透玻璃触发胶囊 + 轻点可展开快捷口令输入框（安静环境或调试可直测「写个 1+2=3」立即落笔）；
/// - 活跃态：原位平滑展开为单行控制胶囊（实时 4 柱声纹 + 简短中文态 + 实时字幕开关 + 快捷口令 + 静音 + 扬声器 + 结束）；
/// - 字幕/操作提示：检测到人声或正在识别时实时呈现「你说的话 → 思考/执行 → 已落笔/已下发」；关闭字幕后仅隐藏正常字幕，始终保留真实报错与一键重试；
/// - 配合 `DraggableLiveVoicePillOverlay` 支持长按 0.32s 自由拖动换位与双击微点握把复位。
struct LiveVoiceFloatingPill: View {
    struct CapsuleDragCoordinator {
        let coordinateSpaceName: String
        let longPressDuration: TimeInterval
        let onLongPressActivated: () -> Void
        let onDragChanged: (CGSize) -> Void
        let onDragEnded: () -> Void
    }

    @Bindable var controller: LiveVoiceSessionController
    var compact: Bool = false
    var showsDragHandle: Bool = false
    var isBeingDragged: Bool = false
    var auxiliaryAlignment: HorizontalAlignment = .leading
    var expandsAuxiliaryBelow: Bool = false
    var includeMountProbe: Bool = false
    var shouldSuppressButtonTap: (() -> Bool)? = nil
    var onDoubleTapResetPosition: (() -> Void)? = nil
    var onCapsuleSizeChange: ((CGSize) -> Void)? = nil
    var capsuleDragCoordinator: CapsuleDragCoordinator? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showQuickInput: Bool = false
    @State private var quickCommandText: String = ""
    @State private var pttGestureMachine = LiveVoicePushToTalkGestureStateMachine()
    @FocusState private var isQuickInputFocused: Bool
    @GestureState private var isDragSequenceActive: Bool = false

    private var isTapSuppressed: Bool {
        isBeingDragged || (shouldSuppressButtonTap?() ?? false)
    }

    private func performInteractiveAction(_ action: () -> Void) {
        guard !isTapSuppressed else { return }
        action()
    }

    var body: some View {
        VStack(alignment: auxiliaryAlignment, spacing: 6) {
            if !expandsAuxiliaryBelow {
                auxiliaryContentStack
            }

            // 主胶囊（单一持久玻璃表面原位平滑伸缩，严禁在 iPadOS 27 Metal/WKWebView 上拆建 .glassEffect 引发闪屏）
            mainCapsuleWithDragSupport

            if expandsAuxiliaryBelow {
                auxiliaryContentStack
            }
        }
        .onAppear {
            controller.syncSubtitlePreferenceFromStore()
        }
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.isActive)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.state)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.isMuted)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.voiceInputMode)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.isPushToTalkActive)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.isPushToTalkCancelling)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.activeActionHint)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.userLiveTranscript)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.assistantLiveTranscript)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.showSubtitles)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.lastError)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.pipelineProgressText)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: showQuickInput)
        .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: isBeingDragged)
        .onChange(of: isDragSequenceActive) { _, isActive in
            if !isActive, isBeingDragged {
                capsuleDragCoordinator?.onDragEnded()
            }
        }
    }

    @ViewBuilder
    private var auxiliaryContentStack: some View {
        let slideEdge: Edge = expandsAuxiliaryBelow ? .top : .bottom
        let stripTransition = AnyTransition.opacity.combined(with: .move(edge: slideEdge))

        // 0. 微信式「按住说话」声波液态玻璃浮层（最高优先显示，实时响应上滑 >= 48pt 切红警示态）
        if controller.isPushToTalkActive {
            pushToTalkWaveformOverlay
                .transition(stripTransition)
        } else if let error = controller.lastError, !error.isEmpty {
            // 1. 错误提示条始终展示（不受关闭字幕影响），附带一键重试与关闭
            errorNoticeStrip(error)
                .transition(stripTransition)
        } else if let pipelineText = controller.pipelineProgressText, !pipelineText.isEmpty {
            // 1.5 多步/循环/自检流水线极简进度条（零 emoji、单行液态玻璃，附一键中止按钮）
            pipelineProgressStrip(pipelineText)
                .transition(stripTransition)
        } else if let hint = controller.activeActionHint, !hint.isEmpty {
            // 2. 动作与切换结果提示（如“已自动切至流式极速模式”“正在书写”“已落笔（12 笔）”）
            captionStrip(prefix: nil, text: hint, tint: IBColor.accent, translucent: false)
                .transition(stripTransition)
        } else if controller.isActive, controller.showSubtitles {
            // 3. 实时字幕微条：你说的话（半透明实时字幕）→ 思考中 → AI 回复
            if !controller.userLiveTranscript.isEmpty && (controller.isSpeechDetected || controller.state == .listening || controller.state == .thinking) {
                captionStrip(
                    prefix: controller.state == .thinking ? "思考中" : "你",
                    text: controller.userLiveTranscript,
                    tint: controller.state == .thinking ? IBColor.accent : IBColor.aiCyan,
                    translucent: true
                )
                .transition(stripTransition)
            } else if !controller.assistantLiveTranscript.isEmpty {
                captionStrip(
                    prefix: nil,
                    text: controller.assistantLiveTranscript,
                    tint: IBColor.textSecondary,
                    translucent: false
                )
                .transition(stripTransition)
            } else if controller.state == .thinking {
                captionStrip(
                    prefix: nil,
                    text: "正在思考并生成动作…",
                    tint: IBColor.accent,
                    translucent: true
                )
                .transition(stripTransition)
            } else if controller.isSpeechDetected && !controller.isMuted {
                captionStrip(
                    prefix: nil,
                    text: "正在识别你的语音…",
                    tint: IBColor.aiCyan,
                    translucent: true
                )
                .transition(stripTransition)
            }
        }

        // 4. 极简快捷口令输入条（仅由用户主动点开，提交后自动收起并释放焦点；不挂长按拖动手势以免干扰选词）
        if showQuickInput {
            quickCommandBar
                .transition(stripTransition)
        }
    }

    // MARK: - 单一持久液态玻璃主胶囊（零拆建、零背景闪白、支持长按拖动抬升）

    private var isCapsuleExpanded: Bool {
        controller.isActive || controller.state == .connecting
    }

    @ViewBuilder
    private var mainCapsuleWithDragSupport: some View {
        let measured = mainCapsule
            .background {
                if includeMountProbe {
                    LiveVoiceEntryMountProbe(controller: controller)
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { size in
                onCapsuleSizeChange?(size)
            }

        if let drag = capsuleDragCoordinator {
            measured.simultaneousGesture(
                LongPressGesture(
                    minimumDuration: drag.longPressDuration,
                    maximumDistance: LiveVoicePillDragStateMachine.preActivationMaxMovement
                )
                .sequenced(
                    before: DragGesture(
                        minimumDistance: 0,
                        coordinateSpace: .named(drag.coordinateSpaceName)
                    )
                )
                .updating($isDragSequenceActive) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    switch value {
                    case .first:
                        break
                    case .second(true, let dragValue):
                        drag.onLongPressActivated()
                        if let dragValue {
                            drag.onDragChanged(dragValue.translation)
                        }
                    case .second(false, _):
                        break
                    }
                }
                .onEnded { _ in
                    drag.onDragEnded()
                }
            )
        } else {
            measured
        }
    }

    private var mainCapsule: some View {
        HStack(spacing: 0) {
            if showsDragHandle {
                LiveVoiceDragHandleGlyph(
                    color: isBeingDragged ? IBColor.accent : IBColor.textTertiary.opacity(0.75)
                )
                .frame(width: 10, height: 14)
                .padding(.leading, 8)
                .padding(.trailing, 2)
                .frame(height: 36)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    performInteractiveAction {
                        onDoubleTapResetPosition?()
                    }
                }
                .accessibilityLabel("长按拖动换位，双击归位左下角")
            }

            if isCapsuleExpanded {
                activeCapsuleContent
            } else {
                idleCapsuleContent
            }
        }
        .frame(height: 36)
        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
        .overlay(
            Capsule().stroke(
                isBeingDragged
                    ? IBColor.accent.opacity(0.55)
                    : (isCapsuleExpanded ? statusTintColor.opacity(0.32) : IBColor.lineHairline),
                lineWidth: isBeingDragged ? 1.25 : 1
            )
        )
        .scaleEffect(isBeingDragged ? 1.04 : 1.0)
        .shadow(
            color: Color.black.opacity(isBeingDragged ? 0.16 : 0.0),
            radius: isBeingDragged ? 14 : 0,
            x: 0,
            y: isBeingDragged ? 6 : 0
        )
    }

    // MARK: - 闲置态内芯（默认支持微信式按住即说 + 短按展开控制条 + 快捷口令入口）

    private var idleCapsuleContent: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                LiveVoiceMicGlyph(
                    isMuted: false,
                    color: controller.isPushToTalkCancelling
                        ? IBColor.danger
                        : (controller.isPushToTalkActive ? IBColor.aiCyan : IBColor.textPrimary)
                )
                .frame(width: 15, height: 15)
                if !compact {
                    Text(
                        controller.isPushToTalkActive
                            ? (controller.isPushToTalkCancelling ? "松开取消" : "松开发送")
                            : (controller.voiceInputMode == .pushToTalk ? "按住说话" : "实时语音")
                    )
                    .font(IBFont.caption)
                    .foregroundStyle(
                        controller.isPushToTalkCancelling
                            ? IBColor.danger
                            : (controller.isPushToTalkActive ? IBColor.aiCyan : IBColor.textPrimary)
                    )
                    .lineLimit(1)
                }
            }
            .padding(.leading, showsDragHandle ? 6 : (compact ? 10 : 12))
            .padding(.trailing, compact ? 10 : 12)
            .frame(minWidth: compact ? 42 : 96)
            .frame(height: 36)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !isBeingDragged else { return }
                        if !pttGestureMachine.isPressing {
                            pttGestureMachine.begin()
                            if controller.voiceInputMode == .pushToTalk {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                controller.beginPushToTalk()
                            }
                        }
                        if controller.voiceInputMode == .pushToTalk {
                            let crossed = pttGestureMachine.updateVerticalTranslation(value.translation.height)
                            if crossed {
                                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                            }
                            controller.updatePushToTalkCancelling(pttGestureMachine.isCancelling)
                        }
                    }
                    .onEnded { _ in
                        guard pttGestureMachine.isPressing else { return }
                        let outcome = pttGestureMachine.finish(allowShortTap: true)
                        if controller.voiceInputMode == .pushToTalk {
                            switch outcome {
                            case .shortTap:
                                // 短按轻点：取消本次空录音，保持会话展开待命，便于用户切换模式或查看状态
                                controller.endPushToTalk(cancelled: true)
                                if !controller.isActive && controller.state != .connecting {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    controller.toggleSession()
                                }
                            case .cancel:
                                controller.endPushToTalk(cancelled: true)
                            case .send:
                                controller.endPushToTalk(cancelled: false)
                            case .none:
                                break
                            }
                        } else if outcome != .none {
                            performInteractiveAction {
                                UISelectionFeedbackGenerator().selectionChanged()
                                controller.toggleSession()
                            }
                        }
                    }
            )
            .accessibilityLabel(controller.voiceInputMode == .pushToTalk ? "按住说话，松开发送；轻点展开语音控制" : "开启实时语音看屏协同")

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 14)

            Button {
                performInteractiveAction {
                    UISelectionFeedbackGenerator().selectionChanged()
                    toggleQuickInput()
                }
            } label: {
                LiveVoiceKeyboardGlyph(
                    color: showQuickInput ? IBColor.accent : IBColor.textSecondary
                )
                .frame(width: 15, height: 15)
                .frame(width: 30, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showQuickInput ? "收起快捷口令输入" : "展开快捷口令输入")
        }
    }

    // MARK: - 活跃态单行控制内芯（微信式按住说话大热区 + 一键切自由对话）

    private var activeCapsuleContent: some View {
        let presentation = statusPresentation
        let isPTTMode = (controller.voiceInputMode == .pushToTalk && !controller.isTextOnlySession)
        return HStack(spacing: 6) {
            if isPTTMode {
                // 微信式「按住说话」大热区按钮（按下即震动收音，松手发送，上滑 >= 48pt 取消）
                pushToTalkHoldButton
            } else {
                Button {
                    performInteractiveAction {
                        if controller.state == .speaking {
                            controller.interruptNow()
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        LiveVoiceMeterGlyph(
                            level: (controller.isMuted && !presentation.showsActiveMeter) ? 0 : controller.micLevel,
                            state: controller.state,
                            isWriting: controller.isWritingInk,
                            tint: statusTintColor
                        )
                        .frame(width: 18, height: 14)

                        Text(presentation.label)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textPrimary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(controller.state == .speaking ? "轻点立即打断播报" : presentation.label)
            }

            if isPTTMode && (controller.state == .thinking || controller.state == .speaking || controller.isWritingInk) {
                Button {
                    performInteractiveAction {
                        if controller.state == .speaking {
                            controller.interruptNow()
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        LiveVoiceMeterGlyph(
                            level: controller.micLevel,
                            state: controller.state,
                            isWriting: controller.isWritingInk,
                            tint: statusTintColor
                        )
                        .frame(width: 14, height: 12)
                        Text(presentation.label)
                            .font(IBFont.caption2)
                            .foregroundStyle(statusTintColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(Capsule().fill(statusTintColor.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(controller.state == .speaking ? "轻点立即打断播报" : presentation.label)
            }

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 14)

            // 语音模式切换：微信式「按住说话」 <-> 「自由对话」
            if !controller.isTextOnlySession {
                Button {
                    performInteractiveAction {
                        UISelectionFeedbackGenerator().selectionChanged()
                        controller.toggleVoiceInputMode()
                    }
                } label: {
                    LiveVoiceInputModeGlyph(
                        isPushToTalk: controller.voiceInputMode == .pushToTalk,
                        color: controller.voiceInputMode == .pushToTalk ? IBColor.accent : IBColor.aiCyan
                    )
                    .frame(width: 15, height: 15)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle().fill(
                            controller.voiceInputMode == .pushToTalk
                                ? IBColor.accentSoft
                                : IBColor.aiSoft
                        )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    controller.voiceInputMode == .pushToTalk
                        ? "切换为自由对话模式"
                        : "切换为按住说话模式"
                )
            }

            // 实时字幕开关（会话中一键开关并同步持久化）
            Button {
                performInteractiveAction {
                    UISelectionFeedbackGenerator().selectionChanged()
                    controller.toggleSubtitles()
                }
            } label: {
                LiveVoiceSubtitleGlyph(
                    isEnabled: controller.showSubtitles,
                    color: controller.showSubtitles ? IBColor.aiCyan : IBColor.textTertiary
                )
                .frame(width: 15, height: 15)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(controller.showSubtitles ? IBColor.aiSoft : .clear)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.showSubtitles ? "关闭实时字幕" : "开启实时字幕")

            // 快捷口令输入开关
            Button {
                performInteractiveAction {
                    UISelectionFeedbackGenerator().selectionChanged()
                    toggleQuickInput()
                }
            } label: {
                LiveVoiceKeyboardGlyph(
                    color: showQuickInput ? IBColor.accent : IBColor.textSecondary
                )
                .frame(width: 15, height: 15)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(showQuickInput ? IBColor.accentSoft : .clear)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showQuickInput ? "收起快捷口令输入" : "输入快捷口令")

            // 自由对话模式与纯文字模式保留原麦克风开关按钮；按住说话模式由左侧大热区按钮直接控制收音
            if !isPTTMode {
                Button {
                    performInteractiveAction {
                        UISelectionFeedbackGenerator().selectionChanged()
                        controller.toggleMute()
                    }
                } label: {
                    LiveVoiceMicGlyph(
                        isMuted: controller.isMuted,
                        color: controller.isMuted ? IBColor.danger : IBColor.textSecondary
                    )
                    .frame(width: 15, height: 15)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle().fill(controller.isMuted ? IBColor.dangerSoft : .clear)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(controller.isMuted ? "开启麦克风" : "麦克风静音")
            }

            Button {
                performInteractiveAction {
                    UISelectionFeedbackGenerator().selectionChanged()
                    controller.toggleSpeaker()
                }
            } label: {
                LiveVoiceSpeakerGlyph(
                    isMuted: controller.isSpeakerMuted,
                    color: controller.isSpeakerMuted ? IBColor.textTertiary : IBColor.textSecondary
                )
                .frame(width: 15, height: 15)
                .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isSpeakerMuted ? "开启语音播报" : "关闭语音播报")

            Button {
                performInteractiveAction {
                    UISelectionFeedbackGenerator().selectionChanged()
                    isQuickInputFocused = false
                    showQuickInput = false
                    controller.stop()
                }
            } label: {
                LiveVoiceStopGlyph(color: IBColor.danger)
                    .frame(width: 11, height: 11)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(IBColor.dangerSoft))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("结束实时语音协同")
        }
        .padding(.leading, showsDragHandle ? 6 : 8)
        .padding(.trailing, 6)
    }

    // MARK: - 微信式「按住说话」大热区按钮与液态玻璃声波浮层

    private var pushToTalkHoldButton: some View {
        let isHolding = controller.isPushToTalkActive
        let isCancelling = controller.isPushToTalkCancelling
        let bgColor: Color = isCancelling
            ? IBColor.dangerSoft
            : (isHolding ? IBColor.aiSoft : IBColor.surfaceSunken.opacity(0.65))
        let fgColor: Color = isCancelling
            ? IBColor.danger
            : (isHolding ? IBColor.aiCyan : IBColor.textPrimary)
        let borderColor: Color = isCancelling
            ? IBColor.danger.opacity(0.55)
            : (isHolding ? IBColor.aiCyan.opacity(0.55) : IBColor.lineHairline)

        return HStack(spacing: 6) {
            LiveVoiceMicGlyph(isMuted: false, color: fgColor)
                .frame(width: 14, height: 14)
            Text(isCancelling ? "松开取消" : (isHolding ? "松开发送" : "按住说话"))
                .font(IBFont.caption)
                .fontWeight(.medium)
                .foregroundStyle(fgColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 108)
        .frame(height: 28)
        .background(Capsule(style: .continuous).fill(bgColor))
        .overlay(Capsule(style: .continuous).stroke(borderColor, lineWidth: 1))
        .contentShape(Capsule())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard !isBeingDragged else { return }
                    if !pttGestureMachine.isPressing {
                        pttGestureMachine.begin()
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        controller.beginPushToTalk()
                    }
                    let crossed = pttGestureMachine.updateVerticalTranslation(value.translation.height)
                    if crossed {
                        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                    }
                    controller.updatePushToTalkCancelling(pttGestureMachine.isCancelling)
                }
                .onEnded { _ in
                    guard pttGestureMachine.isPressing else { return }
                    let outcome = pttGestureMachine.finish(allowShortTap: false)
                    controller.endPushToTalk(cancelled: outcome == .cancel)
                }
        )
        .accessibilityLabel("按住说话，松开发送，上滑取消")
    }

    private var pushToTalkWaveformOverlay: some View {
        let isCancelling = controller.isPushToTalkCancelling
        let accentTint = isCancelling ? IBColor.danger : IBColor.aiCyan
        let preview = controller.userLiveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                if isCancelling {
                    LiveVoiceCancelSlideGlyph(color: IBColor.danger)
                        .frame(width: 18, height: 18)
                } else {
                    LiveVoicePTTWaveformGlyph(level: controller.micLevel, tint: IBColor.aiCyan)
                        .frame(width: 34, height: 18)
                }

                Text(isCancelling ? "松开手指，取消发送" : "松开发送 · 上滑取消")
                    .font(IBFont.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(isCancelling ? IBColor.danger : IBColor.textPrimary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if !isCancelling {
                    LiveVoiceSlideUpHintGlyph(color: IBColor.textTertiary)
                        .frame(width: 12, height: 12)
                }
            }

            if !preview.isEmpty && !isCancelling {
                Text(preview)
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minWidth: 214, maxWidth: 340, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .fill(isCancelling ? IBColor.dangerSoft.opacity(0.45) : Color.clear)
        )
        .ibLiquidGlass(in: RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous), style: .regular, interactive: false)
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .stroke(accentTint.opacity(isCancelling ? 0.62 : 0.42), lineWidth: isCancelling ? 1.35 : 1.0)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: 4)
        .allowsHitTesting(false)
    }

    // MARK: - 极简快捷口令输入条

    private var quickCommandBar: some View {
        let canSend = !quickCommandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 6) {
            TextField("输入口令，如：写个 1+2=3", text: $quickCommandText)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .textInputAutocapitalization(.never)
                .submitLabel(.send)
                .focused($isQuickInputFocused)
                .onSubmit { submitQuickCommand() }
                .frame(minWidth: 150, maxWidth: 230)

            Button {
                performInteractiveAction {
                    submitQuickCommand()
                }
            } label: {
                LiveVoiceSendGlyph(color: canSend ? IBColor.surface : IBColor.textTertiary)
                    .frame(width: 12, height: 12)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(canSend ? IBColor.accent : IBColor.surfaceSunken))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("立即发送口令")

            Button {
                performInteractiveAction {
                    isQuickInputFocused = false
                    showQuickInput = false
                }
            } label: {
                InkBridgeIcon(.close, size: 10, color: IBColor.textTertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起口令输入框")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 34)
        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
        .overlay(
            Capsule().stroke(IBColor.accent.opacity(0.28), lineWidth: 1)
        )
    }

    private func toggleQuickInput() {
        showQuickInput.toggle()
        if showQuickInput {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                isQuickInputFocused = true
            }
        } else {
            isQuickInputFocused = false
        }
    }

    private func submitQuickCommand() {
        let trimmed = quickCommandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        quickCommandText = ""
        isQuickInputFocused = false
        showQuickInput = false
        controller.sendQuickText(trimmed)
    }

    // MARK: - 单行克制字幕与错误提示条

    private func pipelineProgressStrip(_ text: String) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(IBColor.accent)
                .frame(width: 5, height: 5)
            Text(text)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Button {
                performInteractiveAction {
                    UISelectionFeedbackGenerator().selectionChanged()
                    controller.abortActivePipeline()
                }
            } label: {
                Text("中止")
                    .font(IBFont.caption2)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.danger)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(Capsule().fill(IBColor.dangerSoft))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("中止当前指令流水线")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 28)
        .frame(maxWidth: 350, alignment: .leading)
        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
        .overlay(
            Capsule().stroke(IBColor.accent.opacity(0.28), lineWidth: 1)
        )
    }

    private func captionStrip(prefix: String?, text: String, tint: Color, translucent: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
            if let prefix, !prefix.isEmpty {
                Text(prefix)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(text)
                .font(IBFont.caption)
                .foregroundStyle(translucent ? IBColor.textPrimary.opacity(0.84) : IBColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .frame(maxWidth: 340, alignment: .leading)
        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
        .opacity(translucent ? 0.92 : 1.0)
    }

    private func errorNoticeStrip(_ message: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(IBColor.danger)
                .frame(width: 6, height: 6)
            Text(message)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.danger)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                performInteractiveAction {
                    UISelectionFeedbackGenerator().selectionChanged()
                    controller.retrySession()
                }
            } label: {
                Text("重试")
                    .font(IBFont.caption2)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(IBColor.accentSoft))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("重试实时语音")
            Button {
                performInteractiveAction {
                    controller.dismissError()
                }
            } label: {
                InkBridgeIcon(.close, size: 11, color: IBColor.textTertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭语音提示")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .frame(maxWidth: 370, alignment: .leading)
        .ibLiquidGlass(in: RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous), style: .regular, interactive: false)
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .stroke(IBColor.danger.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - 状态语义映射

    private var statusPresentation: LiveVoicePillStatusPresentation {
        LiveVoicePillStatusPresentation.resolve(
            isTextOnlySession: controller.isTextOnlySession,
            isMuted: controller.isMuted,
            isWritingInk: controller.isWritingInk,
            isSpeechDetected: controller.isSpeechDetected,
            state: controller.state,
            isPushToTalkMode: controller.voiceInputMode == .pushToTalk,
            isPushToTalkActive: controller.isPushToTalkActive,
            isPushToTalkCancelling: controller.isPushToTalkCancelling
        )
    }

    private var statusTintColor: Color {
        switch statusPresentation.tone {
        case .accent: return IBColor.accent
        case .danger: return IBColor.danger
        case .warning: return IBColor.warning
        case .aiCyan: return IBColor.aiCyan
        case .neutral: return IBColor.textTertiary
        }
    }
}

// MARK: - 定制线性矢量图标（24×24 viewBox，1.75pt 圆角描边，零 emoji）

/// 极克制 2×3 纵列微点拖拽握把（零 emoji，双击可复位至左下角）。
private struct LiveVoiceDragHandleGlyph: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let r: CGFloat = 1.15
            let cols: [CGFloat] = [size.width * 0.30, size.width * 0.70]
            let rows: [CGFloat] = [size.height * 0.22, size.height * 0.50, size.height * 0.78]
            for x in cols {
                for y in rows {
                    let dot = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    ctx.fill(dot, with: .color(color))
                }
            }
        }
    }
}

private struct LiveVoiceMicGlyph: View {
    let isMuted: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.85 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var capsule = Path()
            capsule.addRoundedRect(
                in: CGRect(x: 9 * sx, y: 3.25 * sy, width: 6 * sx, height: 10.5 * sy),
                cornerSize: CGSize(width: 3 * sx, height: 3 * sy)
            )
            ctx.stroke(capsule, with: .color(color), style: stroke)

            var arc = Path()
            arc.addArc(
                center: CGPoint(x: 12 * sx, y: 11 * sy),
                radius: 6.2 * min(sx, sy),
                startAngle: .degrees(10),
                endAngle: .degrees(170),
                clockwise: false
            )
            ctx.stroke(arc, with: .color(color), style: stroke)

            var stem = Path()
            stem.move(to: CGPoint(x: 12 * sx, y: 17.2 * sy))
            stem.addLine(to: CGPoint(x: 12 * sx, y: 20.5 * sy))
            stem.move(to: CGPoint(x: 8.75 * sx, y: 20.5 * sy))
            stem.addLine(to: CGPoint(x: 15.25 * sx, y: 20.5 * sy))
            ctx.stroke(stem, with: .color(color), style: stroke)

            if isMuted {
                var slash = Path()
                slash.move(to: CGPoint(x: 4.25 * sx, y: 4.25 * sy))
                slash.addLine(to: CGPoint(x: 19.75 * sx, y: 19.75 * sy))
                ctx.stroke(slash, with: .color(color), style: stroke)
            }
        }
    }
}

private struct LiveVoiceSpeakerGlyph: View {
    let isMuted: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.85 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var bodyPath = Path()
            bodyPath.move(to: CGPoint(x: 4.5 * sx, y: 9.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 8.5 * sx, y: 9.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 13.5 * sx, y: 5.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 13.5 * sx, y: 18.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 8.5 * sx, y: 14.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 4.5 * sx, y: 14.5 * sy))
            bodyPath.closeSubpath()
            ctx.stroke(bodyPath, with: .color(color), style: stroke)

            if isMuted {
                var xPath = Path()
                xPath.move(to: CGPoint(x: 16.5 * sx, y: 9.5 * sy))
                xPath.addLine(to: CGPoint(x: 20.5 * sx, y: 14.5 * sy))
                xPath.move(to: CGPoint(x: 20.5 * sx, y: 9.5 * sy))
                xPath.addLine(to: CGPoint(x: 16.5 * sx, y: 14.5 * sy))
                ctx.stroke(xPath, with: .color(color), style: stroke)
            } else {
                var wave = Path()
                wave.addArc(
                    center: CGPoint(x: 14 * sx, y: 12 * sy),
                    radius: 3.4 * min(sx, sy),
                    startAngle: .degrees(-48),
                    endAngle: .degrees(48),
                    clockwise: false
                )
                ctx.stroke(wave, with: .color(color), style: stroke)

                var outerWave = Path()
                outerWave.addArc(
                    center: CGPoint(x: 14 * sx, y: 12 * sy),
                    radius: 6.2 * min(sx, sy),
                    startAngle: .degrees(-44),
                    endAngle: .degrees(44),
                    clockwise: false
                )
                ctx.stroke(outerWave, with: .color(color), style: stroke)
            }
        }
    }
}

private struct LiveVoiceStopGlyph: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 2.4, style: .continuous)
            .fill(color)
    }
}

/// 定制 24×24 实时字幕框矢量图标（零 emoji，关闭态附带对角斜线）。
private struct LiveVoiceSubtitleGlyph: View {
    let isEnabled: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.8 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var frame = Path()
            frame.addRoundedRect(
                in: CGRect(x: 3.0 * sx, y: 5.0 * sy, width: 18.0 * sx, height: 14.0 * sy),
                cornerSize: CGSize(width: 3.0 * sx, height: 3.0 * sy)
            )
            ctx.stroke(frame, with: .color(color), style: stroke)

            var lines = Path()
            lines.move(to: CGPoint(x: 6.5 * sx, y: 11.0 * sy))
            lines.addLine(to: CGPoint(x: 11.5 * sx, y: 11.0 * sy))
            lines.move(to: CGPoint(x: 14.0 * sx, y: 11.0 * sy))
            lines.addLine(to: CGPoint(x: 17.5 * sx, y: 11.0 * sy))
            lines.move(to: CGPoint(x: 6.5 * sx, y: 14.8 * sy))
            lines.addLine(to: CGPoint(x: 14.2 * sx, y: 14.8 * sy))
            ctx.stroke(lines, with: .color(color), style: stroke)

            if !isEnabled {
                var slash = Path()
                slash.move(to: CGPoint(x: 4.0 * sx, y: 4.0 * sy))
                slash.addLine(to: CGPoint(x: 20.0 * sx, y: 20.0 * sy))
                ctx.stroke(slash, with: .color(color), style: stroke)
            }
        }
    }
}

/// 定制 24×24 极简键盘口令图标（零 emoji）。
private struct LiveVoiceKeyboardGlyph: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.8 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var box = Path()
            box.addRoundedRect(
                in: CGRect(x: 2.8 * sx, y: 5.5 * sy, width: 18.4 * sx, height: 13.0 * sy),
                cornerSize: CGSize(width: 2.8 * sx, height: 2.8 * sy)
            )
            ctx.stroke(box, with: .color(color), style: stroke)

            var keys = Path()
            for x in [6.8, 10.3, 13.7, 17.2] {
                keys.move(to: CGPoint(x: x * sx, y: 9.8 * sy))
                keys.addLine(to: CGPoint(x: (x + 0.2) * sx, y: 9.8 * sy))
            }
            keys.move(to: CGPoint(x: 7.5 * sx, y: 14.4 * sy))
            keys.addLine(to: CGPoint(x: 16.5 * sx, y: 14.4 * sy))
            ctx.stroke(keys, with: .color(color), style: stroke)
        }
    }
}

/// 定制 24×24 向上发送箭头图标。
private struct LiveVoiceSendGlyph: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 2.2 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var arrow = Path()
            arrow.move(to: CGPoint(x: 12.0 * sx, y: 19.0 * sy))
            arrow.addLine(to: CGPoint(x: 12.0 * sx, y: 5.5 * sy))
            arrow.move(to: CGPoint(x: 6.5 * sx, y: 11.0 * sy))
            arrow.addLine(to: CGPoint(x: 12.0 * sx, y: 5.2 * sy))
            arrow.addLine(to: CGPoint(x: 17.5 * sx, y: 11.0 * sy))
            ctx.stroke(arrow, with: .color(color), style: stroke)
        }
    }
}

/// 定制 24×24 语音输入模式切换矢量图标（按住说话 PTT vs 自由对话，零 emoji）。
private struct LiveVoiceInputModeGlyph: View {
    let isPushToTalk: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.8 * min(sx, sy), lineCap: .round, lineJoin: .round)

            if isPushToTalk {
                // 按压触控点 + 单向发射波弧（代表“按住说话”）
                var outer = Path()
                outer.addArc(
                    center: CGPoint(x: 12 * sx, y: 12 * sy),
                    radius: 7.4 * min(sx, sy),
                    startAngle: .degrees(-145),
                    endAngle: .degrees(-35),
                    clockwise: false
                )
                ctx.stroke(outer, with: .color(color), style: stroke)

                var ring = Path()
                ring.addEllipse(in: CGRect(x: 8.2 * sx, y: 10.0 * sy, width: 7.6 * sx, height: 7.6 * sy))
                ctx.stroke(ring, with: .color(color), style: stroke)

                var dot = Path()
                dot.addEllipse(in: CGRect(x: 10.6 * sx, y: 12.4 * sy, width: 2.8 * sx, height: 2.8 * sy))
                ctx.fill(dot, with: .color(color))
            } else {
                // 对称连续声波（代表“自由对话”）
                let bars: [(x: CGFloat, h: CGFloat)] = [
                    (4.5, 5.0), (8.25, 11.0), (12.0, 15.0), (15.75, 11.0), (19.5, 5.0)
                ]
                var wave = Path()
                for b in bars {
                    wave.move(to: CGPoint(x: b.x * sx, y: (12.0 - b.h / 2.0) * sy))
                    wave.addLine(to: CGPoint(x: b.x * sx, y: (12.0 + b.h / 2.0) * sy))
                }
                ctx.stroke(wave, with: .color(color), style: stroke)
            }
        }
    }
}

/// 定制 7 柱液态声波条（按住说话实时音量反馈，零 emoji）。
private struct LiveVoicePTTWaveformGlyph: View {
    let level: Double
    let tint: Color

    var body: some View {
        let clamped = min(max(level, 0.0), 1.0)
        let weights: [Double] = [0.38, 0.68, 0.92, 1.0, 0.86, 0.62, 0.35]
        HStack(alignment: .center, spacing: 2.4) {
            ForEach(0..<weights.count, id: \.self) { idx in
                let h = max(4.0, 17.0 * min(1.0, (0.28 + clamped * 0.72) * weights[idx]))
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: 2.5, height: h)
            }
        }
        .animation(.easeOut(duration: 0.09), value: clamped)
    }
}

/// 定制 24×24 上滑取消警示矢量图标（圆环回退叉号，零 emoji）。
private struct LiveVoiceCancelSlideGlyph: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 2.0 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var ring = Path()
            ring.addEllipse(in: CGRect(x: 3.0 * sx, y: 3.0 * sy, width: 18.0 * sx, height: 18.0 * sy))
            ctx.stroke(ring, with: .color(color), style: stroke)

            var cross = Path()
            cross.move(to: CGPoint(x: 9.0 * sx, y: 9.0 * sy))
            cross.addLine(to: CGPoint(x: 15.0 * sx, y: 15.0 * sy))
            cross.move(to: CGPoint(x: 15.0 * sx, y: 9.0 * sy))
            cross.addLine(to: CGPoint(x: 9.0 * sx, y: 15.0 * sy))
            ctx.stroke(cross, with: .color(color), style: stroke)
        }
    }
}

/// 定制 24×24 轻微向上滑动提示箭头（零 emoji）。
private struct LiveVoiceSlideUpHintGlyph: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 2.1 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var chevron = Path()
            chevron.move(to: CGPoint(x: 6.0 * sx, y: 14.5 * sy))
            chevron.addLine(to: CGPoint(x: 12.0 * sx, y: 8.5 * sy))
            chevron.addLine(to: CGPoint(x: 18.0 * sx, y: 14.5 * sy))
            ctx.stroke(chevron, with: .color(color), style: stroke)
        }
    }
}

private struct LiveVoiceMeterGlyph: View {
    let level: Double
    let state: RealtimeConnectionState
    let isWriting: Bool
    let tint: Color

    var body: some View {
        let clamped = min(max(level, 0.0), 1.0)
        let activeBase: Double = {
            if isWriting { return 0.55 }
            switch state {
            case .speaking: return 0.72
            case .thinking: return 0.42
            case .connecting, .reconnecting: return 0.28
            default: return max(0.22, clamped)
            }
        }()
        let weights: [Double] = [0.58, 1.0, 0.76, 0.48]
        HStack(alignment: .center, spacing: 2.2) {
            ForEach(0..<4, id: \.self) { idx in
                let h = max(3.5, 13.5 * min(1.0, activeBase * weights[idx] + clamped * 0.35))
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: 2.4, height: h)
            }
        }
        .animation(.easeOut(duration: 0.11), value: activeBase)
    }
}
