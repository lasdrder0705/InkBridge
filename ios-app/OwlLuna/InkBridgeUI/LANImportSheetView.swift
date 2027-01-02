import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - LANImportSheetView（局域网收发、同伴点对点批量互传与在线 URL 归档面板）

/// 局域网传输与在线课件统一面板：
/// - 标签 1「局域网接收」：开关嵌入式 HTTP + Bonjour 发现广播、高清二维码、LAN 地址与已接收实时列表
/// - 标签 2「发给同伴」：自动发现同局域网墨页设备 + 手动输入对方 IP、批量勾选书架 PDF/HTML（含全选）、PDF 页码子集 & 含笔记开关、HTML 含可编辑手写开关
/// - 标签 3「局域网 URL」：实时在线打开或一键离线归档局域网课件地址
struct LANImportSheetView: View {
    enum ModeTab: String, CaseIterable, Identifiable {
        case receiver = "局域网接收"
        case sendToPeer = "发给同伴"
        case liveURL = "局域网 URL"
        var id: String { rawValue }
    }

    enum PeerDocFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case pdf = "PDF / 纸张"
        case html = "HTML 课件"
        var id: String { rawValue }
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Bindable var coursewareStore: CoursewareStore
    @Bindable var prefs: InkBridgePreferencesStore
    @ObservedObject private var discovery: LANPeerDiscoveryService

    var defaultSubjectId: UUID?
    var onOpenCourseware: (HTMLCoursewareItem) -> Void
    var onOpenNativeNotebook: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: ModeTab = .receiver
    @State private var isTogglingServer = false
    @State private var copiedAddress: String?
    @State private var qrImage: UIImage?

    // MARK: 发给同伴状态
    @State private var selectedPeerID: String?
    @State private var manualPeerHost: String = ""
    @State private var isProbingPeer = false
    @State private var probeStatusMessage: String?
    @State private var probeStatusIsError = false

    @State private var peerDocFilter: PeerDocFilter = .all
    @State private var selectedDocIDs: Set<UUID> = []

    @State private var pdfUseCustomPages = false
    @State private var pdfPageRangeInput = ""
    @State private var includePDFHandwriting = true
    @State private var includeHTMLHandwriting = true

    @State private var isSendingBatch = false
    @State private var sendProgressCurrent = 0
    @State private var sendProgressTotal = 0
    @State private var sendProgressHint = ""
    @State private var batchSendResult: LANPeerBatchTransferResult?
    @State private var sendErrorMessage: String?

