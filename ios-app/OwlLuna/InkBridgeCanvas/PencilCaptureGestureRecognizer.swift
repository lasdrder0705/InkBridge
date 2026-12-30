import CoreGraphics
import QuartzCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

// MARK: - 240Hz Apple Pencil 硬件采样点模型

/// 单次 Apple Pencil 硬件采样快照（支持 240Hz 合并触点、预测触点、硬件压电预估标志与 Apple Pencil Pro 轴向滚转角）。
struct PencilSamplePoint: Hashable, Sendable {
    /// 目标视图坐标系下的高精度笔尖坐标（来自 `UITouch.preciseLocation(in:)`）。
    var location: CGPoint
    /// 硬件触控时间戳（秒）。
    var timestamp: TimeInterval
    /// 归一化压力值（`0.0 ... 1.0`；无压感硬件回退 `0.5`，可被下游笔迹滤波处理）。
    var normalizedForce: CGFloat
    /// 原始 `UITouch.force`。
    var rawForce: CGFloat
    /// 原始 `UITouch.maximumPossibleForce`。
    var maximumPossibleForce: CGFloat
    /// 笔杆与屏幕平面夹角（弧度，`0` 为贴屏平放，`.pi/2` 为垂直）。
    var altitudeAngle: CGFloat
    /// 笔杆在屏幕平面上的方位角（弧度）。
    var azimuthAngle: CGFloat
    /// 方位单位向量。
    var azimuthUnitVector: CGVector
    /// Apple Pencil Pro 绕笔杆自身轴线的滚转角（弧度，驱动扁平笔锋切角动态旋转）。
    var rollAngle: CGFloat
    /// 是否为低延迟预测点（仅用于实时渲染预览，绝不永久落盘）。
    var isPredicted: Bool
    /// 当前压感是否为硬件预估值（`touch.estimatedProperties.contains(.force)`）。
    var isForceEstimated: Bool
    /// 当前压感是否仍在等待异步压电实测回填（`touch.estimatedPropertiesExpectingUpdates.contains(.force)`）。
    var isExpectingForceUpdate: Bool
    /// 异步预估属性更新索引（`touch.estimationUpdateIndex?.int64Value`）。
    var estimationUpdateIndex: Int64?

    /// 设备是否具备真实压电压力传感器（Apple Pencil USB-C / 模拟器 `maximumPossibleForce == 0`，自动旁路力门控绝不阻断）。
    var hasForceSensor: Bool {
        maximumPossibleForce > 0.001
    }

    /// 未经 EMA 滞后的真实硬件归一化压感（即便设置页关闭压感曲线也始终有效，驱动幽灵触控拦截与去尾）。
    var rawNormalizedForce: CGFloat {
        hasForceSensor ? min(max(rawForce / maximumPossibleForce, 0), 1) : 0.5
    }

    init(
        location: CGPoint,
        timestamp: TimeInterval,
        normalizedForce: CGFloat,
        rawForce: CGFloat,
        maximumPossibleForce: CGFloat,
        altitudeAngle: CGFloat,
        azimuthAngle: CGFloat,
        azimuthUnitVector: CGVector,
        rollAngle: CGFloat,
        isPredicted: Bool,
        isForceEstimated: Bool = false,
        isExpectingForceUpdate: Bool = false,
        estimationUpdateIndex: Int64? = nil
    ) {
        self.location = location
        self.timestamp = timestamp
        self.normalizedForce = normalizedForce
        self.rawForce = rawForce
        self.maximumPossibleForce = maximumPossibleForce
        self.altitudeAngle = altitudeAngle
        self.azimuthAngle = azimuthAngle
        self.azimuthUnitVector = azimuthUnitVector
        self.rollAngle = rollAngle
        self.isPredicted = isPredicted
        self.isForceEstimated = isForceEstimated
        self.isExpectingForceUpdate = isExpectingForceUpdate
        self.estimationUpdateIndex = estimationUpdateIndex
    }

    @MainActor
    static func from(touch: UITouch, in view: UIView?, isPredicted: Bool) -> PencilSamplePoint {
        let loc = touch.preciseLocation(in: view)
        let maxForce = touch.maximumPossibleForce
        let rawForce = touch.force
        let normalized: CGFloat
        if maxForce > 0.001 {
            normalized = min(max(rawForce / maxForce, 0), 1)
        } else {
            normalized = 0.5
        }
        let roll: CGFloat
        if #available(iOS 17.5, *) {
            roll = touch.rollAngle
        } else {
            roll = 0
        }
        let isEstimated = touch.estimatedProperties.contains(.force)
        let isExpecting = touch.estimatedPropertiesExpectingUpdates.contains(.force)
        let updateIdx = touch.estimationUpdateIndex?.int64Value
        return PencilSamplePoint(
            location: loc,
            timestamp: touch.timestamp,
            normalizedForce: normalized,
            rawForce: rawForce,
            maximumPossibleForce: maxForce,
            altitudeAngle: touch.altitudeAngle,
            azimuthAngle: touch.azimuthAngle(in: view),
            azimuthUnitVector: touch.azimuthUnitVector(in: view),
            rollAngle: roll,
            isPredicted: isPredicted,
            isForceEstimated: isEstimated,
            isExpectingForceUpdate: isExpecting,
            estimationUpdateIndex: updateIdx
        )
    }
}

/// 笔迹采集阶段。
enum PencilStrokePhase: Equatable, Sendable {
    case began
    case moved
    case ended
    case cancelled
}

/// 每帧派发给渲染层与工具状态机的 240Hz 笔迹事件包。
struct PencilCaptureEvent: Equatable, Sendable {
    var phase: PencilStrokePhase
    /// 真实硬件采集的 240Hz 合并触点序列。
    var coalescedSamples: [PencilSamplePoint]
    /// Apple 触控管线提供的预测点序列（用于消除视觉跟手延迟）。
    var predictedSamples: [PencilSamplePoint]
    /// 当前主触点采样。
    var primarySample: PencilSamplePoint
}

// MARK: - 纯值类型硬件级三态接触门控状态机（彻底根治 0.1–0.5mm 悬空幽灵留墨与已收笔电容拖尾）

