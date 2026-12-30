import Foundation

// MARK: - 动态二维几何基础空间与坐标模型（纯 Swift 6，零 UIKit / WebView 依赖）

/// 动态几何坐标空间（严格限定为等比例数学坐标 `mathXY`，Y 轴向上）。
public enum GeometrySpace: String, Codable, Hashable, Sendable, CaseIterable {
    case mathXY
}

/// 等比例数学平面点（支持 `[x, y]` 数组编码/解码与 `{"x":..., "y":...}` 对象兼容解码）。
public struct GeometryPoint2D: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public var isFinite: Bool {
        x.isFinite && y.isFinite
    }

    public var lengthSquared: Double {
        x * x + y * y
    }

    public var length: Double {
        hypot(x, y)
    }

    public func distance(to other: GeometryPoint2D) -> Double {
        hypot(x - other.x, y - other.y)
    }

    public func dot(_ other: GeometryPoint2D) -> Double {
        x * other.x + y * other.y
    }

    public func cross(_ other: GeometryPoint2D) -> Double {
        x * other.y - y * other.x
    }

    public func normalized(tolerance: Double = 1e-12) -> GeometryPoint2D? {
        let len = length
        guard len.isFinite, len > tolerance else { return nil }
        return GeometryPoint2D(x: x / len, y: y / len)
    }

    public func rotated(byRadians radians: Double) -> GeometryPoint2D {
        let c = cos(radians)
        let s = sin(radians)
        return GeometryPoint2D(x: x * c - y * s, y: x * s + y * c)
    }

    public static func + (lhs: GeometryPoint2D, rhs: GeometryPoint2D) -> GeometryPoint2D {
        GeometryPoint2D(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: GeometryPoint2D, rhs: GeometryPoint2D) -> GeometryPoint2D {
        GeometryPoint2D(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public static func * (lhs: GeometryPoint2D, rhs: Double) -> GeometryPoint2D {
        GeometryPoint2D(x: lhs.x * rhs, y: lhs.y * rhs)
    }

    public static func * (lhs: Double, rhs: GeometryPoint2D) -> GeometryPoint2D {
        GeometryPoint2D(x: lhs * rhs.x, y: lhs * rhs.y)
    }

    private enum CodingKeys: String, CodingKey {
        case x, y
    }

    public init(from decoder: Decoder) throws {
        if var arrayContainer = try? decoder.unkeyedContainer() {
            let xVal = try arrayContainer.decode(Double.self)
            let yVal = try arrayContainer.decode(Double.self)
            self.x = xVal
            self.y = yVal
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.x = try container.decode(Double.self, forKey: .x)
        self.y = try container.decode(Double.self, forKey: .y)
    }

    public func encode(to encoder: Encoder) throws {
        var arrayContainer = encoder.unkeyedContainer()
        try arrayContainer.encode(x)
        try arrayContainer.encode(y)
    }
}

/// 数学画框（`mathXY` 边界，满足 `minX < maxX` 且 `minY < maxY`）。
public struct GeometryViewport: Codable, Hashable, Sendable {
    public var minX: Double
    public var maxX: Double
    public var minY: Double
    public var maxY: Double

    public init(minX: Double, maxX: Double, minY: Double, maxY: Double) {
        self.minX = minX
        self.maxX = maxX
        self.minY = minY
        self.maxY = maxY
    }

    public var isValid: Bool {
        minX.isFinite && maxX.isFinite && minY.isFinite && maxY.isFinite
            && maxX > minX + 1e-9 && maxY > minY + 1e-9
    }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var center: GeometryPoint2D {
        GeometryPoint2D(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
    }

    public var diagonalLength: Double {
        hypot(width, height)
    }

    /// 供 JSXGraph `boundingbox` 使用的 `[left, top, right, bottom]` 顺序。
    public var jsxBoundingBox: [Double] {
        [minX, maxY, maxX, minY]
    }

    public func contains(_ point: GeometryPoint2D, margin: Double = 0) -> Bool {
        point.x >= minX - margin && point.x <= maxX + margin
            && point.y >= minY - margin && point.y <= maxY + margin
    }
}

// MARK: - 题设关系、目标与来源模型

/// 几何约束/目标关系白名单。
public enum GeometryRelationKind: String, Codable, Hashable, Sendable, CaseIterable {
    case equalLength
    case midpoint
    case perpendicular
    case parallel
    case angleValue
    case supplementaryAngles
    case complementaryAngles
    case equalAngle
    case inscribedAngle
    case diameterRightAngle
    case collinear
    case onCircle
    case equidistant
}

/// 题设/约束来源标注。
public enum GeometryRelationSource: String, Codable, Hashable, Sendable, CaseIterable {
    case problemText
    case userConfirmed
    case photoAnchor
    case derived
    case exploration
}

/// 构造来源元信息（用于区分文字题示意、照片对位叠加与已贴动态图卡副本）。
public struct GeometrySourceInfo: Codable, Hashable, Sendable {
    public var kind: String
    public var sourceID: String?
    public var note: String?
    public var isSchematicFromText: Bool

    public init(
        kind: String = "problemText",
        sourceID: String? = nil,
        note: String? = nil,
        isSchematicFromText: Bool = false
    ) {
        self.kind = kind
        self.sourceID = sourceID
        self.note = note
        self.isSchematicFromText = isSchematicFromText
    }

    private enum CodingKeys: String, CodingKey {
        case kind, sourceID, note, isSchematicFromText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "problemText"
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        isSchematicFromText = try c.decodeIfPresent(Bool.self, forKey: .isSchematicFromText) ?? false
    }
}

/// 题干明确给出的已知几何条件。
public struct GeometryGiven: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var relation: GeometryRelationKind
    public var source: GeometryRelationSource
    public var segments: [[String]]?
    public var lines: [[String]]?
    public var points: [String]?
    public var point: String?
    public var of: [String]?
    public var angles: [[String]]?
    public var targetValue: Double?
    public var circle: String?
    public var isFixed: Bool
    public var description: String?

    public init(
        id: String,
        relation: GeometryRelationKind,
        source: GeometryRelationSource = .problemText,
        segments: [[String]]? = nil,
        lines: [[String]]? = nil,
        points: [String]? = nil,
        point: String? = nil,
        of: [String]? = nil,
        angles: [[String]]? = nil,
        targetValue: Double? = nil,
        circle: String? = nil,
        isFixed: Bool = true,
        description: String? = nil
    ) {
        self.id = id
        self.relation = relation
        self.source = source
        self.segments = segments
        self.lines = lines
        self.points = points
        self.point = point
        self.of = of
        self.angles = angles
        self.targetValue = targetValue
        self.circle = circle
        self.isFixed = isFixed
        self.description = description
    }

    private enum CodingKeys: String, CodingKey {
        case id, relation, source, segments, lines, points, point, of, angles
        case targetValue, circle, isFixed, description
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        relation = try c.decode(GeometryRelationKind.self, forKey: .relation)
        source = (try? c.decodeIfPresent(GeometryRelationSource.self, forKey: .source)) ?? .problemText
        segments = try c.decodeIfPresent([[String]].self, forKey: .segments)
        lines = try c.decodeIfPresent([[String]].self, forKey: .lines)
        points = try c.decodeIfPresent([String].self, forKey: .points)
        point = try c.decodeIfPresent(String.self, forKey: .point)
        of = try c.decodeIfPresent([String].self, forKey: .of)
        angles = try c.decodeIfPresent([[String]].self, forKey: .angles)
        targetValue = try c.decodeIfPresent(Double.self, forKey: .targetValue)
        circle = try c.decodeIfPresent(String.self, forKey: .circle)
        isFixed = try c.decodeIfPresent(Bool.self, forKey: .isFixed) ?? true
        description = try c.decodeIfPresent(String.self, forKey: .description)
    }
}

/// 题干要求证明或探究的目标结论（拖动本身不可提前揭晓）。
public struct GeometryGoal: Codable, Hashable, Sendable {
    public var id: String?
    public var relation: GeometryRelationKind
    public var segments: [[String]]?
    public var lines: [[String]]?
    public var points: [String]?
    public var angles: [[String]]?
    public var targetValue: Double?
    public var circle: String?
    public var description: String?

    public init(
        id: String? = nil,
        relation: GeometryRelationKind,
        segments: [[String]]? = nil,
        lines: [[String]]? = nil,
        points: [String]? = nil,
        angles: [[String]]? = nil,
        targetValue: Double? = nil,
        circle: String? = nil,
        description: String? = nil
    ) {
        self.id = id
        self.relation = relation
        self.segments = segments
        self.lines = lines
        self.points = points
        self.angles = angles
        self.targetValue = targetValue
        self.circle = circle
        self.description = description
    }
}

// MARK: - 白名单几何对象模型

/// 墨页动态二维几何严格白名单对象类型（与 JavaScript 函数隔离）。
public enum GeometryObjectKind: String, Codable, Hashable, Sendable, CaseIterable {
    case fixedPoint
    case freePoint
    case pointOnLine
    case pointOnSegment
    case pointOnCircle
    case equidistantPoint
    case midpoint
    case perpendicularFoot
    case intersection
    case segment
    case ray
    case line
    case parallelLine
    case perpendicularLine
    case circle
    case arc
    case angle
    case polygon
    case length
    case equalMark

    public var isPointKind: Bool {
        switch self {
        case .fixedPoint, .freePoint, .pointOnLine, .pointOnSegment,
             .pointOnCircle, .equidistantPoint, .midpoint, .perpendicularFoot, .intersection:
            return true
        default:
            return false
        }
    }

    public var isLineLikeKind: Bool {
        switch self {
        case .segment, .ray, .line, .parallelLine, .perpendicularLine:
            return true
        default:
            return false
        }
    }

    public var isDraggableByDefault: Bool {
        switch self {
        case .freePoint, .pointOnLine, .pointOnSegment, .pointOnCircle, .equidistantPoint:
            return true
        default:
            return false
        }
    }
}

/// 几何对象外观样式（仅安全数值与色值，无脚本/URL）。
public struct GeometryObjectStyle: Codable, Hashable, Sendable {
    public var color: String?
    public var strokeWidth: Double?
    public var dashed: Bool?
    public var fillColor: String?
    public var fillOpacity: Double?
    public var showLabel: Bool?
    public var labelOffset: GeometryPoint2D?

    public init(
        color: String? = nil,
        strokeWidth: Double? = nil,
        dashed: Bool? = nil,
        fillColor: String? = nil,
        fillOpacity: Double? = nil,
        showLabel: Bool? = nil,
        labelOffset: GeometryPoint2D? = nil
    ) {
        self.color = color
        self.strokeWidth = strokeWidth
        self.dashed = dashed
        self.fillColor = fillColor
        self.fillOpacity = fillOpacity
        self.showLabel = showLabel
        self.labelOffset = labelOffset
    }
}

/// 单个几何构造对象的声明式规格。
public struct GeometryObjectSpec: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: GeometryObjectKind
    public var label: String?
    public var parents: [String]
    public var xy: GeometryPoint2D?
    public var driver: String?
    public var parameter: Double?
    public var angleDegrees: Double?
    public var radius: Double?
    public var branch: String?
    /// 仅对 `perpendicularFoot` 生效：`false` 表示向无限直线投影（钝角允许落在延长线），`true` 表示线段最近点。
    public var projectToSegment: Bool?
    /// 垂足落在底边延长线时是否展示延长虚线（默认 `true`）。
    public var showExtensionDashed: Bool?
    /// 对 `angle`/`arc` 指定角区或弧段（如 `"interior"`, `"reflex"`, `"ccw"`, `"cw"`, `"minor"`, `"major"`）。
    public var sector: String?
    /// 是否允许为直角画方框标记（若关联未揭示结论则仍受 `LessonState` 约束）。
    public var markRightAngle: Bool?
    /// 仅对 `equalMark` 生效：短划数量（1~3，默认 1）。
    public var markCount: Int?
    /// 关联的题设 ID（例如 `equalMark` 绑定某条 `equalLength` 题设，拖动打破该题设时自动失效）。
    public var givenID: String?
    /// 演示揭示阶段标识（如 `"s3"`）；`nil` 表示初始立即可见。
    public var revealAt: String?
    /// 是否允许用户手指直接拖动（未指定时由 `kind.isDraggableByDefault` 决定）。
    public var draggable: Bool?
    public var style: GeometryObjectStyle?

    public init(
        id: String,
        kind: GeometryObjectKind,
        label: String? = nil,
        parents: [String] = [],
        xy: GeometryPoint2D? = nil,
        driver: String? = nil,
        parameter: Double? = nil,
        angleDegrees: Double? = nil,
        radius: Double? = nil,
        branch: String? = nil,
        projectToSegment: Bool? = nil,
        showExtensionDashed: Bool? = nil,
        sector: String? = nil,
        markRightAngle: Bool? = nil,
        markCount: Int? = nil,
        givenID: String? = nil,
        revealAt: String? = nil,
        draggable: Bool? = nil,
        style: GeometryObjectStyle? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.parents = parents
        self.xy = xy
        self.driver = driver
        self.parameter = parameter
        self.angleDegrees = angleDegrees
        self.radius = radius
        self.branch = branch
        self.projectToSegment = projectToSegment
        self.showExtensionDashed = showExtensionDashed
        self.sector = sector
        self.markRightAngle = markRightAngle
        self.markCount = markCount
        self.givenID = givenID
        self.revealAt = revealAt
        self.draggable = draggable
        self.style = style
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, label, parents, xy, driver, parameter, angleDegrees, radius
        case branch, projectToSegment, showExtensionDashed, sector
        case markRightAngle, markCount, givenID, revealAt, draggable, style
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(GeometryObjectKind.self, forKey: .kind)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        parents = try c.decodeIfPresent([String].self, forKey: .parents) ?? []
        xy = try c.decodeIfPresent(GeometryPoint2D.self, forKey: .xy)
        driver = try c.decodeIfPresent(String.self, forKey: .driver)
        parameter = try c.decodeIfPresent(Double.self, forKey: .parameter)
        angleDegrees = try c.decodeIfPresent(Double.self, forKey: .angleDegrees)
        radius = try c.decodeIfPresent(Double.self, forKey: .radius)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        projectToSegment = try c.decodeIfPresent(Bool.self, forKey: .projectToSegment)
        showExtensionDashed = try c.decodeIfPresent(Bool.self, forKey: .showExtensionDashed)
        sector = try c.decodeIfPresent(String.self, forKey: .sector)
        markRightAngle = try c.decodeIfPresent(Bool.self, forKey: .markRightAngle)
        markCount = try c.decodeIfPresent(Int.self, forKey: .markCount)
        givenID = try c.decodeIfPresent(String.self, forKey: .givenID)
        revealAt = try c.decodeIfPresent(String.self, forKey: .revealAt)
        draggable = try c.decodeIfPresent(Bool.self, forKey: .draggable)
        style = try c.decodeIfPresent(GeometryObjectStyle.self, forKey: .style)
    }

    /// 实际是否允许交互拖动。
    public var isEffectivelyDraggable: Bool {
        if let draggable { return draggable }
        if driver != nil && kind.isPointKind { return true }
        return kind.isDraggableByDefault
    }
}

// MARK: - 驱动上下界、初始状态、运行时状态与 GeometrySpec

/// 单个驱动参数的合法上下界（支持 `[min, max]` 数组格式与 `{"min":...,"max":...}` 对象格式互解）。
public struct GeometryDriverLimit: Codable, Hashable, Sendable {
    public var min: Double
    public var max: Double
    public var step: Double?
    public var unit: String?

    public init(min: Double, max: Double, step: Double? = nil, unit: String? = nil) {
        self.min = min
        self.max = max
        self.step = step
        self.unit = unit
    }

    public var isValid: Bool {
        min.isFinite && max.isFinite && min <= max
            && (step == nil || (step!.isFinite && step! > 0))
    }

    public func contains(_ value: Double, tolerance: Double = 1e-9) -> Bool {
        value.isFinite && value >= min - tolerance && value <= max + tolerance
    }

    public func clamp(_ value: Double) -> Double {
        Swift.min(Swift.max(value, min), max)
    }

    private enum CodingKeys: String, CodingKey {
        case min, max, step, unit
    }

    public init(from decoder: Decoder) throws {
        if var arr = try? decoder.unkeyedContainer() {
            let lo = try arr.decode(Double.self)
            let hi = try arr.decode(Double.self)
            self.min = lo
            self.max = hi
            self.step = nil
            self.unit = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.min = try c.decode(Double.self, forKey: .min)
        self.max = try c.decode(Double.self, forKey: .max)
        self.step = try c.decodeIfPresent(Double.self, forKey: .step)
        self.unit = try c.decodeIfPresent(String.self, forKey: .unit)
    }

    public func encode(to encoder: Encoder) throws {
        if step == nil && unit == nil {
            var arr = encoder.unkeyedContainer()
            try arr.encode(min)
            try arr.encode(max)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(min, forKey: .min)
            try c.encode(max, forKey: .max)
            try c.encodeIfPresent(step, forKey: .step)
            try c.encodeIfPresent(unit, forKey: .unit)
        }
    }
}

/// 几何构造初始参数快照（兼容单字段 `"branch"` 与字典 `"branches"`）。
public struct GeometryInitialState: Codable, Hashable, Sendable {
    public var drivers: [String: Double]
    public var freePoints: [String: GeometryPoint2D]
    public var branch: String?
    public var branches: [String: String]
    public var viewport: GeometryViewport?

    public init(
        drivers: [String: Double] = [:],
        freePoints: [String: GeometryPoint2D] = [:],
        branch: String? = nil,
        branches: [String: String] = [:],
        viewport: GeometryViewport? = nil
    ) {
        self.drivers = drivers
        self.freePoints = freePoints
        self.branch = branch
        var merged = branches
        if let branch, merged["default"] == nil {
            merged["default"] = branch
        }
        self.branches = merged
        self.viewport = viewport
    }

    private enum CodingKeys: String, CodingKey {
        case drivers, freePoints, branch, branches, viewport
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedDrivers = try c.decodeIfPresent([String: Double].self, forKey: .drivers) ?? [:]
        let decodedFreePoints = try c.decodeIfPresent([String: GeometryPoint2D].self, forKey: .freePoints) ?? [:]
        let decodedBranch = try c.decodeIfPresent(String.self, forKey: .branch)
        let decodedBranches = try c.decodeIfPresent([String: String].self, forKey: .branches) ?? [:]
        let decodedViewport = try c.decodeIfPresent(GeometryViewport.self, forKey: .viewport)
        self.init(
            drivers: decodedDrivers,
            freePoints: decodedFreePoints,
            branch: decodedBranch,
            branches: decodedBranches,
            viewport: decodedViewport
        )
    }
}

/// Swift 侧持有的权威动态几何运行时状态（派生点始终重新求值，不存为第二份自由参数）。
public struct GeometryState: Codable, Hashable, Sendable {
    public var drivers: [String: Double]
    public var freePoints: [String: GeometryPoint2D]
    public var branches: [String: String]
    public var viewport: GeometryViewport?
    public var revision: Int
    public var isExplorationMode: Bool
    /// 已由讲题时间轴公开的阶段标识集合（控制带 `revealAt` 的辅助线与标记显隐）。
    public var revealedStages: [String]
    /// 是否允许显示原题目标结论标记（如待证直角符号）；默认 `false`，拖动本身不可提前揭晓。
    public var allowGoalMarkers: Bool

    public init(
        drivers: [String: Double] = [:],
        freePoints: [String: GeometryPoint2D] = [:],
        branches: [String: String] = [:],
        viewport: GeometryViewport? = nil,
        revision: Int = 0,
        isExplorationMode: Bool = false,
        revealedStages: [String] = [],
        allowGoalMarkers: Bool = false
    ) {
        self.drivers = drivers
        self.freePoints = freePoints
        self.branches = branches
        self.viewport = viewport
        self.revision = max(revision, 0)
        self.isExplorationMode = isExplorationMode
        self.revealedStages = revealedStages
        self.allowGoalMarkers = allowGoalMarkers
    }

    private enum CodingKeys: String, CodingKey {
        case drivers, freePoints, branches, viewport, revision, isExplorationMode
        case revealedStages, allowGoalMarkers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        drivers = try c.decodeIfPresent([String: Double].self, forKey: .drivers) ?? [:]
        freePoints = try c.decodeIfPresent([String: GeometryPoint2D].self, forKey: .freePoints) ?? [:]
        branches = try c.decodeIfPresent([String: String].self, forKey: .branches) ?? [:]
        viewport = try c.decodeIfPresent(GeometryViewport.self, forKey: .viewport)
        revision = max(try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0, 0)
        isExplorationMode = try c.decodeIfPresent(Bool.self, forKey: .isExplorationMode) ?? false
        revealedStages = try c.decodeIfPresent([String].self, forKey: .revealedStages) ?? []
        allowGoalMarkers = try c.decodeIfPresent(Bool.self, forKey: .allowGoalMarkers) ?? false
    }

    public func isStageRevealed(_ stage: String?) -> Bool {
        guard let stage, !stage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return true
        }
        return revealedStages.contains(stage)
    }

    public func withNextRevision() -> GeometryState {
        var next = self
        next.revision += 1
        return next
    }
}

/// 不可被拖动篡改的动态二维几何构造规格（规范第 13.2 节）。
public struct GeometrySpec: Codable, Hashable, Sendable {
    public static let supportedSchemaVersion = 1
    public static let maxObjectCount = 128

    public var schemaVersion: Int
    public var sceneID: String
    public var space: GeometrySpace
    public var title: String?
    public var givens: [GeometryGiven]
    public var goal: GeometryGoal?
    public var objects: [GeometryObjectSpec]
    public var initialState: GeometryInitialState
    public var limits: [String: GeometryDriverLimit]
    public var source: GeometrySourceInfo?
    public var viewport: GeometryViewport?

    public init(
        schemaVersion: Int = GeometrySpec.supportedSchemaVersion,
        sceneID: String,
        space: GeometrySpace = .mathXY,
        title: String? = nil,
        givens: [GeometryGiven] = [],
        goal: GeometryGoal? = nil,
        objects: [GeometryObjectSpec],
        initialState: GeometryInitialState = GeometryInitialState(),
        limits: [String: GeometryDriverLimit] = [:],
        source: GeometrySourceInfo? = nil,
        viewport: GeometryViewport? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.sceneID = sceneID
        self.space = space
        self.title = title
        self.givens = givens
        self.goal = goal
        self.objects = objects
        self.initialState = initialState
        self.limits = limits
        self.source = source
        self.viewport = viewport
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, sceneID, space, title, givens, goal
        case objects, initialState, limits, source, viewport
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        sceneID = try c.decode(String.self, forKey: .sceneID)
        space = try c.decodeIfPresent(GeometrySpace.self, forKey: .space) ?? .mathXY
        title = try c.decodeIfPresent(String.self, forKey: .title)
        givens = try c.decodeIfPresent([GeometryGiven].self, forKey: .givens) ?? []
        goal = try c.decodeIfPresent(GeometryGoal.self, forKey: .goal)
        objects = try c.decode([GeometryObjectSpec].self, forKey: .objects)
        initialState = try c.decodeIfPresent(GeometryInitialState.self, forKey: .initialState) ?? GeometryInitialState()
        limits = try c.decodeIfPresent([String: GeometryDriverLimit].self, forKey: .limits) ?? [:]
        source = try c.decodeIfPresent(GeometrySourceInfo.self, forKey: .source)
        viewport = try c.decodeIfPresent(GeometryViewport.self, forKey: .viewport)
    }

    /// 构造原题初始权威状态（所有自由点补齐初值，辅助线阶段默认未揭示）。
    public func makeInitialState(
        revision: Int = 0,
        revealedStages: [String] = [],
        allowGoalMarkers: Bool = false
    ) -> GeometryState {
        var freePts = initialState.freePoints
        for obj in objects where obj.kind == .freePoint {
            if freePts[obj.id] == nil, let xy = obj.xy {
                freePts[obj.id] = xy
            }
        }
        return GeometryState(
            drivers: initialState.drivers,
            freePoints: freePts,
            branches: initialState.branches,
            viewport: initialState.viewport ?? viewport,
            revision: revision,
            isExplorationMode: false,
            revealedStages: revealedStages,
            allowGoalMarkers: allowGoalMarkers
        )
    }

    /// 一键回到原题初始驱动与自由点状态（可选保留修订号递增与当前已揭示阶段）。
    public func resetState(from current: GeometryState) -> GeometryState {
        makeInitialState(
            revision: current.revision + 1,
            revealedStages: current.revealedStages,
            allowGoalMarkers: current.allowGoalMarkers
        )
    }
}

/// 几何规划模型响应的三种合法形态（构造成功 / 缺条件待确认 / 无法用白名单表达退回静态）。
public enum GeometryPlannerResponse: Hashable, Sendable {
    case spec(GeometrySpec)
    case needConfirmation(question: String)
    case staticFallback(reason: String)

    public static func decode(from data: Data) throws -> GeometryPlannerResponse {
        struct StatusEnvelope: Decodable {
            let status: String?
            let question: String?
            let reason: String?
        }
        let decoder = JSONDecoder()
        if let env = try? decoder.decode(StatusEnvelope.self, from: data),
           let status = env.status?.trimmingCharacters(in: .whitespacesAndNewlines) {
            switch status {
            case "needConfirmation":
                let q = env.question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "请确认题目缺少的几何条件。"
                return .needConfirmation(question: q)
            case "static":
                let r = env.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "该图形暂不支持受限动态构造。"
                return .staticFallback(reason: r)
            default:
                break
            }
        }
        let spec = try decoder.decode(GeometrySpec.self, from: data)
        return .spec(spec)
    }
}

// MARK: - 双向桥接消息协议（规范第 14.2 节）

/// 几何图卡与原生宿主之间的双向消息类型。
public enum GeometryBridgeMessageType: String, Codable, Hashable, Sendable, CaseIterable {
    // 原生 -> 图卡
    case mount
    case restore
    case beginDrag
    case moveDriver
    case endDrag
    case focus
    case reveal
    case requestSnapshot
    case resize
    case accept
    case rollback
    case setLocked
    case resetView
    // 图卡 -> 原生
    case ready
    case layoutChanged
    case preview
    case geometryStateChanged
    case frameReady
    case pointTapped
    case error
}

/// 可拖动控制点/手柄的布局与命中热区描述（由图卡在 `ready`/`layoutChanged` 中回报）。
public struct GeometryDraggableHandle: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var mathXY: GeometryPoint2D
    public var viewportXY: GeometryPoint2D?
    public var hitRadius: Double
    public var driver: String?

    public init(
        id: String,
        kind: String,
        mathXY: GeometryPoint2D,
        viewportXY: GeometryPoint2D? = nil,
        hitRadius: Double = 24.0,
        driver: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.mathXY = mathXY
        self.viewportXY = viewportXY
        self.hitRadius = hitRadius
        self.driver = driver
    }
}

/// 几何桥接消息的强类型安全载荷（严格禁止脚本、URL 或任意 DOM 选择器）。
public struct GeometryBridgePayload: Codable, Hashable, Sendable {
    public var spec: GeometrySpec?
    public var state: GeometryState?
    public var driverName: String?
    public var driverValue: Double?
    public var pointID: String?
    public var xy: GeometryPoint2D?
    public var focusedIDs: [String]?
    public var revealedStages: [String]?
    public var viewport: GeometryViewport?
    public var width: Double?
    public var height: Double?
    public var isLocked: Bool?
    public var draggableHandles: [GeometryDraggableHandle]?
    public var visibleObjectIDs: [String]?
    public var revision: Int?
    public var sourceTag: String?
    public var errorCode: String?
    public var errorMessage: String?

    public init(
        spec: GeometrySpec? = nil,
        state: GeometryState? = nil,
        driverName: String? = nil,
        driverValue: Double? = nil,
        pointID: String? = nil,
        xy: GeometryPoint2D? = nil,
        focusedIDs: [String]? = nil,
        revealedStages: [String]? = nil,
        viewport: GeometryViewport? = nil,
        width: Double? = nil,
        height: Double? = nil,
        isLocked: Bool? = nil,
        draggableHandles: [GeometryDraggableHandle]? = nil,
        visibleObjectIDs: [String]? = nil,
        revision: Int? = nil,
        sourceTag: String? = nil,
        errorCode: String? = nil,
        errorMessage: String? = nil
    ) {
        self.spec = spec
        self.state = state
        self.driverName = driverName
        self.driverValue = driverValue
        self.pointID = pointID
        self.xy = xy
        self.focusedIDs = focusedIDs
        self.revealedStages = revealedStages
        self.viewport = viewport
        self.width = width
        self.height = height
        self.isLocked = isLocked
        self.draggableHandles = draggableHandles
        self.visibleObjectIDs = visibleObjectIDs
        self.revision = revision
        self.sourceTag = sourceTag
        self.errorCode = errorCode
        self.errorMessage = errorMessage
    }
}

/// 双向几何桥接消息信封（含 `instanceID`、`baseRevision`、`seq` 与拖动 `gestureID` 防串话与乱序）。
public struct GeometryBridgeMessage: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var cardID: String
    public var instanceID: String
    public var sceneID: String
    public var baseRevision: Int
    public var type: GeometryBridgeMessageType
    public var seq: Int
    public var gestureID: String?
    public var payload: GeometryBridgePayload?

    public init(
        schemaVersion: Int = GeometryBridgeMessage.currentSchemaVersion,
        cardID: String,
        instanceID: String,
        sceneID: String,
        baseRevision: Int,
        type: GeometryBridgeMessageType,
        seq: Int,
        gestureID: String? = nil,
        payload: GeometryBridgePayload? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.cardID = cardID
        self.instanceID = instanceID
        self.sceneID = sceneID
        self.baseRevision = baseRevision
        self.type = type
        self.seq = seq
        self.gestureID = gestureID
        self.payload = payload
    }

    /// 校验入站消息是否属于当前活跃实例、同一场景与合法序号（拒绝旧实例与乱序迟到帧）。
    public func isValidForSession(
        expectedCardID: String,
        expectedInstanceID: String,
        expectedSceneID: String,
        currentRevision: Int,
        lastAcceptedSeq: Int
    ) -> Bool {
        guard schemaVersion == Self.currentSchemaVersion else { return false }
        guard !cardID.isEmpty, cardID == expectedCardID else { return false }
        guard !instanceID.isEmpty, instanceID == expectedInstanceID else { return false }
        guard !sceneID.isEmpty, sceneID == expectedSceneID else { return false }
        guard seq > lastAcceptedSeq else { return false }
        if type == .frameReady || type == .geometryStateChanged {
            guard baseRevision >= currentRevision else { return false }
        }
        if let val = payload?.driverValue, !val.isFinite { return false }
        if let xy = payload?.xy, !xy.isFinite { return false }
        if let w = payload?.width, (!w.isFinite || w <= 0 || w > 16384) { return false }
        if let h = payload?.height, (!h.isFinite || h <= 0 || h > 16384) { return false }
        return true
    }
}

