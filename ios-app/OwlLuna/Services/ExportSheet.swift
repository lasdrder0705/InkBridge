import SwiftUI
import AVFoundation

// MARK: - 导出进度与结果弹窗（100% 纯中文 · Apple 液态玻璃高级风格）

struct ExportSheet: View {
    let job: ExportJob
    @Environment(\.dismiss) private var dismiss
    @State private var sharing = false

    var body: some View {
        NavigationStack {
            Group {
                if job.state == .choosing {
                    ExportChoices(job: job) { dismiss() }
                } else {
                    ViewThatFits(in: .vertical) {
                        progressAndResult
                        ScrollView {
                            progressAndResult
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(IBColor.surfaceSunken.ignoresSafeArea())
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if job.state != .choosing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                            .font(IBFont.subheadMedium)
                            .foregroundStyle(IBColor.accent)
                    }
                }
            }
        }
        .presentationDetents(job.asks || job.format == .timelapse ? [.large] : [.medium])
        .presentationCornerRadius(24)
        .presentationBackground(.ultraThinMaterial)
        .onDisappear { job.close() }
    }

    private var titleText: String {
        switch job.format {
        case .pdf: return job.isSeveral ? "导出多份 PDF" : "导出 PDF"
        case .images: return "导出图片"
        case .svg: return "导出矢量 SVG"
        case .timelapse: return "导出书写回放"
        case .text: return "导出文本"
        case .notebook: return job.isSeveral ? "导出多份笔记归档" : "导出笔记归档"
        }
    }

    private var progressAndResult: some View {
        VStack(spacing: 22) {
            switch job.state {
            case .choosing:
                EmptyView()

            case .running:
                runningStateView

            case .finished(let urls):
                finishedStateView(urls: urls)

            case .failed(let message):
                failedStateView(message: message)

            case .cancelled:
                cancelledStateView
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: 460)
    }

    // MARK: 导出进行中

    private var runningStateView: some View {
        let clampedProgress = max(0.03, min(1.0, job.progress))
        return VStack(spacing: 20) {
            ZStack {
                Circle()
                    .stroke(IBColor.lineStrong.opacity(0.45), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: clampedProgress)
                    .stroke(
                        IBColor.accent,
                        style: StrokeStyle(lineWidth: 5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(IBMotion.easeBase, value: clampedProgress)

                Text("\(Int((clampedProgress * 100).rounded()))%")
                    .font(IBFont.mono(18, weight: .semibold))
                    .foregroundStyle(IBColor.textPrimary)
            }
            .frame(width: 84, height: 84)

            VStack(spacing: 5) {
                Text("正在生成导出文件…")
                    .font(IBFont.headline)
                    .foregroundStyle(IBColor.textPrimary)
                Text("离线本地渲染，完整保留笔迹与排版细节")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
            }

            Button("取消", role: .cancel) {
                job.cancel()
                dismiss()
            }
            .font(IBFont.subheadMedium)
            .foregroundStyle(IBColor.textSecondary)
            .padding(.horizontal, 22)
            .frame(height: 38)
            .ibLiquidGlass(in: Capsule(), style: .regular, tint: nil, interactive: true)
            .buttonStyle(.plain)
        }
        .padding(.vertical, 12)
    }

    // MARK: 导出完成

    @ViewBuilder
    private func finishedStateView(urls: [URL]) -> some View {
        if job.format == .timelapse, let url = urls.first {
            LoopingVideo(url: url)
                .aspectRatio(job.shape, contentMode: .fit)
                .frame(maxHeight: 380)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(IBColor.lineHairline, lineWidth: 1)
                }
                .ibShadow(.md)
                .accessibilityElement()
                .accessibilityLabel(Text("循环预览书写回放视频"))
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("export.preview")
        }

        if !urls.isEmpty {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(IBColor.successSoft)
                        .frame(width: 56, height: 56)
                    Circle()
                        .strokeBorder(IBColor.success.opacity(0.28), lineWidth: 1)
                        .frame(width: 56, height: 56)
                    InkBridgeIcon(.check, size: 24, color: IBColor.success, strokeWidth: 2.2)
                }

                VStack(spacing: 6) {
                    Text(readyText(urls.count))
                        .font(IBFont.headline)
                        .foregroundStyle(IBColor.textPrimary)
                        .accessibilityIdentifier("export.ready")

                    if let summary = fileSummaryText(for: job.shared.isEmpty ? urls : job.shared) {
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
            }

            if job.offersRecordings {
                recordingsToggle
            }

            HStack(spacing: 12) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    sharing = true
                } label: {
                    HStack(spacing: 7) {
                        InkBridgeIcon(.share, size: 16, color: IBColor.onAccent, strokeWidth: 2.0)
                        Text("分享文件")
                            .font(IBFont.subheadSemibold)
                    }
                    .foregroundStyle(IBColor.onAccent)
                    .padding(.horizontal, 24)
                    .frame(height: 44)
                    .background(Capsule().fill(IBColor.accent))
                    .opacity(job.shared.isEmpty ? 0.5 : 1)
                }
                .buttonStyle(.plain)
                .disabled(job.shared.isEmpty)
                .accessibilityIdentifier("export.share")

                if job.format == .pdf || job.format == .images {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        printFiles(urls)
                    } label: {
                        HStack(spacing: 6) {
                            IBExportPrinterShape()
                                .stroke(IBColor.textPrimary, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                                .frame(width: 17, height: 17)
                            Text("打印")
                                .font(IBFont.subheadMedium)
                                .foregroundStyle(IBColor.textPrimary)
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 44)
                        .ibLiquidGlass(in: Capsule(), style: .regular, tint: nil, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .sheet(isPresented: $sharing) {
                ShareSheet(items: job.shared)
                    .presentationCornerRadius(24)
                    .appModels()
            }

            if job.format == .notebook {
                Text("归档文件完整保留全部页面、手写笔迹、课堂录音与学习卡片，可在其他装有墨页的设备上直接导入恢复。")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380)
                    .accessibilityIdentifier("export.notebook.note")
            }
        }

        if job.skipped > 0 {
            HStack(spacing: 8) {
                IBExportLockShape()
                    .stroke(IBColor.textSecondary, style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
                    .frame(width: 15, height: 15)
                Text("已跳过 \(job.skipped) 份已锁定笔记，解锁后即可一并导出。")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .ibLiquidGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous), style: .regular, tint: nil, interactive: false)
            .accessibilityIdentifier("export.skipped")
        }
    }

    // MARK: 录音打包开关

    private var recordingsToggle: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                InkBridgeIcon(.audioMic, size: 18, color: IBColor.accent)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(IBColor.accentSoft))

                VStack(alignment: .leading, spacing: 2) {
                    Text("包含录音与转写")
                        .font(IBFont.subheadMedium)
                        .foregroundStyle(IBColor.textPrimary)
                    Text(
                        job.recordingCount == 1
                            ? "将 1 段课堂录音及转写文本随 PDF 打包为 ZIP"
                            : "将 \(job.recordingCount) 段课堂录音及转写文本随 PDF 打包为 ZIP"
                    )
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Toggle("包含录音与转写", isOn: Binding(get: { job.includesRecordings }, set: { job.includeRecordings($0) }))
                    .labelsHidden()
                    .tint(IBColor.accent)
                    .accessibilityIdentifier("export.recordings")
            }

            if job.includesRecordings {
                switch job.bundle {
                case .making?:
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在打包录音文件…")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                    }
                    .padding(.leading, 46)
                case .failed(let message)?:
                    Text("打包失败：\(message)")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.danger)
                        .padding(.leading, 46)
                default:
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 400)
        .ibLiquidGlass(in: shape, style: .regular, tint: nil, interactive: false)
    }

    // MARK: 失败与取消状态

    private func failedStateView(message: String) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(IBColor.dangerSoft)
                    .frame(width: 52, height: 52)
                IBExportWarningShape()
                    .stroke(IBColor.danger, style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                    .frame(width: 22, height: 22)
            }
            Text("导出未完成")
                .font(IBFont.headline)
                .foregroundStyle(IBColor.textPrimary)
            Text(message)
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
    }

    private var cancelledStateView: some View {
        VStack(spacing: 10) {
            Text("已取消导出")
                .font(IBFont.headline)
                .foregroundStyle(IBColor.textPrimary)
            Text("原笔记与批注未受任何影响")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textSecondary)
        }
    }