/// Apple Pencil 压电接触三态门控滤波器（无 UIKit 依赖，便于纯逻辑单元测试）：
/// - `.pendingContact`：过滤 `rawForce == 0` 电容近场悬停，支持最多 2 点 / 12ms / 4pt 有效预估点起笔回填；
/// - `.engaged`：正常落墨，实时跟踪压感中位数与力下降斜率 `df/dt`，联合消隐低力/减速预测点；
/// - `.softReleased`：抬笔低力迟滞软缓冲（力回升无缝冲刷 0 断笔，抬笔确认后整段丢弃 0 拖尾）；
/// - `deferredPendingDot`：24ms 极速轻点小数点延迟确认窗（`touchesEnded` 早于 `touchesEstimatedPropertiesUpdated` 到达时不丢点）。
struct PencilContactFilter: Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case pendingContact
        case engaged
        case softReleased
    }

    enum Action: Equatable, Sendable {
        case dispatch(PencilCaptureEvent)
        case armDeferredDot(timeout: TimeInterval)
        case cancelDeferredDot
        case silentConsume
    }

    private struct DeferredPendingDot: Sendable {
        var samples: [PencilSamplePoint]
        var startLocation: CGPoint
        var startTime: TimeInterval
    }

    // MARK: 物理标定参数（对齐 iPad Pro M4 + Apple Pencil Pro 真实轻触力范围）

    static let activationForce: CGFloat = 0.0028
    static let releaseForce: CGFloat = 0.0012
    static let tailDropPeakMinimum: CGFloat = 0.08
    static let tailDropSlopeThreshold: CGFloat = -2.2
    static let maxAdaptiveReleaseForce: CGFloat = 0.0022
    static let pendingBackfillMaxCount: Int = 6
    static let pendingBackfillMaxAge: TimeInterval = 0.035
    static let pendingBackfillMaxDistance: CGFloat = 16.0
    static let deferredDotTimeout: TimeInterval = 0.024
    static let deferredDotMaxDuration: TimeInterval = 0.045
    static let deferredDotMaxDisplacement: CGFloat = 8.0

    /// 是否启用严格墨水压电接触门控（仅 `.pen` / `.highlighter` 为 `true`；`.eraser` / `.lasso` / `.laser` / `.tape` / `.text` 为 `false`，仅挡纯 `rawForce == 0` 悬空，0ms 即触即响应、永不进入 `softReleased`）。
    var usesStrictInkForceGating: Bool = true

    // MARK: 当前会话状态

    private(set) var phase: Phase = .idle
    private var pendingContactSamples: [PencilSamplePoint] = []
    private var pendingStartLocation: CGPoint = .zero
    private var pendingStartTime: TimeInterval = 0
    private var pendingMaxDisplacement: CGFloat = 0

    private var pendingTailSamples: [PencilSamplePoint] = []
    private var lastEngagedSample: PencilSamplePoint?
    private var secondLastEngagedSample: PencilSamplePoint?
    private var engagedSampleCount: Int = 0
    private var peakRawForce: CGFloat = 0
    private var recentRawForces: [CGFloat] = []
    private var lastForceSlope: CGFloat = 0
    private var hasForceSensorInStroke: Bool = true

    /// 独立于当前活跃触控的 24ms 极速小数点等待槽（不阻塞紧接而来的下一笔）。
    private var deferredPendingDot: DeferredPendingDot?

    var hasActiveDeferredDot: Bool {
        deferredPendingDot != nil
    }

    var isEngagedOrSoftReleased: Bool {
        phase == .engaged || phase == .softReleased
    }

    mutating func resetActiveTouch(preserveDeferredDot: Bool = true) {
        phase = .idle
        pendingContactSamples.removeAll(keepingCapacity: true)
        pendingStartLocation = .zero
        pendingStartTime = 0
        pendingMaxDisplacement = 0
        pendingTailSamples.removeAll(keepingCapacity: true)
        lastEngagedSample = nil
        secondLastEngagedSample = nil
        engagedSampleCount = 0
        peakRawForce = 0
        recentRawForces.removeAll(keepingCapacity: true)
        lastForceSlope = 0
        hasForceSensorInStroke = true
        if !preserveDeferredDot {
            deferredPendingDot = nil
        }
    }

    /// 判定样本是否为硬件已确认的纯零力悬空电容触点（非墨水工具也绝不响应空中悬空误触）。
    private func isConfirmedZeroHover(_ sample: PencilSamplePoint) -> Bool {
        sample.hasForceSensor && !sample.isForceEstimated && sample.rawForce <= 0.0001
    }

    mutating func processBegan(coalesced: [PencilSamplePoint]) -> [Action] {
        resetActiveTouch(preserveDeferredDot: true)
        guard let first = coalesced.first else {
            return [.silentConsume]
        }
        hasForceSensorInStroke = first.hasForceSensor
        if !hasForceSensorInStroke {
            // Apple Pencil USB-C / 无压感设备自动旁路力门控，绝不阻断书写
            phase = .engaged
            recordEngagedSamples(coalesced)
            let primary = coalesced.last ?? first
            return [.dispatch(PencilCaptureEvent(
                phase: .began,
                coalescedSamples: coalesced,
                predictedSamples: [],
                primarySample: primary
            ))]
        }

        if !usesStrictInkForceGating {
            // 非墨水工具（橡皮/套索/激光/胶带/文本）：仅过滤已确认 rawForce == 0 的纯悬空点，0ms 即触即响应
            let valid = coalesced.filter { !isConfirmedZeroHover($0) }
            if let primary = valid.last {
                phase = .engaged
                recordEngagedSamples(valid)
                return [.dispatch(PencilCaptureEvent(
                    phase: .began,
                    coalescedSamples: valid,
                    predictedSamples: [],
                    primarySample: primary
                ))]
            }
            phase = .pendingContact
            pendingStartLocation = first.location
            pendingStartTime = first.timestamp
            pendingMaxDisplacement = 0
            return []
        }

        phase = .pendingContact
        pendingStartLocation = first.location
        pendingStartTime = first.timestamp
        pendingMaxDisplacement = 0
        return consumePendingSamples(coalesced)
    }

    mutating func processMoved(coalesced: [PencilSamplePoint], predicted: [PencilSamplePoint]) -> [Action] {
        guard phase != .idle else { return [] }
        if !hasForceSensorInStroke {
            guard !coalesced.isEmpty else { return [] }
            recordEngagedSamples(coalesced)
            let primary = coalesced.last!
            let filteredPred = filterPredicted(predicted, latestSample: primary)
            return [.dispatch(PencilCaptureEvent(
                phase: .moved,
                coalescedSamples: coalesced,
                predictedSamples: filteredPred,
                primarySample: primary
            ))]
        }

        if !usesStrictInkForceGating {
            let valid = coalesced.filter { !isConfirmedZeroHover($0) }
            guard let primary = valid.last else { return [] }
            if phase == .pendingContact {
                phase = .engaged
                recordEngagedSamples(valid)
                return [.dispatch(PencilCaptureEvent(
                    phase: .began,
                    coalescedSamples: valid,
                    predictedSamples: [],
                    primarySample: primary
                ))]
            }
            recordEngagedSamples(valid)
            return [.dispatch(PencilCaptureEvent(
                phase: .moved,
                coalescedSamples: valid,
                predictedSamples: [],
                primarySample: primary
            ))]
        }

        switch phase {
        case .idle:
            return []
        case .pendingContact:
            return consumePendingSamples(coalesced)
        case .engaged, .softReleased:
            return consumeActiveSamples(coalesced, predicted: predicted)
        }
    }

    mutating func processEstimatedUpdate(
        estimationUpdateIndex: Int64,
        updatedRawForce: CGFloat,
        maximumPossibleForce: CGFloat,
        isStillEstimated: Bool
    ) -> [Action] {
        var actions: [Action] = []
        let hasSensor = maximumPossibleForce > 0.001
        let updatedNorm: CGFloat = hasSensor ? min(max(updatedRawForce / maximumPossibleForce, 0), 1) : 0.5

        // 1. 先检查独立 24ms 极速小数点等待槽
        if var deferred = deferredPendingDot,
           let idx = deferred.samples.firstIndex(where: { $0.estimationUpdateIndex == estimationUpdateIndex }) {
            deferred.samples[idx].rawForce = updatedRawForce
            deferred.samples[idx].maximumPossibleForce = maximumPossibleForce
            deferred.samples[idx].normalizedForce = updatedNorm
            deferred.samples[idx].isForceEstimated = isStillEstimated
            deferred.samples[idx].isExpectingForceUpdate = isStillEstimated

            if !isStillEstimated && updatedNorm >= Self.activationForce {
                let confirmed = deferred.samples[idx]
                deferredPendingDot = nil
                actions.append(.cancelDeferredDot)
                actions.append(.dispatch(PencilCaptureEvent(
                    phase: .began,
                    coalescedSamples: [confirmed],
                    predictedSamples: [],
                    primarySample: confirmed
                )))
                actions.append(.dispatch(PencilCaptureEvent(
                    phase: .ended,
                    coalescedSamples: [],
                    predictedSamples: [],
                    primarySample: confirmed
                )))
            } else {
                deferredPendingDot = deferred
                let hasAnyExpecting = deferred.samples.contains(where: \.isExpectingForceUpdate)
                if !hasAnyExpecting {
                    deferredPendingDot = nil
                    actions.append(.cancelDeferredDot)
                }
            }
        }

        // 2. 再检查当前活跃 `.pendingContact` 队列
        if phase == .pendingContact,
           let idx = pendingContactSamples.firstIndex(where: { $0.estimationUpdateIndex == estimationUpdateIndex }) {
            pendingContactSamples[idx].rawForce = updatedRawForce
            pendingContactSamples[idx].maximumPossibleForce = maximumPossibleForce
            pendingContactSamples[idx].normalizedForce = updatedNorm
            pendingContactSamples[idx].isForceEstimated = isStillEstimated
            pendingContactSamples[idx].isExpectingForceUpdate = isStillEstimated

            if !isStillEstimated && updatedNorm < Self.releaseForce {
                // 确认为空中悬停点，立刻从候补队列移除绝不回填
                pendingContactSamples.remove(at: idx)
            } else if isConfirmedContact(pendingContactSamples[idx]) {
                let triggerSample = pendingContactSamples[idx]
                let trailing = Array(pendingContactSamples[(idx + 1)...])
                let backfill = buildPendingBackfill(upTo: triggerSample, candidates: Array(pendingContactSamples[..<idx]))
                let initialBatch = backfill + [triggerSample]
                pendingContactSamples.removeAll(keepingCapacity: true)
                phase = .engaged
                recordEngagedSamples(initialBatch)
                actions.append(.dispatch(PencilCaptureEvent(
                    phase: .began,
                    coalescedSamples: initialBatch,
                    predictedSamples: [],
                    primarySample: triggerSample
                )))
                if !trailing.isEmpty {
                    actions.append(contentsOf: consumeActiveSamples(trailing, predicted: []))
                }
            }
        }

        return actions
    }

    mutating func processEnded(coalesced: [PencilSamplePoint]) -> [Action] {
        defer { resetActiveTouch(preserveDeferredDot: true) }
        guard phase != .idle else { return [.silentConsume] }

        if !hasForceSensorInStroke {
            let primary = coalesced.last ?? lastEngagedSample
            guard let primary else { return [.silentConsume] }
            return [.dispatch(PencilCaptureEvent(
                phase: .ended,
                coalescedSamples: coalesced,
                predictedSamples: [],
                primarySample: primary
            ))]
        }

        if !usesStrictInkForceGating {
            let valid = coalesced.filter { !isConfirmedZeroHover($0) }
            if phase == .pendingContact {
                guard let primary = valid.last else { return [.silentConsume] }
                return [
                    .dispatch(PencilCaptureEvent(
                        phase: .began,
                        coalescedSamples: valid,
                        predictedSamples: [],
                        primarySample: primary
                    )),
                    .dispatch(PencilCaptureEvent(
                        phase: .ended,
                        coalescedSamples: [],
                        predictedSamples: [],
                        primarySample: primary
                    ))
                ]
            }
            if let primary = valid.last ?? lastEngagedSample {
                return [.dispatch(PencilCaptureEvent(
                    phase: .ended,
                    coalescedSamples: valid,
                    predictedSamples: [],
                    primarySample: primary
                ))]
            }
            return [.silentConsume]
        }

        switch phase {
        case .idle:
            return [.silentConsume]

        case .pendingContact:
            var actions = consumePendingSamples(coalesced)
            if phase == .engaged || phase == .softReleased {
                // 抬笔帧携带有效确认力，补发结束事件
                if let primary = lastEngagedSample {
                    actions.append(.dispatch(PencilCaptureEvent(
                        phase: .ended,
                        coalescedSamples: [],
                        predictedSamples: [],
                        primarySample: primary
                    )))
                }
                return actions
            }

            // 仍未进入 engaged：判断是否为 10–20ms 极速轻点小数点（仍有未决 isExpectingForceUpdate）
            let lastTime = coalesced.last?.timestamp ?? pendingContactSamples.last?.timestamp ?? pendingStartTime
            let totalDuration = max(0, lastTime - pendingStartTime)
            let expectingSamples = pendingContactSamples.filter { $0.isExpectingForceUpdate }
            if !expectingSamples.isEmpty,
               totalDuration <= Self.deferredDotMaxDuration,
               pendingMaxDisplacement <= Self.deferredDotMaxDisplacement {
                deferredPendingDot = DeferredPendingDot(
                    samples: expectingSamples,
                    startLocation: pendingStartLocation,
                    startTime: pendingStartTime
                )
                return [.armDeferredDot(timeout: Self.deferredDotTimeout)]
            }
            return [.silentConsume]

        case .engaged:
            var actions: [Action] = []
            if !coalesced.isEmpty {
                let tailActions = consumeActiveSamples(coalesced, predicted: [])
                // 若尾帧最后依然留在 engaged，把有效点交给 .ended；若已切入 softReleased，则丢弃低力尾点并在最后有效点收尾
                if phase == .engaged {
                    var validEndSamples: [PencilSamplePoint] = []
                    for act in tailActions {
                        if case .dispatch(let ev) = act {
                            validEndSamples.append(contentsOf: ev.coalescedSamples)
                        }
                    }
                    if let primary = validEndSamples.last ?? lastEngagedSample {
                        actions.append(.dispatch(PencilCaptureEvent(
                            phase: .ended,
                            coalescedSamples: validEndSamples,
                            predictedSamples: [],
                            primarySample: primary
                        )))
                    }
                    return actions
                } else {
                    // 尾帧部分有效点先于失力点到达，保留前序有效点、丢弃 pendingTailSamples
                    var validPrefix: [PencilSamplePoint] = []
                    for act in tailActions {
                        if case .dispatch(let ev) = act {
                            validPrefix.append(contentsOf: ev.coalescedSamples)
                        }
                    }
                    if let primary = validPrefix.last ?? lastEngagedSample {
                        actions.append(.dispatch(PencilCaptureEvent(
                            phase: .ended,
                            coalescedSamples: validPrefix,
                            predictedSamples: [],
                            primarySample: primary
                        )))
                    }
                    return actions
                }
            }
            if let primary = lastEngagedSample {
                return [.dispatch(PencilCaptureEvent(
                    phase: .ended,
                    coalescedSamples: [],
                    predictedSamples: [],
                    primarySample: primary
                ))]
            }
            return [.silentConsume]

        case .softReleased:
            // 检查抬笔同帧是否有力回升确认点；否则彻底丢弃 pendingTailSamples 杜绝收笔电容拖尾！
            var recovered: [PencilSamplePoint] = []
            if !coalesced.isEmpty {
                let tailActions = consumeActiveSamples(coalesced, predicted: [])
                if phase == .engaged {
                    for act in tailActions {
                        if case .dispatch(let ev) = act {
                            recovered.append(contentsOf: ev.coalescedSamples)
                        }
                    }
                }
            }
            if let primary = recovered.last ?? lastEngagedSample {
                return [.dispatch(PencilCaptureEvent(
                    phase: .ended,
                    coalescedSamples: recovered,
                    predictedSamples: [],
                    primarySample: primary
                ))]
            }
            return [.silentConsume]
        }
    }

    mutating func processCancelled(fallbackSample: PencilSamplePoint?) -> [Action] {
        let wasEngaged = isEngagedOrSoftReleased
        let primary = lastEngagedSample ?? fallbackSample
        resetActiveTouch(preserveDeferredDot: true)
        if wasEngaged, let primary {
            return [.dispatch(PencilCaptureEvent(
                phase: .cancelled,
                coalescedSamples: [],
                predictedSamples: [],
                primarySample: primary
            ))]
        }
        return [.silentConsume]
    }

    mutating func processDeferredDotTimeout() {
        deferredPendingDot = nil
    }

    // MARK: 内部辅助状态转换

    private func isConfirmedContact(_ sample: PencilSamplePoint) -> Bool {
        if !sample.hasForceSensor { return true }
        let rawNorm = sample.rawNormalizedForce
        guard rawNorm >= Self.activationForce else { return false }
        return !sample.isForceEstimated || !sample.isExpectingForceUpdate
    }

    private func isConfirmedBelowThreshold(_ sample: PencilSamplePoint, threshold: CGFloat) -> Bool {
        guard sample.hasForceSensor else { return false }
        return !sample.isForceEstimated && sample.rawNormalizedForce < threshold
    }

    private mutating func consumePendingSamples(_ samples: [PencilSamplePoint]) -> [Action] {
        var actions: [Action] = []
        for (idx, sample) in samples.enumerated() {
            let disp = hypot(sample.location.x - pendingStartLocation.x, sample.location.y - pendingStartLocation.y)
            if disp > pendingMaxDisplacement {
                pendingMaxDisplacement = disp
            }

            if isConfirmedBelowThreshold(sample, threshold: Self.releaseForce) {
                // 已确认的 0 力悬空电容点，彻底丢弃不进入候补回填队列
                continue
            }

            if isConfirmedContact(sample) {
                let backfill = buildPendingBackfill(upTo: sample, candidates: pendingContactSamples)
                let initialBatch = backfill + [sample]
                pendingContactSamples.removeAll(keepingCapacity: true)
                phase = .engaged
                recordEngagedSamples(initialBatch)
                actions.append(.dispatch(PencilCaptureEvent(
                    phase: .began,
                    coalescedSamples: initialBatch,
                    predictedSamples: [],
                    primarySample: sample
                )))
                let remaining = Array(samples[(idx + 1)...])
                if !remaining.isEmpty {
                    actions.append(contentsOf: consumeActiveSamples(remaining, predicted: []))
                }
                return actions
            }

            // 仍在预估等待态的触点入候补队列（最多保留最近 12 个覆盖 35ms 快写起笔回填）
            pendingContactSamples.append(sample)
            if pendingContactSamples.count > 12 {
                pendingContactSamples.removeFirst(pendingContactSamples.count - 12)
            }
        }
        return actions
    }

    private func buildPendingBackfill(upTo trigger: PencilSamplePoint, candidates: [PencilSamplePoint]) -> [PencilSamplePoint] {
        var eligible: [PencilSamplePoint] = []
        for c in candidates.reversed() {
            guard eligible.count < Self.pendingBackfillMaxCount else { break }
            // 严禁回填已确认低于 F_off 的空中电容点；仅回填近距、近时的预估起笔点
            guard c.isForceEstimated else { continue }
            let age = trigger.timestamp - c.timestamp
            let dist = hypot(trigger.location.x - c.location.x, trigger.location.y - c.location.y)
            guard age >= -0.001 && age <= Self.pendingBackfillMaxAge && dist <= Self.pendingBackfillMaxDistance else {
                continue
            }
            var adjusted = c
            // 保守下限初始化预估起笔点压感，避免首点 0 力过虚
            if adjusted.normalizedForce < trigger.normalizedForce * 0.65 {
                adjusted.normalizedForce = max(Self.activationForce, trigger.normalizedForce * 0.65)
            }
            eligible.append(adjusted)
        }
        return eligible.reversed()
    }

    private mutating func consumeActiveSamples(
        _ samples: [PencilSamplePoint],
        predicted: [PencilSamplePoint]
    ) -> [Action] {
        var emitted: [PencilSamplePoint] = []
        var enteredSoftReleaseThisFrame = false

        for sample in samples {
            // 估算压感变化率 df/dt（仅针对已确认力，避免预估 0 值制造假陡降）
            if !sample.isForceEstimated, let prev = lastEngagedSample {
                let dt = max(sample.timestamp - prev.timestamp, 1.0 / 240.0)
                if dt <= 0.06 {
                    let slope = (sample.rawNormalizedForce - prev.rawNormalizedForce) / CGFloat(dt)
                    lastForceSlope = lastForceSlope * 0.4 + slope * 0.6
                }
            }

            let effectiveRelease = currentEffectiveReleaseThreshold()

            if phase == .engaged {
                if isConfirmedBelowThreshold(sample, threshold: effectiveRelease) {
                    phase = .softReleased
                    pendingTailSamples = [sample]
                    enteredSoftReleaseThisFrame = true
                } else {
                    emitted.append(sample)
                    recordEngagedSample(sample)
                }
            } else if phase == .softReleased {
                if isConfirmedContact(sample) {
                    // 笔中极轻滑行后压感回升：把软缓冲尾点与当前点无损冲刷恢复，0 断笔！
                    let restored = pendingTailSamples + [sample]
                    pendingTailSamples.removeAll(keepingCapacity: true)
                    phase = .engaged
                    emitted.append(contentsOf: restored)
                    recordEngagedSamples(restored)
                    enteredSoftReleaseThisFrame = false
                } else {
                    pendingTailSamples.append(sample)
                    if pendingTailSamples.count > 16 {
                        pendingTailSamples.removeFirst(pendingTailSamples.count - 16)
                    }
                }
            }
        }

        if !emitted.isEmpty {
            let primary = emitted.last!
            let safePredicted: [PencilSamplePoint] = (phase == .engaged)
                ? filterPredicted(predicted, latestSample: primary)
                : []
            return [.dispatch(PencilCaptureEvent(
                phase: .moved,
                coalescedSamples: emitted,
                predictedSamples: safePredicted,
                primarySample: primary
            ))]
        }

        if enteredSoftReleaseThisFrame, let anchor = lastEngagedSample {
            // 立刻发一次空预测刷新，让 LiveStrokePreviewView 在 <8ms 内瞬消预测尾段
            return [.dispatch(PencilCaptureEvent(
                phase: .moved,
                coalescedSamples: [],
                predictedSamples: [],
                primarySample: anchor
            ))]
        }

        return []
    }

    private func currentEffectiveReleaseThreshold() -> CGFloat {
        guard peakRawForce >= Self.tailDropPeakMinimum,
              lastForceSlope < Self.tailDropSlopeThreshold else {
            return Self.releaseForce
        }
        let median = strokeMedianRawForce()
        return max(Self.releaseForce, min(Self.maxAdaptiveReleaseForce, 0.04 * median))
    }

    private func strokeMedianRawForce() -> CGFloat {
        guard !recentRawForces.isEmpty else { return peakRawForce }
        let sorted = recentRawForces.sorted()
        return sorted[sorted.count / 2]
    }

    private mutating func recordEngagedSamples(_ samples: [PencilSamplePoint]) {
        for s in samples {
            recordEngagedSample(s)
        }
    }

    private mutating func recordEngagedSample(_ sample: PencilSamplePoint) {
        secondLastEngagedSample = lastEngagedSample
        lastEngagedSample = sample
        engagedSampleCount += 1
        if !sample.isForceEstimated {
            let f = sample.rawNormalizedForce
            if f > peakRawForce { peakRawForce = f }
            if recentRawForces.count < 64 {
                recentRawForces.append(f)
            }
        }
    }

    private func filterPredicted(_ rawPredicted: [PencilSamplePoint], latestSample: PencilSamplePoint) -> [PencilSamplePoint] {
        guard phase == .engaged,
              engagedSampleCount >= 2,
              !rawPredicted.isEmpty else {
            return []
        }
        if latestSample.hasForceSensor {
            if latestSample.rawNormalizedForce < 0.012 || lastForceSlope < -2.2 {
                return []
            }
        }
        guard let prev = secondLastEngagedSample else { return [] }
        let dx0 = latestSample.location.x - prev.location.x
        let dy0 = latestSample.location.y - prev.location.y
        let lastStepLen = hypot(dx0, dy0)
        let dt = max(latestSample.timestamp - prev.timestamp, 1.0 / 240.0)
        let speed = lastStepLen / CGFloat(dt)
        guard speed >= 45.0, lastStepLen >= 0.35 else { return [] }

        let dirX = dx0 / lastStepLen
        let dirY = dy0 / lastStepLen
        let maxAllowedStep = max(lastStepLen * 1.6, 6.0)
        let cos35: CGFloat = 0.819

        var kept: [PencilSamplePoint] = []
        var anchorLoc = latestSample.location
        for cand in rawPredicted.prefix(2) {
            let sdx = cand.location.x - anchorLoc.x
            let sdy = cand.location.y - anchorLoc.y
            let slen = hypot(sdx, sdy)
            if slen < 0.25 || slen > maxAllowedStep {
                break
            }
            let cosAngle = (sdx * dirX + sdy * dirY) / slen
            if cosAngle < cos35 {
                break
            }
            kept.append(cand)
            anchorLoc = cand.location
        }
        return kept
    }
}

