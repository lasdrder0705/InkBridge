import CoreGraphics
import Foundation
import InkBridgeKit
import PencilKit
import SwiftUI
import UIKit

// MARK: - HTML 课件端防冲突提交协议与注册表（供 HTMLCoursewareWorkspace 5 行粘合接入）

/// HTML 互动课件工作台向实时语音协同暴露的无冲突 `PKStroke` 写入协议。
@MainActor
protocol HTMLLiveInkCommitDelegate: AnyObject {
    /// 用户当前是否正在 Apple Pencil / 手指落笔、擦除或套索拖拽中。
    var isUserActivelyWritingOnHTML: Bool { get }
    /// 当前活跃的 `sceneKey`（如当前幻灯片章节或全局黑板键）。
    var activeHTMLSceneKey: String { get }
    /// 当前画布视口尺寸。
    var htmlViewportBounds: CGRect { get }
    /// 将视口坐标点转换为当前场景的内容坐标点（考虑缩放与滚动偏移）。
    func convertHTMLViewportPointToContent(_ point: CGPoint) -> CGPoint
    /// 异步截取当前 HTML 课件 + 笔迹的纯净视口图像（基于 `WKWebView.takeSnapshot(afterScreenUpdates: false)` + CoreGraphics 笔迹合成，零 `drawHierarchy` 闪屏）。
    func captureHTMLPureViewportImage() async -> UIImage?
    /// 毫秒级扫描当前 HTML 可见按钮、链接、输入框与滑块坐标（0~1000），供 Kimi/DeepSeek 等非视觉模型精准点击与滑动。
    func captureFastHTMLInteractiveContext() async -> String?
    /// 最近一次扫描缓存的 HTML 正文/图表/滑块占用区（视口坐标系），用于防压字避让。
    var occupiedHTMLViewportRects: [CGRect] { get }
    /// 最近一次扫描缓存的 HTML 页面真实空白候选区（按面积降序，视口坐标系）。
    var preferredHTMLBlankViewportZones: [CGRect] { get }
    /// 在 HTML 课件上直接执行点击、双击、滚动、滑动、翻页、缩放、切换工具、撤销/重做等 UI 操控动作。
    func performHTMLUIAction(_ command: UIInteractionCommand) async -> (ok: Bool, detail: String)
    /// 使用原生橡皮擦真实擦除笔迹（区域/路径/上一组/全部，单步可撤销）。
    func eraseHTMLInk(_ command: EraseInkCommand, lastAIStrokeCount: Int) async -> (ok: Bool, detail: String, erasedCount: Int)
    /// 调用墨页工具箱原生实体能力（胶带、可编辑文本框、套索删改移、直尺、切换画笔样式）。
    func performHTMLToolboxAction(_ command: ToolboxActionCommand) async -> (ok: Bool, detail: String)
    /// 原子增量追加一组 AI 合成的原生 `PKStroke` 到目标 `sceneKey`（内部走 `commitIncrementalStrokes` 自动完成多滚动窗格锚定 + 单步撤销）。
    @discardableResult
    func commitAIHTMLStrokes(_ strokes: [PKStroke], targetSceneKey: String, actionName: String) -> Bool
}

/// 按 `HTMLCoursewareWorkspaceController` 实例隔离的轻量弱引用注册表（无需改动禁止修改的 `HTMLCoursewareWorkspace.swift` 即可预留完整契约）。
@MainActor
final class HTMLLiveInkCommitRegistry {
    static let shared = HTMLLiveInkCommitRegistry()

    private struct WeakBox {
        weak var delegate: (any HTMLLiveInkCommitDelegate)?
    }

    private var entries: [ObjectIdentifier: WeakBox] = [:]

    func register(_ delegate: any HTMLLiveInkCommitDelegate, for controller: AnyObject) {
        entries[ObjectIdentifier(controller)] = WeakBox(delegate: delegate)
    }

    func unregister(for controller: AnyObject) {
        entries.removeValue(forKey: ObjectIdentifier(controller))
    }

    func delegate(for controller: AnyObject) -> (any HTMLLiveInkCommitDelegate)? {
        let key = ObjectIdentifier(controller)
        guard let box = entries[key] else { return nil }
        if box.delegate == nil { entries.removeValue(forKey: key) }
        return box.delegate
    }
}

// MARK: - 120Hz 只读流式书写动画层（Staging Layer：一笔一笔自然写出，零接触 PKCanvasView，绝不中断用户落笔）

/// 独立的透明只读动画层，用于在 AI 逐笔写出或等待用户抬笔静止栅栏期间，以 120Hz 平滑绘制实时手写动画；
/// 一旦安全提交进入真实 `PKDrawing` 图层后立即清除对应动画批次，实现零闪烁无缝交接。
final class AIStagingStrokeOverlayView: UIView {

    private struct StagedBatch {
        let id: UUID
        let strokes: [SynthesizedStroke]
        let startTime: CFTimeInterval
        let strokeStartOffsets: [CFTimeInterval]
        let totalDuration: CFTimeInterval
    }

    private struct PointerGestureFeedback {
        enum Kind {
            case tap(CGPoint)
            case doubleTap(CGPoint)
            case swipe(from: CGPoint, to: CGPoint)
            case eraseRect(CGRect)
            case laserPoint(point: CGPoint, rect: CGRect?)
        }
        let kind: Kind
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
    }

