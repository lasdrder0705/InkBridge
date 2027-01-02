import Foundation

// MARK: - 基础几何与坐标空间类型

/// 坐标空间枚举：严格区分不同坐标系，严禁按数值大小猜单位。
public enum LessonCoordinateSpace: String, Codable, Hashable, Sendable, CaseIterable {
    /// 与 Web 原型对齐的左图逻辑框（宽 550，高 548，左上为原点，向右和向下递增）。
    case board550
    /// 裁剪后真实题图内的归一化坐标 0...1（排除等比留白/黑边）。
    case sourceUV
    /// 纸张 / PDF / 白板页面坐标（点）。
    case pagePoint
    /// 已有图片对象的局部坐标。
    case imageLocal
    /// HTML 课件滚动容器内的内容坐标。
    case htmlContent
    /// 屏幕视口坐标。
    case viewportPoint
    /// 贴页/浮卡内的局部坐标。
    case cardLocal
    /// 外接显示器投影坐标。
    case externalPoint
    /// 等比例数学坐标系（Y 轴向上，仅由几何适配层负责 Y 翻转）。
    case mathXY
}

/// 二维点（严格值类型，零 UIKit 依赖）。
public struct LessonPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public static let zero = LessonPoint(x: 0, y: 0)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var isFinite: Bool {
        x.isFinite && y.isFinite
    }

    public func distance(to other: LessonPoint) -> Double {
        hypot(x - other.x, y - other.y)
    }

    public static func + (lhs: LessonPoint, rhs: LessonPoint) -> LessonPoint {
        LessonPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: LessonPoint, rhs: LessonPoint) -> LessonPoint {
        LessonPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public static func * (lhs: LessonPoint, rhs: Double) -> LessonPoint {
        LessonPoint(x: lhs.x * rhs, y: lhs.y * rhs)
    }
}

/// 二维尺寸。
public struct LessonSize: Codable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public static let board550 = LessonSize(width: 550, height: 548)

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public var isValidPositive: Bool {
        width.isFinite && height.isFinite && width > 0 && height > 0
    }
}

/// 二维矩形。
public struct LessonRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let board550 = LessonRect(x: 0, y: 0, width: 550, height: 548)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    public var isFiniteNonNegative: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite && width >= 0 && height >= 0
    }

    public var isValidPositive: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
    }

    public func contains(_ point: LessonPoint, tolerance: Double = 0) -> Bool {
        point.x >= minX - tolerance && point.x <= maxX + tolerance
            && point.y >= minY - tolerance && point.y <= maxY + tolerance
    }

    public var corners: [LessonPoint] {
        [
            LessonPoint(x: minX, y: minY),
            LessonPoint(x: maxX, y: minY),
            LessonPoint(x: maxX, y: maxY),
            LessonPoint(x: minX, y: maxY)
        ]
    }
}

/// 可逆二维仿射变换（支持平移、缩放、任意旋转及矩阵求逆，不丢弃旋转信息）。
public struct LessonAffineTransform2D: Codable, Hashable, Sendable {
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public var tx: Double
    public var ty: Double

    public static let identity = LessonAffineTransform2D(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public var isFinite: Bool {
        a.isFinite && b.isFinite && c.isFinite && d.isFinite && tx.isFinite && ty.isFinite
    }

    public var determinant: Double {
        a * d - b * c
    }

    public static func translation(dx: Double, dy: Double) -> LessonAffineTransform2D {
        LessonAffineTransform2D(a: 1, b: 0, c: 0, d: 1, tx: dx, ty: dy)
    }

    public static func scale(sx: Double, sy: Double) -> LessonAffineTransform2D {
        LessonAffineTransform2D(a: sx, b: 0, c: 0, d: sy, tx: 0, ty: 0)
    }

    public static func rotation(radians: Double) -> LessonAffineTransform2D {
        let cs = cos(radians)
        let sn = sin(radians)
        return LessonAffineTransform2D(a: cs, b: sn, c: -sn, d: cs, tx: 0, ty: 0)
    }

    public static func rotation(radians: Double, around center: LessonPoint) -> LessonAffineTransform2D {
        translation(dx: center.x, dy: center.y)
            .concatenating(rotation(radians: radians))
            .concatenating(translation(dx: -center.x, dy: -center.y))
    }

    /// 矩阵左乘：`self(other(p))`。
    public func concatenating(_ other: LessonAffineTransform2D) -> LessonAffineTransform2D {
        LessonAffineTransform2D(
            a: a * other.a + c * other.b,
            b: b * other.a + d * other.b,
            c: a * other.c + c * other.d,
            d: b * other.c + d * other.d,
            tx: a * other.tx + c * other.ty + tx,
            ty: b * other.tx + d * other.ty + ty
        )
    }

    public func apply(_ p: LessonPoint) -> LessonPoint {
        LessonPoint(
            x: a * p.x + c * p.y + tx,
            y: b * p.x + d * p.y + ty
        )
    }

    public func inverted() -> LessonAffineTransform2D? {
        let det = determinant
        guard isFinite, det.isFinite, abs(det) > 1e-12 else { return nil }
        let invDet = 1.0 / det
        let na = d * invDet
        let nb = -b * invDet
        let nc = -c * invDet
        let nd = a * invDet
        let ntx = -(na * tx + nc * ty)
        let nty = -(nb * tx + nd * ty)
        let result = LessonAffineTransform2D(a: na, b: nb, c: nc, d: nd, tx: ntx, ty: nty)
        return result.isFinite ? result : nil
    }
}

/// 等比 letterbox 映射（规范第 4.4 节：`s = min(w/W, h/H)`，排除黑边和留白）。
public struct LessonLetterboxMapping: Codable, Hashable, Sendable {
    public var imageSize: LessonSize
    public var contentFrame: LessonRect

    public init(imageSize: LessonSize, contentFrame: LessonRect) {
        self.imageSize = imageSize
        self.contentFrame = contentFrame
    }

    /// 等比缩放系数 `s = min(w/W, h/H)`。
    public var scale: Double {
        guard imageSize.isValidPositive, contentFrame.isValidPositive else { return 0 }
        return min(contentFrame.width / imageSize.width, contentFrame.height / imageSize.height)
    }

    /// 实际有效图像在目标框内占据的矩形（不含留白）。
    public var fittedImageRect: LessonRect {
        guard imageSize.isValidPositive, contentFrame.isValidPositive else {
            return LessonRect(x: contentFrame.x + contentFrame.width / 2, y: contentFrame.y + contentFrame.height / 2,
                              width: 0, height: 0)
        }
        // 主边直接沿用内容框，避免已适配的矩形在投屏、历史回放时被舍入成更小的矩形。
        let sw = min(contentFrame.width, contentFrame.height * imageSize.width / imageSize.height)
        let sh = min(contentFrame.height, contentFrame.width * imageSize.height / imageSize.width)
        let ox = contentFrame.x + (contentFrame.width - sw) * 0.5
        let oy = contentFrame.y + (contentFrame.height - sh) * 0.5
        return LessonRect(x: ox, y: oy, width: sw, height: sh)
    }

    /// `sourceUV` (0...1) -> `board550` 逻辑坐标。超出 [0,1] 返回 `nil`。
    public func boardPoint(fromSourceUV uv: LessonPoint, tolerance: Double = 1e-6) -> LessonPoint? {
        guard uv.isFinite, imageSize.isValidPositive, contentFrame.isValidPositive else { return nil }
        guard uv.x >= -tolerance && uv.x <= 1.0 + tolerance && uv.y >= -tolerance && uv.y <= 1.0 + tolerance else {
            return nil
        }
        let fitted = fittedImageRect
        return LessonPoint(
            x: fitted.x + uv.x * fitted.width,
            y: fitted.y + uv.y * fitted.height
        )
    }

    /// `board550` 逻辑坐标 -> `sourceUV` (0...1)。落在留白区时默认拒绝返回 `nil`。
    public func sourceUV(fromBoardPoint point: LessonPoint, rejectLetterbox: Bool = true, tolerance: Double = 1e-6) -> LessonPoint? {
        guard point.isFinite, imageSize.isValidPositive, contentFrame.isValidPositive else { return nil }
        let fitted = fittedImageRect
        guard fitted.width > 1e-9, fitted.height > 1e-9 else { return nil }
        let u = (point.x - fitted.x) / fitted.width
        let v = (point.y - fitted.y) / fitted.height
        guard u.isFinite && v.isFinite else { return nil }
        if rejectLetterbox {
            guard u >= -tolerance && u <= 1.0 + tolerance && v >= -tolerance && v <= 1.0 + tolerance else {
                return nil
            }
            return LessonPoint(x: min(1.0, max(0.0, u)), y: min(1.0, max(0.0, v)))
        }
        return LessonPoint(x: u, y: v)
    }
}

/// 可逆坐标变换链（规范第 4.4 节）：
/// 显式区分 `board550`、`sourceUV`、`pagePoint`、`imageLocal`、`htmlContent`、`viewportPoint`、`cardLocal`、`externalPoint`、`mathXY`，
/// 保留旋转、缩放、等比 letterbox、页面归属与修订号，严禁按数值大小猜单位。
public struct LessonTransform: Codable, Hashable, Sendable {
    public var transformID: UUID
    public var sourceRevision: Int
    public var sourceSpace: LessonCoordinateSpace
    /// 裁剪区域在来源空间（如 `pagePoint` / `htmlContent` / `imageLocal` / `cardLocal`）中的基准框（旋转前局部尺寸与位置）。
    public var sourceCropRect: LessonRect
    /// 来源局部裁剪区上的旋转/缩放/平移附加变换（保留完整仿射矩阵，绝不退化为包围盒）。
    public var sourcePlacementTransform: LessonAffineTransform2D
    /// `sourceUV` 到 `board550` 的等比 letterbox 映射。
    public var boardLetterbox: LessonLetterboxMapping
    /// 来源空间到屏幕视口 `viewportPoint` 的可逆变换（缩放、滚动、分屏、横竖屏、旋转）。
    public var sourceToViewport: LessonAffineTransform2D
    /// `board550` 到外接屏 `externalPoint` 的可逆变换。
    public var boardToExternal: LessonAffineTransform2D
    /// `mathXY`（Y 轴向上）在 `board550` 中的等比例数学窗口。
    public var mathBounds: LessonRect?
    /// 归属校验字段（切页 / 切场景 / 换容器后旧坐标无权写入）。
    public var pageID: UUID?
    public var htmlSceneKey: String?
    public var htmlLayerKey: String?
    public var htmlContainerID: String?

    public init(
        transformID: UUID = UUID(),
        sourceRevision: Int = 1,
        sourceSpace: LessonCoordinateSpace = .pagePoint,
        sourceCropRect: LessonRect = .board550,
        sourcePlacementTransform: LessonAffineTransform2D = .identity,
        boardLetterbox: LessonLetterboxMapping? = nil,
        sourceToViewport: LessonAffineTransform2D = .identity,
        boardToExternal: LessonAffineTransform2D = .identity,
        mathBounds: LessonRect? = nil,
        pageID: UUID? = nil,
        htmlSceneKey: String? = nil,
        htmlLayerKey: String? = nil,
        htmlContainerID: String? = nil
    ) {
        self.transformID = transformID
        self.sourceRevision = sourceRevision
        self.sourceSpace = sourceSpace
        self.sourceCropRect = sourceCropRect
        self.sourcePlacementTransform = sourcePlacementTransform
        self.boardLetterbox = boardLetterbox ?? LessonLetterboxMapping(
            imageSize: LessonSize(width: max(1, sourceCropRect.width), height: max(1, sourceCropRect.height)),
            contentFrame: .board550
        )
        self.sourceToViewport = sourceToViewport
        self.boardToExternal = boardToExternal
        self.mathBounds = mathBounds
        self.pageID = pageID
        self.htmlSceneKey = htmlSceneKey
        self.htmlLayerKey = htmlLayerKey
        self.htmlContainerID = htmlContainerID
    }

    /// 旋转后来源裁剪框的四个真实顶点（规范 4.4：旋转矩形保留四角，不丢旋转）。
    public var transformedSourceCorners: [LessonPoint] {
        sourceCropRect.corners.map { sourcePlacementTransform.apply($0) }
    }