    // MARK: URL 标签状态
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
        self._discovery = ObservedObject(wrappedValue: coursewareStore.lanDiscoveryService)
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
                        case .sendToPeer:
                            sendToPeerTabBody
                        case .liveURL:
                            liveURLTabBody
                        }
                    }
                    .padding(20)
                }
            }
            .background(IBColor.bgWorkbench)
            .navigationTitle("局域网收发与在线课件")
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
            discovery.startBrowsing()
            InkBridgeDiagnosticLogger.shared.log(.lan, action: "sheet.open")
        }
        .onDisappear {
            discovery.stopBrowsing()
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
                    HStack(spacing: 6) {
                        Text(tab.rawValue)
                            .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                        if tab == .sendToPeer && !discovery.peers.isEmpty {
                            Text("\(discovery.peers.count)")
                                .font(IBFont.caption2.monospacedDigit())
                                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textTertiary)
                                .padding(.horizontal, 5)
                                .frame(height: 16)
                                .background(Capsule().fill(isSelected ? IBColor.accentSoft : IBColor.surfaceHover))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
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

                    Text("可被同局域网其他墨页设备自动发现，也支持电脑浏览器打开下方地址秒传 HTML / ZIP / PDF")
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

            if coursewareStore.isLANServerRunning {
                HStack(alignment: .center, spacing: 20) {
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
                        Text("尚未收到局域网课件，同伴发送或拖入电脑端发送台后会实时出现在此处并还原批注")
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

    // MARK: 标签 2 · 发给同局域网同伴（Bonjour 发现 + 手动 IP + 批量勾选 + PDF/HTML 发送选项）

    private var allTransferableDocs: [UnifiedShelfDocument] {
        coursewareStore.unifiedDocuments(library: libraryStore, sort: .modifiedDescending)
            .filter { $0.documentType != .htmlLiveURL }
    }

    private var visibleTransferableDocs: [UnifiedShelfDocument] {
        switch peerDocFilter {
        case .all:
            return allTransferableDocs
        case .pdf:
            return allTransferableDocs.filter { $0.isNativeNotebook }
        case .html:
            return allTransferableDocs.filter { $0.isHTML }
        }
    }

    private var selectedTransferDocs: [UnifiedShelfDocument] {
        allTransferableDocs.filter { selectedDocIDs.contains($0.id) }
    }

    private var hasSelectedPDFDocs: Bool {
        selectedTransferDocs.contains { $0.isNativeNotebook }
    }

    private var hasSelectedHTMLDocs: Bool {
        selectedTransferDocs.contains { $0.isHTML }
    }

    private var resolvedTargetBaseURL: String? {
        if let peerID = selectedPeerID,
           let peer = discovery.peers.first(where: { $0.id == peerID }) {
            return peer.baseURLString
        }
        let trimmed = manualPeerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") { return trimmed }
        if trimmed.contains(":") { return "http://\(trimmed)" }
        return "http://\(trimmed):8421"
    }

    private var sendToPeerTabBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. 目标同伴选择（自动发现 + 手动 IP）
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("选择接收设备（同局域网墨页）")
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                    Spacer()
                    HStack(spacing: 6) {
                        if discovery.isBrowsing {
                            ProgressView().controlSize(.mini)
                            Text("扫描中")
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.textTertiary)
                        }
                        Button {
                            discovery.stopBrowsing()
                            discovery.startBrowsing()
                        } label: {
                            Text("重新扫描")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.accent)
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                                .background(Capsule().fill(IBColor.accentSoft))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if discovery.peers.isEmpty {
                    HStack(spacing: 10) {
                        InkBridgeIcon(.lanPush, size: 16, color: IBColor.textTertiary)
                        Text("暂未自动发现其他墨页设备，请确认对方已开启局域网接收，或直接在下方输入对方 IP")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.surfaceSunken)
                    )
                } else {
                    VStack(spacing: 6) {
                        ForEach(discovery.peers) { peer in
                            let isChosen = selectedPeerID == peer.id
                            Button {
                                selectedPeerID = peer.id
                                manualPeerHost = "\(peer.host):\(peer.port)"
                                probeStatusMessage = nil
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(isChosen ? IBColor.accent : IBColor.success)
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(peer.name)
                                            .font(IBFont.footnoteSemibold)
                                            .foregroundStyle(IBColor.textPrimary)
                                        Text(peer.baseURLString)
                                            .font(IBFont.mono(11))
                                            .foregroundStyle(IBColor.textTertiary)
                                    }
                                    Spacer()
                                    if isChosen {
                                        InkBridgeIcon(.check, size: 15, color: IBColor.accent)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .fill(isChosen ? IBColor.accentSoft : IBColor.surfaceSunken)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .stroke(isChosen ? IBColor.accent : IBColor.lineHairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 手动输入对方 IP + 检测连通
                HStack(spacing: 8) {
                    TextField("手动输入对方 IP 或地址，例如 192.168.1.24:8421", text: $manualPeerHost)
                        .font(IBFont.mono(12.5))
                        .foregroundStyle(IBColor.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onChange(of: manualPeerHost) { _, newValue in
                            if let pid = selectedPeerID,
                               let peer = discovery.peers.first(where: { $0.id == pid }),
                               newValue != "\(peer.host):\(peer.port)" {
                                selectedPeerID = nil
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(IBColor.line, lineWidth: 1)
                        )

                    Button {
                        Task { await probeManualPeer() }
                    } label: {
                        HStack(spacing: 5) {
                            if isProbingPeer {
                                ProgressView().controlSize(.mini)
                            }
                            Text(isProbingPeer ? "检测中" : "连接检测")
                                .font(IBFont.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(IBColor.accent)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.accentSoft)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isProbingPeer || manualPeerHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let probeStatusMessage {
                    Text(probeStatusMessage)
                        .font(IBFont.caption)
                        .foregroundStyle(probeStatusIsError ? IBColor.danger : IBColor.success)
                }
            }
            .padding(14)
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )

            // 2. 批量勾选要发送的书架笔记与 HTML 课件
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("选择要发送的笔记与课件")
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                    Spacer()

                    let visibleIDs = Set(visibleTransferableDocs.map(\.id))
                    let allVisibleSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedDocIDs)
                    Button(allVisibleSelected ? "取消全选" : "一键全选") {
                        if allVisibleSelected {
                            selectedDocIDs.subtract(visibleIDs)
                        } else {
                            selectedDocIDs.formUnion(visibleIDs)
                        }
                    }
                    .font(IBFont.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(IBColor.accent)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(IBColor.accentSoft))
                    .buttonStyle(.plain)
                    .disabled(visibleTransferableDocs.isEmpty)
                }

                HStack(spacing: 6) {
                    ForEach(PeerDocFilter.allCases) { filter in
                        let isActive = peerDocFilter == filter
                        Button {
                            peerDocFilter = filter
                        } label: {
                            Text(filter.rawValue)
                                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                                .foregroundStyle(isActive ? IBColor.accent : IBColor.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(isActive ? IBColor.accentSoft : IBColor.surfaceSunken)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Text("已选 \(selectedDocIDs.count) 份")
                        .font(IBFont.caption.monospacedDigit())
                        .foregroundStyle(IBColor.textTertiary)
                }

                if visibleTransferableDocs.isEmpty {
                    Text("当前分类下没有可发送的本地笔记或离线 HTML 课件")
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(visibleTransferableDocs.enumerated()), id: \.element.id) { idx, doc in
                            let isPicked = selectedDocIDs.contains(doc.id)
                            Button {
                                if isPicked {
                                    selectedDocIDs.remove(doc.id)
                                } else {
                                    selectedDocIDs.insert(doc.id)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        Circle()
                                            .fill(isPicked ? IBColor.accent : .clear)
                                            .frame(width: 20, height: 20)
                                        Circle()
                                            .stroke(isPicked ? IBColor.accent : IBColor.lineStrong, lineWidth: 1.5)
                                            .frame(width: 20, height: 20)
                                        if isPicked {
                                            InkBridgeIcon(.check, size: 11, color: IBColor.onAccent)
                                        }
                                    }

                                    Text(doc.documentType.designBadgeText)
                                        .font(IBFont.mono(9.5, weight: .bold))
                                        .foregroundStyle(doc.documentType.badgeTintColor)
                                        .padding(.horizontal, 5)
                                        .frame(height: 18)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(IBColor.surfaceSunken)
                                        )

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(doc.title.isEmpty ? "未命名笔记" : doc.title)
                                            .font(IBFont.footnoteSemibold)
                                            .foregroundStyle(IBColor.textPrimary)
                                            .lineLimit(1)
                                        Text(doc.isNativeNotebook ? "共 \(doc.pageCount) 页" : "离线互动课件")
                                            .font(IBFont.caption2.monospacedDigit())
                                            .foregroundStyle(IBColor.textTertiary)
                                    }

                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(isPicked ? IBColor.accentSoft.opacity(0.45) : .clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if idx < visibleTransferableDocs.count - 1 {
                                Rectangle().fill(IBColor.line).frame(height: 1).padding(.leading, 40)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .stroke(IBColor.lineHairline, lineWidth: 1)
                    )
                }
            }
            .padding(14)
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )

            // 3. 发送内容配置（PDF 页码与笔记开关 / HTML 批注开关）
            VStack(alignment: .leading, spacing: 12) {
                Text("发送选项")
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)

                // PDF / 纸张发送配置
                VStack(alignment: .leading, spacing: 10) {
                    Text("PDF 与纸张笔记")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)

                    Toggle(isOn: $includePDFHandwriting) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("包含手写笔记")
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(IBColor.textPrimary)
                            Text(includePDFHandwriting ? "将手写笔迹、高亮与标注合成导出至 PDF" : "仅发送原始干净 PDF / 底纸，不含手写批注")
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.textTertiary)
                        }
                    }
                    .tint(IBColor.accent)

                    HStack(spacing: 8) {
                        Text("发送页码")
                            .font(IBFont.footnote)
                            .foregroundStyle(IBColor.textPrimary)
                        Spacer()
                        HStack(spacing: 2) {
                            pageModePill(title: "全部页面", active: !pdfUseCustomPages) {
                                pdfUseCustomPages = false
                            }
                            pageModePill(title: "指定页码", active: pdfUseCustomPages) {
                                pdfUseCustomPages = true
                            }
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(IBColor.surfaceSunken))
                    }

                    if pdfUseCustomPages {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("输入页码，例如 1-3, 5, 8-10", text: $pdfPageRangeInput)
                                .font(IBFont.mono(12.5))
                                .foregroundStyle(IBColor.textPrimary)
                                .padding(.horizontal, 10)
                                .frame(height: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .fill(IBColor.surfaceSunken)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .stroke(IBColor.line, lineWidth: 1)
                                )
                            Text(pdfPageValidationHint)
                                .font(IBFont.caption2)
                                .foregroundStyle(isPageRangeSyntaxValid ? IBColor.textTertiary : IBColor.danger)
                        }
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken.opacity(0.65))
                )

                // HTML 课件发送配置
                VStack(alignment: .leading, spacing: 8) {
                    Text("HTML 互动课件")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)

                    Toggle(isOn: $includeHTMLHandwriting) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("包含手写笔记与批注层")
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(IBColor.textPrimary)
                            Text(includeHTMLHandwriting ? "连同可编辑手写笔迹、便签、胶带一起打包，对方书架直接完整还原" : "仅发送纯净离线 HTML 课件页面，不含个人手写批注")
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.textTertiary)
                        }
                    }
                    .tint(IBColor.accent)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken.opacity(0.65))
                )
            }
            .padding(14)
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )

            // 4. 进度、错误与发送回执
            if isSendingBatch {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(
                        value: Double(sendProgressCurrent),
                        total: Double(max(sendProgressTotal, 1))
                    )
                    .tint(IBColor.accent)
                    HStack {
                        Text(sendProgressHint.isEmpty ? "正在传输…" : sendProgressHint)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(sendProgressCurrent)/\(sendProgressTotal)")
                            .font(IBFont.caption.monospacedDigit())
                            .foregroundStyle(IBColor.textTertiary)
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surface)
                )
            }

            if let sendErrorMessage {
                Text(sendErrorMessage)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.danger)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.dangerSoft)
                    )
            }

            if let result = batchSendResult {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        InkBridgeIcon(
                            result.failedCount == 0 ? .check : .more,
                            size: 14,
                            color: result.failedCount == 0 ? IBColor.success : IBColor.warning
                        )
                        Text("发送完成：成功 \(result.succeededCount) 份，失败 \(result.failedCount) 份")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(result.failedCount == 0 ? IBColor.success : IBColor.textPrimary)
                    }
                    ForEach(Array(result.items.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 6) {
                            Text(item.title ?? item.filename)
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text(item.succeeded ? "已送达" : (item.errorMessage ?? "发送失败"))
                                .font(IBFont.caption2)
                                .foregroundStyle(item.succeeded ? IBColor.success : IBColor.danger)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(result.failedCount == 0 ? IBColor.successSoft.opacity(0.7) : IBColor.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .stroke(IBColor.line, lineWidth: 1)
                )
            }

            // 主发送按钮
            Button {
                Task { await executeBatchSendToPeer() }
            } label: {
                HStack(spacing: 8) {
                    if isSendingBatch {
                        ProgressView().controlSize(.small).tint(IBColor.onAccent)
                    } else {
                        InkBridgeIcon(.share, size: 16, color: IBColor.onAccent)
                    }
                    Text(isSendingBatch ? "正在批量发送…" : "一键批量发送（\(selectedDocIDs.count) 份）")
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.onAccent)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(canSendToPeer ? IBColor.accent : IBColor.textDisabled)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSendToPeer)
        }
    }

    private var canSendToPeer: Bool {
        !isSendingBatch
            && !selectedTransferDocs.isEmpty
            && resolvedTargetBaseURL != nil
            && isPageRangeSyntaxValid
    }

    private var isPageRangeSyntaxValid: Bool {
        guard pdfUseCustomPages && hasSelectedPDFDocs else { return true }
        let trimmed = pdfPageRangeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let maxPages = max(selectedTransferDocs.filter(\.isNativeNotebook).map(\.pageCount).max() ?? 999, 1)
        return LANPeerTransferOptions.parsePageIndices(trimmed, totalPages: maxPages) != nil
    }

    private var pdfPageValidationHint: String {
        let trimmed = pdfPageRangeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "留空则默认发送全部页面，支持中文或英文逗号分隔"
        }
        let maxPages = max(selectedTransferDocs.filter(\.isNativeNotebook).map(\.pageCount).max() ?? 999, 1)
        if let parsed = LANPeerTransferOptions.parsePageIndices(trimmed, totalPages: maxPages) {
            let preview = parsed.prefix(8).map { String($0 + 1) }.joined(separator: "、")
            let suffix = parsed.count > 8 ? "…" : ""
            return "将发送第 \(preview)\(suffix) 页（共 \(parsed.count) 页）"
        }
        return "页码格式有误或超出当前所选笔记总页数（最多 \(maxPages) 页），请使用如 1-3, 5 的格式"
    }

    private func pageModePill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? IBColor.textPrimary : IBColor.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? IBColor.surfaceRaised : .clear)
                )
        }
        .buttonStyle(.plain)
    }

    private func probeManualPeer() async {
        let raw = manualPeerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        isProbingPeer = true
        probeStatusMessage = nil
        do {
            let peer = try await discovery.probePeer(host: raw)
            selectedPeerID = peer.id
            manualPeerHost = "\(peer.host):\(peer.port)"
            probeStatusIsError = false
            probeStatusMessage = "已连接同伴设备「\(peer.name)」（\(peer.baseURLString)）"
        } catch {
            probeStatusIsError = true
            probeStatusMessage = error.localizedDescription
        }
        isProbingPeer = false
    }

    private func executeBatchSendToPeer() async {
        guard let targetURL = resolvedTargetBaseURL else {
            sendErrorMessage = "请先选择同局域网设备或输入对方 IP 地址。"
            return
        }
        let docs = selectedTransferDocs
        guard !docs.isEmpty else {
            sendErrorMessage = "请至少勾选 1 份要发送的笔记或课件。"
            return
        }

        sendErrorMessage = nil
        batchSendResult = nil
        isSendingBatch = true
        sendProgressCurrent = 0
        sendProgressTotal = docs.count
        sendProgressHint = "正在准备打包…"

        let options = LANPeerTransferOptions(
            pdfPageRangeExpression: pdfUseCustomPages ? pdfPageRangeInput.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            includePDFHandwriting: includePDFHandwriting,
            includeHTMLHandwriting: includeHTMLHandwriting
        )

        let result = await coursewareStore.sendDocumentsToLANPeer(
            documents: docs,
            library: libraryStore,
            targetBaseURL: targetURL,
            options: options,
            onProgress: { done, total, hint in
                sendProgressCurrent = done
                sendProgressTotal = total
                sendProgressHint = hint
            }
        )

        isSendingBatch = false
        batchSendResult = result
    }

    // MARK: 标签 3 · 输入局域网 URL 实时打开或一键离线归档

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
                        Text(isArchivingURL ? "正在抓取离线资源…" : "一键离线归档并打开")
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