    private var batches: [StagedBatch] = []
    private var pointerFeedbacks: [PointerGestureFeedback] = []
    private var displayLink: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        contentMode = .redraw
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 推入一批即将落盘的 AI 合成笔迹，以 60ms 笔间提前交接（Handover）开启 120Hz 拟真连贯手写动画；返回动画总时长（秒）。
    @discardableResult
    func enqueueStaging(id: UUID, strokes: [SynthesizedStroke]) -> TimeInterval {
        guard !strokes.isEmpty else { return 0 }
        let now = CACurrentMediaTime()
        let handover: CFTimeInterval = 0.06
        let maxQueueDuration: CFTimeInterval = 1.15

        // 先按 60ms 笔间交接估算原始总时长，超出上限时均匀提速防落后语音
        let rawDurations: [CFTimeInterval] = strokes.map { max(0.055, $0.animationDuration * 0.72) }
        var rawCursor: CFTimeInterval = 0
        var rawTotalEnd: CFTimeInterval = 0
        for (i, dur) in rawDurations.enumerated() {
            rawTotalEnd = max(rawTotalEnd, rawCursor + dur)
            if i + 1 < rawDurations.count {
                rawCursor += max(0.025, dur - handover)
            }
        }
        let speedScale: CFTimeInterval = rawTotalEnd > maxQueueDuration ? (maxQueueDuration / rawTotalEnd) : 1.0

        var offsets: [CFTimeInterval] = []
        offsets.reserveCapacity(strokes.count)
        var cursor: CFTimeInterval = 0
        var totalEnd: CFTimeInterval = 0
        for i in 0..<rawDurations.count {
            let scaledDur = max(0.045, rawDurations[i] * speedScale)
            offsets.append(cursor)
            totalEnd = max(totalEnd, cursor + scaledDur)
            if i + 1 < rawDurations.count {
                // 上一笔还剩 60ms 时下一笔无缝起笔，连贯一气呵成
                let effectiveHandover = min(handover * speedScale, scaledDur * 0.65)
                cursor += max(0.02, scaledDur - effectiveHandover)
            }
        }
        let totalDuration = max(0.18, totalEnd + 0.04)
        batches.append(StagedBatch(
            id: id,
            strokes: strokes,
            startTime: now,
            strokeStartOffsets: offsets,
            totalDuration: totalDuration
        ))
        startDisplayLink()
        return totalDuration
    }

    func showTapFeedback(at point: CGPoint, doubleTap: Bool = false) {
        let now = CACurrentMediaTime()
        pointerFeedbacks.append(PointerGestureFeedback(
            kind: doubleTap ? .doubleTap(point) : .tap(point),
            startTime: now,
            duration: doubleTap ? 0.56 : 0.44
        ))
        startDisplayLink()
    }

    func showSwipeFeedback(from start: CGPoint, to end: CGPoint) {
        let now = CACurrentMediaTime()
        pointerFeedbacks.append(PointerGestureFeedback(
            kind: .swipe(from: start, to: end),
            startTime: now,
            duration: 0.46
        ))
        startDisplayLink()
    }

    func showEraseFeedback(in rect: CGRect) {
        guard !rect.isNull, !rect.isEmpty else { return }
        let now = CACurrentMediaTime()
        pointerFeedbacks.append(PointerGestureFeedback(
            kind: .eraseRect(rect),
            startTime: now,
            duration: 0.48
        ))
        startDisplayLink()
    }

    func showLaserFeedback(at point: CGPoint, rect: CGRect? = nil) {
        let now = CACurrentMediaTime()
        pointerFeedbacks.append(PointerGestureFeedback(
            kind: .laserPoint(point: point, rect: rect),
            startTime: now,
            duration: 2.2
        ))
        startDisplayLink()
    }

    func removeStaging(id: UUID) {
        batches.removeAll { $0.id == id }
        if batches.isEmpty && pointerFeedbacks.isEmpty {
            stopDisplayLink()
        } else {
            setNeedsDisplay()
        }
    }

    func clearAll() {
        batches.removeAll()
        pointerFeedbacks.removeAll()
        stopDisplayLink()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { clearAll() }
    }

