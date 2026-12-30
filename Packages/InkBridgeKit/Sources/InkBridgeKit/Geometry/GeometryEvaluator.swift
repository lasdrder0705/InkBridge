import Foundation

// MARK: - 校验与求值错误类型

/// 动态二维几何校验与求值错误（任何失败都禁止发布坏状态）。
public enum GeometryValidationError: Error, Equatable, Hashable, Sendable, LocalizedError {
    case unsupportedSchemaVersion(Int)
    case emptyScene
    case tooManyObjects(count: Int, limit: Int)
    case invalidObjectID(String)
    case duplicateObjectID(String)
    case missingParent(objectID: String, parentID: String)
    case invalidParentCount(objectID: String, expected: String, actual: Int)
    case invalidParentKind(objectID: String, parentID: String, expected: String)
    case cyclicDependency([String])
    case nonFiniteNumber(context: String)
    case outOfBounds(context: String)
    case degenerateGeometry(objectID: String, reason: String)
    case noRealIntersection(objectID: String, reason: String)
    case invalidDriverLimit(driver: String)

    public var errorCode: String {
        switch self {
        case .unsupportedSchemaVersion: return "unsupportedSchemaVersion"
        case .emptyScene: return "emptyScene"
        case .tooManyObjects: return "tooManyObjects"
        case .invalidObjectID: return "invalidObjectID"
        case .duplicateObjectID: return "duplicateObjectID"
        case .missingParent: return "missingParent"
        case .invalidParentCount: return "invalidParentCount"
        case .invalidParentKind: return "invalidParentKind"
        case .cyclicDependency: return "cyclicDependency"
        case .nonFiniteNumber: return "nonFiniteNumber"
        case .outOfBounds: return "outOfBounds"
        case .degenerateGeometry: return "degenerateGeometry"
        case .noRealIntersection: return "noRealIntersection"
        case .invalidDriverLimit: return "invalidDriverLimit"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            return "不支持的几何规格版本：\(v)"
        case .emptyScene:
            return "几何场景不包含任何对象。"
        case .tooManyObjects(let count, let limit):
            return "几何对象数量（\(count)）超出上限（\(limit)）。"
        case .invalidObjectID(let id):
            return "非法的几何对象标识：\(id)"
        case .duplicateObjectID(let id):
            return "重复的几何对象标识：\(id)"
        case .missingParent(let obj, let parent):
            return "对象 \(obj) 引用了不存在的父对象 \(parent)。"
        case .invalidParentCount(let obj, let expected, let actual):
            return "对象 \(obj) 需要 \(expected) 个父对象，实际收到 \(actual) 个。"
        case .invalidParentKind(let obj, let parent, let expected):
            return "对象 \(obj) 的父对象 \(parent) 类型不匹配（期望 \(expected)）。"
        case .cyclicDependency(let nodes):
            return "几何构造存在循环依赖：\(nodes.joined(separator: " → "))。"
        case .nonFiniteNumber(let ctx):
            return "检测到非有限数值：\(ctx)。"
        case .outOfBounds(let ctx):
            return "参数或坐标越界：\(ctx)。"
        case .degenerateGeometry(let obj, let reason):
            return "对象 \(obj) 发生几何退化：\(reason)。"
        case .noRealIntersection(let obj, let reason):
            return "对象 \(obj) 无有效实交点：\(reason)。"
        case .invalidDriverLimit(let driver):
            return "驱动参数 \(driver) 的取值范围配置无效。"
        }
    }
}

// MARK: - 求值产物模型

/// 直线、射线与线段统一求值表示（无限直线先保留真实点向式，绘制时再按画框裁剪）。
public struct GeometryResolvedLine: Hashable, Sendable {
    public var origin: GeometryPoint2D
    /// 单位方向向量。
    public var direction: GeometryPoint2D
    /// 若为线段，保存真实端点 `(start, end)`；若为射线，保存 `(origin, through)`；若为无限直线，保存参考两点。
    public var startPoint: GeometryPoint2D
    public var endPoint: GeometryPoint2D
    public var isInfinite: Bool
    public var isRay: Bool
    /// 按当前数学画框裁剪后的可视绘制端点（线段直接取 `startPoint...endPoint`）。
    public var clippedStart: GeometryPoint2D?
    public var clippedEnd: GeometryPoint2D?
}

/// 垂足求值结果（区分落在原线段内与落在延长线上）。
public struct GeometryResolvedFootInfo: Hashable, Sendable {
    public var foot: GeometryPoint2D
    public var sourcePoint: GeometryPoint2D
    public var baseStart: GeometryPoint2D
    public var baseEnd: GeometryPoint2D
    /// 垂足在基线上的有向投影参数 `t = dot(P-Q, R-Q) / dot(R-Q, R-Q)`。
    public var parameterT: Double
    public var isOnSegment: Bool
    public var isOnExtension: Bool
    /// 垂足落在延长线时离垂足最近的原线段端点（用于绘制延长虚线）。
    public var extensionAnchor: GeometryPoint2D?
    public var showExtensionDashed: Bool
}

public struct GeometryResolvedCircle: Hashable, Sendable {
    public var center: GeometryPoint2D
    public var radius: Double
}

public struct GeometryResolvedArc: Hashable, Sendable {
    public var center: GeometryPoint2D
    public var radius: Double
    public var startPoint: GeometryPoint2D
    public var endPoint: GeometryPoint2D
    public var startAngle: Double
    public var endAngle: Double
    public var sweepAngle: Double
    public var isCounterClockwise: Bool
}

public struct GeometryResolvedAngle: Hashable, Sendable {
    public var vertex: GeometryPoint2D
    public var ray1End: GeometryPoint2D
    public var ray2End: GeometryPoint2D
    /// 射线 1 的极角（弧度）。
    public var startAngle: Double
    /// 从射线 1 扫向射线 2 的有向角（弧度，逆时针为正）。
    public var sweepAngle: Double
    /// 角度绝对大小（0°~360°）。
    public var degrees: Double
    public var isRightAngle: Bool
    public var showRightAngleBox: Bool
    public var sector: String
}

public struct GeometryResolvedLength: Hashable, Sendable {
    public var start: GeometryPoint2D
    public var end: GeometryPoint2D
    public var midpoint: GeometryPoint2D
    public var value: Double
}

public struct GeometryResolvedEqualMark: Hashable, Sendable {
    public var start: GeometryPoint2D
    public var end: GeometryPoint2D
    public var midpoint: GeometryPoint2D
    public var direction: GeometryPoint2D
    public var markCount: Int
    public var isActive: Bool
}

public enum GeometryResolvedValue: Hashable, Sendable {
    case point(GeometryPoint2D, footInfo: GeometryResolvedFootInfo?)
    case line(GeometryResolvedLine)
    case circle(GeometryResolvedCircle)
    case arc(GeometryResolvedArc)
    case angle(GeometryResolvedAngle)
    case polygon([GeometryPoint2D])
    case length(GeometryResolvedLength)
    case equalMark(GeometryResolvedEqualMark)
}

public struct GeometryResolvedObject: Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: GeometryObjectKind
    public var label: String
    public var isVisible: Bool
    public var revealAt: String?
    public var style: GeometryObjectStyle?
    public var value: GeometryResolvedValue
}

/// 单个已知题设或目标结论的约束验证结果（严格区分「原题结论」与「当前探索观察值」）。
public struct GeometryRelationCheck: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var relation: GeometryRelationKind
    public var source: GeometryRelationSource
    public var isGoal: Bool
    public var isSatisfied: Bool
    public var measuredError: Double
    public var measuredValue: Double?
    public var expectedValue: Double?
    /// `true` 表示所有原题题设保持成立，此项代表原题意义下的已知/结论；`false` 表示原题条件已变，仅作当前探索观察值。
    public var isOriginalProblemConclusion: Bool
    public var statusLabel: String
}

/// 确定性二维几何场景完整求值快照。
public struct GeometryEvaluationResult: Hashable, Sendable {
    public var spec: GeometrySpec
    public var state: GeometryState
    public var topologicalOrder: [String]
    /// 本次增量求值实际重算的对象 ID（全量求值时等于 `topologicalOrder`）。
    public var recomputedIDs: [String]
    /// 场景特征长度 `L`（用于 `1e-6` 相对容差标准化）。
    public var characteristicLength: Double
    public var viewport: GeometryViewport
    public var points: [String: GeometryPoint2D]
    public var objects: [String: GeometryResolvedObject]
    public var orderedObjects: [GeometryResolvedObject]
    public var givenChecks: [GeometryRelationCheck]
    public var goalCheck: GeometryRelationCheck?
    public var invalidatedGivenIDs: Set<String>
    public var updatedBranches: [String: String]
    public var draggableHandles: [GeometryDraggableHandle]
    public var warnings: [String]

    /// 便捷获取指定点坐标。
    public func point(_ id: String) -> GeometryPoint2D? {
        points[id]
    }

    /// 便捷获取指定角度（度数）。
    public func angleDegrees(_ id: String) -> Double? {
        guard case .angle(let a) = objects[id]?.value else { return nil }
        return a.degrees
    }

    /// 便捷获取垂足详情。
    public func footInfo(_ id: String) -> GeometryResolvedFootInfo? {
        guard case .point(_, let info) = objects[id]?.value else { return nil }
        return info
    }

    /// 便捷获取两点距离。
    public func distance(between a: String, and b: String) -> Double? {
        guard let pa = points[a], let pb = points[b] else { return nil }
        return pa.distance(to: pb)
    }
}

/// 状态提交结果（严格事务：失败回退至最后有效状态，绝不发布坏状态）。
public struct GeometryStateTransitionOutcome: Hashable, Sendable {
    public var accepted: Bool
    public var committedState: GeometryState
    public var evaluation: GeometryEvaluationResult
    public var rejectionError: GeometryValidationError?
}

// MARK: - 确定性二维几何求值与校验引擎

public enum GeometryEvaluator: Sendable {

    /// 默认相对几何容差（规范第 13.3.4 节）。
    public static let relativeTolerance: Double = 1e-6
    /// 角度度数容差（约对应 1.7e-5 rad，兼顾浮点反三角精度）。
    public static let angleDegreeTolerance: Double = 1e-3
    /// 两直线近平行判定阈值（归一化二维叉积最小下界）。
    public static let parallelDeterminantMin: Double = 1e-4
    /// 圆周点与弦端点防重合最小弧度间距。
    public static let circleCoincidenceAngleMin: Double = 0.025
    /// 禁止使用的原型污染或危险标识符。
    private static let forbiddenIDs: Set<String> = [
        "__proto__", "prototype", "constructor", "toString", "valueOf", "window", "document"
    ]

    // MARK: 1. 静态拓扑校验（版本 / 有限数 / 上限 / 唯一ID / 引用 / 类型 / 无环）

    public struct ValidatedGraph: Sendable {
        public let objectMap: [String: GeometryObjectSpec]
        public let topologicalOrder: [String]
        public let dependents: [String: [String]]
        public let driverDependents: [String: [String]]
    }

