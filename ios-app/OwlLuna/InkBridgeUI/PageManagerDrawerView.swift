import SwiftUI
import InkBridgeKit

// MARK: - 页面 / 章节图层抽屉数据源模型

public struct IBPageSummaryItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let pageIndex: Int
    public let title: String
    public let isPDF: Bool
    public let isBoard: Bool
    public let hasInk: Bool

    public init(id: UUID, pageIndex: Int, title: String, isPDF: Bool = false, isBoard: Bool = false, hasInk: Bool = false) {
        self.id = id
        self.pageIndex = pageIndex
        self.title = title
        self.isPDF = isPDF
        self.isBoard = isBoard
        self.hasInk = hasInk
    }
}

public struct IBHTMLSceneSummaryItem: Identifiable, Hashable, Sendable {
    public var id: String { sceneKey }
    public let sceneKey: String
    public let displayTitle: String
    public let hasInk: Bool
    public let tapeCount: Int
    public let textCount: Int
    public let aiCardCount: Int
    public let updatedAt: Date

    public init(
        sceneKey: String,
        displayTitle: String,
        hasInk: Bool,
        tapeCount: Int,
        textCount: Int,
        aiCardCount: Int,
        updatedAt: Date
    ) {
        self.sceneKey = sceneKey
        self.displayTitle = displayTitle
        self.hasInk = hasInk
        self.tapeCount = tapeCount
        self.textCount = textCount
        self.aiCardCount = aiCardCount
        self.updatedAt = updatedAt
    }
}

public enum IBPageDrawerContentMode {
    case paperPages(
        pages: [IBPageSummaryItem],
        currentIndex: Int,
        onSelectPage: (Int) -> Void,
        onAddBlankPage: () -> Void,
        onAddWhiteboard: () -> Void,
        onDuplicatePage: (Int) -> Void,
        onDeletePage: (Int) -> Void
    )
    case htmlScenes(
        currentSceneKey: String,
        currentSceneTitle: String,
        scenes: [IBHTMLSceneSummaryItem],
        isGlobalBlackboardActive: Bool,
        isManualLayerLocked: Bool = false,
        onSelectScene: (String) -> Void,
        onToggleGlobalBlackboard: () -> Void,
        onUnlockManualLayer: () -> Void = {},
        onAddDraftLayer: () -> Void,
        onClearCurrentLayer: () -> Void
    )
}

// MARK: - PageManagerDrawerView（右侧页面 / 章节图层管理抽屉）

/// 右侧页面与章节图层管理抽屉（304pt 宽）：
/// - HTML 课件模式：切换「全局悬浮黑板层」、查看并切换各章节 `sceneKey` 独立图层、一键揭晓/盖上全部胶带、新增空白草稿层
/// - 纸张 / PDF 模式：多页 3:4 缩略图网格、快速跳转、一键揭晓/盖上全部胶带、新增空白草稿页/自由白板、复制与删除页
public struct PageManagerDrawerView: View {
    public var mode: IBPageDrawerContentMode
    public var onRevealAllTapes: () -> Void
    public var onCoverAllTapes: () -> Void
    public var onClose: () -> Void