    private func startDisplayLink() {
        isHidden = false
        setNeedsDisplay()
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        isHidden = true
        layer.contents = nil
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        if !pointerFeedbacks.isEmpty {
            pointerFeedbacks.removeAll { now - $0.startTime >= $0.duration }
            if batches.isEmpty && pointerFeedbacks.isEmpty {
                stopDisplayLink()
                return
            }
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), (!batches.isEmpty || !pointerFeedbacks.isEmpty) else { return }
        let now = CACurrentMediaTime()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for batch in batches {
            let elapsed = now - batch.startTime
            for (idx, stroke) in batch.strokes.enumerated() {
                let startOffset = batch.strokeStartOffsets[idx]
                guard elapsed >= startOffset, !stroke.points.isEmpty else { continue }
                let localElapsed = elapsed - startOffset
                let dur = max(0.05, stroke.animationDuration * 0.75)
                let progress = min(max(localElapsed / dur, 0.0), 1.0)
                let visibleCount = max(1, Int((Double(stroke.points.count) * progress).rounded(.up)))

                let color = (InkColor(hex: stroke.colorHex)?.uiColor ?? UIColor.systemBlue)
                    .withAlphaComponent(stroke.opacity)
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(stroke.lineWidth)

                if visibleCount == 1 {
                    let pt = stroke.points[0].location
                    let r = max(stroke.lineWidth * 0.5, 1.2)
                    ctx.setFillColor(color.cgColor)
                    ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                } else {
                    ctx.beginPath()
                    ctx.move(to: stroke.points[0].location)
                    for i in 1..<min(visibleCount, stroke.points.count) {
                        ctx.addLine(to: stroke.points[i].location)
                    }
                    ctx.strokePath()
                }
            }
        }

        // Skydive 风格指针点击波纹与滑动光轨反馈（120Hz，只读不拦截手势）
        for fb in pointerFeedbacks {
            let t = min(max((now - fb.startTime) / max(fb.duration, 0.05), 0.0), 1.0)
            let alpha = CGFloat(1.0 - t)
            let cyan = UIColor(red: 0.07, green: 0.72, blue: 0.88, alpha: 1.0)

            switch fb.kind {
            case .tap(let pt):
                let ringRadius = CGFloat(8.0 + 26.0 * t)
                ctx.setStrokeColor(cyan.withAlphaComponent(alpha * 0.85).cgColor)
                ctx.setLineWidth(2.4)
                ctx.strokeEllipse(in: CGRect(x: pt.x - ringRadius, y: pt.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2))
                let dotR = CGFloat(5.5 * (1.0 - t * 0.35))
                ctx.setFillColor(cyan.withAlphaComponent(alpha * 0.92).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2))

            case .doubleTap(let pt):
                for phaseShift in [0.0, 0.25] {
                    let localT = min(max((t - phaseShift) / 0.75, 0.0), 1.0)
                    guard localT > 0 else { continue }
                    let localAlpha = CGFloat(1.0 - localT)
                    let r = CGFloat(7.0 + 28.0 * localT)
                    ctx.setStrokeColor(cyan.withAlphaComponent(localAlpha * 0.85).cgColor)
                    ctx.setLineWidth(2.2)
                    ctx.strokeEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                }
                let dotR: CGFloat = 5.0
                ctx.setFillColor(cyan.withAlphaComponent(alpha * 0.9).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2))

            case .swipe(let start, let end):
                let ease = CGFloat(1.0 - pow(1.0 - t, 2.2))
                let head = CGPoint(
                    x: start.x + (end.x - start.x) * ease,
                    y: start.y + (end.y - start.y) * ease
                )
                let tailEase = max(0, ease - 0.38)
                let tail = CGPoint(
                    x: start.x + (end.x - start.x) * tailEase,
                    y: start.y + (end.y - start.y) * tailEase
                )
                ctx.setStrokeColor(cyan.withAlphaComponent(alpha * 0.78).cgColor)
                ctx.setLineWidth(4.0)
                ctx.beginPath()
                ctx.move(to: tail)
                ctx.addLine(to: head)
                ctx.strokePath()
                let dotR: CGFloat = 6.0
                ctx.setFillColor(cyan.withAlphaComponent(alpha * 0.95).cgColor)
                ctx.fillEllipse(in: CGRect(x: head.x - dotR, y: head.y - dotR, width: dotR * 2, height: dotR * 2))

            case .eraseRect(let rect):
                let eraserColor = UIColor(red: 0.96, green: 0.42, blue: 0.48, alpha: 1.0)
                let rounded = UIBezierPath(roundedRect: rect, cornerRadius: 10)
                ctx.setFillColor(eraserColor.withAlphaComponent(alpha * 0.14).cgColor)
                ctx.addPath(rounded.cgPath)
                ctx.fillPath()
                ctx.setStrokeColor(eraserColor.withAlphaComponent(alpha * 0.72).cgColor)
                ctx.setLineWidth(2.0)
                ctx.setLineDash(phase: 0, lengths: [6, 4])
                ctx.addPath(rounded.cgPath)
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])

            case .laserPoint(let pt, let highlightRect):
                let laserRed = UIColor(red: 0.95, green: 0.22, blue: 0.22, alpha: 1.0)
                let pulse = CGFloat(0.65 + 0.35 * sin(Double(t) * .pi * 5.0))
                let fade = t > 0.75 ? CGFloat((1.0 - t) / 0.25) : 1.0
                if let r = highlightRect, !r.isEmpty {
                    let path = UIBezierPath(roundedRect: r, cornerRadius: 12)
                    ctx.setFillColor(laserRed.withAlphaComponent(0.08 * fade).cgColor)
                    ctx.addPath(path.cgPath)
                    ctx.fillPath()
                    ctx.setStrokeColor(laserRed.withAlphaComponent(0.82 * pulse * fade).cgColor)
                    ctx.setLineWidth(2.8)
                    ctx.addPath(path.cgPath)
                    ctx.strokePath()
                }
                let outerR: CGFloat = 14 + 8 * pulse
                ctx.setFillColor(laserRed.withAlphaComponent(0.24 * fade).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - outerR, y: pt.y - outerR, width: outerR * 2, height: outerR * 2))
                ctx.setFillColor(laserRed.withAlphaComponent(0.95 * fade).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12))
            }
        }
    }
}

/// SwiftUI 透明宿主，用于将 `AIStagingStrokeOverlayView` 无侵入叠放于编辑器画布正上方。
struct AIStagingStrokeOverlayRepresentable: UIViewRepresentable {
    let stagingView: AIStagingStrokeOverlayView

    func makeUIView(context: Context) -> AIStagingStrokeOverlayView {
        stagingView
    }

    func updateUIView(_ uiView: AIStagingStrokeOverlayView, context: Context) {}
}

// MARK: - 防冲突原生 PencilKit 笔迹提交器（纸张/白板 & HTML 双端统一）

/// 将 `StrokeSynthesizer` 生成的 `[SynthesizedStroke]` 转为 100% 原生可编辑 `PKStroke` 并以零冲突事务写入笔迹图层：
/// - 绝不抢占键盘/Apple Pencil 焦点；
/// - 动画阶段仅在只读 `AIStagingStrokeOverlayView` 渲染，不触碰真实 `PKCanvasView`；
/// - 落盘前通过静止栅栏（纸张端复用 `CanvasRest.whenAtRest` + `!canvas.isInUse`；HTML 端检测 `!isUserActivelyWritingOnHTML`），
///   落盘瞬间读取**最新**图层笔迹做追加合并（Append-Only Delta Merge），确保绝不丢弃或打断用户同时书写的新笔画；
/// - 单轮 AI 写入绑定为独立一步撤销（`actionName = "AI 书写"`），支持橡皮擦、套索移动/缩放/旋转/变色与原生几何顶点拖拽。
@MainActor
final class ConflictFreeInkCommitter {

