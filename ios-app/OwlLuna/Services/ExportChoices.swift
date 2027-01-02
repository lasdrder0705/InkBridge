import SwiftUI

// MARK: - 导出选项面板（100% 纯中文 · Apple 液态玻璃高级风格）

/// 导出前参数配置面板：页面范围拖拽选择、纸张底纹、画质压缩、手写文字可搜索及文本格式。
struct ExportChoices: View {
    @Bindable var job: ExportJob
    let cancel: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if job.choosesPages, let package = job.package {
                        optionGroup(title: "选择页面范围") {
                            ProofStrip(pages: job.pages, package: package, range: $job.range, current: job.currentPage)
                        }
                    }

                    if job.format == .text {
                        optionGroup(title: "文本格式") {
                            PlatePair(
                                title: "文本格式",
                                selection: $job.options.markdown,
                                first: (false, "纯文本"),
                                second: (true, "Markdown"),
                                identifier: "export.markdown"
                            )
                            optionNote("Markdown 格式会为笔记与每一页自动生成层级标题。")
                        }
                    } else {
                        optionGroup(title: "纸张底纹") {
                            PlatePair(
                                title: "纸张底纹",
                                selection: $job.options.paper,
                                first: (true, "保留纸张底纹"),
                                second: (false, "隐藏底纹"),
                                identifier: "export.paper"
                            )
                            optionNote(
                                job.options.paper
                                    ? "保留当前纸张底色与横线、方格等底纹样式。"
                                    : "仅保留纯净底面与笔迹，导入的 PDF 原页与插图保持不变。"
                            )
                        }
                    }

                    if job.format == .svg {
                        optionNote("每条手写笔迹将导出为独立可编辑的矢量路径，其余内容保留为高清图像。")
                            .padding(.horizontal, 4)
                    }

                    if job.format == .pdf {
                        optionGroup(title: "画质与体积") {
                            PlatePair(
                                title: "画质与体积",
                                selection: $job.options.quality,
                                first: (.smaller, "轻量化压缩"),
                                second: (.sharper, "超清笔迹"),
                                identifier: "export.quality"
                            )
                            optionNote(
                                job.options.quality == .smaller
                                    ? "优化铅笔纹理、荧光笔与图片体积，兼顾清晰阅读与快速分享。"
                                    : "以最高解析度保留铅笔笔触、荧光层与高分辨率插图细节。"
                            )
                        }

                        optionGroup(title: "手写检索") {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("手写文字可搜索")
                                        .font(IBFont.subheadMedium)
                                        .foregroundStyle(IBColor.textPrimary)
                                    Text("在 PDF 底层嵌入可检索的手写识别文本，方便在任意阅读器内搜索与选中复制。")
                                        .font(IBFont.caption)
                                        .foregroundStyle(IBColor.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 10)
                                Toggle("手写文字可搜索", isOn: $job.options.searchable)
                                    .labelsHidden()
                                    .tint(IBColor.accent)
                                    .accessibilityIdentifier("export.searchable")
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .ibLiquidGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), style: .regular, tint: nil, interactive: false)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: 580)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)

            Rectangle()
                .fill(IBColor.line)
                .frame(height: 0.75)

            HStack(spacing: 12) {
                Button("取消", role: .cancel) {
                    cancel()
                }
                .font(IBFont.subheadMedium)
                .foregroundStyle(IBColor.textSecondary)
                .padding(.horizontal, 18)
                .frame(height: 42)
                .ibLiquidGlass(in: Capsule(), style: .regular, tint: nil, interactive: true)
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    job.start()
                } label: {
                    HStack(spacing: 6) {
                        InkBridgeIcon(.share, size: 15, color: IBColor.onAccent, strokeWidth: 2.0)
                        Text(startTitle)
                            .font(IBFont.subheadSemibold)
                    }
                    .foregroundStyle(IBColor.onAccent)
                    .padding(.horizontal, 22)
                    .frame(height: 42)
                    .background(Capsule().fill(IBColor.accent))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("export.start")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            .background(IBColor.surface.opacity(0.85))
        }
    }

    private func optionGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)
            content()
        }
    }

    private func optionNote(_ text: String) -> some View {
        Text(text)
            .font(IBFont.caption)
            .foregroundStyle(IBColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    private var startTitle: String {
        guard job.choosesPages else { return "立即导出" }
        let count = job.range.count
        return count == 1 ? "立即导出第 \(job.range.lowerBound + 1) 页" : "立即导出（共 \(count) 页）"
    }
}

// MARK: - 双态液态玻璃分段选择胶囊

struct PlatePair<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let first: (Value, LocalizedStringKey)
    let second: (Value, LocalizedStringKey)
    var identifier: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 6))
            : AnyLayout(HStackLayout(spacing: 6))
        let containerShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        layout {
            plate(first, tag: "first")
            plate(second, tag: "second")
        }
        .padding(4)
        .ibLiquidGlass(in: containerShape, style: .regular, tint: nil, interactive: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }

    private func plate(_ choice: (Value, LocalizedStringKey), tag: String) -> some View {
        let chosen = selection == choice.0
        let itemShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(IBMotion.easeFast) {
                selection = choice.0
            }
        } label: {
            Text(choice.1)
                .font(.system(size: 14, weight: chosen ? .semibold : .medium))
                .foregroundStyle(chosen ? IBColor.onAccent : IBColor.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 38)
                .padding(.horizontal, 10)
                .background(
                    itemShape.fill(chosen ? IBColor.accent : .clear)
                )
                .contentShape(itemShape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(identifier.map { "\($0).\(tag)" } ?? "", isEnabled: identifier != nil)
    }
}

