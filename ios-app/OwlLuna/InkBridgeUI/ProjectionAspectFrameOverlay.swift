import SwiftUI
import InkBridgeKit

// MARK: - 投影仪比例预设（供无外接屏时本地预览测试）

public struct IBProjectorAspectPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let size: CGSize

    public init(id: String, label: String, size: CGSize) {
        self.id = id
        self.label = label
        self.size = size
    }

    public static let allPresets: [IBProjectorAspectPreset] = [
        IBProjectorAspectPreset(id: "16:9", label: "16:9 投影仪", size: CGSize(width: 1920, height: 1080)),
        IBProjectorAspectPreset(id: "16:10", label: "16:10 教室屏", size: CGSize(width: 2560, height: 1600)),
        IBProjectorAspectPreset(id: "4:3", label: "4:3 传统幕布", size: CGSize(width: 1440, height: 1080))
    ]
}

extension View {
    /// 让网页、墨水、选区和激光使用同一个实际视口。连接变化时保留控制器及正在编辑的内容。
    func projectorViewport(_ size: CGSize?) -> some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let frame = size.map {
                AspectAlignedProjectionMath.centeredAspectRect(aspectRatio: $0.width / max(1, $0.height), inside: geometry.size)
            } ?? bounds
            self.frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
        }
    }
}

// MARK: - ProjectionAspectFrameOverlay（Notability 投屏比例对齐视口框）

/// 投屏比例对齐辅助视口框：
/// - 精确调用 `AspectAlignedProjectionMath.calculateLayout(...)` 读取外接屏宽高比
/// - 绘制 1pt 细腻虚线边界、4 枚 `10×10pt` 1.5pt 直角定位角标、角落等宽比例标签（如 `16:9 投屏对齐 · 1920 × 1080`）
/// - 可选框外柔和暗化遮罩，完全不拦截 Apple Pencil 书写与手指触控（`allowsHitTesting(false)`）
public struct ProjectionAspectFrameOverlay: View {
    public var projectorSize: CGSize
    public var mode: ProjectionAlignmentMode
    public var documentSize: CGSize
    public var userZoomScale: CGFloat
    public var userContentOffset: CGPoint
    public var showGuideFrame: Bool
    public var dimOutside: Bool
    public var isExternalDisplayConnected: Bool
    public var isSystemScreenCaptured: Bool

    public init(
        projectorSize: CGSize,
        mode: ProjectionAlignmentMode = .fitToProjectorAspect,
        documentSize: CGSize = .zero,
        userZoomScale: CGFloat = 1.0,
        userContentOffset: CGPoint = .zero,
        showGuideFrame: Bool = true,
        dimOutside: Bool = true,
        isExternalDisplayConnected: Bool = true,
        isSystemScreenCaptured: Bool = false
    ) {
        self.projectorSize = projectorSize
        self.mode = mode
        self.documentSize = documentSize
        self.userZoomScale = userZoomScale
        self.userContentOffset = userContentOffset
        self.showGuideFrame = showGuideFrame
        self.dimOutside = dimOutside
        self.isExternalDisplayConnected = isExternalDisplayConnected
        self.isSystemScreenCaptured = isSystemScreenCaptured
    }