    /// 核对写回归属权限：切页、切场景、换容器或版本过期时拒绝写入。
    public func validateWriteAuthority(
        currentPageID: UUID? = nil,
        currentSceneKey: String? = nil,
        currentLayerKey: String? = nil,
        currentContainerID: String? = nil,
        currentSourceRevision: Int
    ) -> Bool {
        guard sourceRevision == currentSourceRevision else { return false }
        if let expectedPage = pageID, expectedPage != currentPageID { return false }
        if let expectedScene = htmlSceneKey, expectedScene != currentSceneKey { return false }
        if let expectedLayer = htmlLayerKey, expectedLayer != currentLayerKey { return false }
        if let expectedContainer = htmlContainerID, expectedContainer != currentContainerID { return false }
        return true
    }

    /// 将旧助手 0...1000 激光数据显式一次性转换为 `sourceUV`（绝不猜测量纲）。
    public static func sourceUV(fromLegacyLaser1000 point: LessonPoint) -> LessonPoint? {
        guard point.isFinite, point.x >= 0, point.x <= 1000, point.y >= 0, point.y <= 1000 else {
            return nil
        }
        return LessonPoint(x: point.x / 1000.0, y: point.y / 1000.0)
    }

    /// `sourceUV` -> 来源空间点（`pagePoint` / `imageLocal` / `htmlContent` / `cardLocal`）。
    public func sourcePoint(fromSourceUV uv: LessonPoint, tolerance: Double = 1e-6) -> LessonPoint? {
        guard uv.isFinite, sourceCropRect.isValidPositive else { return nil }
        guard uv.x >= -tolerance && uv.x <= 1.0 + tolerance && uv.y >= -tolerance && uv.y <= 1.0 + tolerance else {
            return nil
        }
        let local = LessonPoint(
            x: sourceCropRect.x + uv.x * sourceCropRect.width,
            y: sourceCropRect.y + uv.y * sourceCropRect.height
        )
        return sourcePlacementTransform.apply(local)
    }

    /// 来源空间点 -> `sourceUV`。
    public func sourceUV(fromSourcePoint point: LessonPoint, rejectOutside: Bool = true, tolerance: Double = 1e-6) -> LessonPoint? {
        guard point.isFinite, sourceCropRect.isValidPositive,
              let inv = sourcePlacementTransform.inverted() else { return nil }
        let local = inv.apply(point)
        let u = (local.x - sourceCropRect.x) / sourceCropRect.width
        let v = (local.y - sourceCropRect.y) / sourceCropRect.height
        guard u.isFinite && v.isFinite else { return nil }
        if rejectOutside {
            guard u >= -tolerance && u <= 1.0 + tolerance && v >= -tolerance && v <= 1.0 + tolerance else {
                return nil
            }
            return LessonPoint(x: min(1.0, max(0.0, u)), y: min(1.0, max(0.0, v)))
        }
        return LessonPoint(x: u, y: v)
    }

    /// `sourceUV` -> `board550`。
    public func board550Point(fromSourceUV uv: LessonPoint) -> LessonPoint? {
        boardLetterbox.boardPoint(fromSourceUV: uv)
    }

    /// `board550` -> `sourceUV`（留白区返回 `nil`）。
    public func sourceUV(fromBoard550Point point: LessonPoint, rejectLetterbox: Bool = true) -> LessonPoint? {
        boardLetterbox.sourceUV(fromBoardPoint: point, rejectLetterbox: rejectLetterbox)
    }

    /// `mathXY`（Y 轴向上） -> `board550`（Y 轴向下，仅在此处执行 Y 翻转）。
    public func board550Point(fromMathXY point: LessonPoint) -> LessonPoint? {
        guard point.isFinite, let bounds = mathBounds, bounds.isValidPositive else { return nil }
        let frame = boardLetterbox.contentFrame
        guard frame.isValidPositive else { return nil }
        let s = min(frame.width / bounds.width, frame.height / bounds.height)
        let sw = s * bounds.width
        let sh = s * bounds.height
        let ox = frame.x + (frame.width - sw) * 0.5
        let oy = frame.y + (frame.height - sh) * 0.5
        let bx = ox + (point.x - bounds.minX) * s
        let by = oy + (bounds.maxY - point.y) * s
        return LessonPoint(x: bx, y: by)
    }

    /// `board550` -> `mathXY`（Y 轴向上）。
    public func mathXY(fromBoard550Point point: LessonPoint) -> LessonPoint? {
        guard point.isFinite, let bounds = mathBounds, bounds.isValidPositive else { return nil }
        let frame = boardLetterbox.contentFrame
        guard frame.isValidPositive else { return nil }
        let s = min(frame.width / bounds.width, frame.height / bounds.height)
        guard s > 1e-12 else { return nil }
        let sw = s * bounds.width
        let sh = s * bounds.height
        let ox = frame.x + (frame.width - sw) * 0.5
        let oy = frame.y + (frame.height - sh) * 0.5
        let mx = bounds.minX + (point.x - ox) / s
        let my = bounds.maxY - (point.y - oy) / s
        return LessonPoint(x: mx, y: my)
    }

    /// 显式带空间单位的通用可逆转换。
    public func convert(
        _ point: LessonPoint,
        from origin: LessonCoordinateSpace,
        to destination: LessonCoordinateSpace
    ) -> LessonPoint? {
        guard point.isFinite else { return nil }
        if origin == destination { return point }

        // 先规范化到中间枢纽：对于 mathXY / externalPoint / board550 通过 board550；其余通过 sourceUV。
        let boardPoint: LessonPoint?
        switch origin {
        case .board550:
            boardPoint = point
        case .sourceUV:
            boardPoint = board550Point(fromSourceUV: point)
        case .pagePoint, .imageLocal, .htmlContent, .cardLocal:
            guard origin == sourceSpace,
                  let uv = sourceUV(fromSourcePoint: point) else { return nil }
            boardPoint = board550Point(fromSourceUV: uv)
        case .viewportPoint:
            guard let invVP = sourceToViewport.inverted() else { return nil }
            let srcPt = invVP.apply(point)
            guard let uv = sourceUV(fromSourcePoint: srcPt) else { return nil }
            boardPoint = board550Point(fromSourceUV: uv)
        case .externalPoint:
            guard let invExt = boardToExternal.inverted() else { return nil }
            boardPoint = invExt.apply(point)
        case .mathXY:
            boardPoint = board550Point(fromMathXY: point)
        }

        guard let bp = boardPoint else { return nil }

        switch destination {
        case .board550:
            return bp
        case .sourceUV:
            return sourceUV(fromBoard550Point: bp)
        case .pagePoint, .imageLocal, .htmlContent, .cardLocal:
            guard destination == sourceSpace,
                  let uv = sourceUV(fromBoard550Point: bp) else { return nil }
            return sourcePoint(fromSourceUV: uv)
        case .viewportPoint:
            guard let uv = sourceUV(fromBoard550Point: bp),
                  let srcPt = sourcePoint(fromSourceUV: uv) else { return nil }
            return sourceToViewport.apply(srcPt)
        case .externalPoint:
            return boardToExternal.apply(bp)
        case .mathXY:
            return mathXY(fromBoard550Point: bp)
        }
    }
}

// MARK: - 颜色与样式

/// 讲题白板白名单命名颜色。
public enum LessonColorToken: String, Codable, Hashable, Sendable, CaseIterable {
    case blue
    case orange
    case green
    case red
    case ink
    case gray
    case black
    case purple
    case teal

    public var hex: String {
        switch self {
        case .blue: return "#315FE7"
        case .orange: return "#E9652B"
        case .green: return "#058267"
        case .red: return "#DF4438"
        case .ink: return "#1C2A42"
        case .gray: return "#667892"
        case .black: return "#101727"
        case .purple: return "#7950CB"
        case .teal: return "#087C91"
        }
    }

    public static func parse(_ raw: String) -> LessonColorToken? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "blue": return .blue
        case "orange", "hot": return .orange
        case "green": return .green
        case "red": return .red
        case "ink": return .ink
        case "gray", "grey": return .gray
        case "black": return .black
        case "purple": return .purple
        case "teal": return .teal
        default: return nil
        }
    }
}

/// 经校验的白板颜色值（仅允许白名单颜色名或合法 3/6 位十六进制色值）。
public struct LessonColor: Codable, Hashable, Sendable {
    public var hex: String
    public var token: LessonColorToken?

    public static let defaultBlue = LessonColor(token: .blue)
    public static let defaultInk = LessonColor(token: .ink)
    public static let vertexInk = LessonColor(hex: "#183B60", token: nil)

    public init(token: LessonColorToken) {
        self.token = token
        self.hex = token.hex
    }

    public init(hex: String, token: LessonColorToken? = nil) {
        self.hex = hex
        self.token = token
    }

    public static func parse(_ raw: String?) -> LessonColor? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 12 else { return nil }
        if let tok = LessonColorToken.parse(trimmed) {
            return LessonColor(token: tok)
        }
        if Self.isValidHexColor(trimmed) {
            return LessonColor(hex: trimmed.uppercased(), token: nil)
        }
        return nil
    }

    public static func isValidHexColor(_ s: String) -> Bool {
        guard s.hasPrefix("#") else { return false }
        let digits = s.dropFirst()
        guard digits.count == 3 || digits.count == 6 else { return false }
        return digits.allSatisfy { $0.isHexDigit }
    }
}

/// 统一语义高亮色板（规范第 10.4 节）。
public enum LessonHighlightPalette {
    public static let colors: [String] = [
        "#D54D16", // 首组橙红
        "#008273", // 次组青绿
        "#8042CC", // 紫色
        "#B12E70"  // 玫红
    ]

    public static func color(at index: Int) -> String {
        colors[abs(index) % colors.count]
    }
}

// MARK: - 题目来源与附件

/// 题目来源类型。
public enum LessonSourceKind: String, Codable, Hashable, Sendable, CaseIterable {
    case paperSelection
    case paperRegion
    case htmlLassoInkOnly
    case htmlLassoWithBackdrop
    case htmlFullViewport
    case htmlDualAttachments
    case pinnedCard
    case photoAttachment
    case fileAttachment
    case blank
    case history
}

/// 锚点候选来源。
public enum LessonAnchorOrigin: String, Codable, Hashable, Sendable {
    case problem
    case ocr
    case model
    case userConfirmed
    case autoAssigned
}

/// 锚点候选与确认状态。
public struct LessonAnchorCandidate: Codable, Hashable, Sendable {
    public var name: String
    public var boardPoint: LessonPoint
    public var sourceUV: LessonPoint?
    public var origin: LessonAnchorOrigin
    public var confidence: Double
    public var isAlreadyLabeledInPhoto: Bool
    public var needsUserConfirmation: Bool

    public init(
        name: String,
        boardPoint: LessonPoint,
        sourceUV: LessonPoint? = nil,
        origin: LessonAnchorOrigin = .problem,
        confidence: Double = 1.0,
        isAlreadyLabeledInPhoto: Bool = false,
        needsUserConfirmation: Bool = false
    ) {
        self.name = name
        self.boardPoint = boardPoint
        self.sourceUV = sourceUV
        self.origin = origin
        self.confidence = confidence
        self.isAlreadyLabeledInPhoto = isAlreadyLabeledInPhoto
        self.needsUserConfirmation = needsUserConfirmation
    }
}

/// 发送给多模态模型的图像附件（支持「手写图 + HTML 截图」双图或单张合成图）。
public struct LessonImageAttachment: Codable, Hashable, Sendable {
    public var id: String
    public var role: String
    public var mimeType: String
    public var data: Data
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var boardPosition: LessonRect?

    public init(
        id: String = UUID().uuidString,
        role: String = "source",
        mimeType: String = "image/jpeg",
        data: Data,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        boardPosition: LessonRect? = nil
    ) {
        self.id = id
        self.role = role
        self.mimeType = mimeType
        self.data = data
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.boardPosition = boardPosition
    }
}

/// 新拍题用可交互的原生图元。前三种布局仅用于兼容旧历史记录。
public enum LessonPhotoLayout: String, Codable, Hashable, Sendable {
    case fullPhoto, extractedFigure, textOnly, vectorBoard
}

