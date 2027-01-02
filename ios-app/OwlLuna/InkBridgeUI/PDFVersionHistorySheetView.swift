import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - PDFVersionHistorySheetView（Git 式 PDF / 纸张笔记版本历史时间线与一键恢复）

struct PDFVersionHistorySheetView: View {
    let document: NotebookDocument
    var currentPageThumbnailProvider: () async -> UIImage?
    var onRestored: () -> Void
    var onClose: () -> Void

    @State private var showingNewSnapshotBar = false
    @State private var snapshotTagText = ""
    @State private var pendingRestoreRecord: PDFVersionSnapshotRecord?
    @State private var isRestoring = false
    @State private var statusBanner: String?

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy年M月d日 · HH:mm:ss"
        return df
    }()

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)

            if showingNewSnapshotBar {
                newSnapshotComposer
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }

            if let statusBanner {
                HStack(spacing: 8) {
                    Circle().fill(Color(red: 0.24, green: 0.78, blue: 0.48)).frame(width: 7, height: 7)
                    Text(statusBanner)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(Color(red: 0.14, green: 0.25, blue: 0.19))
            }

            if document.versionSnapshots.isEmpty {
                emptyTimelineView
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(document.versionSnapshots.enumerated()), id: \.element.id) { index, record in
                            timelineRow(
                                record: record,
                                isFirst: index == 0,
                                isLast: index == document.versionSnapshots.count - 1
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
            }
        }
        .background(Color(red: 0.10, green: 0.105, blue: 0.12))
        .preferredColorScheme(.dark)
        .onAppear {
            document.loadVersionSnapshots()
        }
        .alert("恢复到此历史版本？", isPresented: Binding(
            get: { pendingRestoreRecord != nil },
            set: { if !$0 { pendingRestoreRecord = nil } }
        )) {
            Button("取消", role: .cancel) {
                pendingRestoreRecord = nil
            }
            Button("立即恢复") {
                if let target = pendingRestoreRecord {
                    performRestore(target)
                }
            }
        } message: {
            if let target = pendingRestoreRecord {
                Text("将还原至「\(target.summary)」（\(target.pageCount) 页）。恢复前系统会自动为当前状态保存一条保护快照。")
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            versionClockIcon(size: 18, color: Color(red: 0.36, green: 0.62, blue: 1.0))

            VStack(alignment: .leading, spacing: 2) {
                Text("版本历史")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Text("\(document.title.isEmpty ? "未命名笔记" : document.title) · 共 \(document.pages.count) 页 · 已存 \(document.versionSnapshots.count)/30 条快照")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer()

            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    showingNewSnapshotBar.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    InkBridgeIcon(.plus, size: 13, color: .white)
                    Text("新建快照")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(Color(red: 0.20, green: 0.49, blue: 0.96)))
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                InkBridgeIcon(.close, size: 14, color: Color.white.opacity(0.8))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭版本历史")
        }
        .padding(.horizontal, 20)
        .frame(height: 60)
    }

    private var newSnapshotComposer: some View {
        HStack(spacing: 10) {
            TextField("输入版本备注或标签（例如：期末复习定稿）", text: $snapshotTagText)
                .font(.system(size: 13.5))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )

            Button {
                createManualSnapshot()
            } label: {
                Text("保存快照")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(red: 0.20, green: 0.49, blue: 0.96)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.03))
    }

    private var emptyTimelineView: some View {
        VStack(spacing: 14) {
            Spacer()
            versionClockIcon(size: 36, color: Color.white.opacity(0.35))
            Text("暂无本地版本快照")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            Text("增删页面、清除页面、更换模板、大面积擦除或退出保存时将自动创建轻量化快照，也可随时手动打标签记录。")
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button {
                createManualSnapshot(defaultSummary: "初始手动快照")
            } label: {
                Text("创建首个快照")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(Capsule().fill(Color(red: 0.20, green: 0.49, blue: 0.96)))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            Spacer()
        }
        .padding(24)
    }

    private func timelineRow(record: PDFVersionSnapshotRecord, isFirst: Bool, isLast: Bool) -> some View {
        let dotColor: Color = record.tag != nil
            ? Color(red: 0.26, green: 0.56, blue: 0.99)
            : (record.isAutoProtected ? Color(red: 0.93, green: 0.67, blue: 0.24) : Color.white.opacity(0.55))

        return HStack(alignment: .top, spacing: 14) {
            // Git 时间线节点与连线
            VStack(spacing: 0) {
                Rectangle()
                    .fill(isFirst ? Color.clear : Color.white.opacity(0.14))
                    .frame(width: 1.5, height: 18)

                Circle()
                    .fill(dotColor)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color(red: 0.10, green: 0.105, blue: 0.12), lineWidth: 2))

                Rectangle()
                    .fill(isLast ? Color.clear : Color.white.opacity(0.14))
                    .frame(width: 1.5)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 14)

            // 快照卡片
            HStack(alignment: .center, spacing: 12) {
                if let thumb = document.versionSnapshotThumbnail(for: record.id) {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 44, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 1))
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .frame(width: 44, height: 58)
                        .overlay {
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.24)).frame(width: 24, height: 2)
                                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.16)).frame(width: 28, height: 2)
                                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.16)).frame(width: 20, height: 2)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(record.summary)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        if let tag = record.tag, !tag.isEmpty {
                            Text(tag)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(red: 0.56, green: 0.78, blue: 1.0))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color(red: 0.20, green: 0.49, blue: 0.96).opacity(0.22)))
                        } else if record.isAutoProtected {
                            Text("自动保护")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color(red: 0.95, green: 0.74, blue: 0.34))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color(red: 0.93, green: 0.67, blue: 0.24).opacity(0.16)))
                        }
                    }

                    HStack(spacing: 8) {
                        Text(Self.timeFormatter.string(from: record.createdAt))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.48))

                        Text("共 \(record.pageCount) 页")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.66))

                        if record.pageCountDelta != 0 {
                            let isAdd = record.pageCountDelta > 0
                            Text(isAdd ? "+\(record.pageCountDelta) 页" : "\(record.pageCountDelta) 页")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(isAdd ? Color(red: 0.35, green: 0.84, blue: 0.54) : Color(red: 0.96, green: 0.44, blue: 0.44))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill((isAdd ? Color.green : Color.red).opacity(0.16))
                                )
                        }
                    }
                }

                Spacer(minLength: 8)

                Button {
                    pendingRestoreRecord = record
                } label: {
                    Text(isRestoring ? "恢复中…" : "恢复到此版本")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white.opacity(0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isRestoring || document.isReadOnly)

                Button {
                    document.deleteVersionSnapshot(record.id)
                } label: {
                    InkBridgeIcon(.trash, size: 13.5, color: Color.white.opacity(0.45))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除该快照")
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
            )
            .padding(.bottom, 10)
        }
    }

    private func createManualSnapshot(defaultSummary: String? = nil) {
        let trimmed = snapshotTagText.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = defaultSummary ?? (trimmed.isEmpty ? "手动标记快照" : "手动快照 · \(trimmed)")
        let tag = trimmed.isEmpty ? nil : trimmed
        Task { @MainActor in
            let thumb = await currentPageThumbnailProvider()
            document.recordVersionSnapshot(
                summary: summary,
                tag: tag,
                pageCountDelta: 0,
                isAutoProtected: false,
                respectCooldown: false,
                thumbnailImage: thumb
            )
            snapshotTagText = ""
            showingNewSnapshotBar = false
            statusBanner = "已保存版本快照「\(summary)」"
        }
    }

    private func performRestore(_ record: PDFVersionSnapshotRecord) {
        pendingRestoreRecord = nil
        isRestoring = true
        Task { @MainActor in
            let thumb = await currentPageThumbnailProvider()
            let ok = await document.restoreVersionSnapshot(record, currentThumbnail: thumb)
            isRestoring = false
            if ok {
                statusBanner = "已恢复至「\(record.summary)」，原状态已自动备份"
                onRestored()
            } else {
                statusBanner = "恢复失败：该版本快照文件已缺失或不可读"
            }
        }
    }

    private func versionClockIcon(size: CGFloat, color: Color) -> some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            let c = CGPoint(x: s * 0.5, y: s * 0.5)
            let r = s * 0.38
            var arc = Path()
            arc.addArc(center: c, radius: r, startAngle: .degrees(-145), endAngle: .degrees(165), clockwise: false)
            ctx.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

            var arrow = Path()
            let tip = CGPoint(x: c.x + r * cos(-145 * .pi / 180), y: c.y + r * sin(-145 * .pi / 180))
            arrow.move(to: CGPoint(x: tip.x - 1.5, y: tip.y - 4))
            arrow.addLine(to: tip)
            arrow.addLine(to: CGPoint(x: tip.x + 4, y: tip.y - 0.8))
            ctx.stroke(arrow, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

            var hands = Path()
            hands.move(to: CGPoint(x: c.x, y: c.y - r * 0.5))
            hands.addLine(to: c)
            hands.addLine(to: CGPoint(x: c.x + r * 0.42, y: c.y + r * 0.22))
            ctx.stroke(hands, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
    }
}
