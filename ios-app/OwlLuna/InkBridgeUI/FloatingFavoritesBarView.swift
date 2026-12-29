import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - FloatingFavoritesBarView（48pt 左侧悬浮收藏笔条）

/// 严格 1:1 复刻 `design/design-tokens.json` 的 48pt 宽左侧悬浮收藏笔条：
/// - 半透明磨砂胶囊（24pt 圆角、顶部拖拽柄支持沿屏幕左侧纵向自由定位）
/// - 支持一键折叠为 `18×72pt` 贴边微柄
/// - 最多 12 个预设槽位，真实呈现钢笔 / 铅笔 / 荧光笔色点、粗细直径与虚线样式
/// - 选中态向右轻移 3pt + 1.04× 缩放 + 1.5pt Notability 蓝光环
/// - 长按单槽弹出上下文菜单管理（编辑样式、上移、下移、删除）
public struct FloatingFavoritesBarView: View {
    @Binding public var collection: FavoriteToolBarCollection
    public var isEditingPenActive: Bool
    public var onSelectSlot: (FavoriteToolSlot) -> Void
    public var onAddCurrentTool: () -> Void
    public var onEditSlot: ((FavoriteToolSlot) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowChromeMetrics) private var windowChromeMetrics
    @Namespace private var glassNamespace
    @State private var dragOffsetY: CGFloat = 0
    @State private var isDragging = false
    @State private var measuredCapsuleHeight: CGFloat = 0

    public init(
        collection: Binding<FavoriteToolBarCollection>,
        isEditingPenActive: Bool = true,
        onSelectSlot: @escaping (FavoriteToolSlot) -> Void = { _ in },
        onAddCurrentTool: @escaping () -> Void = {},
        onEditSlot: ((FavoriteToolSlot) -> Void)? = nil
    ) {
        self._collection = collection
        self.isEditingPenActive = isEditingPenActive
        self.onSelectSlot = onSelectSlot
        self.onAddCurrentTool = onAddCurrentTool
        self.onEditSlot = onEditSlot
    }

    private func estimatedCapsuleHeight(containerHeight: CGFloat, maxSlotsHeight: CGFloat) -> CGFloat {
        let hasRegular = collection.slots.contains { $0.brushKind != .highlighter }
        let hasHighlighter = collection.slots.contains { $0.brushKind == .highlighter }
        let showSeparator = hasRegular && hasHighlighter
        let slotsHeight = min(CGFloat(collection.slots.count) * 40 + (showSeparator ? 10 : 4), maxSlotsHeight)
        return slotsHeight + 88
    }

