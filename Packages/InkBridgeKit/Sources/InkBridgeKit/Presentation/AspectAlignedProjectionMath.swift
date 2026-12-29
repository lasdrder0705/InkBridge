import CoreGraphics
import Foundation

// MARK: - 投屏模式与结果模型

/// 外接投影仪/显示器对齐模式。
public enum ProjectionAlignmentMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// Notability 经典贴合投屏比例模式：在 iPad 端绘制等比对齐框，保证投影端零黑边、零意外裁切。
    case fitToProjectorAspect
    /// 完整页面模式：投影仪完整展示整个文档页面（比例不同时自动居中留黑边）。
    case fullPage
}

/// 激光笔映射至外接投影屏的结果。
public struct ProjectedLaserPoint: Hashable, Sendable {
    /// 外接投影仪像素/点坐标（相对整块外接屏 `projectorSize`，原点左上角）。
    public var projectorPoint: CGPoint
    /// 整屏归一化坐标（相对整块外接屏 `projectorSize` 的 `[0, 1] x [0, 1]`；消费端在整屏 `bounds` 上直接乘以宽高即可，禁止再套入 `pageFrame` 二次换算）。
    public var normalizedPoint: CGPoint
    /// 页面/对齐框内归一化坐标（相对 `projectionGuideRect` / 投影出的内容矩形 `projectedContentRectOnProjector` 的 `[0, 1] x [0, 1]`；仅当消费端在页面矩形内绘制时使用）。
    public var pageNormalizedPoint: CGPoint
    /// 当前点是否落在外接屏可见投影区域内。
    public var isVisibleOnProjector: Bool

    public init(
        projectorPoint: CGPoint,
        normalizedPoint: CGPoint,
        pageNormalizedPoint: CGPoint? = nil,
        isVisibleOnProjector: Bool
    ) {
        self.projectorPoint = projectorPoint
        self.normalizedPoint = normalizedPoint
        self.pageNormalizedPoint = pageNormalizedPoint ?? normalizedPoint
        self.isVisibleOnProjector = isVisibleOnProjector
    }
}

/// 外接投屏比例对齐完整计算结果。
public struct ProjectionLayoutResult: Hashable, Sendable {
    public var mode: ProjectionAlignmentMode
    public var projectorSize: CGSize
    public var ipadViewportSize: CGSize
    /// 外接投影仪宽高比（width / height）。
    public var projectorAspectRatio: CGFloat
    /// iPad 写作视口宽高比（width / height）。
    public var ipadAspectRatio: CGFloat
    /// iPad 写作视口内的等比投影对齐参考框（在 `.fitToProjectorAspect` 模式下精确等于投影仪比例）。
    public var projectionGuideRect: CGRect
    /// 投影内容（`projectionGuideRect` 经 `aspectFitTransform` 映射后）在外接投影仪坐标系中的实际落区。
    public var projectedContentRectOnProjector: CGRect
    /// 将 `projectionGuideRect`（源）按 Aspect-Fit 映射至 `projectorSize`（目标）的仿射变换。
    public var aspectFitTransform: CGAffineTransform
    /// 将 `projectionGuideRect`（源）按 Aspect-Fill 映射至 `projectorSize`（目标）的仿射变换。
    public var aspectFillTransform: CGAffineTransform
    /// 外接屏当前展示的内容在整份文档中的归一化视口矩形（[0, 1] 空间）。
    public var normalizedViewport: CGRect
    /// 用于 UI 角标的简洁宽高比标签（如 `"16:9"`, `"16:10"`, `"4:3"`）。
    public var aspectBadgeLabel: String