    public static func validateStructure(_ spec: GeometrySpec) -> Result<ValidatedGraph, GeometryValidationError> {
        guard spec.schemaVersion == GeometrySpec.supportedSchemaVersion else {
            return .failure(.unsupportedSchemaVersion(spec.schemaVersion))
        }
        guard !spec.objects.isEmpty else {
            return .failure(.emptyScene)
        }
        guard spec.objects.count <= GeometrySpec.maxObjectCount else {
            return .failure(.tooManyObjects(count: spec.objects.count, limit: GeometrySpec.maxObjectCount))
        }

        // 校验驱动范围与初始驱动值
        for (driverName, limit) in spec.limits {
            guard limit.isValid else {
                return .failure(.invalidDriverLimit(driver: driverName))
            }
        }
        for (driverName, val) in spec.initialState.drivers {
            guard val.isFinite else {
                return .failure(.nonFiniteNumber(context: "initialState.drivers.\(driverName)"))
            }
            if let limit = spec.limits[driverName], !limit.contains(val) {
                return .failure(.outOfBounds(context: "initialState.drivers.\(driverName)=\(val)"))
            }
        }
        for (ptID, pt) in spec.initialState.freePoints {
            guard pt.isFinite else {
                return .failure(.nonFiniteNumber(context: "initialState.freePoints.\(ptID)"))
            }
        }
        if let vp = spec.viewport, !vp.isValid {
            return .failure(.outOfBounds(context: "spec.viewport"))
        }
        if let vp = spec.initialState.viewport, !vp.isValid {
            return .failure(.outOfBounds(context: "initialState.viewport"))
        }

        // 校验 ID 唯一与安全格式
        var objectMap: [String: GeometryObjectSpec] = [:]
        for obj in spec.objects {
            let trimmed = obj.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeIdentifier(trimmed), trimmed == obj.id else {
                return .failure(.invalidObjectID(obj.id))
            }
            guard objectMap[obj.id] == nil else {
                return .failure(.duplicateObjectID(obj.id))
            }
            if let xy = obj.xy, !xy.isFinite {
                return .failure(.nonFiniteNumber(context: "\(obj.id).xy"))
            }
            if let p = obj.parameter, !p.isFinite {
                return .failure(.nonFiniteNumber(context: "\(obj.id).parameter"))
            }
            if let a = obj.angleDegrees, !a.isFinite {
                return .failure(.nonFiniteNumber(context: "\(obj.id).angleDegrees"))
            }
            if let r = obj.radius, (!r.isFinite || r <= 0) {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "半径必须为正有限数"))
            }
            objectMap[obj.id] = obj
        }

        // 校验父对象存在、数量与类型，并构建依赖图
        var inDegree: [String: Int] = [:]
        var dependents: [String: [String]] = [:]
        var driverDependents: [String: [String]] = [:]
        for obj in spec.objects {
            inDegree[obj.id] = 0
            dependents[obj.id] = []
        }

        for obj in spec.objects {
            if let parentCheckError = validateParentTypes(obj: obj, objectMap: objectMap) {
                return .failure(parentCheckError)
            }
            var seenParents: Set<String> = []
            for pID in obj.parents {
                if seenParents.insert(pID).inserted {
                    dependents[pID, default: []].append(obj.id)
                    inDegree[obj.id, default: 0] += 1
                }
            }
            if let driver = obj.driver, !driver.isEmpty {
                driverDependents[driver, default: []].append(obj.id)
            }
        }

        // Kahn 拓扑排序并检查环依赖
        var queue: [String] = []
        for obj in spec.objects where inDegree[obj.id] == 0 {
            queue.append(obj.id)
        }
        var topo: [String] = []
        topo.reserveCapacity(spec.objects.count)
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            topo.append(current)
            for next in dependents[current] ?? [] {
                let deg = (inDegree[next] ?? 1) - 1
                inDegree[next] = deg
                if deg == 0 {
                    queue.append(next)
                }
            }
        }

        if topo.count != spec.objects.count {
            let cyclic = spec.objects.map(\.id).filter { !topo.contains($0) }
            return .failure(.cyclicDependency(cyclic))
        }

        return .success(ValidatedGraph(
            objectMap: objectMap,
            topologicalOrder: topo,
            dependents: dependents,
            driverDependents: driverDependents
        ))
    }

    // MARK: 2. 初始与增量拓扑求值

    /// 验证构造规格并按初始状态求值（同时完成初始非退化检查）。
    public static func evaluateInitial(spec: GeometrySpec) -> Result<GeometryEvaluationResult, GeometryValidationError> {
        evaluate(spec: spec, state: spec.makeInitialState())
    }

    /// 按拓扑顺序执行确定性几何求值；传入 `changedKeys` 与 `previous` 时仅重算受影响子图。
    public static func evaluate(
        spec: GeometrySpec,
        state: GeometryState,
        changedKeys: Set<String>? = nil,
        previous: GeometryEvaluationResult? = nil
    ) -> Result<GeometryEvaluationResult, GeometryValidationError> {
        let graph: ValidatedGraph
        switch validateStructure(spec) {
        case .success(let g): graph = g
        case .failure(let err): return .failure(err)
        }

        // 校验 state 内驱动值与自由点有限性及上下界
        for (driverName, val) in state.drivers {
            guard val.isFinite else {
                return .failure(.nonFiniteNumber(context: "state.drivers.\(driverName)"))
            }
            if let limit = spec.limits[driverName], !limit.contains(val) {
                return .failure(.outOfBounds(context: "state.drivers.\(driverName)=\(val) 超出 [\(limit.min), \(limit.max)]"))
            }
        }
        for (ptID, pt) in state.freePoints {
            guard pt.isFinite else {
                return .failure(.nonFiniteNumber(context: "state.freePoints.\(ptID)"))
            }
            if let limX = spec.limits["\(ptID).x"], !limX.contains(pt.x) {
                return .failure(.outOfBounds(context: "\(ptID).x=\(pt.x)"))
            }
            if let limY = spec.limits["\(ptID).y"], !limY.contains(pt.y) {
                return .failure(.outOfBounds(context: "\(ptID).y=\(pt.y)"))
            }
        }
        if let vp = state.viewport, !vp.isValid {
            return .failure(.outOfBounds(context: "state.viewport"))
        }

        // 计算本次受影响子图（增量求值优化）
        let affectedSet: Set<String>
        let canReusePrevious: Bool
        if let prev = previous,
           prev.spec == spec,
           let changedKeys,
           !changedKeys.isEmpty {
            affectedSet = collectAffectedSubgraph(
                changedKeys: changedKeys,
                graph: graph,
                spec: spec
            )
            canReusePrevious = true
        } else {
            affectedSet = Set(graph.topologicalOrder)
            canReusePrevious = false
        }

        var points: [String: GeometryPoint2D] = canReusePrevious ? (previous?.points ?? [:]) : [:]
        var resolvedMap: [String: GeometryResolvedObject] = canReusePrevious ? (previous?.objects ?? [:]) : [:]
        var updatedBranches = state.branches
        var warnings: [String] = []
        var recomputedIDs: [String] = []

        // 预估特征尺度供退化下限参考
        let seedScale = estimateSeedScale(spec: spec, state: state, existingPoints: points)

        // 按拓扑序求值受影响对象
        for objID in graph.topologicalOrder {
            guard let obj = graph.objectMap[objID] else { continue }
            let isVisible = state.isStageRevealed(obj.revealAt)

            if canReusePrevious, !affectedSet.contains(objID), var cached = resolvedMap[objID] {
                cached.isVisible = isVisible
                resolvedMap[objID] = cached
                continue
            }

            recomputedIDs.append(objID)
            let prevObj = previous?.objects[objID]
            let evalResult = evaluateSingleObject(
                obj: obj,
                spec: spec,
                state: state,
                points: points,
                resolved: resolvedMap,
                previousObject: prevObj,
                branches: &updatedBranches,
                scaleHint: seedScale,
                warnings: &warnings
            )
            switch evalResult {
            case .success(let value):
                if case .point(let pt, _) = value {
                    points[objID] = pt
                }
                let displayLabel = obj.label ?? (obj.kind.isPointKind ? obj.id : "")
                resolvedMap[objID] = GeometryResolvedObject(
                    id: obj.id,
                    kind: obj.kind,
                    label: displayLabel,
                    isVisible: isVisible,
                    revealAt: obj.revealAt,
                    style: obj.style,
                    value: value
                )
            case .failure(let err):
                return .failure(err)
            }
        }

        // 计算场景真实特征长度 L 与数学画框 viewport
        let characteristicLength = computeCharacteristicLength(points: points, resolved: resolvedMap, explicitViewport: state.viewport ?? spec.viewport)
        let viewport = resolveViewport(
            explicit: state.viewport ?? spec.initialState.viewport ?? spec.viewport,
            points: points,
            resolved: resolvedMap
        )

        // 用最终画框对无限直线/射线执行精确裁剪（先无限求交、后按画框裁剪！）
        for objID in graph.topologicalOrder {
            guard var item = resolvedMap[objID] else { continue }
            if case .line(var line) = item.value {
                if line.isInfinite {
                    if let clipped = clipInfiniteLine(origin: line.origin, direction: line.direction, to: viewport) {
                        line.clippedStart = clipped.0
                        line.clippedEnd = clipped.1
                    } else {
                        line.clippedStart = line.startPoint
                        line.clippedEnd = line.endPoint
                    }
                } else if line.isRay {
                    if let clipped = clipRay(origin: line.origin, direction: line.direction, to: viewport) {
                        line.clippedStart = clipped.0
                        line.clippedEnd = clipped.1
                    } else {
                        line.clippedStart = line.startPoint
                        line.clippedEnd = line.endPoint
                    }
                } else {
                    line.clippedStart = line.startPoint
                    line.clippedEnd = line.endPoint
                }
                item.value = .line(line)
                resolvedMap[objID] = item
            }
        }

        // 验证全部 givens（相对容差 1e-6）
        var givenChecks: [GeometryRelationCheck] = []
        var invalidatedGivenIDs: Set<String> = []
        for given in spec.givens {
            let check = verifyGiven(
                given,
                points: points,
                resolved: resolvedMap,
                characteristicLength: characteristicLength
            )
            givenChecks.append(check)
            if !check.isSatisfied {
                invalidatedGivenIDs.insert(given.id)
            }
        }

        // 若有非固定题设被打破，同步取消依赖该题设的 equalMark 标记
        if !invalidatedGivenIDs.isEmpty {
            for objID in graph.topologicalOrder {
                guard let objSpec = graph.objectMap[objID],
                      objSpec.kind == .equalMark,
                      var resolvedObj = resolvedMap[objID],
                      case .equalMark(var mark) = resolvedObj.value else { continue }
                if shouldInvalidateEqualMark(objSpec: objSpec, spec: spec, invalidatedGivenIDs: invalidatedGivenIDs) {
                    mark.isActive = false
                    resolvedObj.value = .equalMark(mark)
                    resolvedMap[objID] = resolvedObj
                }
            }
        }

        // 验证 goal（区分「原题结论」与「当前探索观察值」）
        let goalCheck: GeometryRelationCheck?
        if let goal = spec.goal {
            goalCheck = verifyGoal(
                goal,
                points: points,
                resolved: resolvedMap,
                characteristicLength: characteristicLength,
                allGivensValid: invalidatedGivenIDs.isEmpty
            )
        } else {
            goalCheck = nil
        }

        // 若原题条件已被打破或未允许展示目标结论标记，撤销未授权的直角方框标记
        for objID in graph.topologicalOrder {
            guard let objSpec = graph.objectMap[objID],
                  objSpec.kind == .angle,
                  var resolvedObj = resolvedMap[objID],
                  case .angle(var ang) = resolvedObj.value else { continue }
            let explicitlyMarked = objSpec.markRightAngle ?? false
            let allowedByReveal = state.isStageRevealed(objSpec.revealAt)
            let isGoalAngle = isAnglePartOfGoal(
                objSpec: objSpec,
                goal: spec.goal,
                points: points,
                resolved: resolvedMap,
                characteristicLength: characteristicLength
            )
            let canShowBox: Bool
            if !ang.isRightAngle || !allowedByReveal {
                canShowBox = false
            } else if isGoalAngle {
                canShowBox = state.allowGoalMarkers && invalidatedGivenIDs.isEmpty
            } else {
                canShowBox = explicitlyMarked
            }
            if ang.showRightAngleBox != canShowBox {
                ang.showRightAngleBox = canShowBox
                resolvedObj.value = .angle(ang)
                resolvedMap[objID] = resolvedObj
            }
        }

        // 构造有序对象与可拖动控制手柄
        let orderedObjects = graph.topologicalOrder.compactMap { resolvedMap[$0] }
        let handles = buildDraggableHandles(spec: spec, orderedObjects: orderedObjects, points: points)

        var normalizedState = state
        normalizedState.branches = updatedBranches
        if normalizedState.viewport == nil {
            normalizedState.viewport = viewport
        }

        return .success(GeometryEvaluationResult(
            spec: spec,
            state: normalizedState,
            topologicalOrder: graph.topologicalOrder,
            recomputedIDs: recomputedIDs,
            characteristicLength: characteristicLength,
            viewport: viewport,
            points: points,
            objects: resolvedMap,
            orderedObjects: orderedObjects,
            givenChecks: givenChecks,
            goalCheck: goalCheck,
            invalidatedGivenIDs: invalidatedGivenIDs,
            updatedBranches: updatedBranches,
            draggableHandles: handles,
            warnings: warnings
        ))
    }

    /// 事务性应用状态变更：退化、无交点或越界时绝不发布坏状态，自动回退至最后有效状态。
    public static func applyTransition(
        spec: GeometrySpec,
        lastValidResult: GeometryEvaluationResult,
        proposedState: GeometryState,
        changedKeys: Set<String>? = nil,
        commitRevision: Bool
    ) -> GeometryStateTransitionOutcome {
        var candidateState = proposedState
        candidateState.revision = commitRevision ? (lastValidResult.state.revision + 1) : lastValidResult.state.revision

        switch evaluate(
            spec: spec,
            state: candidateState,
            changedKeys: changedKeys,
            previous: lastValidResult
        ) {
        case .success(let evaluated):
            return GeometryStateTransitionOutcome(
                accepted: true,
                committedState: evaluated.state,
                evaluation: evaluated,
                rejectionError: nil
            )
        case .failure(let error):
            return GeometryStateTransitionOutcome(
                accepted: false,
                committedState: lastValidResult.state,
                evaluation: lastValidResult,
                rejectionError: error
            )
        }
    }

    // MARK: 3. 单对象确定性求值

    private static func evaluateSingleObject(
        obj: GeometryObjectSpec,
        spec: GeometrySpec,
        state: GeometryState,
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject],
        previousObject: GeometryResolvedObject?,
        branches: inout [String: String],
        scaleHint: Double,
        warnings: inout [String]
    ) -> Result<GeometryResolvedValue, GeometryValidationError> {
        let eps = max(scaleHint, 1.0) * relativeTolerance

        switch obj.kind {
        case .fixedPoint:
            guard let xy = obj.xy, xy.isFinite else {
                return .failure(.nonFiniteNumber(context: "\(obj.id).xy"))
            }
            return .success(.point(xy, footInfo: nil))

        case .freePoint:
            let pt = state.freePoints[obj.id] ?? obj.xy
            guard let pt, pt.isFinite else {
                return .failure(.nonFiniteNumber(context: "\(obj.id) freePoint"))
            }
            return .success(.point(pt, footInfo: nil))

        case .midpoint:
            guard let (p1, p2) = resolveTwoEndpoints(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "中点缺少有效两端点"))
            }
            let mid = GeometryPoint2D(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            return .success(.point(mid, footInfo: nil))

        case .pointOnLine:
            guard let base = resolveBaseLine(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "线上点缺少有效基线"))
            }
            let span = max(base.startPoint.distance(to: base.endPoint), 1.0)
            let t: Double
            if let driver = obj.driver, let val = state.drivers[driver] {
                t = val
            } else if let target = state.freePoints[obj.id] {
                let v = base.endPoint - base.startPoint
                let denom = v.lengthSquared
                if denom > eps * eps {
                    t = (target - base.startPoint).dot(v) / denom
                } else {
                    t = (target - base.origin).dot(base.direction) / span
                }
            } else {
                t = obj.parameter ?? 0.5
            }
            guard t.isFinite else {
                return .failure(.nonFiniteNumber(context: "\(obj.id).t"))
            }
            let pos: GeometryPoint2D
            if base.startPoint.distance(to: base.endPoint) > eps {
                pos = base.startPoint + (base.endPoint - base.startPoint) * t
            } else {
                pos = base.origin + base.direction * t
            }
            guard pos.isFinite else {
                return .failure(.nonFiniteNumber(context: "\(obj.id) position"))
            }
            return .success(.point(pos, footInfo: nil))

        case .pointOnSegment:
            guard let (p1, p2) = resolveTwoEndpoints(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "线段上点缺少两端点"))
            }
            let segLen = p1.distance(to: p2)
            guard segLen > eps else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "基准线段长度近零"))
            }
            let rawT: Double
            if let driver = obj.driver, let val = state.drivers[driver] {
                rawT = val
            } else if let target = state.freePoints[obj.id] {
                let v = p2 - p1
                rawT = (target - p1).dot(v) / v.lengthSquared
            } else {
                rawT = obj.parameter ?? 0.5
            }
            guard rawT.isFinite else {
                return .failure(.nonFiniteNumber(context: "\(obj.id).t"))
            }
            // 线段参数严格约束在 [0, 1]
            let t = min(max(rawT, 0.0), 1.0)
            let pos = p1 + (p2 - p1) * t
            return .success(.point(pos, footInfo: nil))

        case .pointOnCircle:
            guard let circle = resolveCircleForPoint(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "圆上点缺少有效基准圆"))
            }
            let angleRad: Double
            if let driver = obj.driver, let val = state.drivers[driver] {
                let isDeg = isDegreeDriver(driverName: driver, limit: spec.limits[driver], obj: obj)
                angleRad = isDeg ? (val * Double.pi / 180.0) : val
            } else if let target = state.freePoints[obj.id] {
                let diff = target - circle.center
                guard diff.length > eps else {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "拖动点落于圆心无法定角"))
                }
                angleRad = atan2(diff.y, diff.x)
            } else if let deg = obj.angleDegrees {
                angleRad = deg * Double.pi / 180.0
            } else {
                angleRad = obj.parameter ?? (Double.pi * 0.5)
            }
            guard angleRad.isFinite else {
                return .failure(.nonFiniteNumber(context: "\(obj.id).angle"))
            }

            // 如果父母中额外指定了弦端点（例如 [circle, A, B]），检查是否与弦端点重合以及自动追踪当前所在弧分支
            if obj.parents.count >= 3,
               let chordA = points[obj.parents[1]],
               let chordB = points[obj.parents[2]] {
                let angA = normalizeAngle2Pi(atan2(chordA.y - circle.center.y, chordA.x - circle.center.x))
                let angB = normalizeAngle2Pi(atan2(chordB.y - circle.center.y, chordB.x - circle.center.x))
                let angP = normalizeAngle2Pi(angleRad)
                if angularDistance(angP, angA) < circleCoincidenceAngleMin
                    || angularDistance(angP, angB) < circleCoincidenceAngleMin {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "圆周点过于接近弦端点，避免重合"))
                }
                // 判定当前圆周点处于从 A 到 B 的逆时针弧还是顺时针弧
                let spanAB = normalizeAngle2Pi(angB - angA)
                let offsetAP = normalizeAngle2Pi(angP - angA)
                let onCCWArcAB = offsetAP < spanAB
                let isMinorCCW = spanAB <= Double.pi
                let currentArcSide: String
                if abs(spanAB - Double.pi) < 1e-4 {
                    currentArcSide = onCCWArcAB ? "upperArc" : "lowerArc"
                } else {
                    let isOnMinor = (onCCWArcAB == isMinorCCW)
                    currentArcSide = isOnMinor ? "minorArc" : "majorArc"
                }
                if let prevBranch = branches[obj.id], prevBranch != currentArcSide {
                    warnings.append("点 \(obj.id) 已切换弧段（\(prevBranch) → \(currentArcSide)），已重新选择角区")
                }
                branches[obj.id] = currentArcSide
            } else if obj.parents.count == 1,
                      case .arc(let arc) = resolved[obj.parents[0]]?.value {
                let angA = normalizeAngle2Pi(arc.startAngle)
                let angB = normalizeAngle2Pi(arc.endAngle)
                let angP = normalizeAngle2Pi(angleRad)
                if angularDistance(angP, angA) < circleCoincidenceAngleMin
                    || angularDistance(angP, angB) < circleCoincidenceAngleMin {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "圆弧上点过于接近弧端点"))
                }
                let span = abs(arc.sweepAngle)
                let offset = arc.isCounterClockwise
                    ? normalizeAngle2Pi(angP - angA)
                    : normalizeAngle2Pi(angA - angP)
                if offset > span + 1e-6 {
                    return .failure(.outOfBounds(context: "点 \(obj.id) 超出指定圆弧范围"))
                }
            }

            let pos = GeometryPoint2D(
                x: circle.center.x + circle.radius * cos(angleRad),
                y: circle.center.y + circle.radius * sin(angleRad)
            )
            return .success(.point(pos, footInfo: nil))

        case .equidistantPoint:
            guard let (pB, pC) = resolveTwoEndpoints(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "等距点缺少基准两点"))
            }
            let baseVec = pC - pB
            let baseLen = baseVec.length
            guard baseLen > eps else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "等距点基准底边长度近零"))
            }
            // 在探索模式下允许直接拖动该点打破等距约束
            if state.isExplorationMode, let freeOverride = state.freePoints[obj.id], freeOverride.isFinite {
                // 仍检查不可与底边共线退化
                let area2 = abs(baseVec.cross(freeOverride - pB))
                if area2 / baseLen < max(1e-4 * baseLen, 1e-5) {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "探索模式下顶点接近底边共线退化"))
                }
                return .success(.point(freeOverride, footInfo: nil))
            }

            let height: Double
            if let driver = obj.driver, let val = state.drivers[driver] {
                height = val
            } else {
                height = obj.parameter ?? (baseLen * 0.75)
            }
            guard height.isFinite else {
                return .failure(.nonFiniteNumber(context: "\(obj.id).height"))
            }
            let minNonDegenerateHeight = max(baseLen * 1e-3, 1e-4)
            guard abs(height) >= minNonDegenerateHeight else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "等腰高度近零发生退化"))
            }
            let branchName = branches[obj.id] ?? obj.branch ?? branches["default"] ?? spec.initialState.branch ?? "aboveBC"
            let sign: Double = (branchName.lowercased().contains("below") || branchName.lowercased() == "negative") ? -1.0 : 1.0
            let mid = GeometryPoint2D(x: (pB.x + pC.x) * 0.5, y: (pB.y + pC.y) * 0.5)
            let normal = GeometryPoint2D(x: -baseVec.y / baseLen, y: baseVec.x / baseLen)
            let pos = mid + normal * (sign * height)
            branches[obj.id] = branchName
            return .success(.point(pos, footInfo: nil))

        case .perpendicularFoot:
            guard let (sourcePt, qPt, rPt) = resolvePerpendicularFootInputs(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "垂足缺少源点或基准直线"))
            }
            let v = rPt - qPt
            let len = v.length
            guard len > eps else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "垂足底边长度近零"))
            }
            let t = (sourcePt - qPt).dot(v) / (len * len)
            guard t.isFinite else {
                return .failure(.nonFiniteNumber(context: "\(obj.id).t"))
            }
            let clampToSegment = obj.projectToSegment ?? false
            let effectiveT = clampToSegment ? min(max(t, 0.0), 1.0) : t
            let foot = qPt + v * effectiveT
            let onSegment = effectiveT >= -1e-9 && effectiveT <= 1.0 + 1e-9
            let onExtension = !clampToSegment && !onSegment
            let extensionAnchor: GeometryPoint2D? = onExtension ? (effectiveT < 0 ? qPt : rPt) : nil
            let footInfo = GeometryResolvedFootInfo(
                foot: foot,
                sourcePoint: sourcePt,
                baseStart: qPt,
                baseEnd: rPt,
                parameterT: effectiveT,
                isOnSegment: onSegment,
                isOnExtension: onExtension,
                extensionAnchor: extensionAnchor,
                showExtensionDashed: obj.showExtensionDashed ?? true
            )
            return .success(.point(foot, footInfo: footInfo))

        case .intersection:
            return evaluateIntersection(
                obj: obj,
                points: points,
                resolved: resolved,
                previousObject: previousObject,
                branches: &branches,
                scaleHint: scaleHint
            )

        case .segment:
            guard obj.parents.count == 2,
                  let p1 = points[obj.parents[0]],
                  let p2 = points[obj.parents[1]] else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "线段缺少两个有效端点"))
            }
            let diff = p2 - p1
            guard let dir = diff.normalized(tolerance: eps) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "线段两端点重合"))
            }
            return .success(.line(GeometryResolvedLine(
                origin: p1,
                direction: dir,
                startPoint: p1,
                endPoint: p2,
                isInfinite: false,
                isRay: false,
                clippedStart: p1,
                clippedEnd: p2
            )))

        case .ray:
            guard !obj.parents.isEmpty, let origin = points[obj.parents[0]] else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "射线缺少起点"))
            }
            let dir: GeometryPoint2D
            let throughPt: GeometryPoint2D
            if obj.parents.count >= 2, let p2 = points[obj.parents[1]] {
                guard let normalized = (p2 - origin).normalized(tolerance: eps) else {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "射线起点与经过点重合"))
                }
                dir = normalized
                throughPt = p2
            } else {
                let rad = resolveAngleRadians(obj: obj, spec: spec, state: state, defaultDegrees: 0)
                dir = GeometryPoint2D(x: cos(rad), y: sin(rad))
                throughPt = origin + dir
            }
            return .success(.line(GeometryResolvedLine(
                origin: origin,
                direction: dir,
                startPoint: origin,
                endPoint: throughPt,
                isInfinite: false,
                isRay: true,
                clippedStart: nil,
                clippedEnd: nil
            )))

        case .line:
            if obj.parents.count >= 2,
               let p1 = points[obj.parents[0]],
               let p2 = points[obj.parents[1]] {
                guard let dir = (p2 - p1).normalized(tolerance: eps) else {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "直线两点重合"))
                }
                return .success(.line(GeometryResolvedLine(
                    origin: p1,
                    direction: dir,
                    startPoint: p1,
                    endPoint: p2,
                    isInfinite: true,
                    isRay: false,
                    clippedStart: nil,
                    clippedEnd: nil
                )))
            } else if obj.parents.count == 1, let pivot = points[obj.parents[0]] {
                let rad = resolveAngleRadians(obj: obj, spec: spec, state: state, defaultDegrees: 0)
                guard rad.isFinite else {
                    return .failure(.nonFiniteNumber(context: "\(obj.id).angle"))
                }
                let dir = GeometryPoint2D(x: cos(rad), y: sin(rad))
                return .success(.line(GeometryResolvedLine(
                    origin: pivot,
                    direction: dir,
                    startPoint: pivot,
                    endPoint: pivot + dir,
                    isInfinite: true,
                    isRay: false,
                    clippedStart: nil,
                    clippedEnd: nil
                )))
            } else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "直线缺少有效定义点"))
            }

        case .parallelLine:
            guard let (through, baseLine) = resolvePointAndBaseLine(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "平行线缺少经过点或基线"))
            }
            return .success(.line(GeometryResolvedLine(
                origin: through,
                direction: baseLine.direction,
                startPoint: through,
                endPoint: through + baseLine.direction,
                isInfinite: true,
                isRay: false,
                clippedStart: nil,
                clippedEnd: nil
            )))

        case .perpendicularLine:
            guard let (through, baseLine) = resolvePointAndBaseLine(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "垂线缺少经过点或基线"))
            }
            let perpDir = GeometryPoint2D(x: -baseLine.direction.y, y: baseLine.direction.x)
            return .success(.line(GeometryResolvedLine(
                origin: through,
                direction: perpDir,
                startPoint: through,
                endPoint: through + perpDir,
                isInfinite: true,
                isRay: false,
                clippedStart: nil,
                clippedEnd: nil
            )))

        case .circle:
            if obj.parents.count == 1, let center = points[obj.parents[0]] {
                let r: Double
                if let driver = obj.driver, let val = state.drivers[driver] {
                    r = val
                } else if let radius = obj.radius {
                    r = radius
                } else {
                    r = obj.parameter ?? 1.0
                }
                guard r.isFinite, r > eps else {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "圆半径必须大于零"))
                }
                return .success(.circle(GeometryResolvedCircle(center: center, radius: r)))
            } else if obj.parents.count == 2,
                      let center = points[obj.parents[0]],
                      let onCirc = points[obj.parents[1]] {
                let r = center.distance(to: onCirc)
                guard r > eps else {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "圆心与圆上点重合"))
                }
                return .success(.circle(GeometryResolvedCircle(center: center, radius: r)))
            } else if obj.parents.count == 3,
                      let a = points[obj.parents[0]],
                      let b = points[obj.parents[1]],
                      let c = points[obj.parents[2]] {
                guard let circ = circumcircle(a: a, b: b, c: c, eps: eps) else {
                    return .failure(.degenerateGeometry(objectID: obj.id, reason: "三点共线无法确定外接圆"))
                }
                return .success(.circle(circ))
            } else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "圆定义参数不足"))
            }

        case .arc:
            guard let (center, r, pStart, pEnd) = resolveArcInputs(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "圆弧缺少圆心或端点"))
            }
            guard r > eps else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "圆弧半径近零"))
            }
            let a1 = normalizeAngle2Pi(atan2(pStart.y - center.y, pStart.x - center.x))
            let a2 = normalizeAngle2Pi(atan2(pEnd.y - center.y, pEnd.x - center.x))
            let ccwSpan = normalizeAngle2Pi(a2 - a1)
            let cwSpan = 2.0 * Double.pi - ccwSpan
            let mode = (obj.sector ?? obj.branch ?? "minor").lowercased()
            let isCCW: Bool
            let sweep: Double
            switch mode {
            case "ccw":
                isCCW = true
                sweep = ccwSpan
            case "cw":
                isCCW = false
                sweep = -cwSpan
            case "major":
                if ccwSpan >= Double.pi {
                    isCCW = true
                    sweep = ccwSpan
                } else {
                    isCCW = false
                    sweep = -cwSpan
                }
            default: // minor
                if ccwSpan <= Double.pi {
                    isCCW = true
                    sweep = ccwSpan
                } else {
                    isCCW = false
                    sweep = -cwSpan
                }
            }
            return .success(.arc(GeometryResolvedArc(
                center: center,
                radius: r,
                startPoint: pStart,
                endPoint: pEnd,
                startAngle: a1,
                endAngle: a2,
                sweepAngle: sweep,
                isCounterClockwise: isCCW
            )))

        case .angle:
            guard obj.parents.count == 3,
                  let p1 = points[obj.parents[0]],
                  let vertex = points[obj.parents[1]],
                  let p2 = points[obj.parents[2]] else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "角需要三个有序点 [P1, 顶点, P2]"))
            }
            let v1 = p1 - vertex
            let v2 = p2 - vertex
            guard let u1 = v1.normalized(tolerance: eps),
                  let u2 = v2.normalized(tolerance: eps) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "角的两边存在零长度射线"))
            }
            let a1 = atan2(u1.y, u1.x)
            let ccw = normalizeAngle2Pi(atan2(u1.cross(u2), u1.dot(u2)))
            let cw = ccw > 1e-12 ? (ccw - 2.0 * Double.pi) : 0.0
            let sectorMode = (obj.sector ?? "interior").lowercased()

            let sweep: Double
            let deg: Double
            switch sectorMode {
            case "ccw":
                sweep = ccw
                deg = ccw * 180.0 / Double.pi
            case "cw":
                sweep = cw
                deg = abs(cw) * 180.0 / Double.pi
            case "reflex":
                if ccw >= Double.pi {
                    sweep = ccw
                    deg = ccw * 180.0 / Double.pi
                } else {
                    sweep = cw
                    deg = abs(cw) * 180.0 / Double.pi
                }
            default: // interior: [0, 180°] 最小夹角区
                if ccw <= Double.pi + 1e-9 {
                    sweep = ccw
                    deg = ccw * 180.0 / Double.pi
                } else {
                    sweep = cw
                    deg = abs(cw) * 180.0 / Double.pi
                }
            }
            let isRight = abs(deg - 90.0) <= angleDegreeTolerance
            return .success(.angle(GeometryResolvedAngle(
                vertex: vertex,
                ray1End: p1,
                ray2End: p2,
                startAngle: a1,
                sweepAngle: sweep,
                degrees: deg,
                isRightAngle: isRight,
                showRightAngleBox: isRight && (obj.markRightAngle ?? false),
                sector: sectorMode
            )))

        case .polygon:
            guard obj.parents.count >= 3 else {
                return .failure(.invalidParentCount(objectID: obj.id, expected: "至少 3", actual: obj.parents.count))
            }
            var verts: [GeometryPoint2D] = []
            verts.reserveCapacity(obj.parents.count)
            for pid in obj.parents {
                guard let pt = points[pid] else {
                    return .failure(.missingParent(objectID: obj.id, parentID: pid))
                }
                verts.append(pt)
            }
            return .success(.polygon(verts))

        case .length:
            guard let (p1, p2) = resolveTwoEndpoints(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "长度标注缺少有效端点"))
            }
            let dist = p1.distance(to: p2)
            let mid = GeometryPoint2D(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            return .success(.length(GeometryResolvedLength(start: p1, end: p2, midpoint: mid, value: dist)))

        case .equalMark:
            guard let (p1, p2) = resolveTwoEndpoints(parents: obj.parents, points: points, resolved: resolved) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "等长标记缺少有效线段"))
            }
            guard let dir = (p2 - p1).normalized(tolerance: eps) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "等长标记线段长度近零"))
            }
            let mid = GeometryPoint2D(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            let count = min(max(obj.markCount ?? 1, 1), 3)
            return .success(.equalMark(GeometryResolvedEqualMark(
                start: p1,
                end: p2,
                midpoint: mid,
                direction: dir,
                markCount: count,
                isActive: true
            )))
        }
    }

    // MARK: 4. 交点求值（无限直线求交、近平行保护、相切防跳变）

    private static func evaluateIntersection(
        obj: GeometryObjectSpec,
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject],
        previousObject: GeometryResolvedObject?,
        branches: inout [String: String],
        scaleHint: Double
    ) -> Result<GeometryResolvedValue, GeometryValidationError> {
        let eps = max(scaleHint, 1.0) * relativeTolerance
        let maxRadius = max(scaleHint, 100.0) * 1000.0

        // 4-point 简写：直线(P0,P1) 与 直线(P2,P3)
        if obj.parents.count == 4,
           let a = points[obj.parents[0]], let b = points[obj.parents[1]],
           let c = points[obj.parents[2]], let d = points[obj.parents[3]] {
            guard let d1 = (b - a).normalized(tolerance: eps),
                  let d2 = (d - c).normalized(tolerance: eps) else {
                return .failure(.degenerateGeometry(objectID: obj.id, reason: "求交直线两端点重合"))
            }
            let l1 = GeometryResolvedLine(origin: a, direction: d1, startPoint: a, endPoint: b, isInfinite: true, isRay: false)
            let l2 = GeometryResolvedLine(origin: c, direction: d2, startPoint: c, endPoint: d, isInfinite: true, isRay: false)
            return intersectTwoLines(objID: obj.id, l1: l1, l2: l2, maxRadius: maxRadius)
        }

        guard obj.parents.count == 2,
              let first = resolved[obj.parents[0]],
              let second = resolved[obj.parents[1]] else {
            return .failure(.invalidParentCount(objectID: obj.id, expected: "2 个线/圆或 4 个点", actual: obj.parents.count))
        }

        let prevPoint: GeometryPoint2D?
        if case .point(let p, _) = previousObject?.value {
            prevPoint = p
        } else {
            prevPoint = nil
        }

        switch (first.value, second.value) {
        case (.line(let l1), .line(let l2)):
            return intersectTwoLines(objID: obj.id, l1: l1, l2: l2, maxRadius: maxRadius)

        case (.line(let line), .circle(let circle)):
            return intersectLineAndCircle(
                obj: obj,
                line: line,
                circle: circle,
                points: points,
                prevPoint: prevPoint,
                branches: &branches,
                eps: eps
            )

        case (.circle(let circle), .line(let line)):
            return intersectLineAndCircle(
                obj: obj,
                line: line,
                circle: circle,
                points: points,
                prevPoint: prevPoint,
                branches: &branches,
                eps: eps
            )

        case (.circle(let c1), .circle(let c2)):
            return intersectTwoCircles(
                obj: obj,
                c1: c1,
                c2: c2,
                points: points,
                prevPoint: prevPoint,
                branches: &branches,
                eps: eps
            )

        default:
            return .failure(.invalidParentKind(objectID: obj.id, parentID: obj.parents[0], expected: "直线/线段/射线/圆"))
        }
    }

    private static func intersectTwoLines(
        objID: String,
        l1: GeometryResolvedLine,
        l2: GeometryResolvedLine,
        maxRadius: Double
    ) -> Result<GeometryResolvedValue, GeometryValidationError> {
        let det = l1.direction.cross(l2.direction)
        guard abs(det) >= parallelDeterminantMin else {
            return .failure(.degenerateGeometry(objectID: objID, reason: "两条直线平行或近平行，拒绝输出超大坐标"))
        }
        let delta = l2.origin - l1.origin
        let t = delta.cross(l2.direction) / det
        let pt = l1.origin + l1.direction * t
        guard pt.isFinite else {
            return .failure(.nonFiniteNumber(context: "\(objID) line-line intersection"))
        }
        let centerRef = GeometryPoint2D(
            x: (l1.origin.x + l2.origin.x) * 0.5,
            y: (l1.origin.y + l2.origin.y) * 0.5
        )
        guard pt.distance(to: centerRef) <= maxRadius else {
            return .failure(.outOfBounds(context: "交点 \(objID) 坐标超出合理数值范围"))
        }
        return .success(.point(pt, footInfo: nil))
    }

    private static func intersectLineAndCircle(
        obj: GeometryObjectSpec,
        line: GeometryResolvedLine,
        circle: GeometryResolvedCircle,
        points: [String: GeometryPoint2D],
        prevPoint: GeometryPoint2D?,
        branches: inout [String: String],
        eps: Double
    ) -> Result<GeometryResolvedValue, GeometryValidationError> {
        let rel = circle.center - line.origin
        let proj = rel.dot(line.direction)
        let foot = line.origin + line.direction * proj
        let dist = foot.distance(to: circle.center)
        if dist > circle.radius + eps {
            return .failure(.noRealIntersection(objectID: obj.id, reason: "直线与圆相离无实交点"))
        }
        let halfChordSq = max(0.0, circle.radius * circle.radius - dist * dist)
        let halfChord = sqrt(halfChordSq)
        let c1 = foot - line.direction * halfChord
        let c2 = foot + line.direction * halfChord
        let chosen = selectIntersectionBranch(
            obj: obj,
            candidates: (c1, c2),
            points: points,
            prevPoint: prevPoint,
            branches: &branches
        )
        return .success(.point(chosen, footInfo: nil))
    }

    private static func intersectTwoCircles(
        obj: GeometryObjectSpec,
        c1: GeometryResolvedCircle,
        c2: GeometryResolvedCircle,
        points: [String: GeometryPoint2D],
        prevPoint: GeometryPoint2D?,
        branches: inout [String: String],
        eps: Double
    ) -> Result<GeometryResolvedValue, GeometryValidationError> {
        let diff = c2.center - c1.center
        let d = diff.length
        guard d > eps else {
            return .failure(.degenerateGeometry(objectID: obj.id, reason: "两圆同心无法唯一求交"))
        }
        if d > c1.radius + c2.radius + eps || d < abs(c1.radius - c2.radius) - eps {
            return .failure(.noRealIntersection(objectID: obj.id, reason: "两圆无实交点"))
        }
        let a = (c1.radius * c1.radius - c2.radius * c2.radius + d * d) / (2.0 * d)
        let hSq = max(0.0, c1.radius * c1.radius - a * a)
        let h = sqrt(hSq)
        let u = GeometryPoint2D(x: diff.x / d, y: diff.y / d)
        let n = GeometryPoint2D(x: -u.y, y: u.x)
        let mid = c1.center + u * a
        let p1 = mid + n * h
        let p2 = mid - n * h
        let chosen = selectIntersectionBranch(
            obj: obj,
            candidates: (p1, p2),
            points: points,
            prevPoint: prevPoint,
            branches: &branches
        )
        return .success(.point(chosen, footInfo: nil))
    }

    private static func selectIntersectionBranch(
        obj: GeometryObjectSpec,
        candidates: (GeometryPoint2D, GeometryPoint2D),
        points: [String: GeometryPoint2D],
        prevPoint: GeometryPoint2D?,
        branches: inout [String: String]
    ) -> GeometryPoint2D {
        let explicit = (branches[obj.id] ?? obj.branch ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if explicit.hasPrefix("otherThan:") {
            let refID = String(explicit.dropFirst("otherThan:".count))
            if let refPt = points[refID] {
                return candidates.0.distance(to: refPt) >= candidates.1.distance(to: refPt) ? candidates.0 : candidates.1
            }
        }
        if explicit.hasPrefix("near:") {
            let refID = String(explicit.dropFirst("near:".count))
            if let refPt = points[refID] {
                return candidates.0.distance(to: refPt) <= candidates.1.distance(to: refPt) ? candidates.0 : candidates.1
            }
        }
        if explicit.hasPrefix("far:") {
            let refID = String(explicit.dropFirst("far:".count))
            if let refPt = points[refID] {
                return candidates.0.distance(to: refPt) >= candidates.1.distance(to: refPt) ? candidates.0 : candidates.1
            }
        }
        // 连续拖动防相切跳变：有前帧有效点且未强制换支时按最小位移连续选支
        if let prev = prevPoint, explicit.isEmpty {
            let d0 = candidates.0.distance(to: prev)
            let d1 = candidates.1.distance(to: prev)
            if d0 <= d1 {
                branches[obj.id] = "first"
                return candidates.0
            } else {
                branches[obj.id] = "second"
                return candidates.1
            }
        }

        switch explicit.lowercased() {
        case "second", "positive", "right", "below", "b", "1":
            branches[obj.id] = "second"
            return candidates.1
        default:
            branches[obj.id] = "first"
            return candidates.0
        }
    }

    // MARK: 5. 约束与结论验证（按特征长度 L 归一化，相对容差 1e-6）

    private static func verifyGiven(
        _ given: GeometryGiven,
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject],
        characteristicLength L: Double
    ) -> GeometryRelationCheck {
        let outcome = evaluateRelation(
            relation: given.relation,
            segments: given.segments,
            lines: given.lines,
            pointsRef: given.points,
            singlePoint: given.point,
            ofPair: given.of,
            angles: given.angles,
            targetValue: given.targetValue,
            circleID: given.circle,
            points: points,
            resolved: resolved,
            characteristicLength: L
        )
        return GeometryRelationCheck(
            id: given.id,
            relation: given.relation,
            source: given.source,
            isGoal: false,
            isSatisfied: outcome.satisfied,
            measuredError: outcome.error,
            measuredValue: outcome.measured,
            expectedValue: outcome.expected,
            isOriginalProblemConclusion: outcome.satisfied,
            statusLabel: outcome.satisfied ? "原题已知成立" : "原题条件已打破"
        )
    }

    private static func verifyGoal(
        _ goal: GeometryGoal,
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject],
        characteristicLength L: Double,
        allGivensValid: Bool
    ) -> GeometryRelationCheck {
        let outcome = evaluateRelation(
            relation: goal.relation,
            segments: goal.segments,
            lines: goal.lines,
            pointsRef: goal.points,
            singlePoint: nil,
            ofPair: nil,
            angles: goal.angles,
            targetValue: goal.targetValue,
            circleID: goal.circle,
            points: points,
            resolved: resolved,
            characteristicLength: L
        )
        let label: String
        if allGivensValid {
            label = outcome.satisfied ? "原题结论成立" : "原题结论未满足"
        } else {
            label = outcome.satisfied ? "原题条件已变 · 当前探索观察值碰巧满足" : "原题条件已变 · 当前探索观察值"
        }
        return GeometryRelationCheck(
            id: goal.id ?? "goal",
            relation: goal.relation,
            source: allGivensValid ? .derived : .exploration,
            isGoal: true,
            isSatisfied: outcome.satisfied,
            measuredError: outcome.error,
            measuredValue: outcome.measured,
            expectedValue: outcome.expected,
            isOriginalProblemConclusion: allGivensValid,
            statusLabel: label
        )
    }

    private struct RelationEvalOutcome {
        let satisfied: Bool
        let error: Double
        let measured: Double?
        let expected: Double?
    }

    private static func evaluateRelation(
        relation: GeometryRelationKind,
        segments: [[String]]?,
        lines: [[String]]?,
        pointsRef: [String]?,
        singlePoint: String?,
        ofPair: [String]?,
        angles: [[String]]?,
        targetValue: Double?,
        circleID: String?,
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject],
        characteristicLength L: Double
    ) -> RelationEvalOutcome {
        let scale = max(L, 1.0)
        switch relation {
        case .equalLength:
            guard let segments, segments.count >= 2,
                  let d1 = segmentLength(segments[0], points: points, resolved: resolved),
                  let d2 = segmentLength(segments[1], points: points, resolved: resolved) else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: nil)
            }
            let err = abs(d1 - d2) / scale
            return RelationEvalOutcome(satisfied: err <= relativeTolerance, error: err, measured: d1, expected: d2)

        case .midpoint:
            guard let pid = singlePoint ?? pointsRef?.first,
                  let pair = ofPair ?? (pointsRef.map { Array($0.dropFirst()) }),
                  pair.count == 2,
                  let p = points[pid], let b = points[pair[0]], let c = points[pair[1]] else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: nil)
            }
            let mid = GeometryPoint2D(x: (b.x + c.x) * 0.5, y: (b.y + c.y) * 0.5)
            let err = p.distance(to: mid) / scale
            return RelationEvalOutcome(satisfied: err <= relativeTolerance, error: err, measured: err, expected: 0)

        case .perpendicular:
            guard let lines, lines.count >= 2,
                  let u1 = lineDirection(lines[0], points: points, resolved: resolved),
                  let u2 = lineDirection(lines[1], points: points, resolved: resolved) else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: 90)
            }
            let dotVal = abs(u1.dot(u2))
            let deg = acos(min(max(u1.dot(u2), -1.0), 1.0)) * 180.0 / Double.pi
            return RelationEvalOutcome(satisfied: dotVal <= relativeTolerance, error: dotVal, measured: deg, expected: 90)

        case .parallel:
            guard let lines, lines.count >= 2,
                  let u1 = lineDirection(lines[0], points: points, resolved: resolved),
                  let u2 = lineDirection(lines[1], points: points, resolved: resolved) else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: 0)
            }
            let crossVal = abs(u1.cross(u2))
            return RelationEvalOutcome(satisfied: crossVal <= relativeTolerance, error: crossVal, measured: crossVal, expected: 0)

        case .angleValue:
            guard let angles, let first = angles.first,
                  let deg = measureAngleDegrees(first, points: points, resolved: resolved),
                  let target = targetValue else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: targetValue)
            }
            let err = abs(deg - target)
            return RelationEvalOutcome(satisfied: err <= angleDegreeTolerance, error: err, measured: deg, expected: target)

        case .supplementaryAngles:
            guard let angles, angles.count >= 2,
                  let d1 = measureAngleDegrees(angles[0], points: points, resolved: resolved),
                  let d2 = measureAngleDegrees(angles[1], points: points, resolved: resolved) else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: 180)
            }
            let sum = d1 + d2
            let err = abs(sum - 180.0)
            return RelationEvalOutcome(satisfied: err <= angleDegreeTolerance, error: err, measured: sum, expected: 180)

        case .complementaryAngles:
            guard let angles, angles.count >= 2,
                  let d1 = measureAngleDegrees(angles[0], points: points, resolved: resolved),
                  let d2 = measureAngleDegrees(angles[1], points: points, resolved: resolved) else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: 90)
            }
            let sum = d1 + d2
            let err = abs(sum - 90.0)
            return RelationEvalOutcome(satisfied: err <= angleDegreeTolerance, error: err, measured: sum, expected: 90)

        case .equalAngle:
            guard let angles, angles.count >= 2,
                  let d1 = measureAngleDegrees(angles[0], points: points, resolved: resolved),
                  let d2 = measureAngleDegrees(angles[1], points: points, resolved: resolved) else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: nil)
            }
            let err = abs(d1 - d2)
            return RelationEvalOutcome(satisfied: err <= angleDegreeTolerance, error: err, measured: d1, expected: d2)

        case .diameterRightAngle:
            guard let angles, let first = angles.first,
                  let deg = measureAngleDegrees(first, points: points, resolved: resolved) else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: 90)
            }
            let err = abs(deg - 90.0)
            return RelationEvalOutcome(satisfied: err <= angleDegreeTolerance, error: err, measured: deg, expected: 90)

        case .inscribedAngle:
            guard let angles, angles.count >= 2,
                  let inscribed = measureAngleDegrees(angles[0], points: points, resolved: resolved),
                  let central = measureAngleDegrees(angles[1], points: points, resolved: resolved) else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: nil)
            }
            // 同弧优弧对应 central/2，劣弧对应 (360 - central)/2
            let errMinor = abs(inscribed - central * 0.5)
            let errMajor = abs(inscribed - (360.0 - central) * 0.5)
            let bestErr = min(errMinor, errMajor)
            let expected = errMinor <= errMajor ? central * 0.5 : (360.0 - central) * 0.5
            return RelationEvalOutcome(satisfied: bestErr <= angleDegreeTolerance, error: bestErr, measured: inscribed, expected: expected)

        case .collinear:
            guard let pts = pointsRef, pts.count >= 3,
                  let a = points[pts[0]], let b = points[pts[1]], let c = points[pts[2]] else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: 0)
            }
            let area = abs((b - a).cross(c - a)) / (scale * scale)
            return RelationEvalOutcome(satisfied: area <= relativeTolerance, error: area, measured: area, expected: 0)

        case .onCircle:
            guard let pid = singlePoint ?? pointsRef?.first,
                  let cid = circleID,
                  let p = points[pid],
                  case .circle(let circ) = resolved[cid]?.value else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: nil)
            }
            let dist = p.distance(to: circ.center)
            let err = abs(dist - circ.radius) / scale
            return RelationEvalOutcome(satisfied: err <= relativeTolerance, error: err, measured: dist, expected: circ.radius)

        case .equidistant:
            guard let pid = singlePoint ?? pointsRef?.first,
                  let pair = ofPair ?? (pointsRef.map { Array($0.dropFirst()) }),
                  pair.count == 2,
                  let p = points[pid], let b = points[pair[0]], let c = points[pair[1]] else {
                return RelationEvalOutcome(satisfied: false, error: .infinity, measured: nil, expected: nil)
            }
            let d1 = p.distance(to: b)
            let d2 = p.distance(to: c)
            let err = abs(d1 - d2) / scale
            return RelationEvalOutcome(satisfied: err <= relativeTolerance, error: err, measured: d1, expected: d2)
        }
    }

    // MARK: 6. Liang-Barsky 无限直线/射线画框裁剪

    /// 将无限直线裁剪到矩形数学画框内，返回与画框相交的两个端点。
    public static func clipInfiniteLine(
        origin: GeometryPoint2D,
        direction: GeometryPoint2D,
        to viewport: GeometryViewport
    ) -> (GeometryPoint2D, GeometryPoint2D)? {
        var tMin = -Double.greatestFiniteMagnitude
        var tMax = Double.greatestFiniteMagnitude
        let p = [-direction.x, direction.x, -direction.y, direction.y]
        let q = [
            origin.x - viewport.minX,
            viewport.maxX - origin.x,
            origin.y - viewport.minY,
            viewport.maxY - origin.y
        ]
        for i in 0..<4 {
            if abs(p[i]) < 1e-12 {
                if q[i] < 0 { return nil }
            } else {
                let r = q[i] / p[i]
                if p[i] < 0 {
                    tMin = max(tMin, r)
                } else {
                    tMax = min(tMax, r)
                }
            }
        }
        guard tMin <= tMax, tMin.isFinite, tMax.isFinite else { return nil }
        return (origin + direction * tMin, origin + direction * tMax)
    }

    /// 将射线裁剪到矩形数学画框内（`t >= 0`）。
    public static func clipRay(
        origin: GeometryPoint2D,
        direction: GeometryPoint2D,
        to viewport: GeometryViewport
    ) -> (GeometryPoint2D, GeometryPoint2D)? {
        var tMin = 0.0
        var tMax = Double.greatestFiniteMagnitude
        let p = [-direction.x, direction.x, -direction.y, direction.y]
        let q = [
            origin.x - viewport.minX,
            viewport.maxX - origin.x,
            origin.y - viewport.minY,
            viewport.maxY - origin.y
        ]
        for i in 0..<4 {
            if abs(p[i]) < 1e-12 {
                if q[i] < 0 { return nil }
            } else {
                let r = q[i] / p[i]
                if p[i] < 0 {
                    tMin = max(tMin, r)
                } else {
                    tMax = min(tMax, r)
                }
            }
        }
        guard tMin <= tMax, tMin.isFinite, tMax.isFinite else { return nil }
        return (origin + direction * tMin, origin + direction * tMax)
    }

    // MARK: 7. 内部工具与依赖子图辅助函数

    private static func isSafeIdentifier(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 48, !forbiddenIDs.contains(id) else { return false }
        for scalar in id.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 65 && v <= 90) // A-Z
                || (v >= 97 && v <= 122) // a-z
                || (v >= 48 && v <= 57) // 0-9
                || v == 95 || v == 45 || v == 39 // _ - '
                || (v >= 0x4E00 && v <= 0x9FFF) // 常见中文
                || (v >= 0x0391 && v <= 0x03C9) // 希腊字母
            if !ok { return false }
        }
        return true
    }

    private static func validateParentTypes(
        obj: GeometryObjectSpec,
        objectMap: [String: GeometryObjectSpec]
    ) -> GeometryValidationError? {
        for pID in obj.parents {
            guard objectMap[pID] != nil else {
                return .missingParent(objectID: obj.id, parentID: pID)
            }
        }

        func kindOf(_ id: String) -> GeometryObjectKind { objectMap[id]!.kind }

        switch obj.kind {
        case .fixedPoint, .freePoint:
            return nil
        case .midpoint, .length, .equalMark:
            if obj.parents.count == 1 {
                guard kindOf(obj.parents[0]).isLineLikeKind else {
                    return .invalidParentKind(objectID: obj.id, parentID: obj.parents[0], expected: "线段")
                }
            } else if obj.parents.count == 2 {
                for pid in obj.parents where !kindOf(pid).isPointKind {
                    return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
                }
            } else {
                return .invalidParentCount(objectID: obj.id, expected: "1 条线段或 2 个点", actual: obj.parents.count)
            }
        case .pointOnLine, .pointOnSegment:
            if obj.parents.count == 1 {
                guard kindOf(obj.parents[0]).isLineLikeKind else {
                    return .invalidParentKind(objectID: obj.id, parentID: obj.parents[0], expected: "直线/线段/射线")
                }
            } else if obj.parents.count == 2 {
                for pid in obj.parents where !kindOf(pid).isPointKind {
                    return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
                }
            } else {
                return .invalidParentCount(objectID: obj.id, expected: "1 条线或 2 个点", actual: obj.parents.count)
            }
        case .pointOnCircle:
            guard !obj.parents.isEmpty else {
                return .invalidParentCount(objectID: obj.id, expected: "圆/弧或圆心+点", actual: 0)
            }
            let firstKind = kindOf(obj.parents[0])
            if firstKind == .circle || firstKind == .arc {
                for extra in obj.parents.dropFirst() where !kindOf(extra).isPointKind {
                    return .invalidParentKind(objectID: obj.id, parentID: extra, expected: "点")
                }
            } else if obj.parents.count == 2 {
                for pid in obj.parents where !kindOf(pid).isPointKind {
                    return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
                }
            } else {
                return .invalidParentKind(objectID: obj.id, parentID: obj.parents[0], expected: "圆/弧")
            }
        case .equidistantPoint, .segment:
            guard obj.parents.count == 2 else {
                return .invalidParentCount(objectID: obj.id, expected: "2", actual: obj.parents.count)
            }
            for pid in obj.parents where !kindOf(pid).isPointKind {
                return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
            }
        case .perpendicularFoot, .parallelLine, .perpendicularLine:
            guard obj.parents.count == 2 || obj.parents.count == 3 else {
                return .invalidParentCount(objectID: obj.id, expected: "2 或 3", actual: obj.parents.count)
            }
            guard kindOf(obj.parents[0]).isPointKind else {
                return .invalidParentKind(objectID: obj.id, parentID: obj.parents[0], expected: "点")
            }
            if obj.parents.count == 2 {
                guard kindOf(obj.parents[1]).isLineLikeKind else {
                    return .invalidParentKind(objectID: obj.id, parentID: obj.parents[1], expected: "直线/线段/射线")
                }
            } else {
                for pid in obj.parents.dropFirst() where !kindOf(pid).isPointKind {
                    return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
                }
            }
        case .intersection:
            if obj.parents.count == 4 {
                for pid in obj.parents where !kindOf(pid).isPointKind {
                    return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
                }
            } else if obj.parents.count == 2 {
                for pid in obj.parents {
                    let k = kindOf(pid)
                    guard k.isLineLikeKind || k == .circle else {
                        return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "直线/线段/射线/圆")
                    }
                }
            } else {
                return .invalidParentCount(objectID: obj.id, expected: "2 个线/圆或 4 个点", actual: obj.parents.count)
            }
        case .ray, .line:
            guard obj.parents.count == 1 || obj.parents.count == 2 else {
                return .invalidParentCount(objectID: obj.id, expected: "1 或 2", actual: obj.parents.count)
            }
            for pid in obj.parents where !kindOf(pid).isPointKind {
                return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
            }
        case .circle:
            guard (1...3).contains(obj.parents.count) else {
                return .invalidParentCount(objectID: obj.id, expected: "1~3", actual: obj.parents.count)
            }
            for pid in obj.parents where !kindOf(pid).isPointKind {
                return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
            }
        case .arc:
            guard obj.parents.count == 3 else {
                return .invalidParentCount(objectID: obj.id, expected: "3", actual: obj.parents.count)
            }
            let firstKind = kindOf(obj.parents[0])
            guard firstKind == .circle || firstKind.isPointKind else {
                return .invalidParentKind(objectID: obj.id, parentID: obj.parents[0], expected: "圆或圆心点")
            }
            for pid in obj.parents.dropFirst() where !kindOf(pid).isPointKind {
                return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
            }
        case .angle:
            guard obj.parents.count == 3 else {
                return .invalidParentCount(objectID: obj.id, expected: "3", actual: obj.parents.count)
            }
            for pid in obj.parents where !kindOf(pid).isPointKind {
                return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
            }
        case .polygon:
            guard obj.parents.count >= 3 else {
                return .invalidParentCount(objectID: obj.id, expected: "至少 3", actual: obj.parents.count)
            }
            for pid in obj.parents where !kindOf(pid).isPointKind {
                return .invalidParentKind(objectID: obj.id, parentID: pid, expected: "点")
            }
        }
        return nil
    }

    private static func collectAffectedSubgraph(
        changedKeys: Set<String>,
        graph: ValidatedGraph,
        spec: GeometrySpec
    ) -> Set<String> {
        var queue: [String] = []
        var visited: Set<String> = []

        for key in changedKeys {
            if graph.objectMap[key] != nil, visited.insert(key).inserted {
                queue.append(key)
            }
            for depObj in graph.driverDependents[key] ?? [] where visited.insert(depObj).inserted {
                queue.append(depObj)
            }
        }

        // BFS 向下传播到所有直接与间接依赖对象
        var idx = 0
        while idx < queue.count {
            let cur = queue[idx]
            idx += 1
            for child in graph.dependents[cur] ?? [] where visited.insert(child).inserted {
                queue.append(child)
            }
        }

        // 若有 equalMark 绑定被影响的线段，也确保一起刷新
        for obj in spec.objects where obj.kind == .equalMark {
            if obj.parents.contains(where: { visited.contains($0) }) {
                visited.insert(obj.id)
            }
        }
        return visited
    }

    private static func estimateSeedScale(
        spec: GeometrySpec,
        state: GeometryState,
        existingPoints: [String: GeometryPoint2D]
    ) -> Double {
        if let vp = state.viewport ?? spec.initialState.viewport ?? spec.viewport, vp.isValid {
            return max(vp.diagonalLength, 1.0)
        }
        var pts: [GeometryPoint2D] = Array(existingPoints.values)
        for obj in spec.objects {
            if let xy = obj.xy, xy.isFinite { pts.append(xy) }
        }
        for pt in state.freePoints.values where pt.isFinite {
            pts.append(pt)
        }
        guard pts.count >= 2 else { return 10.0 }
        let xs = pts.map(\.x)
        let ys = pts.map(\.y)
        let span = hypot((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
        return max(span, 1.0)
    }

    private static func computeCharacteristicLength(
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject],
        explicitViewport: GeometryViewport?
    ) -> Double {
        var minX = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var hasAny = false

        for pt in points.values where pt.isFinite {
            minX = min(minX, pt.x); maxX = max(maxX, pt.x)
            minY = min(minY, pt.y); maxY = max(maxY, pt.y)
            hasAny = true
        }
        for obj in resolved.values {
            if case .circle(let c) = obj.value {
                minX = min(minX, c.center.x - c.radius); maxX = max(maxX, c.center.x + c.radius)
                minY = min(minY, c.center.y - c.radius); maxY = max(maxY, c.center.y + c.radius)
                hasAny = true
            }
        }
        if hasAny {
            let diag = hypot(maxX - minX, maxY - minY)
            if diag > 1e-6 { return diag }
        }
        if let vp = explicitViewport, vp.isValid {
            return max(vp.diagonalLength, 1.0)
        }
        return 10.0
    }

    private static func resolveViewport(
        explicit: GeometryViewport?,
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> GeometryViewport {
        if let explicit, explicit.isValid {
            return explicit
        }
        var minX = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var hasAny = false

        for pt in points.values where pt.isFinite {
            minX = min(minX, pt.x); maxX = max(maxX, pt.x)
            minY = min(minY, pt.y); maxY = max(maxY, pt.y)
            hasAny = true
        }
        for obj in resolved.values {
            if case .circle(let c) = obj.value {
                minX = min(minX, c.center.x - c.radius); maxX = max(maxX, c.center.x + c.radius)
                minY = min(minY, c.center.y - c.radius); maxY = max(maxY, c.center.y + c.radius)
                hasAny = true
            }
        }
        guard hasAny else {
            return GeometryViewport(minX: -6, maxX: 6, minY: -5, maxY: 5)
        }
        let w = max(maxX - minX, 2.0)
        let h = max(maxY - minY, 2.0)
        let pad = max(w, h) * 0.22
        return GeometryViewport(
            minX: minX - pad,
            maxX: maxX + pad,
            minY: minY - pad,
            maxY: maxY + pad
        )
    }

    private static func resolveTwoEndpoints(
        parents: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> (GeometryPoint2D, GeometryPoint2D)? {
        if parents.count == 2, let p1 = points[parents[0]], let p2 = points[parents[1]] {
            return (p1, p2)
        }
        if parents.count == 1, case .line(let l) = resolved[parents[0]]?.value {
            return (l.startPoint, l.endPoint)
        }
        return nil
    }

    private static func resolveBaseLine(
        parents: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> GeometryResolvedLine? {
        if parents.count == 1, case .line(let l) = resolved[parents[0]]?.value {
            return l
        }
        if parents.count == 2,
           let p1 = points[parents[0]],
           let p2 = points[parents[1]],
           let dir = (p2 - p1).normalized() {
            return GeometryResolvedLine(
                origin: p1,
                direction: dir,
                startPoint: p1,
                endPoint: p2,
                isInfinite: true,
                isRay: false
            )
        }
        return nil
    }

    private static func resolvePointAndBaseLine(
        parents: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> (GeometryPoint2D, GeometryResolvedLine)? {
        guard !parents.isEmpty, let pt = points[parents[0]] else { return nil }
        if parents.count == 2, case .line(let l) = resolved[parents[1]]?.value {
            return (pt, l)
        }
        if parents.count == 3,
           let q = points[parents[1]],
           let r = points[parents[2]],
           let dir = (r - q).normalized() {
            return (pt, GeometryResolvedLine(origin: q, direction: dir, startPoint: q, endPoint: r, isInfinite: true, isRay: false))
        }
        return nil
    }

    private static func resolvePerpendicularFootInputs(
        parents: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> (GeometryPoint2D, GeometryPoint2D, GeometryPoint2D)? {
        guard !parents.isEmpty, let source = points[parents[0]] else { return nil }
        if parents.count == 3,
           let q = points[parents[1]],
           let r = points[parents[2]] {
            return (source, q, r)
        }
        if parents.count == 2, case .line(let line) = resolved[parents[1]]?.value {
            return (source, line.startPoint, line.endPoint)
        }
        return nil
    }

    private static func resolveCircleForPoint(
        parents: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> GeometryResolvedCircle? {
        guard !parents.isEmpty else { return nil }
        if case .circle(let c) = resolved[parents[0]]?.value {
            return c
        }
        if case .arc(let arc) = resolved[parents[0]]?.value {
            return GeometryResolvedCircle(center: arc.center, radius: arc.radius)
        }
        if parents.count == 2,
           let center = points[parents[0]],
           let onCirc = points[parents[1]] {
            let r = center.distance(to: onCirc)
            guard r > 1e-9 else { return nil }
            return GeometryResolvedCircle(center: center, radius: r)
        }
        return nil
    }

    private static func resolveArcInputs(
        parents: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> (GeometryPoint2D, Double, GeometryPoint2D, GeometryPoint2D)? {
        guard parents.count == 3,
              let p1 = points[parents[1]],
              let p2 = points[parents[2]] else { return nil }
        if case .circle(let c) = resolved[parents[0]]?.value {
            return (c.center, c.radius, p1, p2)
        }
        if let center = points[parents[0]] {
            let r = center.distance(to: p1)
            return (center, r, p1, p2)
        }
        return nil
    }

    private static func circumcircle(
        a: GeometryPoint2D,
        b: GeometryPoint2D,
        c: GeometryPoint2D,
        eps: Double
    ) -> GeometryResolvedCircle? {
        let d = 2.0 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        guard abs(d) > eps * eps else { return nil }
        let a2 = a.lengthSquared
        let b2 = b.lengthSquared
        let c2 = c.lengthSquared
        let ux = (a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d
        let uy = (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d
        let center = GeometryPoint2D(x: ux, y: uy)
        let radius = center.distance(to: a)
        guard center.isFinite, radius.isFinite, radius > eps else { return nil }
        return GeometryResolvedCircle(center: center, radius: radius)
    }

    private static func isDegreeDriver(
        driverName: String,
        limit: GeometryDriverLimit?,
        obj: GeometryObjectSpec
    ) -> Bool {
        if let unit = limit?.unit?.lowercased(), unit == "deg" || unit == "°" || unit == "degree" {
            return true
        }
        if let unit = limit?.unit?.lowercased(), unit == "rad" || unit == "radian" {
            return false
        }
        let lower = driverName.lowercased()
        if lower.contains("deg") || lower.contains("angle") {
            return true
        }
        if obj.angleDegrees != nil {
            return true
        }
        if let limit, abs(limit.max - limit.min) > 2.0 * Double.pi + 0.5 {
            return true
        }
        return false
    }

    private static func resolveAngleRadians(
        obj: GeometryObjectSpec,
        spec: GeometrySpec,
        state: GeometryState,
        defaultDegrees: Double
    ) -> Double {
        if let driver = obj.driver, let val = state.drivers[driver] {
            return isDegreeDriver(driverName: driver, limit: spec.limits[driver], obj: obj)
                ? val * Double.pi / 180.0
                : val
        }
        if let deg = obj.angleDegrees {
            return deg * Double.pi / 180.0
        }
        if let rad = obj.parameter {
            return rad
        }
        return defaultDegrees * Double.pi / 180.0
    }

    private static func normalizeAngle2Pi(_ rad: Double) -> Double {
        let twoPi = 2.0 * Double.pi
        var v = rad.truncatingRemainder(dividingBy: twoPi)
        if v < 0 { v += twoPi }
        return v
    }

    private static func angularDistance(_ a: Double, _ b: Double) -> Double {
        let diff = abs(normalizeAngle2Pi(a) - normalizeAngle2Pi(b))
        return min(diff, 2.0 * Double.pi - diff)
    }

    private static func segmentLength(
        _ ref: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> Double? {
        if ref.count == 2, let p1 = points[ref[0]], let p2 = points[ref[1]] {
            return p1.distance(to: p2)
        }
        if ref.count == 1, case .line(let l) = resolved[ref[0]]?.value {
            return l.startPoint.distance(to: l.endPoint)
        }
        return nil
    }

    private static func lineDirection(
        _ ref: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> GeometryPoint2D? {
        if ref.count == 2, let p1 = points[ref[0]], let p2 = points[ref[1]] {
            return (p2 - p1).normalized()
        }
        if ref.count == 1, case .line(let l) = resolved[ref[0]]?.value {
            return l.direction
        }
        return nil
    }

    private static func measureAngleDegrees(
        _ ref: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> Double? {
        if ref.count == 1, case .angle(let a) = resolved[ref[0]]?.value {
            return a.degrees
        }
        if ref.count == 3,
           let p1 = points[ref[0]],
           let v = points[ref[1]],
           let p2 = points[ref[2]],
           let u1 = (p1 - v).normalized(),
           let u2 = (p2 - v).normalized() {
            let dotVal = min(max(u1.dot(u2), -1.0), 1.0)
            return acos(dotVal) * 180.0 / Double.pi
        }
        return nil
    }

    private static func shouldInvalidateEqualMark(
        objSpec: GeometryObjectSpec,
        spec: GeometrySpec,
        invalidatedGivenIDs: Set<String>
    ) -> Bool {
        if let gid = objSpec.givenID {
            return invalidatedGivenIDs.contains(gid)
        }
        for given in spec.givens where invalidatedGivenIDs.contains(given.id) && given.relation == .equalLength {
            guard let segments = given.segments else { continue }
            for seg in segments {
                if Set(seg) == Set(objSpec.parents) {
                    return true
                }
                if objSpec.parents.count == 1,
                   let segObj = spec.objects.first(where: { $0.id == objSpec.parents[0] }),
                   Set(segObj.parents) == Set(seg) {
                    return true
                }
            }
        }
        return false
    }

    private static func isAnglePartOfGoal(
        objSpec: GeometryObjectSpec,
        goal: GeometryGoal?,
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject],
        characteristicLength L: Double
    ) -> Bool {
        guard let goal else { return false }
        if let angles = goal.angles {
            for ref in angles {
                if ref == [objSpec.id] || ref == objSpec.parents {
                    return true
                }
            }
        }
        if (goal.relation == .perpendicular || goal.relation == .diameterRightAngle),
           let lines = goal.lines, lines.count >= 2,
           objSpec.parents.count == 3,
           let p1 = points[objSpec.parents[0]],
           let v = points[objSpec.parents[1]],
           let p2 = points[objSpec.parents[2]],
           let r1 = (p1 - v).normalized(),
           let r2 = (p2 - v).normalized(),
           let l1 = resolveGoalLine(lines[0], points: points, resolved: resolved),
           let l2 = resolveGoalLine(lines[1], points: points, resolved: resolved) {
            let tol = max(L, 1.0) * 1e-4
            let dToL1 = abs((v - l1.origin).cross(l1.direction))
            let dToL2 = abs((v - l2.origin).cross(l2.direction))
            guard dToL1 <= tol && dToL2 <= tol else { return false }
            let directMatch = abs(r1.cross(l1.direction)) <= 1e-4 && abs(r2.cross(l2.direction)) <= 1e-4
            let swappedMatch = abs(r1.cross(l2.direction)) <= 1e-4 && abs(r2.cross(l1.direction)) <= 1e-4
            if directMatch || swappedMatch {
                return true
            }
        }
        return false
    }

    private static func resolveGoalLine(
        _ ref: [String],
        points: [String: GeometryPoint2D],
        resolved: [String: GeometryResolvedObject]
    ) -> (origin: GeometryPoint2D, direction: GeometryPoint2D)? {
        if ref.count == 2,
           let a = points[ref[0]],
           let b = points[ref[1]],
           let dir = (b - a).normalized() {
            return (a, dir)
        }
        if ref.count == 1, case .line(let line) = resolved[ref[0]]?.value {
            return (line.origin, line.direction)
        }
        return nil
    }

    private static func buildDraggableHandles(
        spec: GeometrySpec,
        orderedObjects: [GeometryResolvedObject],
        points: [String: GeometryPoint2D]
    ) -> [GeometryDraggableHandle] {
        var handles: [GeometryDraggableHandle] = []
        let specMap = Dictionary(uniqueKeysWithValues: spec.objects.map { ($0.id, $0) })
        for resolved in orderedObjects where resolved.isVisible {
            guard let objSpec = specMap[resolved.id], objSpec.isEffectivelyDraggable else { continue }
            guard let pt = points[resolved.id] else { continue }
            handles.append(GeometryDraggableHandle(
                id: resolved.id,
                kind: objSpec.kind.rawValue,
                mathXY: pt,
                viewportXY: nil,
                hitRadius: 24.0,
                driver: objSpec.driver
            ))
        }
        return handles
    }
}

// MARK: - 安全静态 SVG 回退渲染器（离线资源缺失或快照兜底，严格通过白名单净化）

public enum GeometryStaticSVGRenderer: Sendable {

    /// 从已校验的 `GeometryEvaluationResult` 生成离线安全静态 SVG（零脚本、等比例、隐藏未揭示阶段对象）。
    public static func renderSVG(
        evaluation: GeometryEvaluationResult,
        width: Double = 420,
        height: Double = 320,
        theme: AIMathCardTheme = .light,
        focusedIDs: Set<String> = []
    ) -> String {
        let w = max(width, 160)
        let h = max(height, 140)
        let pad: Double = 22
        let vp = evaluation.viewport

        // 等比例映射 mathXY -> SVG 像素（Y 轴向下翻转）
        let innerW = max(w - pad * 2, 40)
        let innerH = max(h - pad * 2, 40)
        let scale = min(innerW / max(vp.width, 1e-6), innerH / max(vp.height, 1e-6))
        let offsetX = pad + (innerW - vp.width * scale) * 0.5
        let offsetY = pad + (innerH - vp.height * scale) * 0.5

        func map(_ pt: GeometryPoint2D) -> (Double, Double) {
            let sx = offsetX + (pt.x - vp.minX) * scale
            let sy = offsetY + (vp.maxY - pt.y) * scale
            return (sx, sy)
        }

        let isDark = theme == .dark
        let bgColor = isDark ? "#1B1E25" : "#FFFFFF"
        let strokeInk = isDark ? "#E5E7EB" : "#1F2937"
        let accentBlue = isDark ? "#60A5FA" : "#1E78FF"
        let auxAmber = isDark ? "#F59E0B" : "#D97706"
        let focusCoral = "#D54D16"
        let subtleGrid = isDark ? "#2D3340" : "#E5E7EB"
        let polyFill = isDark ? "rgba(96,165,250,0.10)" : "rgba(30,120,255,0.06)"

        var parts: [String] = []
        parts.append(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \#(fmt(w)) \#(fmt(h))" width="\#(fmt(w))" height="\#(fmt(h))" preserveAspectRatio="xMidYMid meet" role="img" aria-label="动态几何静态预览">"#)
        parts.append(#"<rect x="0" y="0" width="\#(fmt(w))" height="\#(fmt(h))" fill="\#(bgColor)"/>"#)

        // 1. 多边形底色层
        for obj in evaluation.orderedObjects where obj.isVisible {
            if case .polygon(let verts) = obj.value, verts.count >= 3 {
                let ptsStr = verts.map { pt -> String in
                    let p = map(pt)
                    return "\(fmt(p.0)),\(fmt(p.1))"
                }.joined(separator: " ")
                let fill = obj.style?.fillColor ?? polyFill
                let stroke = focusedIDs.contains(obj.id) ? focusCoral : (obj.style?.color ?? accentBlue)
                parts.append(#"<polygon points="\#(ptsStr)" fill="\#(escapeAttr(fill))" stroke="\#(escapeAttr(stroke))" stroke-width="1.6"/>"#)
            }
        }

        // 2. 圆与弧
        for obj in evaluation.orderedObjects where obj.isVisible {
            let isFocused = focusedIDs.contains(obj.id)
            switch obj.value {
            case .circle(let circ):
                let c = map(circ.center)
                let rPx = circ.radius * scale
                let stroke = isFocused ? focusCoral : (obj.style?.color ?? strokeInk)
                parts.append(#"<circle cx="\#(fmt(c.0))" cy="\#(fmt(c.1))" r="\#(fmt(rPx))" fill="none" stroke="\#(escapeAttr(stroke))" stroke-width="\#(isFocused ? "2.4" : "1.8")"/>"#)
            case .arc(let arc):
                let sPt = map(arc.startPoint)
                let ePt = map(arc.endPoint)
                let rPx = arc.radius * scale
                let largeArc = abs(arc.sweepAngle) > Double.pi ? 1 : 0
                // SVG Y 轴向下，math 逆时针在 SVG 中 sweep-flag = 0
                let sweepFlag = arc.isCounterClockwise ? 0 : 1
                let stroke = isFocused ? focusCoral : (obj.style?.color ?? accentBlue)
                parts.append(#"<path d="M \#(fmt(sPt.0)) \#(fmt(sPt.1)) A \#(fmt(rPx)) \#(fmt(rPx)) 0 \#(largeArc) \#(sweepFlag) \#(fmt(ePt.0)) \#(fmt(ePt.1))" fill="none" stroke="\#(escapeAttr(stroke))" stroke-width="\#(isFocused ? "2.6" : "2.0")"/>"#)
            default:
                break
            }
        }

        // 3. 垂足延长虚线
        for obj in evaluation.orderedObjects where obj.isVisible {
            if case .point(_, let footInfo) = obj.value,
               let footInfo,
               footInfo.isOnExtension,
               footInfo.showExtensionDashed,
               let anchor = footInfo.extensionAnchor {
                let a = map(anchor)
                let f = map(footInfo.foot)
                parts.append(#"<line x1="\#(fmt(a.0))" y1="\#(fmt(a.1))" x2="\#(fmt(f.0))" y2="\#(fmt(f.1))" stroke="\#(subtleGrid)" stroke-width="1.5" stroke-dasharray="5,4"/>"#)
            }
        }

        // 4. 直线、射线、线段
        for obj in evaluation.orderedObjects where obj.isVisible {
            if case .line(let line) = obj.value,
               let s = line.clippedStart,
               let e = line.clippedEnd {
                let p1 = map(s)
                let p2 = map(e)
                let isFocused = focusedIDs.contains(obj.id)
                let defaultStroke = (obj.revealAt != nil) ? auxAmber : strokeInk
                let stroke = isFocused ? focusCoral : (obj.style?.color ?? defaultStroke)
                let widthVal = isFocused ? 2.8 : (obj.style?.strokeWidth ?? 1.9)
                let dashed = (obj.style?.dashed ?? (obj.revealAt != nil)) ? #" stroke-dasharray="6,4""# : ""
                parts.append(#"<line x1="\#(fmt(p1.0))" y1="\#(fmt(p1.1))" x2="\#(fmt(p2.0))" y2="\#(fmt(p2.1))" stroke="\#(escapeAttr(stroke))" stroke-width="\#(fmt(widthVal))"\#(dashed) stroke-linecap="round"/>"#)
            }
        }

        // 5. 角弧与角度标注
        for obj in evaluation.orderedObjects where obj.isVisible {
            if case .angle(let ang) = obj.value {
                let v = map(ang.vertex)
                let rPx = 22.0
                let isFocused = focusedIDs.contains(obj.id)
                let stroke = isFocused ? focusCoral : (obj.style?.color ?? accentBlue)
                if ang.showRightAngleBox {
                    let s1 = GeometryPoint2D(x: cos(ang.startAngle), y: sin(ang.startAngle))
                    let endA = ang.startAngle + ang.sweepAngle
                    let s2 = GeometryPoint2D(x: cos(endA), y: sin(endA))
                    let box = 12.0 / max(scale, 1e-6)
                    let pA = map(ang.vertex + s1 * box)
                    let pB = map(ang.vertex + (s1 + s2) * box)
                    let pC = map(ang.vertex + s2 * box)
                    parts.append(#"<polyline points="\#(fmt(pA.0)),\#(fmt(pA.1)) \#(fmt(pB.0)),\#(fmt(pB.1)) \#(fmt(pC.0)),\#(fmt(pC.1))" fill="none" stroke="\#(escapeAttr(stroke))" stroke-width="1.6"/>"#)
                } else {
                    let endA = ang.startAngle + ang.sweepAngle
                    let sx = v.0 + rPx * cos(ang.startAngle)
                    let sy = v.1 - rPx * sin(ang.startAngle)
                    let ex = v.0 + rPx * cos(endA)
                    let ey = v.1 - rPx * sin(endA)
                    let largeArc = abs(ang.sweepAngle) > Double.pi ? 1 : 0
                    let sweepFlag = ang.sweepAngle >= 0 ? 0 : 1
                    parts.append(#"<path d="M \#(fmt(sx)) \#(fmt(sy)) A \#(fmt(rPx)) \#(fmt(rPx)) 0 \#(largeArc) \#(sweepFlag) \#(fmt(ex)) \#(fmt(ey))" fill="none" stroke="\#(escapeAttr(stroke))" stroke-width="1.7"/>"#)
                }
                let midA = ang.startAngle + ang.sweepAngle * 0.5
                let tx = v.0 + (rPx + 14.0) * cos(midA)
                let ty = v.1 - (rPx + 14.0) * sin(midA)
                let degText = formatAngleLabel(ang.degrees)
                parts.append(#"<text x="\#(fmt(tx))" y="\#(fmt(ty))" font-size="11" font-weight="600" fill="\#(escapeAttr(stroke))" text-anchor="middle" dominant-baseline="middle">\#(escapeText(degText))</text>"#)
            }
        }

        // 6. 等长短划与长度标注
        for obj in evaluation.orderedObjects where obj.isVisible {
            switch obj.value {
            case .equalMark(let mark) where mark.isActive:
                let m = map(mark.midpoint)
                let dirSVG = GeometryPoint2D(x: mark.direction.x, y: -mark.direction.y)
                let perp = GeometryPoint2D(x: -dirSVG.y, y: dirSVG.x)
                let stroke = obj.style?.color ?? accentBlue
                let spacing = 4.2
                let halfTick = 5.5
                let startShift = -Double(mark.markCount - 1) * 0.5 * spacing
                for i in 0..<mark.markCount {
                    let shift = startShift + Double(i) * spacing
                    let cx = m.0 + dirSVG.x * shift
                    let cy = m.1 + dirSVG.y * shift
                    parts.append(#"<line x1="\#(fmt(cx - perp.x * halfTick))" y1="\#(fmt(cy - perp.y * halfTick))" x2="\#(fmt(cx + perp.x * halfTick))" y2="\#(fmt(cy + perp.y * halfTick))" stroke="\#(escapeAttr(stroke))" stroke-width="1.6" stroke-linecap="round"/>"#)
                }
            case .length(let len):
                let m = map(len.midpoint)
                let labelStr = obj.label.isEmpty ? formatLengthValue(len.value) : "\(obj.label) = \(formatLengthValue(len.value))"
                parts.append(#"<text x="\#(fmt(m.0))" y="\#(fmt(m.1 - 8))" font-size="11" fill="\#(strokeInk)" text-anchor="middle">\#(escapeText(labelStr))</text>"#)
            default:
                break
            }
        }

        // 7. 点与外移点名标签
        let centerSVG = map(vp.center)
        for obj in evaluation.orderedObjects where obj.isVisible {
            if case .point(let pt, _) = obj.value {
                let p = map(pt)
                let isFocused = focusedIDs.contains(obj.id)
                let isDraggable = evaluation.draggableHandles.contains { $0.id == obj.id }
                let fill = isFocused ? focusCoral : (isDraggable ? accentBlue : strokeInk)
                let r = isDraggable ? 4.5 : 3.5
                parts.append(#"<circle cx="\#(fmt(p.0))" cy="\#(fmt(p.1))" r="\#(fmt(r))" fill="\#(escapeAttr(fill))" stroke="\#(bgColor)" stroke-width="1.4"/>"#)
                if obj.style?.showLabel != false && !obj.label.isEmpty {
                    let dx = p.0 - centerSVG.0
                    let dy = p.1 - centerSVG.1
                    let len = hypot(dx, dy)
                    let ox = len > 1e-3 ? (dx / len) * 14.0 : 10.0
                    let oy = len > 1e-3 ? (dy / len) * 14.0 : -12.0
                    let lx = min(max(p.0 + ox, 12), w - 12)
                    let ly = min(max(p.1 + oy, 14), h - 10)
                    parts.append(#"<text x="\#(fmt(lx))" y="\#(fmt(ly))" font-size="12" font-weight="600" fill="\#(escapeAttr(isFocused ? focusCoral : strokeInk))" text-anchor="middle" dominant-baseline="middle">\#(escapeText(obj.label))</text>"#)
                }
            }
        }

        parts.append("</svg>")
        return parts.joined()
    }

    private static func fmt(_ v: Double) -> String {
        let snapped = abs(v) < 1e-7 ? 0.0 : v
        return String(format: "%.2f", snapped)
    }

    private static func formatAngleLabel(_ deg: Double) -> String {
        if abs(deg - deg.rounded()) < 0.05 {
            return "\(Int(deg.rounded()))°"
        }
        return String(format: "%.1f°", deg)
    }

    private static func formatLengthValue(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.005 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.2f", value)
    }

    private static func escapeText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeAttr(_ text: String) -> String {
        escapeText(text)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
