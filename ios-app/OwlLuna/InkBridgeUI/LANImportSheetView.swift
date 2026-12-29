import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - LANImportSheetView（局域网一键接收弹窗 + 局域网 URL 实时打开与一键离线归档）

/// 局域网接收与 URL 打开面板（直连 `CoursewareStore.shared` 的 `FlyingFox` 服务与 `CoursewareArchiveImporter`）：
/// - 标签 1「局域网接收」：开关嵌入式 HTTP 服务、高清 CoreImage 二维码、可复制 LAN 地址、已接收课件实时列表与一键打开
/// - 标签 2「局域网 URL」：输入 Mac 本机或局域网课件地址，支持「实时在线打开」或「一键离线归档到本地」
struct LANImportSheetView: View {
    enum ModeTab: String, CaseIterable, Identifiable {
        case receiver = "局域网接收"
        case liveURL = "打开局域网 URL"
        var id: String { rawValue }
    }

    @Bindable var coursewareStore: CoursewareStore
    @Bindable var prefs: InkBridgePreferencesStore
    var defaultSubjectId: UUID?
    var onOpenCourseware: (HTMLCoursewareItem) -> Void
    var onOpenNativeNotebook: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: ModeTab = .receiver
    @State private var isTogglingServer = false
    @State private var copiedAddress: String?
    @State private var qrImage: UIImage?

    // URL 标签状态
    @State private var urlInput: String = "http://"
    @State private var titleInput: String = ""
    @State private var selectedSubjectId: UUID?
    @State private var isArchivingURL = false
    @State private var urlErrorMessage: String?

    init(
        coursewareStore: CoursewareStore = .shared,
        prefs: InkBridgePreferencesStore = .shared,
        defaultSubjectId: UUID? = nil,
        onOpenCourseware: @escaping (HTMLCoursewareItem) -> Void = { _ in },
        onOpenNativeNotebook: @escaping (UUID) -> Void = { _ in }
    ) {
        self.coursewareStore = coursewareStore
        self.prefs = prefs
        self.defaultSubjectId = defaultSubjectId
        self.onOpenCourseware = onOpenCourseware
        self.onOpenNativeNotebook = onOpenNativeNotebook
        self._selectedSubjectId = State(initialValue: defaultSubjectId)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabBar
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 14)