    public init(
        mode: IBPageDrawerContentMode,
        onRevealAllTapes: @escaping () -> Void = {},
        onCoverAllTapes: @escaping () -> Void = {},
        onClose: @escaping () -> Void = {}
    ) {
        self.mode = mode
        self.onRevealAllTapes = onRevealAllTapes
        self.onCoverAllTapes = onCoverAllTapes
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            drawerHeader
            Rectangle().fill(IBColor.line).frame(height: 1)

            // 复习胶带一键控制条
            tapeQuickBar
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Rectangle().fill(IBColor.line).frame(height: 1)

            ScrollView {
                switch mode {
                case let .htmlScenes(
                    currentSceneKey,
                    currentSceneTitle,
                    scenes,
                    isGlobalBlackboardActive,
                    isManualLayerLocked,
                    onSelectScene,
                    onToggleGlobalBlackboard,
                    onUnlockManualLayer,
                    onAddDraftLayer,
                    onClearCurrentLayer
                ):
                    htmlScenesBody(
                        currentSceneKey: currentSceneKey,
                        currentSceneTitle: currentSceneTitle,
                        scenes: scenes,
                        isGlobalBlackboardActive: isGlobalBlackboardActive,
                        isManualLayerLocked: isManualLayerLocked,
                        onSelectScene: onSelectScene,
                        onToggleGlobalBlackboard: onToggleGlobalBlackboard,
                        onUnlockManualLayer: onUnlockManualLayer,
                        onAddDraftLayer: onAddDraftLayer,
                        onClearCurrentLayer: onClearCurrentLayer
                    )

                case let .paperPages(
                    pages,
                    currentIndex,
                    onSelectPage,
                    onAddBlankPage,
                    onAddWhiteboard,
                    onDuplicatePage,
                    onDeletePage
                ):
                    paperPagesBody(
                        pages: pages,
                        currentIndex: currentIndex,
                        onSelectPage: onSelectPage,
                        onAddBlankPage: onAddBlankPage,
                        onAddWhiteboard: onAddWhiteboard,
                        onDuplicatePage: onDuplicatePage,
                        onDeletePage: onDeletePage
                    )
                }
            }
        }
        .frame(width: 304)
        .background(IBColor.surface)
        .overlay(alignment: .leading) {
            Rectangle().fill(IBColor.line).frame(width: 1)
        }
        .ibShadow(.lg)
    }

    private var drawerHeader: some View {
        HStack(spacing: 8) {
            InkBridgeIcon(.pages, size: 18, color: IBColor.accent)
            Text(drawerTitle)
                .font(IBFont.subheadSemibold)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Button(action: onClose) {
                InkBridgeIcon(.close, size: 16, color: IBColor.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
            .accessibilityLabel("关闭页面与图层抽屉")
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }

    private var drawerTitle: String {
        switch mode {
        case .htmlScenes: return "章节图层与草稿"
        case .paperPages(let pages, _, _, _, _, _, _): return "页面管理（\(pages.count) 页）"
        }
    }

    private var tapeQuickBar: some View {
        HStack(spacing: 8) {
            Button(action: onRevealAllTapes) {
                HStack(spacing: 5) {
                    InkBridgeIcon(.tape, size: 14, color: IBColor.textSecondary)
                    Text("揭晓全部胶带")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .stroke(IBColor.line, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))

            Button(action: onCoverAllTapes) {
                Text("盖上全部")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.accent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.accentSoft)
                    )
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        }
    }

    // MARK: HTML 课件章节图层视图

    private func htmlScenesBody(
        currentSceneKey: String,
        currentSceneTitle: String,
        scenes: [IBHTMLSceneSummaryItem],
        isGlobalBlackboardActive: Bool,
        isManualLayerLocked: Bool,
        onSelectScene: @escaping (String) -> Void,
        onToggleGlobalBlackboard: @escaping () -> Void,
        onUnlockManualLayer: @escaping () -> Void,
        onAddDraftLayer: @escaping () -> Void,
        onClearCurrentLayer: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // 全局悬浮黑板层开关卡片
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("全局悬浮黑板层")
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(isGlobalBlackboardActive ? IBColor.accent : IBColor.textPrimary)
                            if isGlobalBlackboardActive {
                                Text("书写中")
                                    .font(IBFont.caption2)
                                    .foregroundStyle(IBColor.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(IBColor.accentSoft))
                            }
                        }
                        Text("脱离网页滚动与章节切换，适合跨页演算推导")
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    Spacer()
                    Toggle(
                        "全局黑板",
                        isOn: Binding(
                            get: { isGlobalBlackboardActive },
                            set: { _ in onToggleGlobalBlackboard() }
                        )
                    )
                    .labelsHidden()
                    .tint(IBColor.accent)
                    .scaleEffect(0.84)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .fill(isGlobalBlackboardActive ? IBColor.accentSoft.opacity(0.65) : IBColor.surfaceSunken)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(isGlobalBlackboardActive ? IBColor.accentRing : IBColor.lineHairline, lineWidth: 1)
            )

            // P2-10 手动草稿层锁定状态与一键恢复跟随网页章节
            if isManualLayerLocked && !isGlobalBlackboardActive {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(IBColor.accent)
                            .frame(width: 6, height: 6)
                        Text("已锁定手动草稿层")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.accent)
                    }
                    Text("同章滚动保持当前草稿层与撤销记录，不自动跳回正文层。")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button(action: onUnlockManualLayer) {
                        Text("恢复跟随网页章节")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.onAccent)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.accent))
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                        .fill(IBColor.accentSoft.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                        .stroke(IBColor.accentRing, lineWidth: 1)
                )
            }

            // 章节 sceneKey 独立图层列表
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("课件章节独立图层")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                    Spacer()
                    Button(action: onAddDraftLayer) {
                        HStack(spacing: 4) {
                            InkBridgeIcon(.plus, size: 13, color: IBColor.accent)
                            Text("新增草稿页")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.accent)
                        }
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: Capsule())
                }

                let displayedScenes: [IBHTMLSceneSummaryItem] = {
                    var list = scenes
                    if !list.contains(where: { $0.sceneKey == currentSceneKey }) {
                        list.insert(
                            IBHTMLSceneSummaryItem(
                                sceneKey: currentSceneKey,
                                displayTitle: currentSceneTitle,
                                hasInk: false,
                                tapeCount: 0,
                                textCount: 0,
                                aiCardCount: 0,
                                updatedAt: Date()
                            ),
                            at: 0
                        )
                    }
                    return list
                }()

                ForEach(displayedScenes) { scene in
                    let isActive = !isGlobalBlackboardActive && scene.sceneKey == currentSceneKey
                    Button {
                        onSelectScene(scene.sceneKey)
                    } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(isActive ? IBColor.accent : IBColor.lineStrong)
                                .frame(width: 3, height: 32)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(scene.displayTitle)
                                    .font(IBFont.footnoteSemibold)
                                    .foregroundStyle(isActive ? IBColor.accent : IBColor.textPrimary)
                                    .lineLimit(1)

                                HStack(spacing: 8) {
                                    Text(scene.sceneKey)
                                        .font(IBFont.mono(10))
                                        .foregroundStyle(IBColor.textTertiary)
                                        .lineLimit(1)
                                    if scene.hasInk || scene.tapeCount > 0 || scene.aiCardCount > 0 {
                                        Text(layerBadgeSummary(scene))
                                            .font(IBFont.caption2)
                                            .foregroundStyle(IBColor.textSecondary)
                                    }
                                }
                            }
                            Spacer()
                            if isActive {
                                InkBridgeIcon(.check, size: 15, color: IBColor.accent)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(isActive ? IBColor.accentSoft : IBColor.surfaceSunken)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(isActive ? IBColor.accentRing : IBColor.lineHairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
                }
            }

            // 清空当前层按钮
            Button(role: .destructive, action: onClearCurrentLayer) {
                HStack(spacing: 6) {
                    InkBridgeIcon(.trash, size: 14, color: IBColor.danger)
                    Text(isGlobalBlackboardActive ? "清空悬浮黑板笔迹" : "清空当前章节图层")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.danger)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.dangerSoft)
                )
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
            .padding(.top, 4)
        }
        .padding(14)
    }

    // MARK: 纸张 / PDF 多页缩略图网格

    private func paperPagesBody(
        pages: [IBPageSummaryItem],
        currentIndex: Int,
        onSelectPage: @escaping (Int) -> Void,
        onAddBlankPage: @escaping () -> Void,
        onAddWhiteboard: @escaping () -> Void,
        onDuplicatePage: @escaping (Int) -> Void,
        onDeletePage: @escaping (Int) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button(action: onAddBlankPage) {
                    HStack(spacing: 5) {
                        InkBridgeIcon(.plus, size: 14, color: IBColor.onAccent)
                        Text("新增草稿页")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.onAccent)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.accent)
                    )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)

                Button(action: onAddWhiteboard) {
                    Text("新增白板")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(IBColor.line, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
            }

            let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(pages) { page in
                    let isCurrent = page.pageIndex == currentIndex
                    Button {
                        onSelectPage(page.pageIndex)
                    } label: {
                        VStack(spacing: 6) {
                            ZStack(alignment: .bottomLeading) {
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .fill(IBColor.paper)
                                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                                    .overlay {
                                        PageMiniWireframe(isPDF: page.isPDF, isBoard: page.isBoard, hasInk: page.hasInk)
                                            .padding(8)
                                    }
                                    .overlay(
                                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                            .stroke(isCurrent ? IBColor.accent : IBColor.line, lineWidth: isCurrent ? 2 : 1)
                                    )
                                    .ibShadow(.sm)

                                if page.isPDF || page.isBoard {
                                    Text(page.isPDF ? "PDF" : "白板")
                                        .font(IBFont.mono(9, weight: .bold))
                                        .foregroundStyle(page.isPDF ? IBColor.typePDF : IBColor.accent)
                                        .padding(.horizontal, 5)
                                        .frame(height: 16)
                                        .background(RoundedRectangle(cornerRadius: 4).fill(IBColor.surface))
                                        .padding(6)
                                }
                            }

                            Text("第 \(page.pageIndex + 1) 页")
                                .font(.system(size: 12, weight: isCurrent ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(isCurrent ? IBColor.accent : IBColor.textSecondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)
                    .contextMenu {
                        Button {
                            onDuplicatePage(page.pageIndex)
                        } label: {
                            Label("复制此页", systemImage: "plus.square.on.square")
                        }
                        if pages.count > 1 {
                            Button(role: .destructive) {
                                onDeletePage(page.pageIndex)
                            } label: {
                                Label("删除此页", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
    }

    private func layerBadgeSummary(_ scene: IBHTMLSceneSummaryItem) -> String {
        var parts: [String] = []
        if scene.hasInk { parts.append("笔迹") }
        if scene.tapeCount > 0 { parts.append("\(scene.tapeCount) 胶带") }
        if scene.aiCardCount > 0 { parts.append("\(scene.aiCardCount) AI卡") }
        return parts.joined(separator: " · ")
    }
}

private struct PageMiniWireframe: View {
    let isPDF: Bool
    let isBoard: Bool
    let hasInk: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if isBoard {
                Spacer()
                HStack {
                    Spacer()
                    InkBridgeIcon(.gridView, size: 18, color: IBColor.lineStrong)
                    Spacer()
                }
                Spacer()
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isPDF ? IBColor.typePDF.opacity(0.28) : IBColor.paperRule)
                    .frame(width: 44, height: 4)
                ForEach(0..<6, id: \.self) { idx in
                    Rectangle()
                        .fill(IBColor.paperRule)
                        .frame(height: 1.2)
                        .padding(.top, idx == 0 ? 4 : 3)
                }
                if hasInk {
                    Path { p in
                        p.move(to: CGPoint(x: 4, y: 12))
                        p.addCurve(to: CGPoint(x: 44, y: 8), control1: CGPoint(x: 16, y: 2), control2: CGPoint(x: 28, y: 18))
                        p.addCurve(to: CGPoint(x: 68, y: 14), control1: CGPoint(x: 52, y: 4), control2: CGPoint(x: 60, y: 16))
                    }
                    .stroke(IBColor.accent.opacity(0.72), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .frame(height: 22)
                }
                Spacer(minLength: 0)
            }
        }
    }
}