/// 冻结后的题目来源（规范第 4.3 & 5.2 节）。
public struct LessonSource: Codable, Hashable, Sendable {
    public var kind: LessonSourceKind
    public var sourceID: String
    public var documentID: String?
    public var pageID: UUID?
    public var courseID: String?
    public var sceneKey: String?
    public var layerKey: String?
    public var containerID: String?
    public var itemID: String?
    public var cardID: String?
    public var crop: LessonRect?
    public var transform: LessonTransform?
    public var sourceRevision: Int
    public var summary: String
    public var ocrText: String?
    public var imageDataRef: String?
    public var secondaryImageDataRef: String?
    public var sourceImagePosition: LessonRect?
    public var photoLayout: LessonPhotoLayout?
    /// 新拍题只使用视觉模型给出的题干与底图。旧记录未保存本字段，仍可按旧规则回放。
    public var directPhoto: Bool?
    /// 在已转正的原图中的归一化范围。sourceUV 始终相对于画板上实际显示的图。
    public var photoFigureUV: LessonRect?
    public var photoProblemUV: LessonRect?
    public var anchors: [LessonAnchorCandidate]
    public var hasExistingPhotoLabels: Bool
    public var isReadOnly: Bool

    public init(
        kind: LessonSourceKind,
        sourceID: String = UUID().uuidString,
        documentID: String? = nil,
        pageID: UUID? = nil,
        courseID: String? = nil,
        sceneKey: String? = nil,
        layerKey: String? = nil,
        containerID: String? = nil,
        itemID: String? = nil,
        cardID: String? = nil,
        crop: LessonRect? = nil,
        transform: LessonTransform? = nil,
        sourceRevision: Int = 1,
        summary: String = "",
        ocrText: String? = nil,
        imageDataRef: String? = nil,
        secondaryImageDataRef: String? = nil,
        sourceImagePosition: LessonRect? = nil,
        anchors: [LessonAnchorCandidate] = [],
        hasExistingPhotoLabels: Bool = false,
        isReadOnly: Bool = false
    ) {
        self.kind = kind
        self.sourceID = sourceID
        self.documentID = documentID
        self.pageID = pageID
        self.courseID = courseID
        self.sceneKey = sceneKey
        self.layerKey = layerKey
        self.containerID = containerID
        self.itemID = itemID
        self.cardID = cardID
        self.crop = crop
        self.transform = transform
        self.sourceRevision = sourceRevision
        self.summary = summary
        self.ocrText = ocrText
        self.imageDataRef = imageDataRef
        self.secondaryImageDataRef = secondaryImageDataRef
        self.sourceImagePosition = sourceImagePosition
        self.anchors = anchors
        self.hasExistingPhotoLabels = hasExistingPhotoLabels
        self.isReadOnly = isReadOnly
    }

    public static func blank(summary: String = "") -> LessonSource {
        LessonSource(kind: .blank, summary: summary)
    }
}

// MARK: - 教学风格、协议与能力配置

/// 教学风格（规范第 4.1 节）。
public enum LessonTeachingStyle: String, Codable, Hashable, Sendable, CaseIterable {
    case detailed
    case hintsOnly
    case errorFocused

    public var modeWireValue: String {
        switch self {
        case .detailed: return "explain"
        case .hintsOnly: return "hintsOnly"
        case .errorFocused: return "errorFocused"
        }
    }
}

// MARK: - Sync-Beat IR 音画节拍流核心枚举与值类型（三学段 + 四区 + 四色 + 五大同步原语）

/// 三学段自适应分级（决定视觉语法与停顿节拍）。
public enum LessonGradeLevel: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case auto
    case elementary
    case middle
    case high

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .auto: return "自动"
        case .elementary: return "小学"
        case .middle: return "初中"
        case .high: return "高中"
        }
    }
}

/// 年级/学段知识边界策略：自动识别题目所属学段（支持显式选择覆盖），并注入硬性防超纲负面清单。
public enum LessonGradeBoundaryPolicy: Sendable {
    public struct Resolution: Equatable, Sendable {
        public var gradeLevel: LessonGradeLevel
        public var isInferred: Bool
        public var matchedSignals: [String]

        public init(gradeLevel: LessonGradeLevel, isInferred: Bool, matchedSignals: [String] = []) {
            self.gradeLevel = gradeLevel
            self.isInferred = isInferred
            self.matchedSignals = matchedSignals
        }
    }

    private static let highExplicitSignals: [String] = [
        "高考", "高一", "高二", "高三", "高中", "选修", "必修一", "必修二", "强基"
    ]
    private static let highConceptSignals: [String] = [
        "导数", "极值", "单调区间", "切线方程", "指数函数", "对数函数", "三角函数图像",
        "正弦定理", "余弦定理", "等差数列", "等比数列", "通项公式", "数列",
        "平面向量", "空间向量", "数量积", "向量", "椭圆", "双曲线", "抛物线", "焦点三角形",
        "离心率", "渐近线", "圆锥曲线", "二项式", "排列组合", "正态分布", "条件概率",
        "复数", "二面角", "直三棱柱", "三棱锥", "四棱锥", "空间几何"
    ]
    private static let middleExplicitSignals: [String] = [
        "中考", "初一", "初二", "初三", "七年级", "八年级", "九年级", "初中"
    ]
    private static let middleExamSignals: [String] = [
        "一模", "二模", "三模", "模拟"
    ]
    private static let middleConceptSignals: [String] = [
        "全等", "相似", "勾股", "一元二次方程", "二次函数", "反比例函数", "一次函数",
        "因式分解", "平行四边形", "菱形", "矩形", "正方形", "梯形", "垂径定理", "圆周角",
        "角平分线", "中垂线", "垂直平分线", "中位线", "内错角", "同位角", "同旁内角",
        "顺时针旋转", "逆时针旋转", "翻折", "折叠", "动点", "求证", "分式方程", "不等式组"
    ]
    private static let elementaryExplicitSignals: [String] = [
        "小学", "一年级", "二年级", "三年级", "四年级", "五年级", "六年级", "小升初", "奥数"
    ]
    private static let elementaryConceptSignals: [String] = [
        "鸡兔同笼", "植树问题", "盈亏问题", "和差问题", "和倍问题", "差倍问题",
        "工程问题", "相遇问题", "追及问题", "分数应用题", "百分数", "长方体", "正方体",
        "圆柱", "圆锥", "最大公因数", "最小公倍数", "平均数"
    ]

    /// 自动识别题目所属学段；当 `explicit != .auto` 时严格尊重显式覆盖。
    public static func resolve(
        explicit: LessonGradeLevel = .auto,
        problemText: String,
        question: String? = nil
    ) -> Resolution {
        if explicit != .auto {
            return Resolution(
                gradeLevel: explicit,
                isInferred: false,
                matchedSignals: ["显式选择:\(explicit.displayTitle)"]
            )
        }

        let combined = [problemText, question ?? ""]
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty else {
            return Resolution(gradeLevel: .auto, isInferred: false, matchedSignals: [])
        }

        let highExplicit = highExplicitSignals.filter { combined.contains($0) }
        let middleExplicit = middleExplicitSignals.filter { combined.contains($0) }
        let elemExplicit = elementaryExplicitSignals.filter { combined.contains($0) }
        if !highExplicit.isEmpty {
            return Resolution(gradeLevel: .high, isInferred: true, matchedSignals: highExplicit)
        }
        if !middleExplicit.isEmpty {
            return Resolution(gradeLevel: .middle, isInferred: true, matchedSignals: middleExplicit)
        }
        if !elemExplicit.isEmpty {
            return Resolution(gradeLevel: .elementary, isInferred: true, matchedSignals: elemExplicit)
        }

        let highConcepts = highConceptSignals.filter { combined.contains($0) }
        let middleConcepts = middleConceptSignals.filter { combined.contains($0) }
        let middleExams = middleExamSignals.filter { combined.contains($0) }
        let elemConcepts = elementaryConceptSignals.filter { combined.contains($0) }

        if !highConcepts.isEmpty {
            return Resolution(gradeLevel: .high, isInferred: true, matchedSignals: highConcepts)
        }
        if !middleConcepts.isEmpty || !middleExams.isEmpty {
            return Resolution(gradeLevel: .middle, isInferred: true, matchedSignals: middleExams + middleConcepts)
        }
        if !elemConcepts.isEmpty {
            return Resolution(gradeLevel: .elementary, isInferred: true, matchedSignals: elemConcepts)
        }
        return Resolution(gradeLevel: .auto, isInferred: false, matchedSignals: [])
    }

    /// 返回对应学段的硬性防超纲负面清单与教学方法约束（纯中文、零 Emoji）。
    public static func promptDirective(for gradeLevel: LessonGradeLevel) -> String {
        switch gradeLevel {
        case .elementary:
            return """
            【学段知识边界硬约束：小学（严禁超纲）】
            - 严禁使用二元一次方程组、一元二次方程、负数运算、三角函数、形式化几何全等/相似证明、解析几何或初高中代数技巧。
            - 必须严格在小学课标范围内，使用直观线段图、份数/比例关系、算术步进或小学简易一元方程讲透。
            """
        case .middle:
            return """
            【学段知识边界硬约束：初中（严禁超纲）】
            - 严禁使用高中解析几何建系暴力硬算（如给纯几何题硬建平面直角坐标系联立直线方程）、三角和差化积/倍角/半角/辅助角公式、正弦定理/余弦定理、向量点积或叉积、导数、矩阵、复数，以及未在初中课标出现的超纲竞赛定理（如梅涅劳斯、塞瓦、托勒密、斯特瓦尔特、圆幂定理未证直用）。
            - 必须严格采用初中课标内的全等三角形、相似三角形、勾股定理、特殊直角三角形、图形旋转/翻折/平移性质、圆的基本性质、一元二次方程与初中函数思想完成严谨清晰的推导。
            """
        case .high:
            return """
            【学段知识边界硬约束：高中（严禁超纲）】
            - 严禁直接套用大学高等数学工具（如洛必达法则、泰勒/麦克劳林展开、拉格朗日/柯西中值定理、分部积分、线性代数特征值、复变函数）或未加证明的竞赛超纲结论替代高中严谨证明。
            - 必须使用高中课标内的函数与导数、数列、平面/空间向量、解析几何、三角恒等变换与概率统计完整推导。
            """
        case .auto:
            return """
            【学段知识边界硬约束：自适应防超纲铁律】
            - 解题前先根据题干与图形判断题目所属学段（小学 / 初中 / 高中），并严格遵守对应学段知识边界，绝不超纲解题：
              1) 小学题：禁用二元一次方程组、一元二次方程、负数、三角函数与形式化几何全等证明，用线段图、份数与算术讲透；
              2) 初中题（含中考/一模/二模几何与代数题）：严禁使用高中解析几何建系硬算、和差化积/倍角公式、正余弦定理、向量叉积、导数或超纲竞赛定理，必须用初中全等、相似、勾股与一元二次方程；
              3) 高中题：禁用大学微积分洛必达法则、泰勒展开、中值定理未证直用等超纲手段。
            """
        }
    }

    /// 自动解析学段并生成可直接注入 Prompt 的知识边界硬约束。
    public static func buildBoundaryDirective(
        explicit: LessonGradeLevel = .auto,
        problemText: String,
        question: String? = nil
    ) -> String {
        let resolved = resolve(explicit: explicit, problemText: problemText, question: question)
        let base = promptDirective(for: resolved.gradeLevel)
        guard resolved.isInferred, !resolved.matchedSignals.isEmpty else { return base }
        let signals = resolved.matchedSignals.prefix(4).joined(separator: "、")
        return "\(base)\n（系统已依据题目特征「\(signals)」自动锁定为\(resolved.gradeLevel.displayTitle)学段边界。）"
    }
}

/// 护眼教学画布主题（默认护眼米黄 `#FAF6E9`，可选深黑板 `#121619`）。
public enum LessonCanvasTheme: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case warmIvory
    case blackboardDark

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .warmIvory: return "护眼米黄"
        case .blackboardDark: return "深黑板"
        }
    }
}