    let stagingOverlayView = AIStagingStrokeOverlayView()

    /// 纸张端待提交队列（按 `pageID` 隔离，并发写入排队串行合并）。
    private var pendingPaperBatches: [UUID: [(stagingID: UUID, strokes: [PKStroke], actionName: String)]] = [:]
    private var paperFenceScheduled: Set<UUID> = []

    /// HTML 端待提交队列（当用户正在落笔时挂起等待抬笔）。
    private var pendingHTMLBatches: [(stagingID: UUID, sceneKey: String, strokes: [PKStroke], actionName: String)] = []
    private var htmlFenceTask: Task<Void, Never>?

    /// 最近一次异步跨页写入通知文案（如“已在第 2 页写入”）。
    var onCrossPageCommitNotice: ((String) -> Void)?
    /// 真实 `PKStroke` 安全落盘完成回调（用于实时提示“已落笔”）。
    var onStrokesCommitted: ((_ strokeCount: Int, _ actionName: String) -> Void)?

    // MARK: 1. 纸张 / PDF / 无限白板无冲突提交

    func stageAndCommitToPaper(
        synthesized: [SynthesizedStroke],
        session: EditorSession,
        actionName: String = "AI 书写"
    ) {
        guard !synthesized.isEmpty,
              let pageStack = session.canvas as? PageStackController,
              let pageIndex = session.document.pages.indices.contains(session.currentPage) ? session.currentPage : nil else {
            return
        }
        let targetPageID = session.document.pages[pageIndex].id
        guard let pageCanvas = pageStack.canvas(forPage: pageIndex) else {
            // 页面画布尚未挂载时，直接后台安全合并到文档模型
            let fallbackStrokes = Self.convertToPKStrokes(synthesized, pointTransform: { $0 }, widthScale: 1.0)
            Task { @MainActor in
                let latest = await session.document.ink(targetPageID)
                let merged = PKDrawing(strokes: latest.strokes + fallbackStrokes)
                _ = session.document.updateInk([targetPageID: merged], actionName: actionName)
            }
            return
        }

        // 将视口坐标精准映射为目标 PKCanvasView 页面坐标（自动计入缩放、滚动、白板平移）
        let sampleA = pageCanvas.convert(CGPoint(x: 0, y: 0), from: pageStack.view)
        let sampleB = pageCanvas.convert(CGPoint(x: 100, y: 0), from: pageStack.view)
        let widthScale = max(0.2, min(4.0, hypot(sampleB.x - sampleA.x, sampleB.y - sampleA.y) / 100.0))

        let pkStrokes = Self.convertToPKStrokes(
            synthesized,
            pointTransform: { pt in pageCanvas.convert(pt, from: pageStack.view) },
            widthScale: widthScale
        )
        guard !pkStrokes.isEmpty else { return }

        // 若 Staging 覆盖层已上树则启动 120Hz 拟真书写动画；否则直接无等待进入静止栅栏落盘
        let stagingID = UUID()
        let hasVisibleOverlay = (stagingOverlayView.window != nil)
        let animDuration = hasVisibleOverlay
            ? stagingOverlayView.enqueueStaging(id: stagingID, strokes: synthesized)
            : 0

        Task { @MainActor [weak self, weak session, weak pageStack] in
            if hasVisibleOverlay && animDuration > 0 {
                // 等待拟真书写动画播完再过静止栅栏落盘，避免刚画一半突然跳变
                let waitNs = UInt64(max(0.16, animDuration) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: waitNs)
            }
            guard let self, let session, let pageStack else { return }
            self.enqueuePaperCommitWithRestFence(
                stagingID: stagingID,
                pkStrokes: pkStrokes,
                targetPageID: targetPageID,
                actionName: actionName,
                session: session,
                pageStack: pageStack
            )
        }
    }

    private func enqueuePaperCommitWithRestFence(
        stagingID: UUID,
        pkStrokes: [PKStroke],
        targetPageID: UUID,
        actionName: String,
        session: EditorSession,
        pageStack: PageStackController
    ) {
        pendingPaperBatches[targetPageID, default: []].append((stagingID, pkStrokes, actionName))
        guard !paperFenceScheduled.contains(targetPageID) else { return }
        paperFenceScheduled.insert(targetPageID)
        drainPaperQueueWhenAtRest(targetPageID: targetPageID, session: session, pageStack: pageStack)
    }

