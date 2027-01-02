import SwiftUI
import UIKit

/// 通用文档导出格式与进度弹窗（100% 纯中文 · Apple 液态玻璃高级风格）：
/// 支持纸张/PDF 笔记、HTML 课件及书架菜单直达导出，提供清晰进度环、文件体积反馈、打印与系统分享。
struct DocumentExportSheet: View {
    enum Format: String, Identifiable {
        case pdf
        case html
        case snapshotPNG

        var id: String { rawValue }

        var title: String {
            switch self {
            case .pdf: return "导出 PDF"
            case .html: return "导出离线 HTML"
            case .snapshotPNG: return "导出当前画面图片"
            }
        }

        var subtitle: String {
            switch self {
            case .pdf: return "高清晰度矢量排版，完整保留底页、公式与手写批注"
            case .html: return "离线自包含单文件网页，任意浏览器离线打开即可查阅与打印"
            case .snapshotPNG: return "导出当前视口高分辨率 PNG 图像"
            }
        }

        var icon: InkBridgeIconName {
            switch self {
            case .pdf: return .importDoc
            case .html: return .note
            case .snapshotPNG: return .addImage
            }
        }
    }

    enum Phase: Equatable {
        case choosing
        case running(Format, Double)
        case finished(Format, [URL])
        case failed(Format, String)
    }

    let documentTitle: String
    let availableFormats: [Format]
    let initialFormat: Format?
    let onOpenAdvancedPDF: (() -> Void)?
    let performExport: @MainActor (Format, @escaping @Sendable (Double) async -> Void) async throws -> [URL]

    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase
    @State private var runningTask: Task<Void, Never>?
    @State private var showingShareSheet = false