/// 完整教学流五阶段（审题 → 直觉 → 构图 → 推导 → 总结）。
public enum LessonBeatStage: String, Codable, Hashable, Sendable, CaseIterable {
    case readProblem = "read_problem"
    case intuition = "intuition"
    case buildVisual = "build_visual"
    case derive = "derive"
    case conclude = "conclude"

    public var displayTitle: String {
        switch self {
        case .readProblem: return "审题"
        case .intuition: return "思路"
        case .buildVisual: return "构图"
        case .derive: return "推导"
        case .conclude: return "结论"
        }
    }
}

/// 五大名师音画同步模式。
public enum LessonSyncMode: String, Codable, Hashable, Sendable, CaseIterable {
    case deicticOnly = "deictic_only"
    case ephemeralFocus = "ephemeral_focus"
    case inPlaceAnchor = "in_place_anchor"
    case streamInk = "stream_ink"
    case milestoneCommit = "milestone_commit"
}

/// 四区固定画布分区（严禁内容跨区乱跳或遮挡）。
public enum LessonCanvasZone: String, Codable, Hashable, Sendable, CaseIterable {
    case zoneProblem = "zone_problem"
    case zoneVisual = "zone_visual"
    case zoneDerivation = "zone_derivation"
    case zoneFormulaDock = "zone_formula_dock"
}

/// 四色护眼语义角色令牌。
public enum LessonSemanticColorRole: String, Codable, Hashable, Sendable, CaseIterable {
    case `default` = "default"
    case derivation = "derivation"
    case strategy = "strategy"
    case focus = "focus"
    case highlighter = "highlighter"
}

/// 几何与对齐线型（实线=已知，虚线=辅助线/对齐线）。
public enum LessonLineStyle: String, Codable, Hashable, Sendable, CaseIterable {
    case solid = "solid"
    case dashed = "dashed"
}

/// Sync-Beat IR 白名单同步视觉原语与 AI 画布操控工具。
public enum LessonSyncPrimitiveOp: String, Codable, Hashable, Sendable, CaseIterable {
    case laserSweep = "laser_sweep"
    case pointerTap = "pointer_tap"
    case tempCircle = "temp_circle"
    case tempBox = "temp_box"
    case tempUnderline = "temp_underline"
    case drawSegment = "draw_segment"
    case drawAuxLine = "draw_aux_line"
    case dashedAlign = "dashed_align"
    case arcLabel = "arc_label"
    case badgeTag = "badge_tag"
    case highlighterStroke = "highlighter_stroke"
    case writeFormulaTokens = "write_formula_tokens"
    case commitMilestone = "commit_milestone"
    // AI 画布操控原语（仅作用于 AI 临时对象，绝不破坏用户手写与原题）
    case clearAI = "clear_ai"
    case erase = "erase"
    case eraseGroup = "erase_group"
    case eraseRegion = "erase_region"
    case lassoGroup = "lasso_group"
    case translate = "translate"
    case rotate = "rotate"
    case scale = "scale"

    /// 默认是否为瞬态动作（随短语结束或 1.5~3 秒自动淡出，重放历史时不残留）。
    public var isEphemeralByDefault: Bool {
        switch self {
        case .laserSweep, .pointerTap, .tempCircle, .tempBox, .tempUnderline, .lassoGroup:
            return true
        default:
            return false
        }
    }

    public var isCanvasManipulationTool: Bool {
        switch self {
        case .clearAI, .erase, .eraseGroup, .eraseRegion, .lassoGroup, .translate, .rotate, .scale:
            return true
        default:
            return false
        }
    }
}

/// AI 套索选中 / 平移 / 旋转 / 缩放期间在左图呈现的短暂虚线套索框反馈。
public struct LessonLassoOverlay: Codable, Hashable, Sendable {
    public var groupID: String?
    public var rect: LessonRect
    public var label: String?
    public var opacity: Double

    public init(groupID: String? = nil, rect: LessonRect, label: String? = nil, opacity: Double = 1.0) {
        self.groupID = groupID
        self.rect = rect
        self.label = label
        self.opacity = min(max(opacity, 0.0), 1.0)
    }
}

/// 口播中剥离出的内联锚点标记（`[#a1]` -> 在纯净 `say` 文本中的精确 UTF-16 偏移）。
public struct LessonSpeechAnchorMark: Codable, Hashable, Sendable {
    public var anchorID: String
    public var utf16Offset: Int

    public init(anchorID: String, utf16Offset: Int) {
        self.anchorID = anchorID
        self.utf16Offset = max(0, utf16Offset)
    }
}

/// 单个原子化 Sync-Beat 同步动作规格。
public struct LessonSyncBeatAction: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var anchor: String?
    public var op: LessonSyncPrimitiveOp
    public var zone: LessonCanvasZone
    public var target: String?
    public var contentText: String?
    public var contentTokens: [String]
    public var colorRole: LessonSemanticColorRole
    public var lineStyle: LessonLineStyle
    public var ephemeral: Bool
    public var durationMs: Int
    public var resolvedPoints: [LessonPoint]
    public var resolvedRect: LessonRect?
    /// 只有板书写出、口播未逐字念出的值必须等待相应字符真正可见。
    public var afterLineUTF16: Int?

    public init(
        id: String = UUID().uuidString,
        anchor: String? = nil,
        op: LessonSyncPrimitiveOp,
        zone: LessonCanvasZone = .zoneVisual,
        target: String? = nil,
        contentText: String? = nil,
        contentTokens: [String] = [],
        colorRole: LessonSemanticColorRole = .default,
        lineStyle: LessonLineStyle? = nil,
        ephemeral: Bool? = nil,
        durationMs: Int = 550,
        resolvedPoints: [LessonPoint] = [],
        resolvedRect: LessonRect? = nil
    ) {
        self.id = id
        self.anchor = anchor
        self.op = op
        self.zone = zone
        self.target = target
        self.contentText = contentText
        self.contentTokens = contentTokens
        self.colorRole = colorRole
        self.lineStyle = lineStyle ?? ((op == .drawAuxLine || op == .dashedAlign) ? .dashed : .solid)
        self.ephemeral = ephemeral ?? op.isEphemeralByDefault
        self.durationMs = min(max(durationMs, 120), 4000)
        self.resolvedPoints = resolvedPoints
        self.resolvedRect = resolvedRect
    }
}

/// 当前帧已求值的活跃 Sync-Beat 视觉元素（供 `LessonBoardView` 与外接投屏四区渲染）。
public struct LessonActiveSyncVisual: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var beatID: Int
    public var stepIndex: Int
    public var op: LessonSyncPrimitiveOp
    public var zone: LessonCanvasZone
    public var colorRole: LessonSemanticColorRole
    public var lineStyle: LessonLineStyle
    public var ephemeral: Bool
    public var progress: Double
    public var opacity: Double
    public var points: [LessonPoint]
    public var rect: LessonRect?
    public var targetText: String?
    public var contentText: String?
    public var tokens: [String]
    public var revealedTokenCount: Int

    public init(
        id: String,
        beatID: Int,
        stepIndex: Int,
        op: LessonSyncPrimitiveOp,
        zone: LessonCanvasZone,
        colorRole: LessonSemanticColorRole = .default,
        lineStyle: LessonLineStyle = .solid,
        ephemeral: Bool = false,
        progress: Double = 1.0,
        opacity: Double = 1.0,
        points: [LessonPoint] = [],
        rect: LessonRect? = nil,
        targetText: String? = nil,
        contentText: String? = nil,
        tokens: [String] = [],
        revealedTokenCount: Int = 0
    ) {
        self.id = id
        self.beatID = beatID
        self.stepIndex = stepIndex
        self.op = op
        self.zone = zone
        self.colorRole = colorRole
        self.lineStyle = lineStyle
        self.ephemeral = ephemeral
        self.progress = min(max(progress, 0.0), 1.0)
        self.opacity = min(max(opacity, 0.0), 1.0)
        self.points = points
        self.rect = rect
        self.targetText = targetText
        self.contentText = contentText
        self.tokens = tokens
        self.revealedTokenCount = max(0, revealedTokenCount)
    }
}

/// 授课模型输出协议偏好。
public enum LessonOutputProtocol: String, Codable, Hashable, Sendable, CaseIterable {
    case auto
    case toolCall
    case jsonlStream
}

/// 讲题板布局偏好。
public enum LessonBoardLayoutPreference: String, Codable, Hashable, Sendable, CaseIterable {
    case autoSplit
    case sideBySide
    case stacked
}

/// 首步画布视图指令。
public enum LessonViewDirective: String, Codable, Hashable, Sendable {
    case keep
    case base
    case new
}

/// 讲题白名单动作类型。
public enum LessonOpKind: String, Codable, Hashable, Sendable, CaseIterable {
    case `let` = "let"
    case point = "point"
    case line = "line"
    case arrow = "arrow"
    case poly = "poly"
    case chain = "chain"
    case circle = "circle"
    case arc = "arc"
    case right = "right"
    case ring = "ring"
    case rect = "rect"
    case text = "text"
    case path = "path"
    case id = "id"
    case complete = "complete"
    case erase = "erase"
    case clearAI = "clear_ai"
    case eraseGroup = "erase_group"
    case eraseRegion = "erase_region"
    case lassoGroup = "lasso_group"
    case translate = "translate"
    case rotate = "rotate"
    case scale = "scale"

    public static let minimalTextOps: [LessonOpKind] = [.line, .point, .poly, .circle, .text, .arrow, .ring]
    public static let fullSupportedOps: [LessonOpKind] = Self.allCases
}

/// 服务商与端点能力矩阵（规范第 6.1 节）。
public struct LessonProviderCapabilities: Codable, Hashable, Sendable {
    public var supportsText: Bool
    public var supportsVision: Bool
    public var supportsStreaming: Bool
    public var supportsToolCalls: Bool
    public var supportsStructuredOutput: Bool
    public var supportsRealtimePCM: Bool
    public var supportsDisableAutoResponse: Bool
    public var supportsCancellation: Bool
    public var supportsTruncation: Bool
    public var supportsWordMarks: Bool
    public var supportsOnDeviceRecognition: Bool
    public var isPaidService: Bool
    public var maxImageAttachments: Int
    public var allowedOps: [LessonOpKind]
    public var supportsCompleteOp: Bool
    public var supportsLineCue: Bool
    public var supportsWaitForStudent: Bool

    public init(
        supportsText: Bool = true,
        supportsVision: Bool = true,
        supportsStreaming: Bool = true,
        supportsToolCalls: Bool = true,
        supportsStructuredOutput: Bool = true,
        supportsRealtimePCM: Bool = false,
        supportsDisableAutoResponse: Bool = false,
        supportsCancellation: Bool = true,
        supportsTruncation: Bool = false,
        supportsWordMarks: Bool = true,
        supportsOnDeviceRecognition: Bool = true,
        isPaidService: Bool = true,
        maxImageAttachments: Int = 2,
        allowedOps: [LessonOpKind] = LessonOpKind.fullSupportedOps,
        supportsCompleteOp: Bool = true,
        supportsLineCue: Bool = true,
        supportsWaitForStudent: Bool = true
    ) {
        self.supportsText = supportsText
        self.supportsVision = supportsVision
        self.supportsStreaming = supportsStreaming
        self.supportsToolCalls = supportsToolCalls
        self.supportsStructuredOutput = supportsStructuredOutput
        self.supportsRealtimePCM = supportsRealtimePCM
        self.supportsDisableAutoResponse = supportsDisableAutoResponse
        self.supportsCancellation = supportsCancellation
        self.supportsTruncation = supportsTruncation
        self.supportsWordMarks = supportsWordMarks
        self.supportsOnDeviceRecognition = supportsOnDeviceRecognition
        self.isPaidService = isPaidService
        self.maxImageAttachments = max(0, maxImageAttachments)
        self.allowedOps = allowedOps
        self.supportsCompleteOp = supportsCompleteOp
        self.supportsLineCue = supportsLineCue
        self.supportsWaitForStudent = supportsWaitForStudent
    }