// MARK: - 硬件级 Apple Pencil 独占手势识别器

/// 硬件级笔手自动分流核心识别器：
/// - 仅接收 `UITouch.TouchType.pencil`（手指 100% 绕过、零延迟直透 `WKWebView`）。
/// - 内置 `PencilContactFilter` 硬件压电接触三态门控与 `touchesEstimatedPropertiesUpdated` 回填，彻底拦截悬空 0.1–0.5mm 幽灵留墨与抬笔电容拖尾，同时 24ms 极速轻点保护绝不误吞小数点；被拒幽灵触控静默吞噬（不转 `.failed`）绝不漏透误点 `WKWebView`。
/// - 自动以 240Hz 读取 `coalescedTouches` 与 `predictedTouches` 并提取压感、倾角、方位角与 `rollAngle`。
/// - 内置「画完停顿自动吸附（Draw & Hold）」与「空白处笔尖长按 0.6s 上下文菜单」双定时器。
final class PencilCaptureGestureRecognizer: UIGestureRecognizer {

    // MARK: 回调与配置

    var onPencilEvent: ((PencilCaptureEvent) -> Void)?
    /// 每次检测到 Apple Pencil 触控活动时上报时间戳（供 `SmartPalmRejectionRecognizer` 维护 350ms 防掌压窗口）。
    var onPencilActivity: ((CFTimeInterval) -> Void)?
    /// Apple Pencil 触控落笔通知（仅 `.pencil` 触发，用于纸张端桶身橡皮接触记录与提示消隐）。
    var onPencilDown: (() -> Void)?
    /// 画完停顿触发几何图形自动吸附（参数：当前笔尖采样点、本笔累计的全部真实采样点）。
    var onDrawAndHold: ((PencilSamplePoint, [PencilSamplePoint]) -> Void)?
    /// 空白处笔尖原地长按 0.6s（位移 < 5pt）触发上下文快捷菜单。
    var onBlankAreaLongPress: ((CGPoint) -> Void)?
    /// 询问外部当前位置是否允许触发空白处长按（例如落在大面积胶带/文本编辑态时可返回 false）。
    var shouldAllowBlankLongPress: ((CGPoint) -> Bool)?