    init(
        documentTitle: String,
        availableFormats: [Format] = [.pdf, .html],
        initialFormat: Format? = nil,
        onOpenAdvancedPDF: (() -> Void)? = nil,
        performExport: @escaping @MainActor (Format, @escaping @Sendable (Double) async -> Void) async throws -> [URL]
    ) {
        self.documentTitle = documentTitle
        self.availableFormats = availableFormats
        self.initialFormat = initialFormat
        self.onOpenAdvancedPDF = onOpenAdvancedPDF
        self.performExport = performExport
        if let initialFormat {
            self._phase = State(initialValue: .running(initialFormat, 0.05))
        } else {
            self._phase = State(initialValue: .choosing)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                contentBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(IBColor.surfaceSunken.ignoresSafeArea())
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isFinished ? "完成" : "取消") {
                        dismiss()
                    }
                    .font(IBFont.subheadMedium)
                    .foregroundStyle(isFinished ? IBColor.accent : IBColor.textSecondary)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationCornerRadius(24)
        .presentationBackground(.ultraThinMaterial)
        .onAppear {
            if let initialFormat, case .running = phase, runningTask == nil {
                startExport(initialFormat)
            }
        }
        .onDisappear {
            runningTask?.cancel()
            runningTask = nil
            if case .finished(_, let urls) = phase {
                ExportFolder.discard(urls)
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            if case .finished(_, let urls) = phase {
                ShareSheet(items: urls)
                    .presentationCornerRadius(24)
            }
        }
    }

    private var isFinished: Bool {
        if case .finished = phase { return true }
        return false
    }

    private var navigationTitle: String {
        switch phase {
        case .choosing:
            return "导出 · \(documentTitle.isEmpty ? "未命名文档" : documentTitle)"
        case .running(let format, _), .finished(let format, _), .failed(let format, _):
            return format.title
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch phase {
        case .choosing:
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(availableFormats) { format in
                        let rowShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            startExport(format)
                        } label: {
                            HStack(spacing: 12) {
                                InkBridgeIcon(format.icon, size: 19, color: format == .pdf ? IBColor.accent : IBColor.textPrimary)
                                    .frame(width: 38, height: 38)
                                    .background(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(format == .pdf ? IBColor.accentSoft : IBColor.surfaceSunken)
                                    )

                                VStack(alignment: .leading, spacing: 2.5) {
                                    Text(format.title)
                                        .font(IBFont.subheadSemibold)
                                        .foregroundStyle(IBColor.textPrimary)
                                    Text(format.subtitle)
                                        .font(IBFont.caption)
                                        .foregroundStyle(IBColor.textSecondary)
                                        .multilineTextAlignment(.leading)
                                }

                                Spacer(minLength: 4)

                                InkBridgeIcon(.chevronRight, size: 14, color: IBColor.textTertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .ibLiquidGlass(in: rowShape, style: .regular, tint: nil, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("documentExport.option.\(format.rawValue)")
                    }

                    if let onOpenAdvancedPDF {
                        let advancedShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                        Button {
                            dismiss()
                            onOpenAdvancedPDF()
                        } label: {
                            HStack(spacing: 8) {
                                InkBridgeIcon(.settings, size: 15, color: IBColor.accent)
                                Text("自定义 PDF 页码范围、纸张底纹与可搜索手写…")
                                    .font(IBFont.footnoteSemibold)
                                    .foregroundStyle(IBColor.textPrimary)
                                Spacer()
                                InkBridgeIcon(.chevronRight, size: 13, color: IBColor.textTertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .ibLiquidGlass(in: advancedShape, style: .regular, tint: nil, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        .accessibilityIdentifier("documentExport.option.advancedPDF")
                    }
                }
                .padding(20)
            }

        case .running(let format, let value):
            let clamped = max(0.04, min(1.0, value))
            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .stroke(IBColor.lineStrong.opacity(0.45), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: clamped)
                        .stroke(IBColor.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(IBMotion.easeBase, value: clamped)

                    Text("\(Int((clamped * 100).rounded()))%")
                        .font(IBFont.mono(18, weight: .semibold))
                        .foregroundStyle(IBColor.textPrimary)
                }
                .frame(width: 82, height: 82)

                Text("正在生成\(format == .pdf ? " PDF " : (format == .html ? "离线 HTML " : "高清图像"))…")
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)

                Button("取消") {
                    runningTask?.cancel()
                    runningTask = nil
                    if initialFormat != nil {
                        dismiss()
                    } else {
                        phase = .choosing
                    }
                }
                .font(IBFont.footnoteSemibold)
                .foregroundStyle(IBColor.textSecondary)
                .padding(.horizontal, 20)
                .frame(height: 36)
                .ibLiquidGlass(in: Capsule(), style: .regular, tint: nil, interactive: true)
                .buttonStyle(.plain)
            }
            .padding(28)

        case .finished(let format, let urls):
            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(IBColor.successSoft)
                        .frame(width: 54, height: 54)
                    Circle()
                        .strokeBorder(IBColor.success.opacity(0.28), lineWidth: 1)
                        .frame(width: 54, height: 54)
                    InkBridgeIcon(.check, size: 23, color: IBColor.success, strokeWidth: 2.2)
                }

                VStack(spacing: 6) {
                    Text(format == .pdf ? "PDF 已准备就绪" : (format == .html ? "离线 HTML 已准备就绪" : "图像已准备就绪"))
                        .font(IBFont.headline)
                        .foregroundStyle(IBColor.textPrimary)
                        .accessibilityIdentifier("documentExport.ready")
                    if let summary = formattedFileSummary(urls: urls) {
                        Text(summary)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(IBColor.surfaceRaised))
                            .overlay(Capsule().strokeBorder(IBColor.lineHairline, lineWidth: 0.8))
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showingShareSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            InkBridgeIcon(.share, size: 15, color: IBColor.onAccent, strokeWidth: 2.0)
                            Text("分享文件")
                                .font(IBFont.subheadSemibold)
                        }
                        .foregroundStyle(IBColor.onAccent)
                        .padding(.horizontal, 22)
                        .frame(height: 42)
                        .background(Capsule().fill(IBColor.accent))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("documentExport.shareButton")

                    if format == .pdf, let first = urls.first {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            presentPrint(url: first)
                        } label: {
                            Text("打印")
                                .font(IBFont.subheadMedium)
                                .foregroundStyle(IBColor.textPrimary)
                                .padding(.horizontal, 18)
                                .frame(height: 42)
                                .ibLiquidGlass(in: Capsule(), style: .regular, tint: nil, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(28)

        case .failed(let format, let message):
            VStack(spacing: 16) {
                Text("导出失败")
                    .font(IBFont.headline)
                    .foregroundStyle(IBColor.danger)

                Text(message)
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)

                HStack(spacing: 10) {
                    if initialFormat == nil {
                        Button("返回选择") {
                            phase = .choosing
                        }
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.textSecondary)
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .ibLiquidGlass(in: Capsule(), style: .regular, tint: nil, interactive: true)
                        .buttonStyle(.plain)
                    }

                    Button("重试") {
                        startExport(format)
                    }
                    .font(IBFont.footnoteSemibold)
                    .foregroundStyle(IBColor.onAccent)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(Capsule().fill(IBColor.accent))
                    .buttonStyle(.plain)
                }
            }
            .padding(28)
        }
    }

    private func formattedFileSummary(urls: [URL]) -> String? {
        guard let first = urls.first else { return nil }
        let totalBytes = urls.reduce(Int64(0)) { acc, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return acc + Int64(max(0, size))
        }
        let sizeText = totalBytes > 0 ? ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) : nil
        if urls.count == 1 {
            return sizeText.map { "\(first.lastPathComponent) · \($0)" } ?? first.lastPathComponent
        }
        return sizeText.map { "共 \(urls.count) 个文件 · 总计 \($0)" } ?? "共 \(urls.count) 个文件"
    }

    private func startExport(_ format: Format) {
        runningTask?.cancel()
        phase = .running(format, 0.08)
        runningTask = Task { @MainActor in
            do {
                let urls = try await performExport(format) { value in
                    await MainActor.run {
                        if case .running(let activeFormat, let current) = phase, activeFormat == format {
                            phase = .running(format, max(current, value))
                        }
                    }
                }
                guard !Task.isCancelled else {
                    ExportFolder.discard(urls)
                    return
                }
                guard !urls.isEmpty else {
                    phase = .failed(format, "未生成可导出的文件，请重试。")
                    return
                }
                phase = .finished(format, urls)
            } catch is CancellationError {
                if initialFormat != nil {
                    dismiss()
                } else {
                    phase = .choosing
                }
            } catch {
                phase = .failed(format, error.localizedDescription)
            }
        }
    }

    private func presentPrint(url: URL) {
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.jobName = url.deletingPathExtension().lastPathComponent
        info.outputType = .general
        controller.printInfo = info
        controller.printingItem = url
        ExportFolder.beginReading([url])
        if !controller.present(animated: true, completionHandler: { _, _, _ in
            ExportFolder.endReading([url])
        }) {
            ExportFolder.endReading([url])
        }
    }
}