                Rectangle().fill(IBColor.line).frame(height: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch selectedTab {
                        case .receiver:
                            receiverTabBody
                        case .liveURL:
                            liveURLTabBody
                        }
                    }
                    .padding(20)
                }
            }
            .background(IBColor.bgWorkbench)
            .navigationTitle("局域网传输与在线课件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(IBFont.subheadMedium)
                        .foregroundStyle(IBColor.accent)
                }
            }
        }
        .onAppear {
            refreshQR()
            if !coursewareStore.isLANServerRunning {
                Task {
                    isTogglingServer = true
                    _ = await coursewareStore.startLANServer(port: prefs.lanPort)
                    isTogglingServer = false
                    refreshQR()
                }
            }
        }
        .onChange(of: coursewareStore.primaryLANURL) { _, _ in
            refreshQR()
        }
    }

    // MARK: 分段标签头

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(ModeTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(IBMotion.easeFast) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                .fill(isSelected ? IBColor.surfaceRaised : .clear)
                                .ibShadow(isSelected ? .sm : .xs)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                .fill(IBColor.surfaceSunken)
        )
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                .stroke(IBColor.lineHairline, lineWidth: 1)
        )
    }

    // MARK: 标签 1 · 局域网接收服务

    private var receiverTabBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 服务总开关与状态卡片
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(coursewareStore.isLANServerRunning ? IBColor.successSoft : IBColor.surfaceSunken)
                        .frame(width: 40, height: 40)
                    InkBridgeIcon(
                        .lanPush,
                        size: 20,
                        color: coursewareStore.isLANServerRunning ? IBColor.success : IBColor.textTertiary
                    )
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("局域网一键接收服务")
                            .font(IBFont.subheadSemibold)
                            .foregroundStyle(IBColor.textPrimary)

                        if coursewareStore.isLANServerRunning {
                            HStack(spacing: 5) {
                                Circle().fill(IBColor.success).frame(width: 6, height: 6)
                                Text("接收中 · 端口 \(coursewareStore.lanServerPort)")
                                    .font(IBFont.caption2.monospacedDigit())
                                    .foregroundStyle(IBColor.success)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 20)
                            .background(Capsule().fill(IBColor.successSoft))
                        }
                    }

                    Text("在同局域网 Mac 浏览器打开下方地址或运行 push_to_ipad.py 即可秒传 HTML / ZIP / PDF")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                }

                Spacer()

                if isTogglingServer {
                    ProgressView().controlSize(.small)
                } else {
                    Toggle(
                        "开启服务",
                        isOn: Binding(
                            get: { coursewareStore.isLANServerRunning },
                            set: { desired in
                                Task {
                                    isTogglingServer = true
                                    if desired {
                                        _ = await coursewareStore.startLANServer(port: prefs.lanPort)
                                    } else {
                                        await coursewareStore.stopLANServer()
                                    }
                                    isTogglingServer = false
                                    refreshQR()
                                }
                            }
                        )
                    )
                    .labelsHidden()
                    .tint(IBColor.accent)
                }
            }
            .padding(14)
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )

            if let error = coursewareStore.lanLastError {
                VStack(alignment: .leading, spacing: 4) {
                    Text("接收失败（文件未入库）")
                        .font(IBFont.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(IBColor.danger)
                    Text(error)
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.dangerSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .stroke(IBColor.danger.opacity(0.28), lineWidth: 1)
                )
            }

            // 二维码与局域网地址面板
            if coursewareStore.isLANServerRunning {
                HStack(alignment: .center, spacing: 20) {
                    // 高清无插值二维码
                    Group {
                        if let qrImage {
                            Image(uiImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 148, height: 148)
                                .padding(10)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                                        .stroke(IBColor.line, lineWidth: 1)
                                )
                        } else {
                            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                                .frame(width: 168, height: 168)
                                .overlay(
                                    Text("等待 Wi-Fi 地址")
                                        .font(IBFont.caption)
                                        .foregroundStyle(IBColor.textTertiary)
                                )
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("局域网访问地址")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)

                        ForEach(coursewareStore.lanAccessURLs, id: \.self) { urlString in
                            HStack(spacing: 8) {
                                Text(urlString)
                                    .font(IBFont.mono(13, weight: .semibold))
                                    .foregroundStyle(IBColor.textPrimary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)

                                Spacer()

                                Button {
                                    UIPasteboard.general.string = urlString
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    copiedAddress = urlString
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .seconds(1.5))
                                        if copiedAddress == urlString { copiedAddress = nil }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        InkBridgeIcon(
                                            copiedAddress == urlString ? .check : .copy,
                                            size: 14,
                                            color: copiedAddress == urlString ? IBColor.success : IBColor.accent
                                        )
                                        Text(copiedAddress == urlString ? "已复制" : "复制")
                                            .font(IBFont.caption)
                                            .foregroundStyle(copiedAddress == urlString ? IBColor.success : IBColor.accent)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(copiedAddress == urlString ? IBColor.successSoft : IBColor.accentSoft)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(IBColor.surfaceSunken)
                            .clipShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .stroke(IBColor.line, lineWidth: 1)
                            )
                        }

                        if let primary = coursewareStore.primaryLANURL {
                            Text("命令行推送：python3 tools/push_to_ipad.py 课件目录 --target \(primary)")
                                .font(IBFont.mono(11))
                                .foregroundStyle(IBColor.textTertiary)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .background(IBColor.surface)
                .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                        .stroke(IBColor.lineHairline, lineWidth: 1)
                )
            }

            // 已接收与最近导入的 HTML 课件实时列表
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("最近接收与导入的课件")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                    Spacer()
                    if coursewareStore.lanReceivedCount > 0 {
                        Text("本次会话已接收 \(coursewareStore.lanReceivedCount) 份")
                            .font(IBFont.caption.monospacedDigit())
                            .foregroundStyle(IBColor.success)
                    }
                }
                .padding(.horizontal, 4)

                let recentItems = Array(coursewareStore.items.prefix(8))
                if recentItems.isEmpty {
                    VStack(spacing: 8) {
                        InkBridgeIcon(.tray, size: 28, color: IBColor.textDisabled)
                        Text("尚未收到局域网课件，拖入电脑端发送台即可实时出现在此处")
                            .font(IBFont.footnote)
                            .foregroundStyle(IBColor.textTertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .background(IBColor.surface)
                    .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                            .stroke(IBColor.lineHairline, lineWidth: 1)
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(recentItems.enumerated()), id: \.element.id) { idx, item in
                            HStack(spacing: 12) {
                                Text(item.kind.designBadgeText)
                                    .font(IBFont.mono(10, weight: .bold))
                                    .foregroundStyle(item.kind.badgeTintColor)
                                    .padding(.horizontal, 6)
                                    .frame(height: 20)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(IBColor.surfaceSunken)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .stroke(item.kind.badgeTintColor.opacity(0.32), lineWidth: 1)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(IBFont.footnoteSemibold)
                                        .foregroundStyle(IBColor.textPrimary)
                                        .lineLimit(1)
                                    Text("\(item.extractedFileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: max(item.totalBytes, 0), countStyle: .file))")
                                        .font(IBFont.caption2.monospacedDigit())
                                        .foregroundStyle(IBColor.textTertiary)
                                }

                                Spacer()

                                Button("立即打开") {
                                    dismiss()
                                    onOpenCourseware(item)
                                }
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.accent)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(IBColor.accentSoft)
                                )
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            if idx < recentItems.count - 1 {
                                Rectangle().fill(IBColor.line).frame(height: 1)
                            }
                        }
                    }
                    .background(IBColor.surface)
                    .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                            .stroke(IBColor.lineHairline, lineWidth: 1)
                    )
                }
            }
        }
    }

    // MARK: 标签 2 · 输入局域网 URL 实时打开或一键离线归档

    private var liveURLTabBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("课件地址")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(width: 82, alignment: .leading)

                    TextField("http://192.168.1.10:8765/course-file/...", text: $urlInput)
                        .font(IBFont.mono(12))
                        .foregroundStyle(IBColor.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                                .overlay(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                        )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Rectangle().fill(IBColor.line).frame(height: 1)

                HStack(spacing: 12) {
                    Text("课件标题")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(width: 82, alignment: .leading)

                    TextField("可选，留空自动从网页标题提取", text: $titleInput)
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                                .overlay(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                        )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Rectangle().fill(IBColor.line).frame(height: 1)

                HStack(spacing: 12) {
                    Text("归属主题")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(width: 82, alignment: .leading)

                    Menu {
                        Button("未分类") { selectedSubjectId = nil }
                        ForEach(coursewareStore.subjects) { subject in
                            Button(subject.name) { selectedSubjectId = subject.id }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if let subject = coursewareStore.subjects.first(where: { $0.id == selectedSubjectId }) {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(IBColor.sRGB(subject.colorHex))
                                    .frame(width: 9, height: 9)
                                Text(subject.name)
                                    .font(IBFont.footnote)
                                    .foregroundStyle(IBColor.textPrimary)
                            } else {
                                Text("未分类")
                                    .font(IBFont.footnote)
                                    .foregroundStyle(IBColor.textSecondary)
                            }
                            Spacer()
                            InkBridgeIcon(.chevronDown, size: 14, color: IBColor.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                                .overlay(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )

            if let urlErrorMessage {
                Text(urlErrorMessage)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.danger)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.dangerSoft)
                    )
            }

            HStack(spacing: 12) {
                Button(action: openLiveURLDirectly) {
                    HStack(spacing: 6) {
                        InkBridgeIcon(.lanPush, size: 16, color: IBColor.textPrimary)
                        Text("实时在线打开")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.textPrimary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(IBColor.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(IBColor.line, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isArchivingURL)

                Button(action: archiveAndOpenLiveURL) {
                    HStack(spacing: 6) {
                        if isArchivingURL {
                            ProgressView().controlSize(.small).tint(IBColor.onAccent)
                        } else {
                            InkBridgeIcon(.importDoc, size: 16, color: IBColor.onAccent)
                        }
                        Text(isArchivingURL ? "正在抓取消化资源…" : "一键离线归档并打开")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.onAccent)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(IBColor.accent)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isArchivingURL)
            }

            Text("提示：「实时在线打开」适合边在电脑改代码边在 iPad 预览批注；「一键离线归档」会自动抓取主页面及全部同源 CSS/JS/图片资源，断网进教室也能流畅使用。")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.horizontal, 4)
        }
    }

    // MARK: 逻辑操作

    private func refreshQR() {
        qrImage = coursewareStore.makeLANQRCodeImage(size: 240)
    }

    private func validatedRemoteURL() -> URL? {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            urlErrorMessage = "请输入合法的局域网 HTTP / HTTPS 地址，例如 http://192.168.1.10:8765/..."
            return nil
        }
        urlErrorMessage = nil
        return url
    }

    private func openLiveURLDirectly() {
        if coursewareStore.isCatalogSaveSuspended {
            urlErrorMessage = "目录处于只读保护状态，请先在书架恢复或备份重建目录后再导入。"
            return
        }
        guard let url = validatedRemoteURL() else { return }
        let title = titleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = coursewareStore.addLiveURL(
            url,
            title: title.isEmpty ? nil : title,
            subjectId: selectedSubjectId
        )
        dismiss()
        onOpenCourseware(item)
    }

    private func archiveAndOpenLiveURL() {
        if coursewareStore.isCatalogSaveSuspended {
            urlErrorMessage = "目录处于只读保护状态，请先在书架恢复或备份重建目录后再导入。"
            return
        }
        guard let url = validatedRemoteURL() else { return }
        isArchivingURL = true
        urlErrorMessage = nil
        let title = titleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = coursewareStore.addLiveURL(
            url,
            title: title.isEmpty ? nil : title,
            subjectId: selectedSubjectId
        )
        Task {
            do {
                let archived = try await coursewareStore.archiveLiveCourseware(id: item.id)
                await MainActor.run {
                    isArchivingURL = false
                    let missing = coursewareStore.lastArchiveMissingSubresources
                    if !missing.isEmpty {
                        let sample = missing.prefix(3).joined(separator: "、")
                        urlErrorMessage = "已部分归档并存入书架，但缺失 \(missing.count) 个外链资源（\(sample)）。请核对后点「完成」并从书架打开，或稍后重新归档。"
                        return
                    }
                    dismiss()
                    onOpenCourseware(archived)
                }
            } catch {
                await MainActor.run {
                    isArchivingURL = false
                    urlErrorMessage = "归档失败，已保留实时课件，可稍后在编辑器或书架重试（\(error.localizedDescription)）"
                }
            }
        }
    }
}