    public static func inferred(for protocolKind: AIProtocolKind, model: String) -> LessonProviderCapabilities {
        let lower = model.lowercased()
        let isDeepSeekTextOnly = protocolKind == .deepseek && !lower.contains("vl")
        let supportsVision = (protocolKind.supportsNoteVision || protocolKind == .responses) && !isDeepSeekTextOnly
        let supportsTools: Bool
        switch protocolKind {
        case .openai, .responses, .anthropic, .google, .deepseek, .alibaba, .mistral:
            supportsTools = true
        case .ollama, .cohere, .bedrock:
            supportsTools = false
        }
        return LessonProviderCapabilities(
            supportsText: true,
            supportsVision: supportsVision,
            supportsStreaming: true,
            supportsToolCalls: supportsTools,
            supportsStructuredOutput: true,
            supportsRealtimePCM: protocolKind.supportsNativeRealtimeVoice,
            supportsDisableAutoResponse: protocolKind.supportsNativeRealtimeVoice,
            supportsCancellation: true,
            supportsTruncation: protocolKind == .openai || protocolKind == .responses,
            supportsWordMarks: true,
            supportsOnDeviceRecognition: true,
            isPaidService: protocolKind != .ollama,
            maxImageAttachments: supportsVision ? 2 : 0
        )
    }
}

/// 讲题模型端点配置（独立于旧视觉解析配置，可从 `AIServiceProfile` 构建）。
public struct LessonEndpointConfig: Codable, Hashable, Sendable {
    public var profileID: UUID?
    public var profileName: String
    public var protocolKind: AIProtocolKind
    public var baseURL: String
    public var model: String
    public var authMode: AIAuthMode
    public var generationPath: String?
    public var timeoutSeconds: Double
    public var thinkingEffort: AIThinkingEffortLevel
    public var capabilities: LessonProviderCapabilities
    public var outputProtocol: LessonOutputProtocol
    public var teachingStyle: LessonTeachingStyle
    public var boardLayoutPreference: LessonBoardLayoutPreference
    public var allowPaidCloudTTS: Bool