// MARK: - 页面缩略图范围拖拽选择条

struct ProofStrip: View {
    let pages: [NotebookPage]
    let package: NotebookPackage
    @Binding var range: ClosedRange<Int>
    let current: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cell = CGSize(width: 44, height: 60)
    private let gap: CGFloat = 6
    private let inset: CGFloat = 14

    var body: some View {
        let trayShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: gap) {
                        ForEach(pages.indices, id: \.self) { index in
                            ProofThumb(page: pages[index], package: package, number: index + 1, chosen: range.contains(index))
                                .frame(width: cell.width, height: cell.height + 16)
                                .contentShape(Rectangle())
                                .onTapGesture { reach(index) }
                                .id(index)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(inset)
                    .overlay(alignment: .topLeading) { bracket }
                    .coordinateSpace(.named(Self.space))
                }
                .onAppear { proxy.scrollTo(range.lowerBound, anchor: .center) }
            }
            .ibLiquidGlass(in: trayShape, style: .regular, tint: nil, interactive: false)

            HStack(spacing: 8) {
                Text(summary)
                    .font(IBFont.footnoteSemibold)
                    .foregroundStyle(IBColor.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("export.pages")

                if let current, range != current...current {
                    Button("仅当前页") {
                        UISelectionFeedbackGenerator().selectionChanged()
                        set(current...current)
                    }
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.accent)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(Capsule().fill(IBColor.accentSoft))
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("export.thisPage")
                }

                if range != 0...(pages.count - 1) {
                    Button("全部页面") {
                        UISelectionFeedbackGenerator().selectionChanged()
                        set(0...(pages.count - 1))
                    }
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.accent)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(Capsule().fill(IBColor.accentSoft))
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("export.allPages")
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private static let space = "proof-strip"

    private var summary: String {
        if range.count == pages.count { return "全部 \(pages.count) 页" }
        if range.count == 1 { return "第 \(range.lowerBound + 1) 页 · 共 \(pages.count) 页" }
        return "第 \(range.lowerBound + 1)–\(range.upperBound + 1) 页 · 共 \(pages.count) 页"
    }

    private func x(of index: Int) -> CGFloat { inset + CGFloat(index) * (cell.width + gap) }

    private func index(at x: CGFloat) -> Int {
        min(max(Int(((x - inset + gap / 2) / (cell.width + gap)).rounded(.down)), 0), pages.count - 1)
    }

    private var bracket: some View {
        let left = x(of: range.lowerBound) - 4, right = x(of: range.upperBound) + cell.width + 4
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(IBColor.accent, lineWidth: 2)
                .frame(width: right - left, height: cell.height + 8)
                .offset(x: left, y: inset - 4)
                .allowsHitTesting(false)
            end(first: true).offset(x: left - 11, y: inset + cell.height / 2 - 18)
            end(first: false).offset(x: right - 11, y: inset + cell.height / 2 - 18)
        }
        .animation(reduceMotion ? nil : IBMotion.easeFast, value: range)
    }

    private func end(first: Bool) -> some View {
        Capsule()
            .fill(IBColor.accent)
            .frame(width: 10, height: 34)
            .overlay {
                VStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule()
                            .fill(IBColor.onAccent.opacity(0.75))
                            .frame(width: 4, height: 1.2)
                    }
                }
            }
            .shadow(color: IBColor.accent.opacity(0.28), radius: 3, y: 1)
            .frame(width: 24, height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).onChanged { value in
                let at = index(at: value.location.x)
                range = first ? min(at, range.upperBound)...range.upperBound : range.lowerBound...max(at, range.lowerBound)
            })
            .accessibilityElement()
            .accessibilityLabel(first ? Text("起始页") : Text("结束页"))
            .accessibilityValue(Text("第 \((first ? range.lowerBound : range.upperBound) + 1) 页"))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 1 : -1
                if first {
                    range = min(max(range.lowerBound + step, 0), range.upperBound)...range.upperBound
                } else {
                    range = range.lowerBound...min(max(range.upperBound + step, range.lowerBound), pages.count - 1)
                }
            }
            .accessibilityIdentifier(first ? "export.firstPage" : "export.lastPage")
    }

    private func reach(_ index: Int) {
        if index < range.lowerBound { return set(index...range.upperBound) }
        if index > range.upperBound { return set(range.lowerBound...index) }
        set(index - range.lowerBound <= range.upperBound - index ? index...range.upperBound : range.lowerBound...index)
    }

    private func set(_ new: ClosedRange<Int>) {
        range = new
    }
}

private struct ProofThumb: View {
    let page: NotebookPage
    let package: NotebookPackage
    let number: Int
    let chosen: Bool
    @PaperNight private var night
    @AppStorage(SettingsKey.evenHighlights) private var evenHighlights = false
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Color.white
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .aspectRatio(page.shownSize.width / max(page.shownSize.height, 1), contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(IBColor.lineHairline, lineWidth: 0.75)
            }
            .frame(maxHeight: .infinity)
            .opacity(chosen ? 1 : 0.42)

            Text("\(number)")
                .font(.caption2.weight(chosen ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(chosen ? IBColor.textPrimary : IBColor.textTertiary)
        }
        .task(id: "\(page.id)-\(page.inkHash ?? "")-\(page.appearanceKey)-\(night)-\(evenHighlights)") {
            if let document = DocumentRegistry.shared.document(for: package.id) {
                image = await document.thumbnail(for: page, night: night)
            } else {
                image = await PageThumbnailer.thumbnail(package: package, page: page, night: night, even: evenHighlights)
            }
        }
    }
}