    /// 是否允许捕获触控（例如某些弹窗打开时可临时暂停）。
    var isCaptureEnabled: Bool = true
    /// 是否允许单指直接书写（默认 `false`，HTML 课件画布严格只接 Apple Pencil、手指 100% 透传给 WKWebView；
    /// 纸张/PDF 画布在 `effectivePolicy == .anyInput` 时开启，双指捏合/滚动自动放弃让行）。
    var allowsFingerInput: Bool = false {
        didSet {
            guard oldValue != allowsFingerInput else { return }
            if allowsFingerInput {
                allowedTouchTypes = [
                    NSNumber(value: UITouch.TouchType.pencil.rawValue),
                    NSNumber(value: UITouch.TouchType.direct.rawValue)
                ]
                requiresExclusiveTouchType = false
            } else {
                allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
                requiresExclusiveTouchType = true
            }
        }
    }
    /// 是否启用严格墨水压电接触门控（仅 `.pen`/`.highlighter` 启用；橡皮/套索/激光/胶带/文本关闭，0ms 即触即响应）。
    var usesStrictInkForceGating: Bool = true {
        didSet {
            contactFilter.usesStrictInkForceGating = usesStrictInkForceGating
        }
    }
    /// 是否启用「画完停顿吸附」检测。
    var holdToSnapEnabled: Bool = true
    /// 触发图形吸附的停顿时长（默认 0.75s，防止快速写汉字或停顿思考误触发）。
    var holdToSnapDuration: TimeInterval = 0.75
    /// 停顿判定允许的微小手抖半径（pt，收紧至 2.2pt 确保必须真正静止按住）。
    var holdToSnapTolerance: CGFloat = 2.2