    public init(
        mode: ProjectionAlignmentMode,
        projectorSize: CGSize,
        ipadViewportSize: CGSize,
        projectorAspectRatio: CGFloat,
        ipadAspectRatio: CGFloat,
        projectionGuideRect: CGRect,
        projectedContentRectOnProjector: CGRect? = nil,
        aspectFitTransform: CGAffineTransform,
        aspectFillTransform: CGAffineTransform,
        normalizedViewport: CGRect,
        aspectBadgeLabel: String
    ) {
        self.mode = mode
        self.projectorSize = projectorSize
        self.ipadViewportSize = ipadViewportSize
        self.projectorAspectRatio = projectorAspectRatio
        self.ipadAspectRatio = ipadAspectRatio
        self.projectionGuideRect = projectionGuideRect
        self.projectedContentRectOnProjector = projectedContentRectOnProjector ?? projectionGuideRect.applying(aspectFitTransform)
        self.aspectFitTransform = aspectFitTransform
        self.aspectFillTransform = aspectFillTransform
        self.normalizedViewport = normalizedViewport
        self.aspectBadgeLabel = aspectBadgeLabel
    }
}

// MARK: - AspectAlignedProjectionMath

/// Notability 风格的外接投屏比例对齐数学引擎。
///
/// 解决 iPad（约 4:3）连接 16:9 / 16:10 / 4:3 教室投影仪时的黑边浪费与板书裁切错位问题：
/// - 在 `.fitToProjectorAspect` 模式下，精确在 iPad 端框出与外接屏等比的 `projectionGuideRect`；
/// - 计算 iPad 局部缩放/滚动映射到外接屏的 `normalizedViewport`；
/// - 实现激光笔坐标在 iPad 视口与外接投影仪之间的无损双向映射。
public enum AspectAlignedProjectionMath: Sendable {

    /// 计算完整的投屏布局、对齐框、缩放变换矩阵与归一化视口。
    ///
    /// - Parameters:
    ///   - projectorSize: 外接投影仪/显示器分辨率或逻辑尺寸（如 1920x1080、2560x1600、1024x768）。
    ///   - ipadViewportSize: iPad 编辑器画布视口尺寸（扣除顶部工具栏后的可见画布尺寸）。
    ///   - mode: 对齐模式（`.fitToProjectorAspect` 或 `.fullPage`）。
    ///   - documentSize: 文档或课件内容逻辑总尺寸；若传 `.zero` 则默认等同 `ipadViewportSize`。
    ///   - userZoomScale: iPad 当前局部双指缩放倍率（默认 `1.0`）。
    ///   - userContentOffset: iPad 当前滚动偏移量（单位为缩放后或文档像素坐标，按当前可视左上角文档坐标传入，默认 `.zero`）。
    public static func calculateLayout(
        projectorSize: CGSize,
        ipadViewportSize: CGSize,
        mode: ProjectionAlignmentMode = .fitToProjectorAspect,
        documentSize: CGSize = .zero,
        userZoomScale: CGFloat = 1.0,
        userContentOffset: CGPoint = .zero
    ) -> ProjectionLayoutResult {
        let safeProjector = sanitizedSize(projectorSize, fallback: CGSize(width: 1920, height: 1080))
        let safeViewport = sanitizedSize(ipadViewportSize, fallback: CGSize(width: 1366, height: 972))
        let safeDocument = (documentSize.width > 0 && documentSize.height > 0) ? documentSize : safeViewport
        let safeZoom = max(userZoomScale, 0.05)

        let projectorAspect = safeProjector.width / safeProjector.height
        let ipadAspect = safeViewport.width / safeViewport.height

        let guideRect: CGRect
        switch mode {
        case .fitToProjectorAspect:
            guideRect = centeredAspectRect(aspectRatio: projectorAspect, inside: safeViewport)
        case .fullPage:
            // 全页模式投影的是 iPad 当前可视截取画面（完整 safeViewport），不因长网页或宽网页全文比例挤压判定区域
            guideRect = CGRect(origin: .zero, size: safeViewport)
        }

        let fitTransform = aspectFitTransform(from: guideRect, to: CGRect(origin: .zero, size: safeProjector))
        let fillTransform = aspectFillTransform(from: guideRect, to: CGRect(origin: .zero, size: safeProjector))

        let normalizedViewport = computeNormalizedViewport(
            mode: mode,
            guideRect: guideRect,
            ipadViewportSize: safeViewport,
            documentSize: safeDocument,
            userZoomScale: safeZoom,
            userContentOffset: userContentOffset
        )

        return ProjectionLayoutResult(
            mode: mode,
            projectorSize: safeProjector,
            ipadViewportSize: safeViewport,
            projectorAspectRatio: projectorAspect,
            ipadAspectRatio: ipadAspect,
            projectionGuideRect: guideRect,
            aspectFitTransform: fitTransform,
            aspectFillTransform: fillTransform,
            normalizedViewport: normalizedViewport,
            aspectBadgeLabel: formatAspectRatioBadge(width: safeProjector.width, height: safeProjector.height)
        )
    }