    public var body: some View {
        GeometryReader { proxy in
            let height = max(proxy.size.height, 200)
            let stageGlobalOrigin = proxy.frame(in: .global).origin
            let missingTopSafe = max(0, windowChromeMetrics.topSafeInset - max(0, stageGlobalOrigin.y))
            let trafficLightsOverlay: CGFloat = {
                guard windowChromeMetrics.hasLeadingTrafficLights else { return 0 }
                let localLightsMaxX = max(0, windowChromeMetrics.leadingTrafficLightsInset - max(0, stageGlobalOrigin.x))
                guard localLightsMaxX > 0 else { return 0 }
                return max(0, windowChromeMetrics.topClearanceBelowTrafficLights - max(0, stageGlobalOrigin.y))
            }()
            let topSafeMargin = max(12, max(proxy.safeAreaInsets.top, max(missingTopSafe, trafficLightsOverlay)) + 8)
            let bottomSafeMargin = max(12, proxy.safeAreaInsets.bottom + 8)
            let maxSlotsHeight = max(80, min(height * 0.62, height - topSafeMargin - bottomSafeMargin - 96))

            let activeCapsuleHeight: CGFloat = collection.isCollapsed
                ? 72
                : (measuredCapsuleHeight > 40 ? measuredCapsuleHeight : estimatedCapsuleHeight(containerHeight: height, maxSlotsHeight: maxSlotsHeight))
            let halfCapsuleHeight = activeCapsuleHeight * 0.5
            let minCenterY = min(halfCapsuleHeight + topSafeMargin, height * 0.5)
            let maxCenterY = max(height - halfCapsuleHeight - bottomSafeMargin, minCenterY)
            let baseCenterY = height * CGFloat(collection.verticalPositionRatio)
            let clampedY = min(max(baseCenterY + dragOffsetY, minCenterY), maxCenterY)

            IBLiquidGlassContainer {
                if collection.isCollapsed {
                    collapsedTab
                        .ibGlassMorph(id: "favorites-bar", in: glassNamespace)
                        .position(x: 9, y: clampedY)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                } else {
                    expandedCapsule(
                        containerHeight: height,
                        maxSlotsHeight: maxSlotsHeight,
                        minCenterY: minCenterY,
                        maxCenterY: maxCenterY
                    )
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured in
                            if measured > 40 { measuredCapsuleHeight = measured }
                        }
                        .ibGlassMorph(id: "favorites-bar", in: glassNamespace)
                        .position(x: 12 + IBLayout.favoritesBarWidth * 0.5, y: clampedY)
                        .transition(.scale(scale: 0.92, anchor: .leading).combined(with: .opacity))
                }
            }
            .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: collection.isCollapsed)
        }
        .allowsHitTesting(true)
    }

    // MARK: 展开态磨砂胶囊

    private func expandedCapsule(
        containerHeight: CGFloat,
        maxSlotsHeight: CGFloat,
        minCenterY: CGFloat,
        maxCenterY: CGFloat
    ) -> some View {
        let regularSlots = collection.slots.filter { $0.brushKind != .highlighter }
        let highlighterSlots = collection.slots.filter { $0.brushKind == .highlighter }
        let showSeparator = !regularSlots.isEmpty && !highlighterSlots.isEmpty

        return VStack(spacing: IBSpacing.sp1) {
            dragHandle(containerHeight: containerHeight, minCenterY: minCenterY, maxCenterY: maxCenterY)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: IBSpacing.sp1) {
                    ForEach(regularSlots) { slot in
                        slotButton(slot)
                    }

                    if showSeparator {
                        Rectangle()
                            .fill(IBColor.line)
                            .frame(width: 18, height: 1)
                            .padding(.vertical, 3)
                    }

                    ForEach(highlighterSlots) { slot in
                        slotButton(slot)
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 6)
            }
            .frame(maxHeight: min(CGFloat(collection.slots.count) * 40 + (showSeparator ? 10 : 4), maxSlotsHeight))

            // 添加当前笔到收藏条（满 12 槽后自动置灰禁用）
            Button(action: onAddCurrentTool) {
                InkBridgeIcon(
                    .plus,
                    size: 14,
                    color: collection.isFull ? IBColor.textDisabled : IBColor.textTertiary
                )
                .frame(width: 28, height: 28)
                .overlay(
                    Circle()
                        .strokeBorder(
                            collection.isFull ? IBColor.line : IBColor.lineStrong,
                            style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(collection.isFull)
            .padding(.top, 2)
            .ibPencilHover(shape: Circle(), prominent: true)
            .accessibilityLabel(collection.isFull ? "收藏笔条已满 12 槽" : "收藏当前笔到笔条")

            // 折叠为贴边微柄
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                collection.isCollapsed = true
            } label: {
                InkBridgeIcon(.chevronLeft, size: 14, color: IBColor.textTertiary)
                    .frame(width: 28, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: Capsule())
            .accessibilityLabel("折叠收藏笔条")
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
        .frame(width: IBLayout.favoritesBarWidth)
        .ibLiquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), style: .clear, tint: nil, interactive: true)
        .scaleEffect(isDragging ? 1.03 : 1.0)
        .animation(IBMotion.easeFast, value: isDragging)
    }

    // MARK: 顶部拖拽柄

    private func dragHandle(containerHeight: CGFloat, minCenterY: CGFloat, maxCenterY: CGFloat) -> some View {
        VStack(spacing: 2.5) {
            Capsule(style: .continuous)
                .fill(IBColor.textTertiary.opacity(0.7))
                .frame(width: 16, height: 1.5)
            Capsule(style: .continuous)
                .fill(IBColor.textTertiary.opacity(0.7))
                .frame(width: 16, height: 1.5)
        }
        .frame(width: 34, height: 18)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    isDragging = true
                    dragOffsetY = value.translation.height
                }
                .onEnded { value in
                    isDragging = false
                    let currentY = containerHeight * CGFloat(collection.verticalPositionRatio) + value.translation.height
                    let clampedFinalY = min(max(currentY, minCenterY), maxCenterY)
                    let updated = Double(clampedFinalY / max(containerHeight, 1))
                    withAnimation(IBMotion.springBase) {
                        collection.verticalPositionRatio = updated
                        dragOffsetY = 0
                    }
                }
        )
        .accessibilityLabel("拖动调整收藏笔条上下位置")
    }

    // MARK: 单个预设槽位

    private func slotButton(_ slot: FavoriteToolSlot) -> some View {
        let isActive = isEditingPenActive && collection.activeSlotID == slot.id
        let dotDiameter = mappedDotDiameter(for: slot.lineWidth, isHighlighter: slot.brushKind == .highlighter)
        let index = collection.slots.firstIndex(where: { $0.id == slot.id })

        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            collection.activeSlotID = slot.id
            onSelectSlot(slot)
        } label: {
            ZStack {
                if isActive {
                    Circle()
                        .fill(IBColor.surfaceRaised)
                        .ibShadow(.sm)
                }

                slotGlyph(for: slot, dotDiameter: dotDiameter)

                if isActive {
                    Circle()
                        .strokeBorder(IBColor.accent, lineWidth: 1.5)
                        .padding(-1)
                }
            }
            .frame(width: IBLayout.favoriteSlotSize, height: IBLayout.favoriteSlotSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: Circle(), prominent: true)
        .offset(x: isActive ? 3 : 0)
        .scaleEffect(isActive ? 1.04 : 1.0)
        .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: isActive)
        .contextMenu {
            if let onEditSlot {
                Button {
                    onEditSlot(slot)
                } label: {
                    Label("编辑此笔预设", systemImage: "slider.horizontal.3")
                }
            }

            if let index, index > 0 {
                Button {
                    collection.moveSlot(from: index, to: index - 1)
                } label: {
                    Label("上移一位", systemImage: "arrow.up")
                }
            }

            if let index, index < collection.slots.count - 1 {
                Button {
                    collection.moveSlot(from: index, to: index + 1)
                } label: {
                    Label("下移一位", systemImage: "arrow.down")
                }
            }

            Divider()

            Button(role: .destructive) {
                withAnimation(IBMotion.springBase) {
                    collection.removeSlot(id: slot.id)
                }
            } label: {
                Label("删除预设", systemImage: "trash")
            }
            .disabled(collection.slots.count <= 1)
        }
        .accessibilityLabel(slot.label.isEmpty ? "\(slot.brushKind.chineseLabel) \(String(format: "%.1f", slot.lineWidth)) 磅" : slot.label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    @ViewBuilder
    private func slotGlyph(for slot: FavoriteToolSlot, dotDiameter: CGFloat) -> some View {
        let baseColor = slot.color.swiftUIColor
        switch slot.brushKind {
        case .highlighter:
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(baseColor.opacity(max(slot.color.alpha, 0.55)))
                .frame(width: 16, height: min(max(dotDiameter * 0.72, 5), 11))
                .rotationEffect(.degrees(-30))
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .stroke(Color.black.opacity(0.08), lineWidth: 0.5)
                        .frame(width: 16, height: min(max(dotDiameter * 0.72, 5), 11))
                        .rotationEffect(.degrees(-30))
                )
        case .pencil:
            Circle()
                .fill(
                    RadialGradient(
                        colors: [baseColor.opacity(0.92), baseColor.opacity(0.55), baseColor.opacity(0.28)],
                        center: .init(x: 0.35, y: 0.35),
                        startRadius: 0,
                        endRadius: dotDiameter * 0.65
                    )
                )
                .frame(width: dotDiameter, height: dotDiameter)
                .overlay(
                    Circle()
                        .stroke(baseColor.opacity(0.45), style: StrokeStyle(lineWidth: 0.75, dash: [1.5, 1.5]))
                )
        default:
            ZStack {
                Circle()
                    .fill(baseColor)
                    .frame(width: dotDiameter, height: dotDiameter)
                    .overlay(
                        Circle()
                            .stroke(Color.black.opacity(0.14), lineWidth: 0.5)
                    )

                if slot.dashStyle != .solid {
                    Circle()
                        .stroke(
                            baseColor.opacity(0.7),
                            style: StrokeStyle(
                                lineWidth: 1,
                                dash: slot.dashStyle == .dashed ? [3, 2] : [1, 2]
                            )
                        )
                        .frame(width: min(dotDiameter + 6, 22), height: min(dotDiameter + 6, 22))
                }
            }
        }
    }

    // MARK: 折叠态贴边微柄（18 × 72pt）

    private var collapsedTab: some View {
        let tabShape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 12,
            topTrailingRadius: 12,
            style: .continuous
        )
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            collection.isCollapsed = false
        } label: {
            InkBridgeIcon(.chevronRight, size: 14, color: IBColor.textPrimary)
                .frame(width: 18, height: 72)
                .ibLiquidGlass(in: tabShape, style: .clear, tint: nil, interactive: true)
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: tabShape, prominent: true)
        .accessibilityLabel("展开左侧收藏笔条")
    }

    /// 将真实线宽（0.3 ~ 36pt）平滑映射到设计规范要求的 `3 ~ 14pt` 视觉圆点直径。
    private func mappedDotDiameter(for width: Double, isHighlighter: Bool) -> CGFloat {
        let maxW: Double = isHighlighter ? 36.0 : 14.0
        let normalized = min(max((width - 0.3) / (maxW - 0.3), 0), 1)
        let curved = pow(normalized, 0.58)
        return CGFloat(3.5 + curved * 10.5)
    }
}