    /// 是否启用空白处长按（0.6s 位移 < 5pt）。
    var blankLongPressEnabled: Bool = true
    var blankLongPressDuration: TimeInterval = 0.6
    var blankLongPressMaxDisplacement: CGFloat = 5.0

    /// 最近一次 Apple Pencil 活跃时间（`CACurrentMediaTime()`）。
    private(set) var lastPencilActivityTimestamp: CFTimeInterval = 0
    /// 当前是否有 Apple Pencil 笔尖真实接触屏幕并已通过压电接触门控。
    private(set) var isPencilTouching: Bool = false

    // MARK: 内部状态

    private var trackedTouch: UITouch?
    private var trackedTouchBeganAt: CFTimeInterval = 0
    /// 是否已向宿主派发过尚未收尾的 `.began`（用于在 UIKit 异常直接调 `reset()` 时补发 `.cancelled`，杜绝死锁）。
    private var hasDispatchedActiveStroke: Bool = false
    /// `.anyInput` 单指直触消歧缓冲（55ms / 6pt）：等待确认并非异步双指滚屏/捏合或轻点交互后才进入 `.began` 并无损冲刷起笔点；
    /// Apple Pencil 恒为 0ms 零延迟直通，绝不进入此缓冲。
    private var pendingDirectTouch: UITouch?
    private var pendingDirectSamples: [PencilSamplePoint] = []
    private var pendingDirectStartLocation: CGPoint = .zero
    private var directDisambiguationTimer: Timer?
    var directTouchDisambiguationDelay: TimeInterval = 0.055
    var directTouchMovementThreshold: CGFloat = 6.0
    private var contactFilter = PencilContactFilter()
    private var accumulatedSamples: [PencilSamplePoint] = []
    private var strokeStartLocation: CGPoint = .zero
    private var maxDisplacementFromStart: CGFloat = 0
    private var cumulativeArcLength: CGFloat = 0
    private var lastSampleLocation: CGPoint?
    private var holdAnchorLocation: CGPoint = .zero
    private var didTriggerDrawHold: Bool = false
    private var didTriggerBlankLongPress: Bool = false