    private func drainPaperQueueWhenAtRest(
        targetPageID: UUID,
        session: EditorSession,
        pageStack: PageStackController
    ) {
        guard let pageIndex = session.document.index(of: targetPageID) else {
            // 页面已被删除，安全清理 Staging 动画层
            let dropped = pendingPaperBatches.removeValue(forKey: targetPageID) ?? []
            paperFenceScheduled.remove(targetPageID)
            for item in dropped { stagingOverlayView.removeStaging(id: item.stagingID) }
            return
        }

        if let canvas = pageStack.canvas(forPage: pageIndex) {
            if canvas.isInUse || canvas.canvasRest.isTouched {
                // 用户正在落笔或触碰画布：严格交由 OwlLuna 原生 CanvasRest 静止栅栏排队等待，绝不打断笔画！
                canvas.canvasRest.whenAtRest { [weak self, weak session, weak pageStack] in
                    guard let self, let session, let pageStack else { return }
                    self.drainPaperQueueWhenAtRest(targetPageID: targetPageID, session: session, pageStack: pageStack)
                }
                return
            }
        }

        let batches = pendingPaperBatches.removeValue(forKey: targetPageID) ?? []
        paperFenceScheduled.remove(targetPageID)
        guard !batches.isEmpty else { return }

        let allNewStrokes = batches.flatMap(\.strokes)
        let actionName = batches.last?.actionName ?? "AI 书写"

        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            // 提交瞬间读取最新笔迹做 Append-Only Delta Merge，并使用 PKDrawing(strokes:) 浅拷贝避开 PencilKit 版本回滚坑
            let latest = await session.document.ink(targetPageID)
            let merged = PKDrawing(strokes: latest.strokes + allNewStrokes)
            _ = session.document.updateInk([targetPageID: merged], actionName: actionName)
            for item in batches {
                self.stagingOverlayView.removeStaging(id: item.stagingID)
            }
            self.onStrokesCommitted?(allNewStrokes.count, actionName)
            if let currentID = session.shownPage?.id, currentID != targetPageID,
               let idx = session.document.index(of: targetPageID) {
                self.onCrossPageCommitNotice?("AI 笔迹已安全写入第 \(idx + 1) 页")
            }
        }
    }

    // MARK: 2. HTML 互动课件无冲突提交

    func stageAndCommitToHTML(
        synthesized: [SynthesizedStroke],
        controller: AnyObject,
        fallbackSceneKey: String,
        actionName: String = "AI 书写"
    ) {
        guard !synthesized.isEmpty else { return }
        let stagingID = UUID()
        let hasVisibleOverlay = (stagingOverlayView.window != nil)
        let animDuration = hasVisibleOverlay
            ? stagingOverlayView.enqueueStaging(id: stagingID, strokes: synthesized)
            : 0

        let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller)
        let targetSceneKey = delegate?.activeHTMLSceneKey ?? fallbackSceneKey

        let pkStrokes: [PKStroke]
        if let delegate {
            let p0 = delegate.convertHTMLViewportPointToContent(.zero)
            let p1 = delegate.convertHTMLViewportPointToContent(CGPoint(x: 100, y: 0))
            let widthScale = max(0.25, min(4.0, hypot(p1.x - p0.x, p1.y - p0.y) / 100.0))
            pkStrokes = Self.convertToPKStrokes(
                synthesized,
                pointTransform: { delegate.convertHTMLViewportPointToContent($0) },
                widthScale: widthScale
            )
        } else {
            pkStrokes = Self.convertToPKStrokes(synthesized, pointTransform: { $0 }, widthScale: 1.0)
        }

        Task { @MainActor [weak self, weak controller] in
            if hasVisibleOverlay && animDuration > 0 {
                let waitNs = UInt64(max(0.16, animDuration) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: waitNs)
            }
            guard let self, let controller else { return }
            self.pendingHTMLBatches.append((stagingID, targetSceneKey, pkStrokes, actionName))
            self.drainHTMLQueueWhenIdle(controller: controller)
        }
    }

    private func drainHTMLQueueWhenIdle(controller: AnyObject) {
        guard !pendingHTMLBatches.isEmpty else { return }
        guard let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else {
            // 尚未挂载 HTML 端粘合代理时保留 Staging 视觉预览 4 秒后清理，绝不崩溃
            htmlFenceTask?.cancel()
            htmlFenceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4.0))
                guard let self, !Task.isCancelled else { return }
                let batches = self.pendingHTMLBatches
                self.pendingHTMLBatches.removeAll()
                for item in batches { self.stagingOverlayView.removeStaging(id: item.stagingID) }
            }
            return
        }

        if delegate.isUserActivelyWritingOnHTML {
            htmlFenceTask?.cancel()
            htmlFenceTask = Task { @MainActor [weak self, weak controller] in
                try? await Task.sleep(for: .milliseconds(120))
                guard let self, let controller, !Task.isCancelled else { return }
                self.drainHTMLQueueWhenIdle(controller: controller)
            }
            return
        }

        let batches = pendingHTMLBatches
        pendingHTMLBatches.removeAll()
        let grouped = Dictionary(grouping: batches, by: \.sceneKey)
        for (sceneKey, items) in grouped {
            let strokes = items.flatMap(\.strokes)
            let name = items.last?.actionName ?? "AI 书写"
            if delegate.commitAIHTMLStrokes(strokes, targetSceneKey: sceneKey, actionName: name) {
                onStrokesCommitted?(strokes.count, name)
            }
            for item in items {
                stagingOverlayView.removeStaging(id: item.stagingID)
            }
        }
    }

    // MARK: 2B. 可揭开便签（Sticky Note）高清原生手写笔迹创建与续写提交

    /// 在纸张 / PDF 端创建可揭开便签并原子写入高清中文 + 数学公式原生 `PKStroke`（一步可撤销，零裁切）。
    @discardableResult
    func createStickyNoteOnPaper(
        inViewportRect viewportRect: CGRect,
        title: String?,
        style: StickyNotePaperStyle,
        text: String?,
        colorHex: String?,
        fontSizePt: CGFloat,
        tool: RealtimeInkTool = .pen,
        lineWidth: Double? = nil,
        session: EditorSession
    ) -> (noteID: UUID?, strokeCount: Int) {
        let contentScale = resolvePaperViewportToContentScale(session: session)
        let localBodyWidth = min(
            max(viewportRect.width * contentScale, StickyNoteAnnotation.minSize.width),
            StickyNoteAnnotation.maxWidth
        )
        let localBodyHeight = max(
            StickyNoteAnnotation.minSize.height - StickyNoteAnnotation.headerHeight,
            viewportRect.height * contentScale - StickyNoteAnnotation.headerHeight
        )
        let cleanText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let localPKStrokes: [PKStroke]
        var adjustedViewportRect = viewportRect

        if !cleanText.isEmpty {
            // `.localBody` 原点 (0,0) 已位于 32pt 顶栏压条正下方，故 headerHeight 传 0
            let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
                text: cleanText,
                noteRect: CGRect(x: 0, y: 0, width: localBodyWidth, height: localBodyHeight),
                headerHeight: 0,
                contentInsets: (12, 16, 16, 16),
                fontSizePt: fontSizePt,
                colorHex: colorHex,
                tool: tool,
                lineWidth: lineWidth,
                maxNoteHeight: StickyNoteAnnotation.maxHeight - StickyNoteAnnotation.headerHeight
            )
            localPKStrokes = Self.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
            let neededViewportH = (synth.finalNoteRect.height + StickyNoteAnnotation.headerHeight) / max(contentScale, 0.25)
            adjustedViewportRect.size.height = max(adjustedViewportRect.height, neededViewportH)
        } else {
            localPKStrokes = []
        }

        let createdID = session.createStickyNote(
            inViewportRect: adjustedViewportRect,
            title: title,
            style: style,
            typedText: "",
            author: .skydive,
            initialLocalStrokes: localPKStrokes,
            autoExpandHeight: true
        )
        if createdID != nil && !localPKStrokes.isEmpty {
            onStrokesCommitted?(localPKStrokes.count, "AI 便签书写")
        }
        return (createdID, localPKStrokes.count)
    }

    /// 在纸张 / PDF 端创建可揭开便签并在其内部局部画布直接绘制简图/坐标系。
    @discardableResult
    func createStickyNoteWithDiagramOnPaper(
        inViewportRect viewportRect: CGRect,
        title: String?,
        style: StickyNotePaperStyle,
        diagramAction: RealtimeCanvasAction,
        typography: SpatialLayoutDirective.Typography?,
        session: EditorSession
    ) -> (noteID: UUID?, strokeCount: Int) {
        let contentScale = resolvePaperViewportToContentScale(session: session)
        let localBodyWidth = min(
            max(viewportRect.width * contentScale, StickyNoteAnnotation.minSize.width),
            StickyNoteAnnotation.maxWidth
        )
        let localBodyHeight = max(
            StickyNoteAnnotation.minSize.height - StickyNoteAnnotation.headerHeight,
            viewportRect.height * contentScale - StickyNoteAnnotation.headerHeight
        )
        let synth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagramAction,
            noteRect: CGRect(x: 0, y: 0, width: localBodyWidth, height: localBodyHeight),
            headerHeight: 0,
            contentInsets: (12, 16, 16, 16),
            typography: typography
        )
        let localPKStrokes = Self.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
        var adjustedViewportRect = viewportRect
        let neededViewportH = (synth.finalNoteRect.height + StickyNoteAnnotation.headerHeight) / max(contentScale, 0.25)
        adjustedViewportRect.size.height = max(adjustedViewportRect.height, neededViewportH)

        let createdID = session.createStickyNote(
            inViewportRect: adjustedViewportRect,
            title: title,
            style: style,
            typedText: "",
            author: .skydive,
            initialLocalStrokes: localPKStrokes,
            autoExpandHeight: true
        )
        if createdID != nil && !localPKStrokes.isEmpty {
            onStrokesCommitted?(localPKStrokes.count, "AI 便签绘图")
        }
        return (createdID, localPKStrokes.count)
    }

    /// 向纸张 / PDF 端已有便签续写下一步高清手写笔迹（紧接 `contentInkMaxY` 下方自动折行并自适应增高）。
    @discardableResult
    func appendToStickyNoteOnPaper(
        target: StickyNoteViewportSummary,
        text: String,
        colorHex: String?,
        fontSizePt: CGFloat,
        tool: RealtimeInkTool = .pen,
        lineWidth: Double? = nil,
        session: EditorSession
    ) -> (ok: Bool, strokeCount: Int) {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return (false, 0) }
        let startY: CGFloat = target.contentInkMaxY > 1.0 ? (target.contentInkMaxY + 14.0) : 12.0
        let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: cleanText,
            noteRect: CGRect(origin: .zero, size: target.writableSize),
            headerHeight: 0,
            contentInsets: (12, 16, 16, 16),
            startYOffset: startY,
            fontSizePt: fontSizePt,
            colorHex: colorHex,
            tool: tool,
            lineWidth: lineWidth,
            maxNoteHeight: StickyNoteAnnotation.maxHeight - StickyNoteAnnotation.headerHeight
        )
        let pkStrokes = Self.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
        guard !pkStrokes.isEmpty else { return (false, 0) }
        let ok = session.appendStrokesToStickyNote(
            pkStrokes,
            stickyNoteID: target.id,
            coordinateSpace: .localBody,
            autoExpandHeight: true,
            actionName: "AI 便签续写"
        )
        if ok {
            onStrokesCommitted?(pkStrokes.count, "AI 便签续写")
        }
        return (ok, ok ? pkStrokes.count : 0)
    }

    /// 向纸张 / PDF 端已有便签内部局部画布追加简图或坐标系（紧接 `contentInkMaxY` 下方并自动增高）。
    @discardableResult
    func appendDiagramToStickyNoteOnPaper(
        target: StickyNoteViewportSummary,
        diagramAction: RealtimeCanvasAction,
        typography: SpatialLayoutDirective.Typography?,
        session: EditorSession
    ) -> (ok: Bool, strokeCount: Int) {
        let startY: CGFloat = target.contentInkMaxY > 1.0 ? (target.contentInkMaxY + 14.0) : 12.0
        let synth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagramAction,
            noteRect: CGRect(origin: .zero, size: target.writableSize),
            headerHeight: 0,
            contentInsets: (12, 16, 16, 16),
            startYOffset: startY,
            typography: typography
        )
        let pkStrokes = Self.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
        guard !pkStrokes.isEmpty else { return (false, 0) }
        let ok = session.appendStrokesToStickyNote(
            pkStrokes,
            stickyNoteID: target.id,
            coordinateSpace: .localBody,
            autoExpandHeight: true,
            actionName: "AI 便签绘图"
        )
        if ok {
            onStrokesCommitted?(pkStrokes.count, "AI 便签绘图")
        }
        return (ok, ok ? pkStrokes.count : 0)
    }

    /// 在 HTML 互动课件端创建可揭开便签并原子写入高清中文 + 数学公式原生 `PKStroke`（一步可撤销，零裁切）。
    @discardableResult
    func createStickyNoteOnHTML(
        inViewportRect viewportRect: CGRect,
        title: String?,
        style: StickyNotePaperStyle,
        text: String?,
        colorHex: String?,
        fontSizePt: CGFloat,
        tool: RealtimeInkTool = .pen,
        lineWidth: Double? = nil,
        controller: HTMLCoursewareWorkspaceController
    ) -> (noteID: UUID?, strokeCount: Int) {
        let contentScale = resolveHTMLViewportToContentScale(controller: controller)
        let localBodyWidth = min(
            max(viewportRect.width * contentScale, StickyNoteAnnotation.minSize.width),
            StickyNoteAnnotation.maxWidth
        )
        let localBodyHeight = max(
            StickyNoteAnnotation.minSize.height - StickyNoteAnnotation.headerHeight,
            viewportRect.height * contentScale - StickyNoteAnnotation.headerHeight
        )
        let cleanText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let localPKStrokes: [PKStroke]
        var adjustedViewportRect = viewportRect

        if !cleanText.isEmpty {
            let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
                text: cleanText,
                noteRect: CGRect(x: 0, y: 0, width: localBodyWidth, height: localBodyHeight),
                headerHeight: 0,
                contentInsets: (12, 16, 16, 16),
                fontSizePt: fontSizePt,
                colorHex: colorHex,
                tool: tool,
                lineWidth: lineWidth,
                maxNoteHeight: StickyNoteAnnotation.maxHeight - StickyNoteAnnotation.headerHeight
            )
            localPKStrokes = Self.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
            let neededViewportH = (synth.finalNoteRect.height + StickyNoteAnnotation.headerHeight) / max(contentScale, 0.25)
            adjustedViewportRect.size.height = max(adjustedViewportRect.height, neededViewportH)
        } else {
            localPKStrokes = []
        }

        let createdID = controller.createStickyNote(
            inViewportRect: adjustedViewportRect,
            title: title,
            style: style,
            typedText: "",
            author: .skydive,
            initialLocalStrokes: localPKStrokes,
            autoExpandHeight: true
        )
        if createdID != nil && !localPKStrokes.isEmpty {
            onStrokesCommitted?(localPKStrokes.count, "AI 便签书写")
        }
        return (createdID, localPKStrokes.count)
    }

    /// 在 HTML 互动课件端创建可揭开便签并在其内部局部画布直接绘制简图/坐标系。
    @discardableResult
    func createStickyNoteWithDiagramOnHTML(
        inViewportRect viewportRect: CGRect,
        title: String?,
        style: StickyNotePaperStyle,
        diagramAction: RealtimeCanvasAction,
        typography: SpatialLayoutDirective.Typography?,
        controller: HTMLCoursewareWorkspaceController
    ) -> (noteID: UUID?, strokeCount: Int) {
        let contentScale = resolveHTMLViewportToContentScale(controller: controller)
        let localBodyWidth = min(
            max(viewportRect.width * contentScale, StickyNoteAnnotation.minSize.width),
            StickyNoteAnnotation.maxWidth
        )
        let localBodyHeight = max(
            StickyNoteAnnotation.minSize.height - StickyNoteAnnotation.headerHeight,
            viewportRect.height * contentScale - StickyNoteAnnotation.headerHeight
        )
        let synth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagramAction,
            noteRect: CGRect(x: 0, y: 0, width: localBodyWidth, height: localBodyHeight),
            headerHeight: 0,
            contentInsets: (12, 16, 16, 16),
            typography: typography
        )
        let localPKStrokes = Self.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
        var adjustedViewportRect = viewportRect
        let neededViewportH = (synth.finalNoteRect.height + StickyNoteAnnotation.headerHeight) / max(contentScale, 0.25)
        adjustedViewportRect.size.height = max(adjustedViewportRect.height, neededViewportH)

        let createdID = controller.createStickyNote(
            inViewportRect: adjustedViewportRect,
            title: title,
            style: style,
            typedText: "",
            author: .skydive,
            initialLocalStrokes: localPKStrokes,
            autoExpandHeight: true
        )
        if createdID != nil && !localPKStrokes.isEmpty {
            onStrokesCommitted?(localPKStrokes.count, "AI 便签绘图")
        }
        return (createdID, localPKStrokes.count)
    }

    /// 向 HTML 互动课件端已有便签续写下一步高清手写笔迹（紧接 `contentInkMaxY` 下方自动折行并自适应增高）。
    @discardableResult
    func appendToStickyNoteOnHTML(
        target: StickyNoteViewportSummary,
        text: String,
        colorHex: String?,
        fontSizePt: CGFloat,
        tool: RealtimeInkTool = .pen,
        lineWidth: Double? = nil,
        controller: HTMLCoursewareWorkspaceController
    ) -> (ok: Bool, strokeCount: Int) {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return (false, 0) }
        let startY: CGFloat = target.contentInkMaxY > 1.0 ? (target.contentInkMaxY + 14.0) : 12.0
        let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: cleanText,
            noteRect: CGRect(origin: .zero, size: target.writableSize),
            headerHeight: 0,
            contentInsets: (12, 16, 16, 16),
            startYOffset: startY,
            fontSizePt: fontSizePt,
            colorHex: colorHex,
            tool: tool,
            lineWidth: lineWidth,
            maxNoteHeight: StickyNoteAnnotation.maxHeight - StickyNoteAnnotation.headerHeight
        )
        let pkStrokes = Self.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
        guard !pkStrokes.isEmpty else { return (false, 0) }
        let ok = controller.appendStrokesToStickyNote(
            pkStrokes,
            stickyNoteID: target.id,
            coordinateSpace: .localBody,
            autoExpandHeight: true,
            actionName: "AI 便签续写"
        )
        if ok {
            onStrokesCommitted?(pkStrokes.count, "AI 便签续写")
        }
        return (ok, ok ? pkStrokes.count : 0)
    }

    /// 向 HTML 互动课件端已有便签内部局部画布追加简图或坐标系（紧接 `contentInkMaxY` 下方并自动增高）。
    @discardableResult
    func appendDiagramToStickyNoteOnHTML(
        target: StickyNoteViewportSummary,
        diagramAction: RealtimeCanvasAction,
        typography: SpatialLayoutDirective.Typography?,
        controller: HTMLCoursewareWorkspaceController
    ) -> (ok: Bool, strokeCount: Int) {
        let startY: CGFloat = target.contentInkMaxY > 1.0 ? (target.contentInkMaxY + 14.0) : 12.0
        let synth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagramAction,
            noteRect: CGRect(origin: .zero, size: target.writableSize),
            headerHeight: 0,
            contentInsets: (12, 16, 16, 16),
            startYOffset: startY,
            typography: typography
        )
        let pkStrokes = Self.convertToPKStrokes(synth.strokes, pointTransform: { $0 }, widthScale: 1.0)
        guard !pkStrokes.isEmpty else { return (false, 0) }
        let ok = controller.appendStrokesToStickyNote(
            pkStrokes,
            stickyNoteID: target.id,
            coordinateSpace: .localBody,
            autoExpandHeight: true,
            actionName: "AI 便签绘图"
        )
        if ok {
            onStrokesCommitted?(pkStrokes.count, "AI 便签绘图")
        }
        return (ok, ok ? pkStrokes.count : 0)
    }

    private func resolvePaperViewportToContentScale(session: EditorSession) -> CGFloat {
        guard let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded,
              session.document.pages.indices.contains(session.currentPage),
              let pageCanvas = pageStack.canvas(forPage: session.currentPage) else {
            return 1.0
        }
        let page = session.document.pages[session.currentPage]
        let rectInView = pageCanvas.convert(pageCanvas.bounds, to: pageStack.view)
        guard rectInView.width > 10, page.sheetSize.width > 10 else { return 1.0 }
        return max(0.25, min(4.0, page.sheetSize.width / rectInView.width))
    }

    private func resolveHTMLViewportToContentScale(controller: HTMLCoursewareWorkspaceController) -> CGFloat {
        guard let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else {
            return 1.0
        }
        let p0 = delegate.convertHTMLViewportPointToContent(.zero)
        let p1 = delegate.convertHTMLViewportPointToContent(CGPoint(x: 100, y: 0))
        return max(0.25, min(4.0, hypot(p1.x - p0.x, p1.y - p0.y) / 100.0))
    }

    func reset() {
        htmlFenceTask?.cancel()
        htmlFenceTask = nil
        pendingPaperBatches.removeAll()
        paperFenceScheduled.removeAll()
        pendingHTMLBatches.removeAll()
        stagingOverlayView.clearAll()
    }

    // MARK: 3. 100% 同源原生 PKStroke 转换器

    static func convertToPKStrokes(
        _ synthesized: [SynthesizedStroke],
        pointTransform: (CGPoint) -> CGPoint,
        widthScale: CGFloat
    ) -> [PKStroke] {
        let baseDate = Date()
        return synthesized.enumerated().compactMap { index, stroke -> PKStroke? in
            guard !stroke.points.isEmpty else { return nil }
            let inkType: PKInk.InkType
            switch stroke.tool {
            case .pen, .monoline, .dashed:
                inkType = .monoline
            case .fountainPen:
                inkType = .fountainPen
            case .pencil:
                inkType = .pencil
            case .marker, .highlighter:
                inkType = .marker
            }
            // 与 InkBridge CanvasStrokeEngine 严格保持一致：PKInk.color 存 alpha=1 纯色，真实透明度存入 PKStrokePoint.opacity
            let pureColor = (InkColor(hex: stroke.colorHex)?.uiColor ?? UIColor(red: 0.118, green: 0.310, blue: 0.722, alpha: 1.0))
                .withAlphaComponent(1.0)
            let ink = PKInk(inkType, color: pureColor)

            let controlPoints: [PKStrokePoint] = stroke.points.map { pt in
                let mappedLocation = pointTransform(pt.location)
                let scaledSize = CGSize(
                    width: max(0.6, pt.size.width * widthScale),
                    height: max(0.6, pt.size.height * widthScale)
                )
                return PKStrokePoint(
                    location: mappedLocation,
                    timeOffset: pt.timeOffset,
                    size: scaledSize,
                    opacity: pt.opacity,
                    force: pt.force,
                    azimuth: pt.azimuth,
                    altitude: .pi * 0.42
                )
            }
            let path = PKStrokePath(
                controlPoints: controlPoints,
                creationDate: baseDate.addingTimeInterval(Double(index) * 0.001)
            )
            return PKStroke(ink: ink, path: path, transform: .identity)
        }
    }
}