    // MARK: 文案与文件体积辅助

    private func readyText(_ count: Int) -> String {
        switch job.format {
        case .pdf:
            return count == 1 ? "PDF 已准备就绪" : "共 \(count) 份 PDF 已准备就绪"
        case .images:
            return count == 1 ? "图片已准备就绪" : "共 \(count) 张图片已准备就绪"
        case .svg:
            return count == 1 ? "矢量 SVG 已准备就绪" : "共 \(count) 份矢量 SVG 已准备就绪"
        case .timelapse:
            return "书写回放视频已准备就绪"
        case .text:
            return "文本已准备就绪"
        case .notebook:
            return job.notebookCount == 1 ? "笔记归档已准备就绪" : "共 \(job.notebookCount) 份笔记归档已准备就绪"
        }
    }

    private func fileSummaryText(for urls: [URL]) -> String? {
        guard let first = urls.first else { return nil }
        let totalBytes = urls.reduce(Int64(0)) { acc, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return acc + Int64(max(0, size))
        }
        let sizeLabel = totalBytes > 0 ? ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) : nil
        if urls.count == 1 {
            if let sizeLabel {
                return "\(first.lastPathComponent) · \(sizeLabel)"
            }
            return first.lastPathComponent
        }
        if let sizeLabel {
            return "共 \(urls.count) 个文件 · 总计 \(sizeLabel)"
        }
        return "共 \(urls.count) 个文件"
    }

    private func printFiles(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.jobName = first.deletingPathExtension().lastPathComponent
        info.outputType = .general
        controller.printInfo = info
        if urls.count == 1 { controller.printingItem = first } else { controller.printingItems = urls }
        ExportFolder.beginReading(urls)
        if !controller.present(animated: true, completionHandler: { _, _, _ in ExportFolder.endReading(urls) }) {
            ExportFolder.endReading(urls)
        }
    }
}