    /// 在容器尺寸 `containerSize` 内计算居中的最大等比矩形。
    public static func centeredAspectRect(aspectRatio: CGFloat, inside containerSize: CGSize) -> CGRect {
        let safeContainer = sanitizedSize(containerSize, fallback: CGSize(width: 1, height: 1))
        let targetAspect = max(aspectRatio, 0.01)
        let containerAspect = safeContainer.width / safeContainer.height

        let width: CGFloat
        let height: CGFloat
        if targetAspect >= containerAspect {
            // 目标更宽（例如 16:9 投屏放进 4:3 iPad）：贴满宽度，上下留白
            width = safeContainer.width
            height = width / targetAspect
        } else {
            // 目标更高（例如 4:3 放进宽屏视口）：贴满高度，左右留白
            height = safeContainer.height
            width = height * targetAspect
        }

        let originX = (safeContainer.width - width) * 0.5
        let originY = (safeContainer.height - height) * 0.5
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    /// 计算将 `sourceRect` 等比完整容纳于 `destinationRect` 内的 Aspect-Fit 仿射变换矩阵。
    public static func aspectFitTransform(from sourceRect: CGRect, to destinationRect: CGRect) -> CGAffineTransform {
        guard sourceRect.width > 0, sourceRect.height > 0, destinationRect.width > 0, destinationRect.height > 0 else {
            return .identity
        }
        let scaleX = destinationRect.width / sourceRect.width
        let scaleY = destinationRect.height / sourceRect.height
        let scale = min(scaleX, scaleY)

        let scaledWidth = sourceRect.width * scale
        let scaledHeight = sourceRect.height * scale
        let offsetX = destinationRect.minX + (destinationRect.width - scaledWidth) * 0.5 - sourceRect.minX * scale
        let offsetY = destinationRect.minY + (destinationRect.height - scaledHeight) * 0.5 - sourceRect.minY * scale

        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: offsetX, ty: offsetY)
    }