    public init(
        profileID: UUID? = nil,
        profileName: String = "AI 讲题服务",
        protocolKind: AIProtocolKind = .openai,
        baseURL: String? = nil,
        model: String? = nil,
        authMode: AIAuthMode = .auto,
        generationPath: String? = nil,
        timeoutSeconds: Double = 60,
        thinkingEffort: AIThinkingEffortLevel = .auto,
        capabilities: LessonProviderCapabilities? = nil,
        outputProtocol: LessonOutputProtocol = .auto,
        teachingStyle: LessonTeachingStyle = .detailed,
        boardLayoutPreference: LessonBoardLayoutPreference = .autoSplit,
        allowPaidCloudTTS: Bool = false
    ) {
        let resolvedModel = (model?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? model!.trimmingCharacters(in: .whitespacesAndNewlines)
            : protocolKind.defaultModel
        self.profileID = profileID
        self.profileName = profileName
        self.protocolKind = protocolKind
        self.baseURL = (baseURL ?? protocolKind.defaultBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = resolvedModel
        self.authMode = authMode
        let trimmedPath = generationPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.generationPath = (trimmedPath?.isEmpty == false) ? trimmedPath : nil
        self.timeoutSeconds = min(max(timeoutSeconds, 5), 180)
        self.thinkingEffort = thinkingEffort
        self.capabilities = capabilities ?? LessonProviderCapabilities.inferred(for: protocolKind, model: resolvedModel)
        self.outputProtocol = outputProtocol
        self.teachingStyle = teachingStyle
        self.boardLayoutPreference = boardLayoutPreference
        self.allowPaidCloudTTS = allowPaidCloudTTS
    }

    public static func from(
        profile: AIServiceProfile,
        modelOverride: String? = nil,
        outputProtocol: LessonOutputProtocol = .auto,
        teachingStyle: LessonTeachingStyle = .detailed,
        boardLayoutPreference: LessonBoardLayoutPreference = .autoSplit,
        allowPaidCloudTTS: Bool = false,
        thinkingEffort: AIThinkingEffortLevel = .auto
    ) -> LessonEndpointConfig {
        let chosenModel = (modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? modelOverride!
            : profile.defaultModel
        return LessonEndpointConfig(
            profileID: profile.id,
            profileName: profile.name,
            protocolKind: profile.provider,
            baseURL: profile.baseURL,
            model: chosenModel,
            authMode: profile.auth,
            generationPath: profile.generationPath,
            thinkingEffort: thinkingEffort,
            outputProtocol: outputProtocol,
            teachingStyle: teachingStyle,
            boardLayoutPreference: boardLayoutPreference,
            allowPaidCloudTTS: allowPaidCloudTTS
        )
    }

    /// 按端点能力解析最终使用的单一输出模式（每轮绝不混用两种模式）。
    /// `.auto` 默认与 BoardTutorMVP 保持一致走单次连续 `.jsonlStream`，避免仅返回首个 `tool_call` 后提前截停。
    public var resolvedOutputProtocol: LessonOutputProtocol {
        switch outputProtocol {
        case .toolCall:
            return capabilities.supportsToolCalls ? .toolCall : .jsonlStream
        case .jsonlStream:
            return .jsonlStream
        case .auto:
            return .jsonlStream
        }
    }
}

/// 异步事件与会话身份归属令牌（规范第 5.2 节）。
public struct LessonSessionIdentity: Codable, Hashable, Sendable {
    public var windowID: UUID
    public var lessonID: UUID
    public var transportID: UUID
    public var turnID: UUID
    public var epoch: Int
    public var requestID: UUID?
    public var seq: Int

    public init(
        windowID: UUID = UUID(),
        lessonID: UUID = UUID(),
        transportID: UUID = UUID(),
        turnID: UUID = UUID(),
        epoch: Int = 0,
        requestID: UUID? = nil,
        seq: Int = 0
    ) {
        self.windowID = windowID
        self.lessonID = lessonID
        self.transportID = transportID
        self.turnID = turnID
        self.epoch = epoch
        self.requestID = requestID
        self.seq = seq
    }

    public func matchesSession(_ other: LessonSessionIdentity) -> Bool {
        windowID == other.windowID && lessonID == other.lessonID
    }

    public func matchesTurn(_ other: LessonSessionIdentity) -> Bool {
        windowID == other.windowID
            && lessonID == other.lessonID
            && transportID == other.transportID
            && turnID == other.turnID
            && epoch == other.epoch
    }
}

// MARK: - 白名单点表达式、路径与绘图指令

/// 确定性几何点表达式（最大求值深度 8）。
public indirect enum LessonPointExpr: Codable, Hashable, Sendable {
    case named(String)
    case coordinate(LessonPoint)
    case mid(LessonPointExpr, LessonPointExpr)
    case foot(point: LessonPointExpr, lineA: LessonPointExpr, lineB: LessonPointExpr)
    case cross(p1: LessonPointExpr, p2: LessonPointExpr, p3: LessonPointExpr, p4: LessonPointExpr)
    case offset(LessonPointExpr, dx: Double, dy: Double)
    case along(LessonPointExpr, LessonPointExpr, t: Double)
    case perp(LessonPointExpr, LessonPointExpr, distance: Double)

    /// 递归深度（叶节点为 0）。
    public var depth: Int {
        switch self {
        case .named, .coordinate:
            return 0
        case .offset(let p, _, _):
            return 1 + p.depth
        case .mid(let a, let b), .along(let a, let b, _), .perp(let a, let b, _):
            return 1 + max(a.depth, b.depth)
        case .foot(let p, let a, let b):
            return 1 + max(p.depth, max(a.depth, b.depth))
        case .cross(let a, let b, let c, let d):
            return 1 + max(max(a.depth, b.depth), max(c.depth, d.depth))
        }
    }

    /// 表达式中直接引用的所有点名。
    public var referencedNames: [String] {
        switch self {
        case .named(let name): return [name]
        case .coordinate: return []
        case .offset(let p, _, _): return p.referencedNames
        case .mid(let a, let b), .along(let a, let b, _), .perp(let a, let b, _):
            return a.referencedNames + b.referencedNames
        case .foot(let p, let a, let b):
            return p.referencedNames + a.referencedNames + b.referencedNames
        case .cross(let a, let b, let c, let d):
            return a.referencedNames + b.referencedNames + c.referencedNames + d.referencedNames
        }
    }
}

/// 圆半径规范：数值半径或过圆上已知点。
public enum LessonCircleRadius: Codable, Hashable, Sendable {
    case value(Double)
    case through(LessonPointExpr)
}

/// 经逐命令校验并重建的安全 SVG 路径命令。
public enum LessonPathCommand: Codable, Hashable, Sendable {
    case moveTo(relative: Bool, x: Double, y: Double)
    case lineTo(relative: Bool, x: Double, y: Double)
    case horizontalLineTo(relative: Bool, x: Double)
    case verticalLineTo(relative: Bool, y: Double)
    case quadCurveTo(relative: Bool, cx: Double, cy: Double, x: Double, y: Double)
    case smoothQuadTo(relative: Bool, x: Double, y: Double)
    case cubicCurveTo(relative: Bool, c1x: Double, c1y: Double, c2x: Double, c2y: Double, x: Double, y: Double)
    case smoothCubicTo(relative: Bool, c2x: Double, c2y: Double, x: Double, y: Double)
    case arcTo(relative: Bool, rx: Double, ry: Double, xAxisRotation: Double, largeArc: Bool, sweep: Bool, x: Double, y: Double)
    case closePath(relative: Bool)
}

/// 严格类型化的白名单白板动作（规范第 8.2 节）。
public enum LessonDrawOp: Codable, Hashable, Sendable {
    case define(name: String, expr: LessonPointExpr)
    case point(name: String, at: LessonPointExpr, color: LessonColor?, dx: Double?, dy: Double?)
    case line(from: LessonPointExpr, to: LessonPointExpr, color: LessonColor?, dashed: Bool)
    case arrow(from: LessonPointExpr, to: LessonPointExpr, color: LessonColor?, dashed: Bool)
    case poly(points: [LessonPointExpr], color: LessonColor?, dashed: Bool)
    case chain(points: [LessonPointExpr], color: LessonColor?, dashed: Bool)
    case circle(center: LessonPointExpr, radius: LessonCircleRadius, color: LessonColor?, dashed: Bool)
    case arc(center: LessonPointExpr, radius: Double, startDeg: Double, endDeg: Double, color: LessonColor?, dashed: Bool)
    case rightAngle(p: LessonPointExpr, vertex: LessonPointExpr, q: LessonPointExpr, color: LessonColor?, size: Double?)
    case ring(center: LessonPointExpr, rx: Double, ry: Double, color: LessonColor?, dashed: Bool)
    case rect(origin: LessonPointExpr, width: Double, height: Double, color: LessonColor?, dashed: Bool)
    case text(at: LessonPointExpr, text: String, color: LessonColor?, size: Double?)
    case path(commands: [LessonPathCommand], canonicalData: String, closedPolygon: [LessonPoint]?, color: LessonColor?, dashed: Bool)
    case complete(id: String)
    case erase(id: String)
    case clearAI
    case eraseIDs(ids: [String])
    case eraseGroup(groupID: String)
    case eraseRegion(rect: LessonRect)
    case lassoGroup(groupID: String, targetIDs: [String], rect: LessonRect?)
    case translate(groupID: String?, targetIDs: [String], dx: Double, dy: Double)
    case rotate(groupID: String?, targetIDs: [String], center: LessonPointExpr, angleDeg: Double, copy: Bool)
    case scale(groupID: String?, targetIDs: [String], center: LessonPointExpr, factor: Double, copy: Bool)

    var referencedPointNames: [String] {
        switch self {
        case .define(_, let p), .point(_, let p, _, _, _), .text(let p, _, _, _),
             .arc(let p, _, _, _, _, _), .ring(let p, _, _, _, _), .rect(let p, _, _, _, _),
             .rotate(_, _, let p, _, _), .scale(_, _, let p, _, _):
            return p.referencedNames
        case .line(let a, let b, _, _), .arrow(let a, let b, _, _):
            return a.referencedNames + b.referencedNames
        case .poly(let points, _, _), .chain(let points, _, _):
            return points.flatMap(\.referencedNames)
        case .circle(let c, let radius, _, _):
            if case .through(let p) = radius { return c.referencedNames + p.referencedNames }
            return c.referencedNames
        case .rightAngle(let a, let v, let b, _, _):
            return a.referencedNames + v.referencedNames + b.referencedNames
        default: return []
        }
    }

    public var kind: LessonOpKind {
        switch self {
        case .define: return .let
        case .point: return .point
        case .line: return .line
        case .arrow: return .arrow
        case .poly: return .poly
        case .chain: return .chain
        case .circle: return .circle
        case .arc: return .arc
        case .rightAngle: return .right
        case .ring: return .ring
        case .rect: return .rect
        case .text: return .text
        case .path: return .path
        case .complete: return .complete
        case .erase, .eraseIDs: return .erase
        case .clearAI: return .clearAI
        case .eraseGroup: return .eraseGroup
        case .eraseRegion: return .eraseRegion
        case .lassoGroup: return .lassoGroup
        case .translate: return .translate
        case .rotate: return .rotate
        case .scale: return .scale
        }
    }
}

/// 归一化后的单步内单条动作记录（携带宿主分配的 opID、可选局部对象编号与单笔 cue）。
public struct LessonStepOperation: Codable, Hashable, Sendable {
    public var opID: String
    public var objectID: String?
    public var cue: String?
    public var op: LessonDrawOp

    public init(
        opID: String = UUID().uuidString,
        objectID: String? = nil,
        cue: String? = nil,
        op: LessonDrawOp
    ) {
        self.opID = opID
        self.objectID = objectID
        self.cue = cue
        self.op = op
    }
}

/// 步内锚点声明。
public struct LessonAnchorSpec: Codable, Hashable, Sendable {
    public var name: String
    public var point: LessonPoint

    public init(name: String, point: LessonPoint) {
        self.name = name
        self.point = point
    }
}

/// 步内聚焦引用声明（仅临时高亮，绝不转为永久画线）。
public struct LessonFocusSpec: Codable, Hashable, Sendable {
    public var target: String?
    public var cue: String?
    public var objectID: String?
    public var kind: LessonReferenceKind?
    public var points: [LessonPointExpr]?
    public var radius: Double?
    public var rx: Double?
    public var ry: Double?
    public var width: Double?
    public var height: Double?
    public var fromDeg: Double?
    public var toDeg: Double?

    public init(
        target: String? = nil,
        cue: String? = nil,
        objectID: String? = nil,
        kind: LessonReferenceKind? = nil,
        points: [LessonPointExpr]? = nil,
        radius: Double? = nil,
        rx: Double? = nil,
        ry: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        fromDeg: Double? = nil,
        toDeg: Double? = nil
    ) {
        self.target = target
        self.cue = cue
        self.objectID = objectID
        self.kind = kind
        self.points = points
        self.radius = radius
        self.rx = rx
        self.ry = ry
        self.width = width
        self.height = height
        self.fromDeg = fromDeg
        self.toDeg = toDeg
    }
}

// MARK: - 教学步骤与计划

/// 经归一化与校验后的单条教学步骤（兼容原有 `board_step` 与 Sync-Beat IR 音画节拍）。
public struct LessonStep: Codable, Hashable, Sendable {
    public var stepID: String
    public var parentSolutionStepID: String?
    public var say: String
    public var line: String
    public var title: String?
    public var view: LessonViewDirective
    public var cue: String?
    public var lineCue: String?
    public var ops: [LessonStepOperation]
    public var anchors: [LessonAnchorSpec]
    public var focus: [LessonFocusSpec]
    public var waitForStudent: Bool
    public var skippedOpCount: Int
    /// 与 `ops` 等长，缓存宿主为每条动作分配的稳定顶点名（重播/拖动/追问不重算字母）。
    public var assignedVertices: [[String?]?]
    // Sync-Beat IR 扩展字段（均带安全默认值，100% 兼容旧存档与既有 board_step）
    public var beatID: Int?
    public var stage: LessonBeatStage?
    public var syncMode: LessonSyncMode?
    public var speechAnchors: [LessonSpeechAnchorMark]
    public var syncActions: [LessonSyncBeatAction]
    public var pauseAfterMs: Int
    public var problemText: String?
    /// 只有看过原图的模型能声明是否需要底图。缺省代表未声明，兼容旧记录。
    public var hasFigure: Bool?
    public var gradeLevel: LessonGradeLevel?
    public var canvasTheme: LessonCanvasTheme?
    public var formulaDockText: String?
    /// 图号只影响点的定位，字幕、口播和板书仍保持原来的点名。
    public var figureAliases: [String: String]?

    public init(
        stepID: String = UUID().uuidString,
        parentSolutionStepID: String? = nil,
        say: String,
        line: String = "",
        title: String? = nil,
        view: LessonViewDirective = .keep,
        cue: String? = nil,
        lineCue: String? = nil,
        ops: [LessonStepOperation] = [],
        anchors: [LessonAnchorSpec] = [],
        focus: [LessonFocusSpec] = [],
        waitForStudent: Bool = false,
        skippedOpCount: Int = 0,
        assignedVertices: [[String?]?] = [],
        beatID: Int? = nil,
        stage: LessonBeatStage? = nil,
        syncMode: LessonSyncMode? = nil,
        speechAnchors: [LessonSpeechAnchorMark] = [],
        syncActions: [LessonSyncBeatAction] = [],
        pauseAfterMs: Int = 0,
        problemText: String? = nil,
        hasFigure: Bool? = nil,
        gradeLevel: LessonGradeLevel? = nil,
        canvasTheme: LessonCanvasTheme? = nil,
        formulaDockText: String? = nil
    ) {
        self.stepID = stepID
        self.parentSolutionStepID = parentSolutionStepID
        self.say = say
        self.line = line
        self.title = title
        self.view = view
        self.cue = cue
        self.lineCue = lineCue
        self.ops = ops
        self.anchors = anchors
        self.focus = focus
        self.waitForStudent = waitForStudent
        self.skippedOpCount = skippedOpCount
        self.assignedVertices = assignedVertices
        self.beatID = beatID
        self.stage = stage
        self.syncMode = syncMode
        self.speechAnchors = speechAnchors
        self.syncActions = syncActions
        self.pauseAfterMs = min(max(pauseAfterMs, 0), 3000)
        self.problemText = problemText
        self.hasFigure = hasFigure
        self.gradeLevel = gradeLevel
        self.canvasTheme = canvasTheme
        self.formulaDockText = formulaDockText
    }

    private enum CodingKeys: String, CodingKey {
        case stepID, parentSolutionStepID, say, line, title, view, cue, lineCue
        case ops, anchors, focus, waitForStudent, skippedOpCount, assignedVertices
        case beatID, stage, syncMode, speechAnchors, syncActions, pauseAfterMs
        case problemText, gradeLevel, canvasTheme, formulaDockText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stepID = try c.decodeIfPresent(String.self, forKey: .stepID) ?? UUID().uuidString
        parentSolutionStepID = try c.decodeIfPresent(String.self, forKey: .parentSolutionStepID)
        say = try c.decode(String.self, forKey: .say)
        line = try c.decodeIfPresent(String.self, forKey: .line) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title)
        view = try c.decodeIfPresent(LessonViewDirective.self, forKey: .view) ?? .keep
        cue = try c.decodeIfPresent(String.self, forKey: .cue)
        lineCue = try c.decodeIfPresent(String.self, forKey: .lineCue)
        ops = try c.decodeIfPresent([LessonStepOperation].self, forKey: .ops) ?? []
        anchors = try c.decodeIfPresent([LessonAnchorSpec].self, forKey: .anchors) ?? []
        focus = try c.decodeIfPresent([LessonFocusSpec].self, forKey: .focus) ?? []
        waitForStudent = try c.decodeIfPresent(Bool.self, forKey: .waitForStudent) ?? false
        skippedOpCount = try c.decodeIfPresent(Int.self, forKey: .skippedOpCount) ?? 0
        assignedVertices = try c.decodeIfPresent([[String?]?].self, forKey: .assignedVertices) ?? []
        beatID = try c.decodeIfPresent(Int.self, forKey: .beatID)
        stage = try c.decodeIfPresent(LessonBeatStage.self, forKey: .stage)
        syncMode = try c.decodeIfPresent(LessonSyncMode.self, forKey: .syncMode)
        speechAnchors = try c.decodeIfPresent([LessonSpeechAnchorMark].self, forKey: .speechAnchors) ?? []
        syncActions = try c.decodeIfPresent([LessonSyncBeatAction].self, forKey: .syncActions) ?? []
        pauseAfterMs = min(max(try c.decodeIfPresent(Int.self, forKey: .pauseAfterMs) ?? 0, 0), 3000)
        problemText = try c.decodeIfPresent(String.self, forKey: .problemText)
        gradeLevel = try c.decodeIfPresent(LessonGradeLevel.self, forKey: .gradeLevel)
        canvasTheme = try c.decodeIfPresent(LessonCanvasTheme.self, forKey: .canvasTheme)
        formulaDockText = try c.decodeIfPresent(String.self, forKey: .formulaDockText)
    }

    /// 是否包含可见绘图动作（不含隐形 `let`）。
    public var hasVisibleDrawingAction: Bool {
        ops.contains { $0.op.kind != .let }
    }
}

/// 一轮或多轮组成的教学计划（未公开步骤仅存于本机私有区）。
public struct LessonPlan: Codable, Hashable, Sendable {
    public var schemaVersion: Int
    public var lessonID: UUID
    public var sourceID: String
    public var planRevision: Int
    public var mode: LessonTeachingStyle
    public var steps: [LessonStep]
    public var mainCursor: Int

    public init(
        schemaVersion: Int = 1,
        lessonID: UUID = UUID(),
        sourceID: String = "",
        planRevision: Int = 1,
        mode: LessonTeachingStyle = .detailed,
        steps: [LessonStep] = [],
        mainCursor: Int = 0
    ) {
        self.schemaVersion = schemaVersion
        self.lessonID = lessonID
        self.sourceID = sourceID
        self.planRevision = planRevision
        self.mode = mode
        self.steps = steps
        self.mainCursor = mainCursor
    }
}

// MARK: - 场景对象与回执

/// 对象归属来源（原题、用户手写与已保留对象对 AI 只读）。
public enum LessonObjectOrigin: String, Codable, Hashable, Sendable {
    case problem
    case user
    case aiTemporary
    case aiRetained

    public var isReadOnlyForAI: Bool {
        self != .aiTemporary
    }
}

/// 场景对象生命周期状态。
public enum LessonObjectStatus: String, Codable, Hashable, Sendable {
    case queued
    case drawing
    case completed
    case pausedPartial
    case rejected
    case cancelled
    case erased
    case retained
}

/// 场景对象的已求值几何数据。
public struct LessonObjectGeometry: Codable, Hashable, Sendable {
    public var points: [LessonPoint]
    public var currentEnd: LessonPoint?
    public var radius: Double?
    public var rx: Double?
    public var ry: Double?
    public var width: Double?
    public var height: Double?
    public var startDeg: Double?
    public var endDeg: Double?
    public var text: String?
    public var fontSize: Double?
    public var pathData: String?
    public var isClosed: Bool
    public var vertexNames: [String?]

    public init(
        points: [LessonPoint] = [],
        currentEnd: LessonPoint? = nil,
        radius: Double? = nil,
        rx: Double? = nil,
        ry: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        startDeg: Double? = nil,
        endDeg: Double? = nil,
        text: String? = nil,
        fontSize: Double? = nil,
        pathData: String? = nil,
        isClosed: Bool = false,
        vertexNames: [String?] = []
    ) {
        self.points = points
        self.currentEnd = currentEnd
        self.radius = radius
        self.rx = rx
        self.ry = ry
        self.width = width
        self.height = height
        self.startDeg = startDeg
        self.endDeg = endDeg
        self.text = text
        self.fontSize = fontSize
        self.pathData = pathData
        self.isClosed = isClosed
        self.vertexNames = vertexNames
    }
}

/// 场景对象绘制样式。
public struct LessonObjectStyle: Codable, Hashable, Sendable {
    public var colorHex: String
    public var dashed: Bool
    public var lineWidth: Double
    public var opacity: Double

    public init(
        colorHex: String = LessonColor.defaultBlue.hex,
        dashed: Bool = false,
        lineWidth: Double = 3.0,
        opacity: Double = 1.0
    ) {
        self.colorHex = colorHex
        self.dashed = dashed
        self.lineWidth = lineWidth
        self.opacity = opacity
    }
}

/// 讲题场景中的稳定实体对象（规范第 5.2 节）。
public struct LessonObject: Codable, Hashable, Sendable, Identifiable {
    public var id: String { objectID }
    public var objectID: String
    public var localName: String?
    public var sceneID: String
    public var origin: LessonObjectOrigin
    public var kind: LessonOpKind
    public var parents: [String]
    public var geometry: LessonObjectGeometry
    public var style: LessonObjectStyle
    public var anchorSpace: LessonCoordinateSpace
    public var visibleFraction: Double
    public var status: LessonObjectStatus
    public var stepIndex: Int
    public var opIndex: Int
    public var groupID: String?

    public init(
        objectID: String,
        localName: String? = nil,
        sceneID: String = "default",
        origin: LessonObjectOrigin = .aiTemporary,
        kind: LessonOpKind,
        parents: [String] = [],
        geometry: LessonObjectGeometry = LessonObjectGeometry(),
        style: LessonObjectStyle = LessonObjectStyle(),
        anchorSpace: LessonCoordinateSpace = .board550,
        visibleFraction: Double = 0,
        status: LessonObjectStatus = .queued,
        stepIndex: Int = 0,
        opIndex: Int = 0,
        groupID: String? = nil
    ) {
        self.objectID = objectID
        self.localName = localName
        self.sceneID = sceneID
        self.origin = origin
        self.kind = kind
        self.parents = parents
        self.geometry = geometry
        self.style = style
        self.anchorSpace = anchorSpace
        self.visibleFraction = visibleFraction
        self.status = status
        self.stepIndex = stepIndex
        self.opIndex = opIndex
        self.groupID = groupID
    }
}

/// 明确的协议与校验错误码（规范第 8.3 节）。
public enum LessonErrorCode: String, Error, Codable, Hashable, Sendable {
    case missingPoint
    case ambiguousAngle
    case staleRevision
    case invalidGeometry
    case unsupportedAction
    case readOnlyObject
    case resourceLimitExceeded
    case invalidPath
    case cyclicDependency
    case protocolViolation
}

/// 动作执行回执状态。
public enum ActionReceiptStatus: String, Codable, Hashable, Sendable {
    case queued
    case executing
    case completed
    case paused
    case rejected
    case cancelled
    case retained
}

/// 单个动作的权威执行回执（规范第 5.2 节）。
public struct ActionReceipt: Codable, Hashable, Sendable {
    public var opID: String
    public var objectID: String?
    public var baseRevision: Int
    public var status: ActionReceiptStatus
    public var visibleFraction: Double
    public var errorCode: LessonErrorCode?
    public var detail: String?

    public init(
        opID: String,
        objectID: String? = nil,
        baseRevision: Int = 0,
        status: ActionReceiptStatus,
        visibleFraction: Double = 0,
        errorCode: LessonErrorCode? = nil,
        detail: String? = nil
    ) {
        self.opID = opID
        self.objectID = objectID
        self.baseRevision = baseRevision
        self.status = status
        self.visibleFraction = visibleFraction
        self.errorCode = errorCode
        self.detail = detail
    }
}

// MARK: - 双向引用与高亮模型

/// UTF-16 字符区间（与 `NSString` / `AVSpeechSynthesisMarker.textRange` 一致）。
public struct LessonUTF16Range: Codable, Hashable, Sendable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    public var length: Int { max(0, end - start) }

    public func contains(_ offset: Int) -> Bool {
        offset >= start && offset < end
    }
}

/// 几何引用类型。
public enum LessonReferenceKind: String, Codable, Hashable, Sendable {
    case point
    case segment
    case angle
    case polygon
    case chain
    case circle
    case arc
    case sector
    case rect
    case ring
    case object
}

/// 引用定位确定度。
public enum LessonReferenceCertainty: String, Codable, Hashable, Sendable {
    case exact
    case vertexOnly
    case centerOnly
    case ambiguous
    case unresolved
}

/// 讲稿、右栏板书与左图对象之间的双向引用（规范第 5.2 & 10.3 节）。
public struct LessonReference: Codable, Hashable, Sendable {
    public var key: String
    public var label: String
    public var targetID: String?
    public var kind: LessonReferenceKind
    public var pointNames: [String]
    /// 保留书写方向的点序（反向线段身份合一，但保留起点到终点方向）。
    public var directionPreservedPoints: [String]
    public var prefix: String?
    public var spokenRanges: [LessonUTF16Range]
    public var lineRanges: [LessonUTF16Range]
    public var cueTimes: [Double]
    public var group: Int
    public var colorHex: String
    public var certainty: LessonReferenceCertainty
    public var isExplicit: Bool
    public var cueText: String?

