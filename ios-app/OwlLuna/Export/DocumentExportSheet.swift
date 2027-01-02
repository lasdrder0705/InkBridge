import SwiftUI
import UIKit

/// 通用文档导出格式与进度弹窗（支持纸张/PDF 笔记、HTML 课件及书架菜单直达导出）。
/// 零 emoji、克制纸墨风格，提供清晰的 PDF / HTML 选项、进度反馈、失败提示与系统分享/存储到「文件」。
struct DocumentExportSheet: View {
    enum Format: String, Identifiable {
        case pdf
        case html
        case snapshotPNG

        var id: String { rawValue }

        var title: String {
            switch self {
            case .pdf: return "导出 PDF"
            case .html: return "导出 HTML"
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
            case .snapshotPNG: return .pages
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
            .background(IBColor.surface)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isFinished ? "完成" : "关闭") {
                        dismiss()
                    }
                    .foregroundStyle(IBColor.textPrimary)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationCornerRadius(Radius.sheet)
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
                    .presentationCornerRadius(Radius.sheet)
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
                        Button {
                            startExport(format)
                        } label: {
                            HStack(spacing: 12) {
                                InkBridgeIcon(format.icon, size: 18, color: format == .pdf ? IBColor.accent : IBColor.textPrimary)
                                    .frame(width: 36, height: 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                            .fill(format == .pdf ? IBColor.accentSoft : IBColor.surfaceSunken)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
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
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                                    .fill(IBColor.surfaceRaised)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                                    .stroke(IBColor.line, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("documentExport.option.\(format.rawValue)")
                    }

                    if let onOpenAdvancedPDF {
                        Button {
                            dismiss()
                            onOpenAdvancedPDF()
                        } label: {
                            HStack(spacing: 8) {
                                InkBridgeIcon(.settings, size: 15, color: IBColor.textSecondary)
                                Text("自定义 PDF 页码、底纹与可搜索手写选项…")
                                    .font(IBFont.footnote)
                                    .foregroundStyle(IBColor.textSecondary)
                                Spacer()
                                InkBridgeIcon(.chevronRight, size: 13, color: IBColor.textTertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .fill(IBColor.surfaceSunken)
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        .accessibilityIdentifier("documentExport.option.advancedPDF")
                    }
                }
                .padding(20)
            }

        case .running(let format, let value):
            VStack(spacing: 18) {
                ProgressView(value: max(0.04, min(1.0, value)))
                    .progressViewStyle(.linear)
                    .tint(IBColor.accent)
                    .frame(maxWidth: 320)

                Text("正在生成\(format == .pdf ? " PDF " : (format == .html ? "离线 HTML " : "图像"))… \(Int((max(0, min(1, value)) * 100).rounded()))%")
                    .font(IBFont.footnoteSemibold.monospacedDigit())
                    .foregroundStyle(IBColor.textSecondary)

                Button("取消导出") {
                    runningTask?.cancel()
                    runningTask = nil
                    if initialFormat != nil {
                        dismiss()
                    } else {
                        phase = .choosing
                    }
                }
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textSecondary)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
                .buttonStyle(.plain)
            }
            .padding(28)

        case .finished(let format, let urls):
            VStack(spacing: 18) {
                InkBridgeIcon(.check, size: 22, color: IBColor.success)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(IBColor.success.opacity(0.14)))

                VStack(spacing: 4) {
                    Text(format == .pdf ? "PDF 已准备就绪" : (format == .html ? "离线 HTML 已准备就绪" : "图像已准备就绪"))
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                        .accessibilityIdentifier("documentExport.ready")
                    if let first = urls.first {
                        Text(first.lastPathComponent)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        showingShareSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            InkBridgeIcon(.share, size: 15, color: IBColor.onAccent)
                            Text("分享或存储到「文件」")
                                .font(IBFont.footnoteSemibold)
                        }
                        .foregroundStyle(IBColor.onAccent)
                        .padding(.horizontal, 18)
                        .frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.accent))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("documentExport.shareButton")

                    if format == .pdf, let first = urls.first {
                        Button {
                            presentPrint(url: first)
                        } label: {
                            Text("打印")
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(IBColor.textPrimary)
                                .padding(.horizontal, 14)
                                .frame(height: 38)
                                .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.surfaceSunken))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(28)

        case .failed(let format, let message):
            VStack(spacing: 16) {
                Text("导出失败")
                    .font(IBFont.subheadSemibold)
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
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textSecondary)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
                        .buttonStyle(.plain)
                    }

                    Button("重试") {
                        startExport(format)
                    }
                    .font(IBFont.footnoteSemibold)
                    .foregroundStyle(IBColor.onAccent)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.accent))
                    .buttonStyle(.plain)
                }
            }
            .padding(28)
        }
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