    private var drawHoldTimer: Timer?
    private var blankLongPressTimer: Timer?
    private var deferredDotTimer: Timer?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = true
        delaysTouchesBegan = true
        delaysTouchesEnded = false
        requiresExclusiveTouchType = true
    }

    // MARK: UIGestureRecognizer 生命周期

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard isCaptureEnabled else {
            state = .failed
            return
        }

        // 若单指直触尚处于 55ms 消歧缓冲期：
        // - 落入 Apple Pencil -> 立即丢弃手指缓冲，优先接管 Apple Pencil；
        // - 落入第二根手指 -> 确认为异步双指滚屏/捏合，零事件静默失败让行给 UIScrollView（不闪预览、不清选区、不通知 AI）。
        if let pendingFinger = pendingDirectTouch {
            if let pencilTouch = touches.first(where: { $0.type == .pencil }) {
                clearPendingDirectTouch()
                beginTrackingImmediateTouch(pencilTouch, allTouches: touches, event: event)
                return
            }
            if touches.contains(where: { $0 !== pendingFinger && $0.type == .direct }) {
                clearPendingDirectTouch()
                state = .failed
                return
            }
            for other in touches where other !== pendingFinger {
                ignore(other, for: event)
            }
            return
        }

        // 若当前已跟踪单指触控，而第二根手指很快落下（双指滚屏/捏合缩放），立即取消单指笔画让行给 UIScrollView
        if let active = trackedTouch {
            if active.type == .direct,
               touches.contains(where: { $0 !== active && $0.type == .direct }) {
                let elapsed = CACurrentMediaTime() - trackedTouchBeganAt
                if elapsed < 0.20 || maxDisplacementFromStart < 24.0 {
                    cancelForLayerChange()
                    return
                }
            }
            for other in touches where other !== active {
                ignore(other, for: event)
            }
            return
        }

        // 始终优先捕获 Apple Pencil（0ms 直通）；仅在 allowsFingerInput == true 时回退接受单指直触（双指/掌压立即放行）
        if let pencilTouch = touches.first(where: { $0.type == .pencil }) {
            beginTrackingImmediateTouch(pencilTouch, allTouches: touches, event: event)
            return
        }

        guard allowsFingerInput else {
            state = .failed
            return
        }
        let directTouches = touches.filter { $0.type == .direct }
        let totalDirectInEvent = (event.allTouches ?? touches).filter {
            $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled
        }.count
        guard directTouches.count == 1,
              totalDirectInEvent == 1,
              let finger = directTouches.first,
              finger.majorRadius <= 26.0 else {
            state = .failed
            return
        }
        for other in touches where other !== finger {
            ignore(other, for: event)
        }

        // 单指直触进入短暂消歧缓冲（保持 state == .possible，不破坏选区/双击/异步双指滚屏）
        let coalesced = extractSamples(from: event.coalescedTouches(for: finger) ?? [finger], isPredicted: false)
        pendingDirectTouch = finger
        pendingDirectSamples = coalesced
        pendingDirectStartLocation = coalesced.first?.location ?? finger.preciseLocation(in: view)
        scheduleDirectDisambiguationTimer()
    }

    private func beginTrackingImmediateTouch(_ activeTouch: UITouch, allTouches: Set<UITouch>, event: UIEvent) {
        for other in allTouches where other !== activeTouch {
            ignore(other, for: event)
        }

        trackedTouch = activeTouch
        trackedTouchBeganAt = CACurrentMediaTime()
        didTriggerDrawHold = false
        didTriggerBlankLongPress = false
        maxDisplacementFromStart = 0
        cumulativeArcLength = 0
        lastSampleLocation = nil
        accumulatedSamples.removeAll(keepingCapacity: true)

        if activeTouch.type == .pencil {
            recordPencilActivity()
        }
        state = .began
        // 硬守卫：若 delegate.gestureRecognizerShouldBegin(self) 返回 false，UIKit 会立即将 state 置为 .failed；
        // 此时严禁向 contactFilter 与下游派发 .began，防止无 .ended/.cancelled 回调造成状态永久卡死。
        guard state == .began else {
            cleanupTouchState(preserveDeferredDot: false)
            return
        }
        if activeTouch.type == .pencil {
            onPencilDown?()
        }

        let coalesced = extractSamples(from: event.coalescedTouches(for: activeTouch) ?? [activeTouch], isPredicted: false)
        let actions = contactFilter.processBegan(coalesced: coalesced)
        handleFilterActions(actions)
    }

    @discardableResult
    private func promotePendingDirectTouchToActive() -> Bool {
        guard let finger = pendingDirectTouch else { return false }
        let buffered = pendingDirectSamples
        clearPendingDirectTouch()
        guard isCaptureEnabled else {
            state = .failed
            return false
        }

        trackedTouch = finger
        trackedTouchBeganAt = CACurrentMediaTime()
        didTriggerDrawHold = false
        didTriggerBlankLongPress = false
        maxDisplacementFromStart = 0
        cumulativeArcLength = 0
        lastSampleLocation = nil
        accumulatedSamples.removeAll(keepingCapacity: true)

        state = .began
        guard state == .began else {
            cleanupTouchState(preserveDeferredDot: false)
            return false
        }

        guard !buffered.isEmpty else { return true }
        let actions = contactFilter.processBegan(coalesced: buffered)
        handleFilterActions(actions)
        return true
    }

    private func scheduleDirectDisambiguationTimer() {
        directDisambiguationTimer?.invalidate()
        let delay = max(directTouchDisambiguationDelay, 0.015)
        directDisambiguationTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.pendingDirectTouch != nil else { return }
                self.directDisambiguationTimer = nil
                _ = self.promotePendingDirectTouchToActive()
            }
        }
    }

    private func clearPendingDirectTouch() {
        directDisambiguationTimer?.invalidate()
        directDisambiguationTimer = nil
        pendingDirectTouch = nil
        pendingDirectSamples.removeAll(keepingCapacity: true)
        pendingDirectStartLocation = .zero
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let pendingFinger = pendingDirectTouch, touches.contains(pendingFinger) {
            if pendingFinger.majorRadius > 26.0 {
                clearPendingDirectTouch()
                state = .failed
                return
            }
            let coalesced = extractSamples(from: event.coalescedTouches(for: pendingFinger) ?? [pendingFinger], isPredicted: false)
            pendingDirectSamples.append(contentsOf: coalesced)
            let movedDist = coalesced.reduce(CGFloat(0)) { currentMax, sample in
                max(currentMax, hypot(sample.location.x - pendingDirectStartLocation.x, sample.location.y - pendingDirectStartLocation.y))
            }
            if movedDist >= directTouchMovementThreshold {
                _ = promotePendingDirectTouchToActive()
            }
            return
        }

        guard let activeTouch = trackedTouch, touches.contains(activeTouch) else { return }
        if activeTouch.type == .pencil {
            recordPencilActivity()
        }

        if didTriggerBlankLongPress {
            return
        }

        let coalesced = extractSamples(from: event.coalescedTouches(for: activeTouch) ?? [activeTouch], isPredicted: false)
        let predicted = extractSamples(from: event.predictedTouches(for: activeTouch) ?? [], isPredicted: true)
        state = .changed

        let actions = contactFilter.processMoved(coalesced: coalesced, predicted: predicted)
        handleFilterActions(actions)
    }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        for touch in touches where touch.type == .pencil {
            guard let index = touch.estimationUpdateIndex?.int64Value else { continue }
            let isStillEstimated = touch.estimatedProperties.contains(.force)
            let actions = contactFilter.processEstimatedUpdate(
                estimationUpdateIndex: index,
                updatedRawForce: touch.force,
                maximumPossibleForce: touch.maximumPossibleForce,
                isStillEstimated: isStillEstimated
            )
            handleFilterActions(actions)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let pendingFinger = pendingDirectTouch, touches.contains(pendingFinger) {
            let coalesced = extractSamples(from: event.coalescedTouches(for: pendingFinger) ?? [pendingFinger], isPredicted: false)
            pendingDirectSamples.append(contentsOf: coalesced)
            guard promotePendingDirectTouchToActive() else { return }
            cancelStrokeTimers()
            let endActions = contactFilter.processEnded(coalesced: [])
            cleanupTouchState(preserveDeferredDot: true)
            state = .ended
            handleFilterActions(endActions)
            return
        }

        guard let activeTouch = trackedTouch, touches.contains(activeTouch) else { return }
        if activeTouch.type == .pencil {
            recordPencilActivity()
        }
        cancelStrokeTimers()

        let wasLongPress = didTriggerBlankLongPress
        let coalesced = extractSamples(from: event.coalescedTouches(for: activeTouch) ?? [activeTouch], isPredicted: false)
        let actions = contactFilter.processEnded(coalesced: coalesced)

        cleanupTouchState(preserveDeferredDot: true)
        // 硬约束：被力门控拒绝的幽灵触控也必须正常走 .ended 静默吞噬，严禁转 .failed 漏透给 WKWebView！
        state = .ended

        if !wasLongPress {
            handleFilterActions(actions)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let pendingFinger = pendingDirectTouch, touches.contains(pendingFinger) {
            clearPendingDirectTouch()
            state = .failed
            return
        }

        guard let activeTouch = trackedTouch, touches.contains(activeTouch) else { return }
        if activeTouch.type == .pencil {
            recordPencilActivity()
        }
        cancelStrokeTimers()

        let fallback = PencilSamplePoint.from(touch: activeTouch, in: view, isPredicted: false)
        let actions = contactFilter.processCancelled(fallbackSample: fallback)
        cleanupTouchState(preserveDeferredDot: true)
        state = .cancelled

        handleFilterActions(actions)
    }

    override func reset() {
        super.reset()
        cancelStrokeTimers()
        clearPendingDirectTouch()
        if hasDispatchedActiveStroke {
            // 兜底闭环：若 UIKit 在未走 touchesEnded/touchesCancelled 的异常路径直接 reset()，强制向宿主派发 .cancelled 防止状态死锁
            let fallback = accumulatedSamples.last ?? PencilSamplePoint(
                location: strokeStartLocation,
                timestamp: CACurrentMediaTime(),
                normalizedForce: 0,
                rawForce: 0,
                maximumPossibleForce: 0,
                altitudeAngle: .pi / 2,
                azimuthAngle: 0,
                azimuthUnitVector: .zero,
                rollAngle: 0,
                isPredicted: false
            )
            hasDispatchedActiveStroke = false
            cleanupTouchState(preserveDeferredDot: false)
            onPencilEvent?(PencilCaptureEvent(
                phase: .cancelled,
                coalescedSamples: [],
                predictedSamples: [],
                primarySample: fallback
            ))
            return
        }
        // 注意：UIKit 在 .ended 后立刻调 reset()，此处必须保留 24ms 极速小数点延迟确认槽！
        cleanupTouchState(preserveDeferredDot: true)
    }

    /// 翻页/滚动/切模式后，旧页未完成的笔画、直触消歧缓冲与仍在等待压感确认的点都不能提交到画布。
    func cancelForLayerChange() {
        let hadPendingDirect = (pendingDirectTouch != nil)
        clearPendingDirectTouch()
        if hadPendingDirect && trackedTouch == nil && !hasDispatchedActiveStroke && !contactFilter.hasActiveDeferredDot {
            if state == .possible { state = .failed }
            return
        }
        guard trackedTouch != nil || hasDispatchedActiveStroke || contactFilter.hasActiveDeferredDot else { return }
        cancelStrokeTimers()
        let fallback = accumulatedSamples.last ?? PencilSamplePoint(
            location: strokeStartLocation,
            timestamp: CACurrentMediaTime(),
            normalizedForce: 0,
            rawForce: 0,
            maximumPossibleForce: 0,
            altitudeAngle: .pi / 2,
            azimuthAngle: 0,
            azimuthUnitVector: .zero,
            rollAngle: 0,
            isPredicted: false
        )
        let hadDispatched = hasDispatchedActiveStroke
        let actions = contactFilter.processCancelled(fallbackSample: fallback)
        cleanupTouchState(preserveDeferredDot: false)
        if state == .began || state == .changed { state = .cancelled }
        handleFilterActions(actions)
        if hadDispatched && hasDispatchedActiveStroke {
            hasDispatchedActiveStroke = false
            onPencilEvent?(PencilCaptureEvent(
                phase: .cancelled,
                coalescedSamples: [],
                predictedSamples: [],
                primarySample: fallback
            ))
        }
    }

    // MARK: 门控动作执行

    private func handleFilterActions(_ actions: [PencilContactFilter.Action]) {
        for action in actions {
            switch action {
            case .silentConsume:
                break

            case .armDeferredDot(let timeout):
                scheduleDeferredDotTimeout(duration: timeout)

            case .cancelDeferredDot:
                cancelDeferredDotTimer()

            case .dispatch(let event):
                dispatchFilteredEvent(event)
            }
        }
    }

    private func dispatchFilteredEvent(_ event: PencilCaptureEvent) {
        switch event.phase {
        case .began:
            isPencilTouching = true
            hasDispatchedActiveStroke = true
            accumulatedSamples.removeAll(keepingCapacity: true)
            maxDisplacementFromStart = 0
            cumulativeArcLength = 0
            lastSampleLocation = nil

            for sample in event.coalescedSamples {
                if let prev = lastSampleLocation {
                    cumulativeArcLength += hypot(sample.location.x - prev.x, sample.location.y - prev.y)
                }
                lastSampleLocation = sample.location
            }
            accumulatedSamples.append(contentsOf: event.coalescedSamples)
            strokeStartLocation = event.coalescedSamples.first?.location ?? event.primarySample.location
            holdAnchorLocation = event.primarySample.location

            onPencilEvent?(event)
            if trackedTouch != nil {
                scheduleBlankLongPressTimerIfNeeded(at: strokeStartLocation)
            }

        case .moved:
            for sample in event.coalescedSamples {
                let dStart = hypot(sample.location.x - strokeStartLocation.x, sample.location.y - strokeStartLocation.y)
                if dStart > maxDisplacementFromStart {
                    maxDisplacementFromStart = dStart
                }
                if let prev = lastSampleLocation {
                    cumulativeArcLength += hypot(sample.location.x - prev.x, sample.location.y - prev.y)
                }
                lastSampleLocation = sample.location
            }
            accumulatedSamples.append(contentsOf: event.coalescedSamples)

            if maxDisplacementFromStart >= blankLongPressMaxDisplacement {
                cancelBlankLongPressTimer()
            }

            if !event.coalescedSamples.isEmpty {
                if holdToSnapEnabled && !didTriggerDrawHold && maxDisplacementFromStart >= 48.0 && cumulativeArcLength >= 56.0 {
                    let maxDrift = event.coalescedSamples.reduce(CGFloat(0)) { currentMax, sample in
                        max(currentMax, hypot(sample.location.x - holdAnchorLocation.x, sample.location.y - holdAnchorLocation.y))
                    }
                    if maxDrift > holdToSnapTolerance {
                        holdAnchorLocation = event.primarySample.location
                        rescheduleDrawHoldTimer(latestSample: event.primarySample)
                    } else if drawHoldTimer == nil {
                        rescheduleDrawHoldTimer(latestSample: event.primarySample)
                    }
                } else if drawHoldTimer != nil {
                    cancelDrawHoldTimer()
                }
            }

            onPencilEvent?(event)

        case .ended:
            isPencilTouching = false
            hasDispatchedActiveStroke = false
            cancelStrokeTimers()
            onPencilEvent?(event)

        case .cancelled:
            isPencilTouching = false
            hasDispatchedActiveStroke = false
            cancelStrokeTimers()
            onPencilEvent?(event)
        }
    }

    // MARK: 内部采样与定时器辅助

    private func extractSamples(from touches: [UITouch], isPredicted: Bool) -> [PencilSamplePoint] {
        touches.map { PencilSamplePoint.from(touch: $0, in: view, isPredicted: isPredicted) }
    }

    private func recordPencilActivity() {
        let now = CACurrentMediaTime()
        lastPencilActivityTimestamp = now
        onPencilActivity?(now)
    }

    private func scheduleDeferredDotTimeout(duration: TimeInterval) {
        cancelDeferredDotTimer()
        deferredDotTimer = Timer.scheduledTimer(withTimeInterval: max(duration, 0.015), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.deferredDotTimer = nil
                self.contactFilter.processDeferredDotTimeout()
            }
        }
    }

    private func cancelDeferredDotTimer() {
        deferredDotTimer?.invalidate()
        deferredDotTimer = nil
    }

    private func scheduleBlankLongPressTimerIfNeeded(at startPoint: CGPoint) {
        cancelBlankLongPressTimer()
        guard blankLongPressEnabled else { return }
        let duration = max(blankLongPressDuration, 0.25)
        blankLongPressTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleBlankLongPressFired()
            }
        }
    }

    private func handleBlankLongPressFired() {
        guard isPencilTouching,
              contactFilter.isEngagedOrSoftReleased,
              maxDisplacementFromStart < blankLongPressMaxDisplacement,
              !didTriggerDrawHold else {
            return
        }
        // Hit testing older shapes can walk an entire drawing. Only do this after a stationary hold.
        guard shouldAllowBlankLongPress?(strokeStartLocation) != false else { return }
        didTriggerBlankLongPress = true
        cancelDrawHoldTimer()
        // 通知外部取消刚刚开始的小墨点预览
        if let sample = accumulatedSamples.last {
            hasDispatchedActiveStroke = false
            onPencilEvent?(PencilCaptureEvent(
                phase: .cancelled,
                coalescedSamples: [],
                predictedSamples: [],
                primarySample: sample
            ))
        }
        onBlankAreaLongPress?(strokeStartLocation)
    }

    private func rescheduleDrawHoldTimer(latestSample: PencilSamplePoint) {
        cancelDrawHoldTimer()
        guard holdToSnapEnabled, !didTriggerDrawHold else { return }
        let duration = min(max(holdToSnapDuration, 0.2), 1.5)
        drawHoldTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDrawHoldFired(sample: latestSample)
            }
        }
    }

    private func handleDrawHoldFired(sample: PencilSamplePoint) {
        guard isPencilTouching, !didTriggerBlankLongPress, !didTriggerDrawHold else { return }
        guard accumulatedSamples.count >= 4 else { return }
        didTriggerDrawHold = true
        onDrawAndHold?(accumulatedSamples.last ?? sample, accumulatedSamples)
    }

    private func cancelDrawHoldTimer() {
        drawHoldTimer?.invalidate()
        drawHoldTimer = nil
    }

    private func cancelBlankLongPressTimer() {
        blankLongPressTimer?.invalidate()
        blankLongPressTimer = nil
    }

    private func cancelStrokeTimers() {
        cancelDrawHoldTimer()
        cancelBlankLongPressTimer()
    }

    private func cleanupTouchState(preserveDeferredDot: Bool) {
        trackedTouch = nil
        isPencilTouching = false
        cumulativeArcLength = 0
        lastSampleLocation = nil
        accumulatedSamples.removeAll(keepingCapacity: true)
        contactFilter.resetActiveTouch(preserveDeferredDot: preserveDeferredDot)
        if !preserveDeferredDot {
            cancelDeferredDotTimer()
        }
    }
}