    public init(
        key: String,
        label: String,
        targetID: String? = nil,
        kind: LessonReferenceKind,
        pointNames: [String] = [],
        directionPreservedPoints: [String]? = nil,
        prefix: String? = nil,
        spokenRanges: [LessonUTF16Range] = [],
        lineRanges: [LessonUTF16Range] = [],
        cueTimes: [Double] = [],
        group: Int = 0,
        colorHex: String = LessonHighlightPalette.colors[0],
        certainty: LessonReferenceCertainty = .exact,
        isExplicit: Bool = false,
        cueText: String? = nil
    ) {
        self.key = key
        self.label = label
        self.targetID = targetID
        self.kind = kind
        self.pointNames = pointNames
        self.directionPreservedPoints = directionPreservedPoints ?? pointNames
        self.prefix = prefix
        self.spokenRanges = spokenRanges
        self.lineRanges = lineRanges
        self.cueTimes = cueTimes
        self.group = group
        self.colorHex = colorHex
        self.certainty = certainty
        self.isExplicit = isExplicit
        self.cueText = cueText
    }
}

// MARK: - 语音词标与音频切片

/// 同次语音合成的字词时间标记（UTF-16 范围 + 未变速音频秒数）。
public struct LessonWordMark: Codable, Hashable, Sendable {
    public var utf16Start: Int
    public var utf16End: Int
    public var time: Double
    public var until: Double?

    public init(utf16Start: Int, utf16End: Int, time: Double, until: Double? = nil) {
        self.utf16Start = utf16Start
        self.utf16End = utf16End
        self.time = time
        self.until = until
    }
}

/// 音画同步时钟来源精度（规范第 9.1 节，未知精度禁止冒充逐词实测）。
public enum LessonTimingQuality: String, Codable, Hashable, Sendable {
    case marked
    case phrase
    case estimated
    case silent
}

/// 原话 `say` 与朗读稿 `spokenText` 之间的可逆 UTF-16 区间映射。
public struct LessonTextMappingSegment: Codable, Hashable, Sendable {
    public var rawRange: LessonUTF16Range
    public var spokenRange: LessonUTF16Range

    public init(rawRange: LessonUTF16Range, spokenRange: LessonUTF16Range) {
        self.rawRange = rawRange
        self.spokenRange = spokenRange
    }
}

/// 音频切片与同源词标（统一使用未变速媒体秒数）。
public struct LessonVoiceClip: Codable, Hashable, Sendable {
    public var cueID: String
    public var clipID: String
    public var sayText: String
    public var spokenText: String
    public var sampleRate: Int
    public var bytesPerFrame: Int
    public var channelCount: Int
    public var duration: Double
    public var wordMarks: [LessonWordMark]
    public var textMapping: [LessonTextMappingSegment]
    public var timingQuality: LessonTimingQuality
    public var voiceIdentifier: String?
    public var speechRate: Double

    public init(
        cueID: String = UUID().uuidString,
        clipID: String = UUID().uuidString,
        sayText: String,
        spokenText: String? = nil,
        sampleRate: Int = 24_000,
        bytesPerFrame: Int = 4,
        channelCount: Int = 1,
        duration: Double,
        wordMarks: [LessonWordMark] = [],
        textMapping: [LessonTextMappingSegment] = [],
        timingQuality: LessonTimingQuality = .estimated,
        voiceIdentifier: String? = nil,
        speechRate: Double = 1.0
    ) {
        self.cueID = cueID
        self.clipID = clipID
        self.sayText = sayText
        self.spokenText = spokenText ?? sayText
        self.sampleRate = sampleRate
        self.bytesPerFrame = bytesPerFrame
        self.channelCount = channelCount
        self.duration = duration
        self.wordMarks = wordMarks
        self.textMapping = textMapping
        self.timingQuality = timingQuality
        self.voiceIdentifier = voiceIdentifier
        self.speechRate = speechRate
    }
}

// MARK: - 半笔、检查点、分支栈与纯净投屏快照

/// 画到一半冻结的笔迹快照（如 AD 画到 42%，可见末端在 (275,206)）。
public struct LessonPartialInkState: Codable, Hashable, Sendable {
    public var objectID: String
    public var kind: LessonOpKind
    public var fromName: String?
    public var toName: String?
    public var progress: Double
    public var visibleEnd: LessonPoint?
    public var stepIndex: Int
    public var opIndex: Int

    public init(
        objectID: String,
        kind: LessonOpKind,
        fromName: String? = nil,
        toName: String? = nil,
        progress: Double,
        visibleEnd: LessonPoint? = nil,
        stepIndex: Int = 0,
        opIndex: Int = 0
    ) {
        self.objectID = objectID
        self.kind = kind
        self.fromName = fromName
        self.toName = toName
        self.progress = progress
        self.visibleEnd = visibleEnd
        self.stepIndex = stepIndex
        self.opIndex = opIndex
    }
}

/// 真正已经说过、写过的公开内容条目。
public struct LessonShownEntry: Codable, Hashable, Sendable {
    public var stepID: String
    public var say: String
    public var line: String
    public var percent: Int

    public init(stepID: String, say: String, line: String, percent: Int) {
        self.stepID = stepID
        self.say = say
        self.line = line
        self.percent = min(100, max(0, percent))
    }
}

/// 追问分支栈帧（支持多级追问打断与返回主线）。
public struct LessonBranchFrame: Codable, Hashable, Sendable {
    public var branchID: UUID
    public var parentTurnID: UUID
    public var question: String
    public var plan: LessonPlan
    public var stepCursor: Int
    public var stepProgress: Double
    public var opProgresses: [Double]
    public var partialInks: [LessonPartialInkState]
    public var shownHistory: [LessonShownEntry]
    public var baseSceneRevision: Int
    public var objectReceipts: [String: ActionReceipt]
    /// 老记录没有这两个字段，回到主线时可由已讲步骤重建。
    public var savedVisuals: [LessonActiveSyncVisual]?
    public var savedFormulaDock: [String]?

    public init(
        branchID: UUID = UUID(),
        parentTurnID: UUID,
        question: String = "",
        plan: LessonPlan,
        stepCursor: Int,
        stepProgress: Double,
        opProgresses: [Double],
        partialInks: [LessonPartialInkState] = [],
        shownHistory: [LessonShownEntry] = [],
        baseSceneRevision: Int = 0,
        objectReceipts: [String: ActionReceipt] = [:],
        savedVisuals: [LessonActiveSyncVisual]? = nil,
        savedFormulaDock: [String]? = nil
    ) {
        self.branchID = branchID
        self.parentTurnID = parentTurnID
        self.question = question
        self.plan = plan
        self.stepCursor = stepCursor
        self.stepProgress = stepProgress
        self.opProgresses = opProgresses
        self.partialInks = partialInks
        self.shownHistory = shownHistory
        self.baseSceneRevision = baseSceneRevision
        self.objectReceipts = objectReceipts
        self.savedVisuals = savedVisuals
        self.savedFormulaDock = savedFormulaDock
    }
}

/// 可持久化的教学检查点（不含 WebView、原始录音、访问凭据或网络任务）。
public struct LessonCheckpoint: Codable, Hashable, Sendable {
    public var schemaVersion: Int
    public var savedAt: Date
    public var lessonID: UUID
    public var source: LessonSource
    public var planRevision: Int
    public var sceneRevision: Int
    public var mainCursor: Int
    public var branchStack: [LessonBranchFrame]
    public var cueID: String?
    public var heardRange: LessonUTF16Range
    public var writtenRange: LessonUTF16Range
    public var currentOpIndex: Int
    public var currentOpProgress: Double
    public var opProgresses: [Double]
    public var objects: [LessonObject]
    public var visiblePoints: [String: LessonPoint]
    public var shownHistory: [LessonShownEntry]
    public var partialInks: [LessonPartialInkState]
    public var receipts: [String: ActionReceipt]
    /// 从前轮带入的图上已知量。右栏始终按当前轮实际公开的步骤重建。
    public var diagramBaseVisuals: [LessonActiveSyncVisual]?