// MARK: - 几何规划提示词（规范第 13.2 节）

/// 第二阶段动态二维几何规划模型系统指令与受限上下文构造器。
public enum GeometryPrompts: Sendable {
    /// 规范第 13.2 节完整几何规划系统提示词（中文简体）。
    public static let plannerSystemZhHans: String = """
    你只负责把本轮已确认的平面几何条件整理成一个结构化 GeometrySpec。直接返回一个 JSON 对象，不要脚本、HTML、SVG、代码块和解题过程。先复用 suppliedObjects 里的点名和 ID。题干明确给出的条件写入 givens 并注明来源，要证的结论只写 goal。图上看似相等、垂直、平行不得自动作为已知。明确哪些是自由量、哪些由父对象唯一计算、哪些只能沿直线或圆移动。只从 allowedKinds、allowedRelations 和当前支持的参数名中选择。父对象排在子对象之前，ID 唯一，不允许环依赖和未知函数。辅助线注明需要讲到才显示。初始布局须避免重合、越界和退化。缺少条件时返回 {"status":"needConfirmation","question":"一个具体问题"}。无法用允许对象表达时返回 {"status":"static","reason":"简短原因"}。不要把任意猜测补成题设。
    """

    public static var allowedKinds: [String] {
        GeometryObjectKind.allCases.map(\.rawValue)
    }

    public static var allowedRelations: [String] {
        GeometryRelationKind.allCases.map(\.rawValue)
    }

    /// 供宿主发送给几何规划模型的结构化请求上下文（自动附加允许种类、关系与坐标空间）。
    public struct PlannerContext: Codable, Hashable, Sendable {
        public var schemaVersion: Int
        public var space: GeometrySpace
        public var allowedKinds: [String]
        public var allowedRelations: [String]
        public var suppliedObjects: [String]
        public var problemText: String
        public var confirmedGivens: [String]
        public var goalSummary: String?
        public var allowedRevealStages: [String]

        public init(
            suppliedObjects: [String] = [],
            problemText: String,
            confirmedGivens: [String] = [],
            goalSummary: String? = nil,
            allowedRevealStages: [String] = []
        ) {
            self.schemaVersion = GeometrySpec.supportedSchemaVersion
            self.space = .mathXY
            self.allowedKinds = GeometryPrompts.allowedKinds
            self.allowedRelations = GeometryPrompts.allowedRelations
            self.suppliedObjects = suppliedObjects
            self.problemText = problemText
            self.confirmedGivens = confirmedGivens
            self.goalSummary = goalSummary
            self.allowedRevealStages = allowedRevealStages
        }
    }
}