// MARK: - 智能掌压防误触识别器（仅拦截悬停/抬笔 350ms 内的大半径掌压）

/// 智能防掌压手势识别器：
/// - 仅接收手指直接触控（`allowedTouchTypes = [.direct]`），且 `delaysTouchesBegan = false` 保证正常指尖零延迟！
/// - 仅当 Apple Pencil 正在书写、正在悬停或抬笔后 `350ms` 窗口期内，且触点 `majorRadius > 26` 时吞噬掌压防误点 HTML 按钮。
/// - 正常指尖（`majorRadius <= 25`）或窗口期外直接 `.failed`，100% 穿透至 `WKWebView`！
final class SmartPalmRejectionRecognizer: UIGestureRecognizer {

    /// 判定为手掌边缘的最小接触半径阈值（pt），默认 > 26pt 拦截，<= 25pt 正常指尖零拦截直透。
    var palmRadiusThreshold: CGFloat = 26.0
    /// 抬笔后的防掌压保护窗口（默认 350ms）。
    var postPencilWindowSeconds: CFTimeInterval = 0.35

    /// 实时查询 Apple Pencil 是否正在接触或悬停。
    var isPencilActiveOrHovering: () -> Bool = { false }
    /// 实时查询最近一次 Apple Pencil 活跃时间戳（`CACurrentMediaTime()`）。
    var lastPencilActivityTimestamp: () -> CFTimeInterval = { 0 }