    public init(
        schemaVersion: Int = 1,
        savedAt: Date = Date(),
        lessonID: UUID,
        source: LessonSource,
        planRevision: Int,
        sceneRevision: Int,
        mainCursor: Int,
        branchStack: [LessonBranchFrame] = [],
        cueID: String? = nil,
        heardRange: LessonUTF16Range = LessonUTF16Range(start: 0, end: 0),
        writtenRange: LessonUTF16Range = LessonUTF16Range(start: 0, end: 0),
        currentOpIndex: Int = 0,
        currentOpProgress: Double = 0,
        opProgresses: [Double] = [],
        objects: [LessonObject] = [],
        visiblePoints: [String: LessonPoint] = [:],
        shownHistory: [LessonShownEntry] = [],
        partialInks: [LessonPartialInkState] = [],
        receipts: [String: ActionReceipt] = [:],
        diagramBaseVisuals: [LessonActiveSyncVisual]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.savedAt = savedAt
        self.lessonID = lessonID
        self.source = source
        self.planRevision = planRevision
        self.sceneRevision = sceneRevision
        self.mainCursor = mainCursor
        self.branchStack = branchStack
        self.cueID = cueID
        self.heardRange = heardRange
        self.writtenRange = writtenRange
        self.currentOpIndex = currentOpIndex
        self.currentOpProgress = currentOpProgress
        self.opProgresses = opProgresses
        self.objects = objects
        self.visiblePoints = visiblePoints
        self.shownHistory = shownHistory
        self.partialInks = partialInks
        self.receipts = receipts
        self.diagramBaseVisuals = diagramBaseVisuals
    }
}

/// 顶点标签排版放置结果（含可选细引导线）。
public struct PlacedVertexLabel: Codable, Hashable, Sendable {
    public var name: String
    public var vertex: LessonPoint
    public var labelCenter: LessonPoint
    public var box: LessonRect
    public var colorHex: String
    public var leaderStart: LessonPoint?
    public var leaderEnd: LessonPoint?

    public init(
        name: String,
        vertex: LessonPoint,
        labelCenter: LessonPoint,
        box: LessonRect,
        colorHex: String = LessonColor.vertexInk.hex,
        leaderStart: LessonPoint? = nil,
        leaderEnd: LessonPoint? = nil
    ) {
        self.name = name
        self.vertex = vertex
        self.labelCenter = labelCenter
        self.box = box
        self.colorHex = colorHex
        self.leaderStart = leaderStart
        self.leaderEnd = leaderEnd
    }

    public var hasLeader: Bool {
        leaderStart != nil && leaderEnd != nil
    }
}

/// 正在落笔中的瞬时笔尖指示（冻结与保留时清除）。
public struct LessonPenTip: Codable, Hashable, Sendable {
    public var objectID: String
    public var position: LessonPoint
    public var colorHex: String

    public init(objectID: String, position: LessonPoint, colorHex: String) {
        self.objectID = objectID
        self.position = position
        self.colorHex = colorHex
    }
}

/// 右栏单行符号染色区间。
public struct LessonLineHighlightRange: Codable, Hashable, Sendable {
    public var range: LessonUTF16Range
    public var colorHex: String
    public var referenceKey: String
    public var label: String
    public var isSelected: Bool

    public init(
        range: LessonUTF16Range,
        colorHex: String,
        referenceKey: String,
        label: String,
        isSelected: Bool = false
    ) {
        self.range = range
        self.colorHex = colorHex
        self.referenceKey = referenceKey
        self.label = label
        self.isSelected = isSelected
    }
}

/// 当前帧激活的高亮图元（严格裁剪到当前已画进度，绝不提前露出未画线条）。
public struct LessonActiveHighlight: Codable, Hashable, Sendable {
    public var referenceKey: String
    public var label: String
    public var kind: LessonReferenceKind
    public var colorHex: String
    public var pulse: Double
    public var certainty: LessonReferenceCertainty
    public var targetObjectID: String?
    public var points: [LessonPoint]
    public var radius: Double?
    public var rx: Double?
    public var ry: Double?
    public var width: Double?
    public var height: Double?
    public var startDeg: Double?
    public var endDeg: Double?
    public var clippedFraction: Double

    public init(
        referenceKey: String,
        label: String,
        kind: LessonReferenceKind,
        colorHex: String,
        pulse: Double = 0,
        certainty: LessonReferenceCertainty = .exact,
        targetObjectID: String? = nil,
        points: [LessonPoint] = [],
        radius: Double? = nil,
        rx: Double? = nil,
        ry: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        startDeg: Double? = nil,
        endDeg: Double? = nil,
        clippedFraction: Double = 1.0
    ) {
        self.referenceKey = referenceKey
        self.label = label
        self.kind = kind
        self.colorHex = colorHex
        self.pulse = pulse
        self.certainty = certainty
        self.targetObjectID = targetObjectID
        self.points = points
        self.radius = radius
        self.rx = rx
        self.ry = ry
        self.width = width
        self.height = height
        self.startDeg = startDeg
        self.endDeg = endDeg
        self.clippedFraction = clippedFraction
    }
}

/// 右栏已公开揭示的板书行。
public struct LessonRevealedBoardLine: Codable, Hashable, Sendable {
    public var stepID: String
    public var stepIndex: Int
    public var fullTextLength: Int
    public var visibleText: String
    public var revealFraction: Double
    public var highlightRanges: [LessonLineHighlightRange]

    public init(
        stepID: String,
        stepIndex: Int,
        fullTextLength: Int,
        visibleText: String,
        revealFraction: Double,
        highlightRanges: [LessonLineHighlightRange] = []
    ) {
        self.stepID = stepID
        self.stepIndex = stepIndex
        self.fullTextLength = fullTextLength
        self.visibleText = visibleText
        self.revealFraction = revealFraction
        self.highlightRanges = highlightRanges
    }
}

/// 纯净投屏与公开画面快照（规范第 12.4 节）：
/// 严格仅包含当前已公开内容、已画图元、笔尖、高亮及可选已听公开字幕，
/// 绝不包含下一步计划、未公开答案、私密预览、教师输入框或凭据。
public struct LessonPresentationSnapshot: Codable, Hashable, Sendable {
    public var lessonID: UUID
    public var sceneRevision: Int
    public var title: String?
    public var boardSize: LessonSize
    /// 有独立示意图时，原题作为参考图单独展示。画板本身仍使用完整的 board550 坐标。
    public var sourceImageAsReference: Bool
    public var photoLayout: LessonPhotoLayout?
    public var visibleObjects: [LessonObject]
    public var visibleVertexLabels: [PlacedVertexLabel]
    public var penTips: [LessonPenTip]
    public var activeHighlights: [LessonActiveHighlight]
    public var revealedLines: [LessonRevealedBoardLine]
    public var publicSubtitle: String?
    // Sync-Beat IR 公开帧状态（四区渲染与激光笔光标，严禁包含未到达节拍或私密数据）
    public var activeSyncVisuals: [LessonActiveSyncVisual]
    public var problemText: String
    public var formulaDockItems: [String]
    public var currentStage: LessonBeatStage?
    public var currentSyncMode: LessonSyncMode?
    public var laserCursorPoint: LessonPoint?
    public var activeLassoOverlay: LessonLassoOverlay?

    public init(
        lessonID: UUID,
        sceneRevision: Int,
        title: String? = nil,
        boardSize: LessonSize = .board550,
        sourceImageAsReference: Bool = false,
        photoLayout: LessonPhotoLayout? = nil,
        visibleObjects: [LessonObject] = [],
        visibleVertexLabels: [PlacedVertexLabel] = [],
        penTips: [LessonPenTip] = [],
        activeHighlights: [LessonActiveHighlight] = [],
        revealedLines: [LessonRevealedBoardLine] = [],
        publicSubtitle: String? = nil,
        activeSyncVisuals: [LessonActiveSyncVisual] = [],
        problemText: String = "",
        formulaDockItems: [String] = [],
        currentStage: LessonBeatStage? = nil,
        currentSyncMode: LessonSyncMode? = nil,
        laserCursorPoint: LessonPoint? = nil,
        activeLassoOverlay: LessonLassoOverlay? = nil
    ) {
        self.lessonID = lessonID
        self.sceneRevision = sceneRevision
        self.title = title
        self.boardSize = boardSize
        self.sourceImageAsReference = sourceImageAsReference
        self.photoLayout = photoLayout
        self.visibleObjects = visibleObjects
        self.visibleVertexLabels = visibleVertexLabels
        self.penTips = penTips
        self.activeHighlights = activeHighlights
        self.revealedLines = revealedLines
        self.publicSubtitle = publicSubtitle
        self.activeSyncVisuals = activeSyncVisuals
        self.problemText = problemText
        self.formulaDockItems = formulaDockItems
        self.currentStage = currentStage
        self.currentSyncMode = currentSyncMode
        self.laserCursorPoint = laserCursorPoint
        self.activeLassoOverlay = activeLassoOverlay
    }

    private enum CodingKeys: String, CodingKey {
        case lessonID, sceneRevision, title, boardSize, sourceImageAsReference, photoLayout, visibleObjects
        case visibleVertexLabels, penTips, activeHighlights, revealedLines, publicSubtitle
        case activeSyncVisuals, problemText, formulaDockItems, currentStage, currentSyncMode, laserCursorPoint, activeLassoOverlay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lessonID = try c.decode(UUID.self, forKey: .lessonID)
        sceneRevision = try c.decode(Int.self, forKey: .sceneRevision)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        boardSize = try c.decodeIfPresent(LessonSize.self, forKey: .boardSize) ?? .board550
        sourceImageAsReference = try c.decodeIfPresent(Bool.self, forKey: .sourceImageAsReference) ?? false
        photoLayout = try c.decodeIfPresent(LessonPhotoLayout.self, forKey: .photoLayout)
        visibleObjects = try c.decodeIfPresent([LessonObject].self, forKey: .visibleObjects) ?? []
        visibleVertexLabels = try c.decodeIfPresent([PlacedVertexLabel].self, forKey: .visibleVertexLabels) ?? []
        penTips = try c.decodeIfPresent([LessonPenTip].self, forKey: .penTips) ?? []
        activeHighlights = try c.decodeIfPresent([LessonActiveHighlight].self, forKey: .activeHighlights) ?? []
        revealedLines = try c.decodeIfPresent([LessonRevealedBoardLine].self, forKey: .revealedLines) ?? []
        publicSubtitle = try c.decodeIfPresent(String.self, forKey: .publicSubtitle)
        activeSyncVisuals = try c.decodeIfPresent([LessonActiveSyncVisual].self, forKey: .activeSyncVisuals) ?? []
        problemText = try c.decodeIfPresent(String.self, forKey: .problemText) ?? ""
        formulaDockItems = try c.decodeIfPresent([String].self, forKey: .formulaDockItems) ?? []
        currentStage = try c.decodeIfPresent(LessonBeatStage.self, forKey: .currentStage)
        currentSyncMode = try c.decodeIfPresent(LessonSyncMode.self, forKey: .currentSyncMode)
        laserCursorPoint = try c.decodeIfPresent(LessonPoint.self, forKey: .laserCursorPoint)
        activeLassoOverlay = try c.decodeIfPresent(LessonLassoOverlay.self, forKey: .activeLassoOverlay)
    }
}