    public var body: some View {
        if showGuideFrame {
            GeometryReader { proxy in
                let viewportSize = proxy.size
                let layout = AspectAlignedProjectionMath.calculateLayout(
                    projectorSize: projectorSize,
                    ipadViewportSize: viewportSize,
                    mode: mode,
                    documentSize: documentSize,
                    userZoomScale: userZoomScale,
                    userContentOffset: userContentOffset
                )
                let frame = layout.projectionGuideRect

                ZStack(alignment: .topLeading) {
                    // 框外柔和遮罩（使用 even-odd 挖空中心，保证投屏区域零色偏）
                    if dimOutside {
                        ProjectionCutoutShape(cutout: frame)
                            .fill(IBColor.projectionOutside, style: FillStyle(eoFill: true))
                    }

                    // 1pt 虚线对齐框 + 4 个 10×10pt 1.5pt 角落括号
                    ZStack {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .strokeBorder(
                                IBColor.projectionLine,
                                style: StrokeStyle(lineWidth: 1, dash: [6, 4])
                            )

                        ProjectionCornerBracketsShape(cornerLength: 10)
                            .stroke(IBColor.projection, style: StrokeStyle(lineWidth: 1.5, lineCap: .square, lineJoin: .miter))
                    }
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)

                    // 角落比例角标（例如 `16:9 投屏对齐 · 1920 × 1080`）
                    aspectTag(layout: layout)
                        .position(
                            x: max(frame.maxX - 96, frame.minX + 96),
                            y: frame.minY >= 24 ? frame.minY - 9 : frame.minY + 13
                        )
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func aspectTag(layout: ProjectionLayoutResult) -> some View {
        let isLiveSharing = isExternalDisplayConnected
        let modeSuffix: String
        if mode == .fullPage {
            modeSuffix = "全页模式"
        } else if !isExternalDisplayConnected && isSystemScreenCaptured {
            modeSuffix = "比例预览"
        } else {
            modeSuffix = "投屏对齐"
        }
        let widthInt = Int(round(layout.projectorSize.width))
        let heightInt = Int(round(layout.projectorSize.height))
        let text = "\(layout.aspectBadgeLabel) \(modeSuffix) · \(widthInt) × \(heightInt)"

        return HStack(spacing: 5) {
            Circle()
                .fill(isLiveSharing ? IBColor.success : IBColor.warning)
                .frame(width: 5, height: 5)
            Text(text)
                .font(IBFont.mono(10, weight: .semibold))
                .tracking(0.3)
                .foregroundStyle(IBColor.projection)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 4,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 4,
                style: .continuous
            )
            .fill(IBColor.accentSoft)
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 4,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 4,
                style: .continuous
            )
            .stroke(IBColor.projectionLine.opacity(0.45), lineWidth: 0.75)
        )
    }
}

// MARK: - ProjectionControlBubbleView（投屏快捷控制气泡）

/// 顶栏投屏按钮展开的快捷控制气泡：
/// - 显示当前外接屏幕连接状态与分辨率（未外接时支持选择模拟预览比例）
/// - 切换「贴合投影比例 / 全页」
/// - 开关「显示投屏对齐框」与「框外微暗遮罩」
/// - 一键「停止投屏 / 开启投屏预览」
public struct ProjectionControlBubbleView: View {
    public var isExternalDisplayConnected: Bool
    public var isSystemScreenCaptured: Bool
    public var externalDisplayName: String
    public var activeProjectorSize: CGSize
    @Binding public var isProjectionActive: Bool
    @Binding public var mode: ProjectionAlignmentMode
    @Binding public var showGuideFrame: Bool
    @Binding public var dimOutside: Bool
    @Binding public var previewPreset: IBProjectorAspectPreset

    public var onStopProjection: () -> Void
    public var onStartPreview: () -> Void

    public init(
        isExternalDisplayConnected: Bool,
        isSystemScreenCaptured: Bool = false,
        externalDisplayName: String = "外接投影仪",
        activeProjectorSize: CGSize = CGSize(width: 1920, height: 1080),
        isProjectionActive: Binding<Bool>,
        mode: Binding<ProjectionAlignmentMode>,
        showGuideFrame: Binding<Bool>,
        dimOutside: Binding<Bool>,
        previewPreset: Binding<IBProjectorAspectPreset>,
        onStopProjection: @escaping () -> Void = {},
        onStartPreview: @escaping () -> Void = {}
    ) {
        self.isExternalDisplayConnected = isExternalDisplayConnected
        self.isSystemScreenCaptured = isSystemScreenCaptured
        self.externalDisplayName = externalDisplayName
        self.activeProjectorSize = activeProjectorSize
        self._isProjectionActive = isProjectionActive
        self._mode = mode
        self._showGuideFrame = showGuideFrame
        self._dimOutside = dimOutside
        self._previewPreset = previewPreset
        self.onStopProjection = onStopProjection
        self.onStartPreview = onStartPreview
    }