    /// 计算将 `sourceRect` 等比铺满 `destinationRect` 的 Aspect-Fill 仿射变换矩阵。
    public static func aspectFillTransform(from sourceRect: CGRect, to destinationRect: CGRect) -> CGAffineTransform {
        guard sourceRect.width > 0, sourceRect.height > 0, destinationRect.width > 0, destinationRect.height > 0 else {
            return .identity
        }
        let scaleX = destinationRect.width / sourceRect.width
        let scaleY = destinationRect.height / sourceRect.height
        let scale = max(scaleX, scaleY)

        let scaledWidth = sourceRect.width * scale
        let scaledHeight = sourceRect.height * scale
        let offsetX = destinationRect.minX + (destinationRect.width - scaledWidth) * 0.5 - sourceRect.minX * scale
        let offsetY = destinationRect.minY + (destinationRect.height - scaledHeight) * 0.5 - sourceRect.minY * scale

        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: offsetX, ty: offsetY)
    }

    /// 将 iPad 视口上的激光笔坐标精确转换为外接投影仪上的坐标与归一化位置。
    public static func mapLaserPointToProjector(
        ipadPoint: CGPoint,
        layout: ProjectionLayoutResult
    ) -> ProjectedLaserPoint {
        let transform: CGAffineTransform
        switch layout.mode {
        case .fitToProjectorAspect:
            // projectionGuideRect 与 projectorSize 等比，fit 与 fill 严格等价（无黑边无裁切）
            transform = layout.aspectFitTransform
        case .fullPage:
            transform = layout.aspectFitTransform
        }

        let projected = ipadPoint.applying(transform)
        let normX = layout.projectorSize.width > 0 ? projected.x / layout.projectorSize.width : 0
        let normY = layout.projectorSize.height > 0 ? projected.y / layout.projectorSize.height : 0
        let guide = layout.projectionGuideRect
        let pageNormX = guide.width > 0 ? (ipadPoint.x - guide.minX) / guide.width : normX
        let pageNormY = guide.height > 0 ? (ipadPoint.y - guide.minY) / guide.height : normY
        let visible = guide.insetBy(dx: -0.001, dy: -0.001).contains(ipadPoint)

        return ProjectedLaserPoint(
            projectorPoint: projected,
            normalizedPoint: CGPoint(x: normX, y: normY),
            pageNormalizedPoint: CGPoint(x: pageNormX, y: pageNormY),
            isVisibleOnProjector: visible
        )
    }

    /// 逆变换：将外接投影仪上的坐标映射回 iPad 视口坐标。
    public static func mapProjectorPointToIPad(
        projectorPoint: CGPoint,
        layout: ProjectionLayoutResult
    ) -> CGPoint {
        projectorPoint.applying(layout.aspectFitTransform.inverted())
    }

    /// 将常见投影仪分辨率格式化为简洁易读的比例角标（如 `"16:9"`, `"16:10"`, `"4:3"`, `"3:2"`）。
    public static func formatAspectRatioBadge(width: CGFloat, height: CGFloat) -> String {
        guard width > 0, height > 0 else { return "16:9" }
        let ratio = width / height
        let knownPresets: [(CGFloat, String)] = [
            (16.0 / 9.0, "16:9"),
            (16.0 / 10.0, "16:10"),
            (4.0 / 3.0, "4:3"),
            (3.0 / 2.0, "3:2"),
            (21.0 / 9.0, "21:9"),
            (1.0, "1:1")
        ]
        for (target, label) in knownPresets where abs(ratio - target) < 0.015 {
            return label
        }

        let iw = max(Int(round(width)), 1)
        let ih = max(Int(round(height)), 1)
        let divisor = gcd(iw, ih)
        let sw = iw / divisor
        let sh = ih / divisor
        if sw <= 32 && sh <= 32 {
            return "\(sw):\(sh)"
        }
        return String(format: "%.2f:1", Double(ratio))
    }

    // MARK: 内部辅助

    private static func computeNormalizedViewport(
        mode: ProjectionAlignmentMode,
        guideRect: CGRect,
        ipadViewportSize: CGSize,
        documentSize: CGSize,
        userZoomScale: CGFloat,
        userContentOffset: CGPoint
    ) -> CGRect {
        switch mode {
        case .fullPage:
            return CGRect(x: 0, y: 0, width: 1, height: 1)

        case .fitToProjectorAspect:
            // iPad 当前在文档坐标中的可见窗口左上角为 userContentOffset，
            // 投影框 guideRect 在 iPad 视口中的相对位置需按 userZoomScale 换算到文档坐标。
            let docVisibleOriginX = userContentOffset.x + guideRect.minX / userZoomScale
            let docVisibleOriginY = userContentOffset.y + guideRect.minY / userZoomScale
            let docVisibleWidth = guideRect.width / userZoomScale
            let docVisibleHeight = guideRect.height / userZoomScale

            let normX = docVisibleOriginX / documentSize.width
            let normY = docVisibleOriginY / documentSize.height
            let normW = docVisibleWidth / documentSize.width
            let normH = docVisibleHeight / documentSize.height

            let clampedX = min(max(normX, 0), 1)
            let clampedY = min(max(normY, 0), 1)
            let clampedW = min(max(normW, 0), 1 - clampedX)
            let clampedH = min(max(normH, 0), 1 - clampedY)

            // 保留高精度投影视口比例
            return CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
        }
    }

    private static func sanitizedSize(_ size: CGSize, fallback: CGSize) -> CGSize {
        if size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite {
            return size
        }
        return fallback
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var x = abs(a)
        var y = abs(b)
        while y != 0 {
            let t = x % y
            x = y
            y = t
        }
        return max(x, 1)
    }
}