// MARK: - 导出专属精简线性矢量图标（零 Emoji）

private struct IBExportPrinterShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 6.5 * sx, y: 3.75 * sy, width: 11 * sx, height: 5.5 * sy), cornerSize: CGSize(width: 1.5 * sx, height: 1.5 * sy))
        path.addRoundedRect(in: CGRect(x: 3.75 * sx, y: 9.25 * sy, width: 16.5 * sx, height: 7.5 * sy), cornerSize: CGSize(width: 2 * sx, height: 2 * sy))
        path.addRoundedRect(in: CGRect(x: 6.75 * sx, y: 14.25 * sy, width: 10.5 * sx, height: 6 * sy), cornerSize: CGSize(width: 1.5 * sx, height: 1.5 * sy))
        return path
    }
}

private struct IBExportLockShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 5.25 * sx, y: 10.5 * sy, width: 13.5 * sx, height: 9.75 * sy), cornerSize: CGSize(width: 2.2 * sx, height: 2.2 * sy))
        path.move(to: CGPoint(x: 8.25 * sx, y: 10.5 * sy))
        path.addLine(to: CGPoint(x: 8.25 * sx, y: 7.75 * sy))
        path.addArc(center: CGPoint(x: 12 * sx, y: 7.75 * sy), radius: 3.75 * sx, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: 15.75 * sx, y: 10.5 * sy))
        return path
    }
}

private struct IBExportWarningShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var path = Path()
        path.move(to: CGPoint(x: 12 * sx, y: 3.75 * sy))
        path.addLine(to: CGPoint(x: 20.5 * sx, y: 19 * sy))
        path.addLine(to: CGPoint(x: 3.5 * sx, y: 19 * sy))
        path.closeSubpath()
        path.move(to: CGPoint(x: 12 * sx, y: 9.5 * sy))
        path.addLine(to: CGPoint(x: 12 * sx, y: 13.75 * sy))
        path.move(to: CGPoint(x: 12 * sx, y: 16.4 * sy))
        path.addLine(to: CGPoint(x: 12 * sx, y: 16.7 * sy))
        return path
    }
}

/// A film playing silently over and over, without controls: the preview of an exported time-lapse.
struct LoopingVideo: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var looper: AVPlayerLooper?
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        let player = AVQueuePlayer()
        player.isMuted = true
        view.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        (view.layer as? AVPlayerLayer)?.player = player
        (view.layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
        player.play()
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {}

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        (view.layer as? AVPlayerLayer)?.player?.pause()
        view.looper = nil
    }
}