    /// 统计拦截次数（便于诊断面板展示或自动化测试验证）。
    private(set) var rejectedPalmCount: Int = 0
    private var capturedPalmTouches: Set<UITouch> = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    private var isWithinProtectionWindow: Bool {
        if isPencilActiveOrHovering() { return true }
        let last = lastPencilActivityTimestamp()
        guard last > 0 else { return false }
        return (CACurrentMediaTime() - last) <= postPencilWindowSeconds
    }

    private func isPalmTouch(_ touch: UITouch) -> Bool {
        touch.type == .direct && touch.majorRadius > palmRadiusThreshold
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard isWithinProtectionWindow else {
            state = .failed
            return
        }

        let palmTouches = touches.filter { isPalmTouch($0) }
        if palmTouches.isEmpty {
            // 正常指尖（majorRadius <= 25）：立即失败放行，零延迟穿透给 WKWebView
            if capturedPalmTouches.isEmpty {
                state = .failed
            } else {
                for finger in touches { ignore(finger, for: event) }
            }
            return
        }

        // 忽略同时存在的正常指尖，仅吞噬掌压触点
        for touch in touches where !palmTouches.contains(touch) {
            ignore(touch, for: event)
        }
        capturedPalmTouches.formUnion(palmTouches)
        rejectedPalmCount += palmTouches.count
        state = (state == .possible) ? .began : .changed
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if capturedPalmTouches.isEmpty {
            // 若触控最初是小面积接触随后手掌压扁导致半径扩大 > 26pt，且仍在 350ms 保护窗口内，立即接管取消
            if isWithinProtectionWindow {
                let latePalms = touches.filter { isPalmTouch($0) }
                if !latePalms.isEmpty {
                    for touch in touches where !latePalms.contains(touch) {
                        ignore(touch, for: event)
                    }
                    capturedPalmTouches.formUnion(latePalms)
                    rejectedPalmCount += latePalms.count
                    state = .began
                    return
                }
            }
            state = .failed
            return
        }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        capturedPalmTouches.subtract(touches)
        if capturedPalmTouches.isEmpty {
            state = (state == .began || state == .changed) ? .ended : .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        capturedPalmTouches.subtract(touches)
        if capturedPalmTouches.isEmpty {
            state = (state == .began || state == .changed) ? .cancelled : .failed
        }
    }

    override func reset() {
        super.reset()
        capturedPalmTouches.removeAll()
    }
}