    public var body: some View {
        let isLiveSharing = isExternalDisplayConnected
        let effectiveSize = isLiveSharing ? activeProjectorSize : previewPreset.size
        let badge = AspectAlignedProjectionMath.formatAspectRatioBadge(width: effectiveSize.width, height: effectiveSize.height)
        let statusTitle: String = {
            if isLiveSharing { return externalDisplayName }
            return isProjectionActive ? "投屏对齐预览中" : externalDisplayName
        }()

        VStack(alignment: .leading, spacing: 12) {
            // 连接状态头
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(isLiveSharing ? IBColor.successSoft : IBColor.accentSoft)
                        .frame(width: 34, height: 34)
                    InkBridgeIcon(
                        .projector,
                        size: 18,
                        color: isLiveSharing ? IBColor.success : IBColor.accent
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                    Text(!isExternalDisplayConnected && isSystemScreenCaptured
                         ? "无独立外屏，仅可预览比例"
                         : "\(badge) · \(Int(round(effectiveSize.width))) × \(Int(round(effectiveSize.height)))")
                        .font(IBFont.mono(11))
                        .foregroundStyle(IBColor.textTertiary)
                }

                Spacer()

                Circle()
                    .fill(isLiveSharing ? IBColor.success : (isProjectionActive ? IBColor.warning : IBColor.textDisabled))
                    .frame(width: 8, height: 8)
            }

            Divider().overlay(IBColor.line)

            // 对齐模式分段切换（贴合投影比例 / 全页）
            VStack(alignment: .leading, spacing: 6) {
                Text("画面对齐方式")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)

                HStack(spacing: 2) {
                    modeSegmentButton(title: "贴合投影比例", target: .fitToProjectorAspect)
                    modeSegmentButton(title: "全页", target: .fullPage)
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .stroke(IBColor.lineHairline, lineWidth: 1)
                )
            }

            // 未连接真实外接屏时允许选择教室常见比例预览
            if !isExternalDisplayConnected {
                VStack(alignment: .leading, spacing: 6) {
                    Text("预览参考比例")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)

                    HStack(spacing: 6) {
                        ForEach(IBProjectorAspectPreset.allPresets) { preset in
                            let isSelected = previewPreset.id == preset.id
                            Button {
                                previewPreset = preset
                            } label: {
                                Text(preset.id)
                                    .font(IBFont.mono(11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 28)
                                    .background(
                                        RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                            .fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                            .stroke(isSelected ? IBColor.accentRing : IBColor.lineHairline, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
                        }
                    }
                }
            }

            Divider().overlay(IBColor.line)

            // 辅助框选项
            VStack(spacing: 10) {
                HStack {
                    Text("显示投屏对齐框")
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textPrimary)
                    Spacer()
                    Toggle("显示投屏对齐框", isOn: $showGuideFrame)
                        .labelsHidden()
                        .tint(IBColor.accent)
                        .scaleEffect(0.84)
                }

                if showGuideFrame {
                    HStack {
                        Text("微暗化框外区域")
                            .font(IBFont.footnote)
                            .foregroundStyle(IBColor.textPrimary)
                        Spacer()
                        Toggle("微暗化框外区域", isOn: $dimOutside)
                            .labelsHidden()
                            .tint(IBColor.accent)
                            .scaleEffect(0.84)
                    }
                }
            }

            Divider().overlay(IBColor.line)

            // 启停按钮（严格以实时激活态 isProjectionActive 判定，确保停止后可随时重新开启）
            if isProjectionActive {
                Button {
                    isProjectionActive = false
                    onStopProjection()
                } label: {
                    Text(isExternalDisplayConnected ? "停止投屏演示" : "关闭对齐框预览")
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.danger)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.dangerSoft)
                        )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)
            } else {
                Button {
                    isProjectionActive = true
                    showGuideFrame = true
                    onStartPreview()
                } label: {
                    Text(isExternalDisplayConnected ? "开始投屏演示" : "开启投屏对齐框预览")
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.accent)
                        )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)
            }
        }
        .padding(14)
        .frame(width: 292)
        .ibLiquidGlass(
            in: RoundedRectangle(cornerRadius: 22, style: .continuous),
            style: .regular,
            tint: nil,
            interactive: false
        )
    }

    private func modeSegmentButton(title: String, target: ProjectionAlignmentMode) -> some View {
        let isSelected = mode == target
        return Button {
            mode = target
        } label: {
            Text(title)
                .font(IBFont.caption)
                .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(isSelected ? IBColor.surfaceRaised : .clear)
                        .ibShadow(isSelected ? .sm : .xs)
                )
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
    }
}

// MARK: - 投屏几何路径

private struct ProjectionCutoutShape: Shape {
    let cutout: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        path.addRect(cutout)
        return path
    }
}

private struct ProjectionCornerBracketsShape: Shape {
    let cornerLength: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let l = min(cornerLength, rect.width * 0.25, rect.height * 0.25)

        // 左上
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))

        // 右上
        path.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))

        // 左下
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - l))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + l, y: rect.maxY))

        // 右下
        path.move(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - l))

        return path
    }
}
