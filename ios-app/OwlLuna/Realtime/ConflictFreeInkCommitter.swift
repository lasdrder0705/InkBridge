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
    func visibleLivePolygons(staged: [PKStroke]) -> [LiveVoicePolygon]
    func visibleLivePlots(staged: [PKStroke]) -> [LiveVoicePlot]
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
    /// 使用原生橡皮擦真实擦除笔迹（区域/路径/上一组/仅清空 AI 临时笔迹/全部，单步可撤销）。
    func eraseHTMLInk(
        _ command: EraseInkCommand,
        lastAIStrokeCount: Int,
        aiStrokeCreationDates: Set<Date>
    ) async -> (ok: Bool, detail: String, erasedCount: Int)
    /// 调用墨页工具箱原生实体能力（胶带、可编辑文本框、套索删改移、直尺、切换画笔样式）。
    func performHTMLToolboxAction(_ command: ToolboxActionCommand) async -> (ok: Bool, detail: String)
    /// 原子增量追加一组 AI 合成的原生 `PKStroke` 到目标 `sceneKey`（内部走 `commitIncrementalStrokes` 自动完成多滚动窗格锚定 + 单步撤销）。
    @discardableResult
    func commitAIHTMLStrokes(_ strokes: [PKStroke], targetSceneKey: String, actionName: String, replacing: Set<Date>) -> Bool

    // MARK: Wave A/B 扩展工具桥接（默认实现保障未触碰的 HTMLCoursewareWorkspace.swift 在 Wave A 零报错编译）

    func deleteHTMLStickyNote(id stickyNoteID: UUID?) -> UUID?
    func deleteAllHTMLStickyNotes() -> Int
    func moveHTMLStickyNote(id stickyNoteID: UUID?, toViewportRect viewportRect: CGRect) -> Bool
    func updateHTMLStickyNoteMetadata(id stickyNoteID: UUID?, title: String?, style: StickyNotePaperStyle?) -> Bool
    func performHTMLLassoAction(_ command: LassoActionCommand) async -> (ok: Bool, detail: String, extra: [String: String])
    func performHTMLEntityAction(_ command: CanvasEntityActionCommand) async -> (ok: Bool, detail: String)
    func moveHTMLAIStrokes(creationDates: Set<Date>, deltaInContent: CGPoint, actionName: String) -> Bool
    func deleteHTMLAIStrokes(creationDates: Set<Date>, actionName: String) -> Int
    func survivingHTMLStrokeDates() -> Set<Date>?
    func forwardHTMLLaserToExternalDisplay(viewportPoint: CGPoint?)
}

extension HTMLLiveInkCommitDelegate {
    func deleteHTMLStickyNote(id stickyNoteID: UUID?) -> UUID? { nil }
    func deleteAllHTMLStickyNotes() -> Int { 0 }
    func moveHTMLStickyNote(id stickyNoteID: UUID?, toViewportRect viewportRect: CGRect) -> Bool { false }
    func updateHTMLStickyNoteMetadata(id stickyNoteID: UUID?, title: String?, style: StickyNotePaperStyle?) -> Bool { false }
    func performHTMLLassoAction(_ command: LassoActionCommand) async -> (ok: Bool, detail: String, extra: [String: String]) {
        (false, "HTML 扩展套索桥接等待绑定", [:])
    }
    func performHTMLEntityAction(_ command: CanvasEntityActionCommand) async -> (ok: Bool, detail: String) {
        (false, "HTML 实体管理桥接等待绑定")
    }
    func moveHTMLAIStrokes(creationDates: Set<Date>, deltaInContent: CGPoint, actionName: String) -> Bool { false }
    func deleteHTMLAIStrokes(creationDates: Set<Date>, actionName: String) -> Int { 0 }
    func survivingHTMLStrokeDates() -> Set<Date>? { nil }
    func forwardHTMLLaserToExternalDisplay(viewportPoint: CGPoint?) {}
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
        let strokeDurations: [CFTimeInterval]
        let currentProjection: (@MainActor () -> CGAffineTransform?)?
        let totalDuration: CFTimeInterval
        let adaptsForDarkCanvas: Bool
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

    /// 传入点始终属于画布视口。只在绘制预览/手势反馈时转换为 SwiftUI 覆盖层坐标。
    weak var viewportSource: UIView?

    var viewportTransform: CGAffineTransform {
        guard let source = viewportSource, let window, source.window === window else { return .identity }
        let origin = convert(CGPoint.zero, from: source)
        let x = convert(CGPoint(x: 100, y: 0), from: source)
        let y = convert(CGPoint(x: 0, y: 100), from: source)
        return CGAffineTransform(a: (x.x - origin.x) / 100, b: (x.y - origin.y) / 100,
                                 c: (y.x - origin.x) / 100, d: (y.y - origin.y) / 100,
                                 tx: origin.x, ty: origin.y)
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
    func enqueueStaging(
        id: UUID,
        strokes: [SynthesizedStroke],
        adaptsForDarkCanvas: Bool = false,
        currentProjection: (@MainActor () -> CGAffineTransform?)? = nil
    ) -> TimeInterval {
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
            strokeDurations: rawDurations.map { max(0.045, $0 * speedScale) },
            currentProjection: currentProjection,
            totalDuration: totalDuration,
            adaptsForDarkCanvas: adaptsForDarkCanvas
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

    static func relativeLuminance(of color: UIColor) -> CGFloat {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return 0.5 }
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    static func adaptInkColorForDarkCanvasIfNeeded(_ baseColor: UIColor, isHighlighter: Bool) -> UIColor {
        guard !isHighlighter, relativeLuminance(of: baseColor) < 0.22 else {
            return baseColor
        }
        let converted = PKInkingTool.convertColor(baseColor, from: .light, to: .dark)
        if relativeLuminance(of: converted) >= 0.35 {
            return converted
        }
        return UIColor(red: 0.957, green: 0.945, blue: 0.918, alpha: 1.0)
    }

    private static func resolvedStagingColor(
        hex: String,
        opacity: CGFloat,
        tool: RealtimeInkTool,
        adaptsForDarkCanvas: Bool
    ) -> UIColor {
        let base = InkColor(hex: hex)?.uiColor ?? UIColor.systemBlue
        let isHighlighter = (tool == .marker || tool == .highlighter)
        let effective = adaptsForDarkCanvas
            ? adaptInkColorForDarkCanvasIfNeeded(base, isHighlighter: isHighlighter)
            : base
        return effective.withAlphaComponent(opacity)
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
        ctx.concatenate(viewportTransform)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for batch in batches {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            if let projection = batch.currentProjection {
                guard let transform = projection() else { continue }
                ctx.concatenate(transform)
            }
            let elapsed = now - batch.startTime
            for (idx, stroke) in batch.strokes.enumerated() {
                let startOffset = batch.strokeStartOffsets[idx]
                guard elapsed >= startOffset, !stroke.points.isEmpty else { continue }
                let localElapsed = elapsed - startOffset
                let dur = batch.strokeDurations[idx]
                let progress = min(max(localElapsed / dur, 0.0), 1.0)
                let visibleCount = max(1, Int((Double(stroke.points.count) * progress).rounded(.up)))

                let color = Self.resolvedStagingColor(
                    hex: stroke.colorHex,
                    opacity: stroke.opacity,
                    tool: stroke.tool,
                    adaptsForDarkCanvas: batch.adaptsForDarkCanvas
                )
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
    private(set) var plotInk = LiveVoicePlotInkIndex()
    /// 会话级 AI 落墨对象台账（登记每一项 AI 写入的短 ID `AI1/AI2...`、文案、内容系包围盒与精确 `PKStroke` 时间指纹）。
    var itemRegistry = CommittedAIItemRegistry()

    /// 纸张端待提交队列（按 `pageID` 隔离，并发写入排队串行合并）。
    private var pendingPaperBatches: [UUID: [(stagingID: UUID, strokes: [PKStroke], actionName: String)]] = [:]
    private var paperFenceScheduled: Set<UUID> = []

    // 动画进行中的笔画也可被同一轮的构造命令引用。清场会同时取消尚未入队的批次。
    private var animatingPaper: [UUID: (page: UUID, strokes: [PKStroke], actionName: String)] = [:]
    private var animatingPaperOrder: [UUID] = []
    private var animatingHTML: [UUID: (scene: String, strokes: [PKStroke], actionName: String)] = [:]
    private var animatingHTMLOrder: [UUID] = []

    var hasPendingCommits: Bool {
        !animatingPaper.isEmpty || !pendingPaperBatches.isEmpty || !animatingHTML.isEmpty || !pendingHTMLBatches.isEmpty
    }

    func stagedStrokes(page: UUID) -> [PKStroke] {
        animatingPaper.values.filter { $0.page == page }.flatMap(\.strokes)
            + (pendingPaperBatches[page] ?? []).flatMap(\.strokes)
    }

    func stagedStrokes(scene: String) -> [PKStroke] {
        animatingHTML.values.filter { $0.scene == scene }.flatMap(\.strokes)
            + pendingHTMLBatches.filter { $0.sceneKey == scene }.flatMap(\.strokes)
    }

    /// HTML 端待提交队列（当用户正在落笔时挂起等待抬笔）。
    private var pendingHTMLBatches: [(stagingID: UUID, sceneKey: String, strokes: [PKStroke], actionName: String)] = []
    private var htmlFenceTask: Task<Void, Never>?

    /// 记录本会话内由 AI 成功落盘的 `PKStroke.path.creationDate` 指纹（按纸张 `pageID` / HTML `sceneKey` 隔离），
    /// 供 `erase_ink(target: "ai_all")` 精准清除 AI 临时笔迹并 100% 保留用户自己的手写内容。
    private var committedAIStrokeDatesByPage: [UUID: Set<Date>] = [:]
    private var committedAIStrokeDatesByHTMLScene: [String: Set<Date>] = [:]
    /// 单调递增毫秒时间戳种子，确保同一会话内每条 AI 笔迹的 `creationDate` 严格唯一且无浮点精度抖动。
    private static var lastAICreationSeedMs: Int64 = 0

    /// 查询指定纸张页在本会话内由 AI 写入的笔迹时间指纹集合。
    func aiStrokeCreationDates(forPageID pageID: UUID) -> Set<Date> {
        committedAIStrokeDatesByPage[pageID] ?? []
    }

    /// 查询指定 HTML 场景在本会话内由 AI 写入的笔迹时间指纹集合。
    func aiStrokeCreationDates(forHTMLScene sceneKey: String) -> Set<Date> {
        committedAIStrokeDatesByHTMLScene[sceneKey] ?? []
    }

    /// 取消指定纸张页尚未落盘的 AI 挂起动画批次，防止清场后旧笔迹延迟落地。
    func cancelPendingPaperAIStrokes(forPageID pageID: UUID) {
        for (id, batch) in animatingPaper where batch.page == pageID {
            animatingPaper[id] = nil
            animatingPaperOrder.removeAll { $0 == id }
            stagingOverlayView.removeStaging(id: id)
        }
        let dropped = pendingPaperBatches.removeValue(forKey: pageID) ?? []
        paperFenceScheduled.remove(pageID)
        for item in dropped {
            stagingOverlayView.removeStaging(id: item.stagingID)
        }
    }

    /// 取消指定 HTML 场景尚未落盘的 AI 挂起动画批次。
    func cancelPendingHTMLAIStrokes(forHTMLScene sceneKey: String) {
        for (id, batch) in animatingHTML where batch.scene == sceneKey {
            animatingHTML[id] = nil
            animatingHTMLOrder.removeAll { $0 == id }
            stagingOverlayView.removeStaging(id: id)
        }
        let dropped = pendingHTMLBatches.filter { $0.sceneKey == sceneKey }
        pendingHTMLBatches.removeAll { $0.sceneKey == sceneKey }
        for item in dropped {
            stagingOverlayView.removeStaging(id: item.stagingID)
        }
    }

    /// 多步动作屏障：在执行翻页、擦除、套索或撤销前，立即将所有在途纸张动画批次推进落盘，
    /// 避免旧页预览残留或后续擦除/套索读不到刚画好的笔迹。
    func flushPendingPaperCommits(for session: EditorSession, timeoutSeconds: TimeInterval = 0.8) async {
        guard let pageStack = session.canvas as? PageStackController else { return }
        let orderedIDs = animatingPaperOrder
        for stagingID in orderedIDs {
            guard let batch = animatingPaper.removeValue(forKey: stagingID) else { continue }
            animatingPaperOrder.removeAll { $0 == stagingID }
            pendingPaperBatches[batch.page, default: []].append((stagingID, batch.strokes, batch.actionName))
        }
        let deadline = Date().addingTimeInterval(max(0.05, timeoutSeconds))
        while !pendingPaperBatches.isEmpty && Date() < deadline && !Task.isCancelled {
            let pageIDs = Array(pendingPaperBatches.keys)
            for pageID in pageIDs {
                if session.document.loadedInk(pageID) == nil {
                    _ = await session.document.ink(pageID)
                }
                drainPaperQueueWhenAtRest(
                    targetPageID: pageID,
                    session: session,
                    pageStack: pageStack,
                    scheduleRetryIfBusy: false
                )
            }
            if !pendingPaperBatches.isEmpty {
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        // 若超时后用户仍在书写导致仍有未落盘批次，每页仅确保挂接唯一一个静止栅栏重试任务，避免轮询循环放大并发 Task。
        for pageID in Array(pendingPaperBatches.keys) {
            guard !paperFenceScheduled.contains(pageID) else { continue }
            paperFenceScheduled.insert(pageID)
            drainPaperQueueWhenAtRest(
                targetPageID: pageID,
                session: session,
                pageStack: pageStack,
                scheduleRetryIfBusy: true
            )
        }
    }

    /// 多步动作屏障：在执行 HTML 切页、滚动、擦除或套索前，立即将所有在途 HTML 动画批次落盘到原归属场景并清除预览，
    /// 彻底避免旧页动画幽灵浮在新页上或跨页竞态。
    func flushPendingHTMLCommits(for controller: AnyObject, timeoutSeconds: TimeInterval = 0.8) async {
        let orderedIDs = animatingHTMLOrder
        for stagingID in orderedIDs {
            guard let batch = animatingHTML.removeValue(forKey: stagingID) else { continue }
            animatingHTMLOrder.removeAll { $0 == stagingID }
            pendingHTMLBatches.append((stagingID, batch.scene, batch.strokes, batch.actionName))
        }
        guard HTMLLiveInkCommitRegistry.shared.delegate(for: controller) != nil else {
            drainHTMLQueueWhenIdle(controller: controller)
            return
        }
        drainHTMLQueueWhenIdle(controller: controller)
        let deadline = Date().addingTimeInterval(max(0.05, timeoutSeconds))
        while !pendingHTMLBatches.isEmpty && Date() < deadline && !Task.isCancelled {
            guard HTMLLiveInkCommitRegistry.shared.delegate(for: controller) != nil else {
                drainHTMLQueueWhenIdle(controller: controller)
                return
            }
            try? await Task.sleep(for: .milliseconds(25))
            drainHTMLQueueWhenIdle(controller: controller)
        }
    }

    /// 清空指定纸张页已记录的 AI 笔迹指纹（在 `erase_ink(ai_all / all)` 完成后调用）。
    func clearTrackedAIStrokes(forPageID pageID: UUID) {
        committedAIStrokeDatesByPage.removeValue(forKey: pageID)
        itemRegistry.removeAll(onPaperPageID: pageID)
    }

    /// 清空指定 HTML 场景已记录的 AI 笔迹指纹。
    func clearTrackedAIStrokes(forHTMLScene sceneKey: String) {
        committedAIStrokeDatesByHTMLScene.removeValue(forKey: sceneKey)
        itemRegistry.removeAll(onHTMLSceneKey: sceneKey)
    }

    private func recordCommittedAIStrokes(_ strokes: [PKStroke], forPageID pageID: UUID) {
        guard !strokes.isEmpty else { return }
        var set = committedAIStrokeDatesByPage[pageID] ?? []
        for s in strokes { set.insert(s.path.creationDate) }
        committedAIStrokeDatesByPage[pageID] = set
    }

    private func recordCommittedAIStrokes(_ strokes: [PKStroke], forHTMLScene sceneKey: String) {
        guard !strokes.isEmpty else { return }
        var set = committedAIStrokeDatesByHTMLScene[sceneKey] ?? []
        for s in strokes { set.insert(s.path.creationDate) }
        committedAIStrokeDatesByHTMLScene[sceneKey] = set
    }

    /// 最近一次异步跨页写入通知文案（如“已在第 2 页写入”）。
    var onCrossPageCommitNotice: ((String) -> Void)?
    /// 真实 `PKStroke` 安全落盘完成回调（用于实时提示“已落笔”）。
    var onStrokesCommitted: ((_ strokeCount: Int, _ actionName: String) -> Void)?

    // MARK: 1. 纸张 / PDF / 无限白板无冲突提交

    /// 供 `stageAndCommitToPaper` / `stageAndCommitToHTML` 登记台账的可选元数据。
    struct CommittedItemRegistrationSpec {
        let kind: CommittedAIItem.Kind
        let text: String
        let colorHex: String?
        let fontSizePt: Double?
        let tool: RealtimeInkTool?
        let verticalAlign: WriteInkVerticalAlign?
        let turnID: Int
    }

    @discardableResult
    func stageAndCommitToPaper(
        synthesized: [SynthesizedStroke],
        session: EditorSession,
        actionName: String = "AI 书写",
        targetPageIndex: Int? = nil,
        plot: DrawAxesPlotCommand? = nil,
        captions: [String: Range<Int>] = [:],
        registration: CommittedItemRegistrationSpec? = nil,
        registeredItemOut: ((CommittedAIItem) -> Void)? = nil
    ) -> Bool {
        guard !synthesized.isEmpty, !session.document.isReadOnly,
              let pageStack = session.canvas as? PageStackController, pageStack.isViewLoaded else {
            return false
        }
        stagingOverlayView.viewportSource = pageStack.view
        let hasVisibleOverlay = stagingOverlayView.window != nil && stagingOverlayView.window === pageStack.view.window
        let unionBounds = synthesized.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let hitCenter = CGPoint(x: unionBounds.midX, y: unionBounds.midY)
        guard !unionBounds.isNull,
              let pageIndex = targetPageIndex ?? pageStack.liveVoiceTargetPageIndex(
                forViewportPoint: hitCenter, fallbackPageIndex: session.currentPage
              ), session.document.pages.indices.contains(pageIndex),
              let localBounds = pageStack.convertViewportRectToPage(unionBounds, pageIndex: pageIndex),
              CGRect(origin: .zero, size: session.document.pages[pageIndex].size)
                .insetBy(dx: -0.1, dy: -0.1).contains(localBounds),
              let origin = pageStack.convertViewportPointToPage(.zero, pageIndex: pageIndex),
              let axis = pageStack.convertViewportPointToPage(CGPoint(x: 100, y: 0), pageIndex: pageIndex)
        else { return false }
        let targetPage = session.document.pages[pageIndex]
        let targetPageID = targetPage.id
        let pageIsDark = targetPage.isDark(night: pageStack.isNightActive)
        // 炭黑纸张（.charcoal）底色为深色但 PKCanvasView 运行在 .light 外观下不会自动反色，需显式将深黑墨水转为柔和粉笔白
        let forceLightInkOnDarkPaper = pageIsDark && (targetPage.inkAppearance(night: pageStack.isNightActive) == .light)

        // 严格经由 PageStackController.convertViewportPointToPage（已除 bakedScale）映射至 PKDrawing 页内点坐标系，
        // 确保空白纸张、多页 PDF 与 40,000×40,000 无限白板在任意缩放/滚动下都与 Staging 动画 0px 误差重合且持久可见！
        let widthScale = (axis.x - origin.x) / 100
        guard widthScale.isFinite, widthScale > 0 else { return false }
        let toPage = CGAffineTransform(a: widthScale, b: 0, c: 0, d: widthScale, tx: origin.x, ty: origin.y)
        let pkStrokes = Self.convertToPKStrokes(
            synthesized,
            pointTransform: { pt in
                pt.applying(toPage)
            },
            widthScale: widthScale,
            forceLightInkOnDarkPaper: forceLightInkOnDarkPaper
        )
        guard !pkStrokes.isEmpty else { return false }
        plotInk.register(pkStrokes, plot: plot, captions: captions)
        if let registration {
            let strokeBounds = pkStrokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
            let item = itemRegistry.register(
                kind: registration.kind,
                text: registration.text,
                colorHex: registration.colorHex,
                fontSizePt: registration.fontSizePt,
                tool: registration.tool,
                verticalAlign: registration.verticalAlign,
                surface: .paper(pageID: targetPageID, pageIndex: pageIndex),
                contentBounds: strokeBounds.isNull ? localBounds : strokeBounds,
                strokeCreationDates: pkStrokes.map(\.path.creationDate),
                turnID: registration.turnID
            )
            registeredItemOut?(item)
        }

        // 若 Staging 覆盖层已上树则启动 120Hz 拟真书写动画；否则直接无等待进入静止栅栏落盘
        let stagingID = UUID()
        let animDuration = hasVisibleOverlay
            ? stagingOverlayView.enqueueStaging(
                id: stagingID,
                strokes: synthesized,
                adaptsForDarkCanvas: pageIsDark,
                currentProjection: { [weak pageStack, weak session] in
                    // 书写动画期间也可能翻页、平移或捏合。用提交时的页内坐标重新投影每一帧。
                    guard let stack = pageStack, let doc = session?.document,
                          let index = doc.index(of: targetPageID),
                          let page = stack.convertPageRectToViewport(
                            CGRect(origin: .zero, size: doc.pages[index].size), pageIndex: index
                          ), page.intersects(stack.canvasViewportBounds) else { return nil }
                    let scale = page.width / max(1, doc.pages[index].size.width)
                    return toPage.concatenating(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                                 tx: page.minX, ty: page.minY))
                }
            )
            : 0

        animatingPaper[stagingID] = (targetPageID, pkStrokes, actionName)
        animatingPaperOrder.append(stagingID)
        Task { @MainActor [weak self, weak session, weak pageStack] in
            if hasVisibleOverlay && animDuration > 0 {
                // 等待拟真书写动画播完再过静止栅栏落盘，避免刚画一半突然跳变
                let waitNs = UInt64(max(0.16, animDuration) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: waitNs)
            }
            guard let self, self.animatingPaper.removeValue(forKey: stagingID) != nil else { return }
            self.animatingPaperOrder.removeAll { $0 == stagingID }
            guard let session, let pageStack else {
                self.stagingOverlayView.removeStaging(id: stagingID)
                return
            }
            self.enqueuePaperCommitWithRestFence(
                stagingID: stagingID,
                pkStrokes: pkStrokes,
                targetPageID: targetPageID,
                actionName: actionName,
                session: session,
                pageStack: pageStack
            )
        }
        return true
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
        pageStack: PageStackController,
        scheduleRetryIfBusy: Bool = true
    ) {
        guard let first = pendingPaperBatches[targetPageID]?.first else {
            paperFenceScheduled.remove(targetPageID)
            return
        }
        guard let pageIndex = session.document.index(of: targetPageID), !session.document.isReadOnly else {
            cancelPendingPaperAIStrokes(forPageID: targetPageID)
            return
        }

        // CanvasRest.whenAtRest 只保留最后一个回调，不能覆盖页面已有的重绘任务。
        // 等待期间批次仍可供后续作图读取，也可以被取消。加载后重新检查页面和触笔状态。
        let canvas = pageStack.canvas(forPage: pageIndex)
        let busy = pageStack.isUserActivelyWritingWithUnifiedPen
            || (canvas.map { $0.isInUse || $0.canvasRest.isTouched || $0.canvasRest.isWaiting } ?? false)
        guard !busy, let latest = session.document.loadedInk(targetPageID) else {
            guard scheduleRetryIfBusy else { return }
            let token = first.stagingID
            Task { @MainActor [weak self, weak session, weak pageStack] in
                if busy {
                    try? await Task.sleep(for: .seconds(CanvasRest.liftPause))
                } else {
                    _ = await session?.document.ink(targetPageID)
                }
                guard let self, self.pendingPaperBatches[targetPageID]?.first?.stagingID == token else { return }
                guard let session, let pageStack else {
                    self.cancelPendingPaperAIStrokes(forPageID: targetPageID)
                    return
                }
                self.drainPaperQueueWhenAtRest(targetPageID: targetPageID, session: session, pageStack: pageStack, scheduleRetryIfBusy: true)
            }
            return
        }

        // 从读最新笔迹到追加、移除预览都在同一个主线程事件中，避免用户刚补写的内容被旧快照覆盖。
        let batches = pendingPaperBatches.removeValue(forKey: targetPageID) ?? []
        paperFenceScheduled.remove(targetPageID)
        let (allNewStrokes, replaced) = plotInk.captionUpdate(batches.flatMap(\.strokes))
        let actionName = batches.last?.actionName ?? "AI 书写"
        let kept = replaced.isEmpty ? latest.strokes : latest.strokes.filter { !replaced.contains($0.path.creationDate) }
        let merged = PKDrawing(strokes: kept + allNewStrokes)
        let committed = session.document.undoManager.withInkUndoStep {
            session.document.updateInk([targetPageID: merged], actionName: actionName)
        }
        for item in batches { stagingOverlayView.removeStaging(id: item.stagingID) }
        if committed {
            recordCommittedAIStrokes(allNewStrokes, forPageID: targetPageID)
            session.refreshUndoState()
            onStrokesCommitted?(allNewStrokes.count, actionName)
            if let currentID = session.shownPage?.id, currentID != targetPageID {
                onCrossPageCommitNotice?("AI 笔迹已安全写入第 \(pageIndex + 1) 页")
            }
        }
    }

    // MARK: 2. HTML 互动课件无冲突提交

    func stageAndCommitToHTML(
        synthesized: [SynthesizedStroke],
        controller: AnyObject,
        fallbackSceneKey: String,
        actionName: String = "AI 书写",
        plot: DrawAxesPlotCommand? = nil,
        captions: [String: Range<Int>] = [:],
        registration: CommittedItemRegistrationSpec? = nil,
        registeredItemOut: ((CommittedAIItem) -> Void)? = nil
    ) {
        guard !synthesized.isEmpty else { return }
        stagingOverlayView.viewportSource = (controller as? HTMLCoursewareWorkspaceController)?.hostViewController?.htmlInkViewportView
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
                widthScale: widthScale,
                encoding: .directUnifiedRenderer
            )
        } else {
            pkStrokes = Self.convertToPKStrokes(
                synthesized,
                pointTransform: { $0 },
                widthScale: 1.0,
                encoding: .directUnifiedRenderer
            )
        }

        plotInk.register(pkStrokes, plot: plot, captions: captions)
        if let registration {
            let strokeBounds = pkStrokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
            let item = itemRegistry.register(
                kind: registration.kind,
                text: registration.text,
                colorHex: registration.colorHex,
                fontSizePt: registration.fontSizePt,
                tool: registration.tool,
                verticalAlign: registration.verticalAlign,
                surface: .html(sceneKey: targetSceneKey),
                contentBounds: strokeBounds.isNull ? .zero : strokeBounds,
                strokeCreationDates: pkStrokes.map(\.path.creationDate),
                turnID: registration.turnID
            )
            registeredItemOut?(item)
        }
        animatingHTML[stagingID] = (targetSceneKey, pkStrokes, actionName)
        animatingHTMLOrder.append(stagingID)
        Task { @MainActor [weak self, weak controller] in
            if hasVisibleOverlay && animDuration > 0 {
                let waitNs = UInt64(max(0.16, animDuration) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: waitNs)
            }
            guard let self, self.animatingHTML.removeValue(forKey: stagingID) != nil else { return }
            self.animatingHTMLOrder.removeAll { $0 == stagingID }
            guard let controller else {
                self.stagingOverlayView.removeStaging(id: stagingID)
                return
            }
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
            let (strokes, replaced) = plotInk.captionUpdate(items.flatMap(\.strokes))
            let name = items.last?.actionName ?? "AI 书写"
            if delegate.commitAIHTMLStrokes(strokes, targetSceneKey: sceneKey, actionName: name, replacing: replaced) {
                recordCommittedAIStrokes(strokes, forHTMLScene: sceneKey)
                onStrokesCommitted?(strokes.count, name)
            }
            for item in items {
                stagingOverlayView.removeStaging(id: item.stagingID)
            }
        }
    }

    // MARK: 2B. 可揭开便签（Sticky Note）高清原生手写笔迹创建与续写提交

    struct StickyNoteLayoutMetrics: Equatable {
        let insetTop: CGFloat
        let insetLeft: CGFloat
        let insetBottom: CGFloat
        let insetRight: CGFloat
        let fontSizePt: CGFloat
        let lineWidth: Double?
        let appendGap: CGFloat

        var contentInsets: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
            (insetTop, insetLeft, insetBottom, insetRight)
        }
    }

    /// 将屏幕期望边距（左 22pt / 右 20pt / 上 14pt / 下 18pt）与字号/笔宽按 `contentScale` 精确换算到便签局部逻辑坐标，
    /// 确保在纸张/PDF/无限白板与 HTML 任意缩放倍率下每行首字左侧都拥有充裕可见留白且不因高缩放倍率过度膨胀。
    static func resolveStickyNoteLayoutMetrics(
        fontSizePt: CGFloat,
        lineWidth: Double?,
        contentScale rawScale: CGFloat,
        noteLogicalWidth: CGFloat
    ) -> StickyNoteLayoutMetrics {
        let scale = max(0.25, min(4.0, rawScale))
        let safeW = max(StickyNoteAnnotation.minSize.width, noteLogicalWidth)
        let left = min(max(18.0, 22.0 * scale), max(18.0, safeW * 0.22))
        let right = min(max(16.0, 20.0 * scale), max(16.0, safeW * 0.20))
        let top = max(12.0, 14.0 * scale)
        let bottom = max(16.0, 18.0 * scale)
        let scaledFont = min(max(fontSizePt * scale, 14.0), 42.0)
        let scaledLW = lineWidth.map { min(max($0 * Double(scale), 0.9), 6.0) }
        let appendGap = max(12.0, 14.0 * scale)
        return StickyNoteLayoutMetrics(
            insetTop: top,
            insetLeft: left,
            insetBottom: bottom,
            insetRight: right,
            fontSizePt: scaledFont,
            lineWidth: scaledLW,
            appendGap: appendGap
        )
    }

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
        let pageMaxWidth: CGFloat = {
            guard let pageW = session.shownPage?.size.width, pageW > 0 else {
                return StickyNoteAnnotation.maxWidth
            }
            return min(StickyNoteAnnotation.maxWidth, max(StickyNoteAnnotation.minSize.width, pageW - 24.0))
        }()
        let localBodyWidth = min(
            max(viewportRect.width * contentScale, StickyNoteAnnotation.minSize.width),
            pageMaxWidth
        )
        let localBodyHeight = max(
            StickyNoteAnnotation.minSize.height - StickyNoteAnnotation.headerHeight,
            viewportRect.height * contentScale - StickyNoteAnnotation.headerHeight
        )
        let metrics = Self.resolveStickyNoteLayoutMetrics(
            fontSizePt: fontSizePt,
            lineWidth: lineWidth,
            contentScale: contentScale,
            noteLogicalWidth: localBodyWidth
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
                contentInsets: metrics.contentInsets,
                fontSizePt: metrics.fontSizePt,
                colorHex: colorHex,
                tool: tool,
                lineWidth: metrics.lineWidth,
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
        let pageMaxWidth: CGFloat = {
            guard let pageW = session.shownPage?.size.width, pageW > 0 else {
                return StickyNoteAnnotation.maxWidth
            }
            return min(StickyNoteAnnotation.maxWidth, max(StickyNoteAnnotation.minSize.width, pageW - 24.0))
        }()
        let localBodyWidth = min(
            max(viewportRect.width * contentScale, StickyNoteAnnotation.minSize.width),
            pageMaxWidth
        )
        let localBodyHeight = max(
            StickyNoteAnnotation.minSize.height - StickyNoteAnnotation.headerHeight,
            viewportRect.height * contentScale - StickyNoteAnnotation.headerHeight
        )
        let metrics = Self.resolveStickyNoteLayoutMetrics(
            fontSizePt: typography?.clampedFontSize ?? 20.0,
            lineWidth: typography?.lineWidth,
            contentScale: contentScale,
            noteLogicalWidth: localBodyWidth
        )
        let synth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagramAction,
            noteRect: CGRect(x: 0, y: 0, width: localBodyWidth, height: localBodyHeight),
            headerHeight: 0,
            contentInsets: metrics.contentInsets,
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
        let contentScale = resolvePaperViewportToContentScale(session: session)
        let metrics = Self.resolveStickyNoteLayoutMetrics(
            fontSizePt: fontSizePt,
            lineWidth: lineWidth,
            contentScale: contentScale,
            noteLogicalWidth: target.writableSize.width
        )
        let startY: CGFloat = target.contentInkMaxY > 1.0
            ? (target.contentInkMaxY + metrics.appendGap)
            : metrics.insetTop
        let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: cleanText,
            noteRect: CGRect(origin: .zero, size: target.writableSize),
            headerHeight: 0,
            contentInsets: metrics.contentInsets,
            startYOffset: startY,
            fontSizePt: metrics.fontSizePt,
            colorHex: colorHex,
            tool: tool,
            lineWidth: metrics.lineWidth,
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
        let contentScale = resolvePaperViewportToContentScale(session: session)
        let metrics = Self.resolveStickyNoteLayoutMetrics(
            fontSizePt: typography?.clampedFontSize ?? 20.0,
            lineWidth: typography?.lineWidth,
            contentScale: contentScale,
            noteLogicalWidth: target.writableSize.width
        )
        let startY: CGFloat = target.contentInkMaxY > 1.0
            ? (target.contentInkMaxY + metrics.appendGap)
            : metrics.insetTop
        let synth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagramAction,
            noteRect: CGRect(origin: .zero, size: target.writableSize),
            headerHeight: 0,
            contentInsets: metrics.contentInsets,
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
        let metrics = Self.resolveStickyNoteLayoutMetrics(
            fontSizePt: fontSizePt,
            lineWidth: lineWidth,
            contentScale: contentScale,
            noteLogicalWidth: localBodyWidth
        )
        let cleanText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let localPKStrokes: [PKStroke]
        var adjustedViewportRect = viewportRect

        if !cleanText.isEmpty {
            let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
                text: cleanText,
                noteRect: CGRect(x: 0, y: 0, width: localBodyWidth, height: localBodyHeight),
                headerHeight: 0,
                contentInsets: metrics.contentInsets,
                fontSizePt: metrics.fontSizePt,
                colorHex: colorHex,
                tool: tool,
                lineWidth: metrics.lineWidth,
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
        let metrics = Self.resolveStickyNoteLayoutMetrics(
            fontSizePt: typography?.clampedFontSize ?? 20.0,
            lineWidth: typography?.lineWidth,
            contentScale: contentScale,
            noteLogicalWidth: localBodyWidth
        )
        let synth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagramAction,
            noteRect: CGRect(x: 0, y: 0, width: localBodyWidth, height: localBodyHeight),
            headerHeight: 0,
            contentInsets: metrics.contentInsets,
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
        let contentScale = resolveHTMLViewportToContentScale(controller: controller)
        let metrics = Self.resolveStickyNoteLayoutMetrics(
            fontSizePt: fontSizePt,
            lineWidth: lineWidth,
            contentScale: contentScale,
            noteLogicalWidth: target.writableSize.width
        )
        let startY: CGFloat = target.contentInkMaxY > 1.0
            ? (target.contentInkMaxY + metrics.appendGap)
            : metrics.insetTop
        let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: cleanText,
            noteRect: CGRect(origin: .zero, size: target.writableSize),
            headerHeight: 0,
            contentInsets: metrics.contentInsets,
            startYOffset: startY,
            fontSizePt: metrics.fontSizePt,
            colorHex: colorHex,
            tool: tool,
            lineWidth: metrics.lineWidth,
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
        let contentScale = resolveHTMLViewportToContentScale(controller: controller)
        let metrics = Self.resolveStickyNoteLayoutMetrics(
            fontSizePt: typography?.clampedFontSize ?? 20.0,
            lineWidth: typography?.lineWidth,
            contentScale: contentScale,
            noteLogicalWidth: target.writableSize.width
        )
        let startY: CGFloat = target.contentInkMaxY > 1.0
            ? (target.contentInkMaxY + metrics.appendGap)
            : metrics.insetTop
        let synth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagramAction,
            noteRect: CGRect(origin: .zero, size: target.writableSize),
            headerHeight: 0,
            contentInsets: metrics.contentInsets,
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
              pageStack.isViewLoaded else {
            return 1.0
        }
        return max(0.25, min(4.0, pageStack.viewportToPagePointScale))
    }

    private func resolveHTMLViewportToContentScale(controller: HTMLCoursewareWorkspaceController) -> CGFloat {
        guard let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else {
            return 1.0
        }
        let p0 = delegate.convertHTMLViewportPointToContent(.zero)
        let p1 = delegate.convertHTMLViewportPointToContent(CGPoint(x: 100, y: 0))
        return max(0.25, min(4.0, hypot(p1.x - p0.x, p1.y - p0.y) / 100.0))
    }

    // MARK: 2C. AI 落墨对象级精确修正（move / replace / delete，基于 strokeCreationDates 零残笔、零误伤用户手写）

    /// 按台账 `itemID` 精确平移纸张页内指定 AI 对象全部笔迹（单步可撤销，自动更新台账包围盒）。
    func moveAIItemOnPaper(
        itemID: String,
        deltaInViewport: CGPoint,
        session: EditorSession
    ) async -> (ok: Bool, detail: String, updatedItem: CommittedAIItem?) {
        guard !session.document.isReadOnly,
              let pageStack = session.canvas as? PageStackController, pageStack.isViewLoaded,
              let item = itemRegistry.item(id: itemID),
              case .paper(let pageID, let storedIdx) = item.surface else {
            return (false, "未找到目标 AI 落墨项 \(itemID)", nil)
        }
        await flushPendingPaperCommits(for: session)
        let pageIndex = session.document.index(of: pageID) ?? storedIdx
        guard session.document.pages.indices.contains(pageIndex),
              let p0 = pageStack.convertViewportPointToPage(.zero, pageIndex: pageIndex),
              let p1 = pageStack.convertViewportPointToPage(deltaInViewport, pageIndex: pageIndex) else {
            return (false, "无法映射目标页面坐标", nil)
        }
        let dxPage = p1.x - p0.x
        let dyPage = p1.y - p0.y
        if session.document.loadedInk(pageID) == nil {
            _ = await session.document.ink(pageID)
        }
        guard let current = session.document.loadedInk(pageID) else {
            return (false, "当前页笔迹尚未加载", nil)
        }
        let targetDates = item.strokeDateSet
        let pageRect = CGRect(origin: .zero, size: session.document.pages[pageIndex].size)
        let shift = CGAffineTransform(translationX: dxPage, y: dyPage)
        var matched = 0
        var newUnion = CGRect.null
        var updatedStrokes: [PKStroke] = []
        updatedStrokes.reserveCapacity(current.strokes.count)
        for stroke in current.strokes {
            if targetDates.contains(stroke.path.creationDate) {
                matched += 1
                var moved = stroke
                moved.transform = moved.transform.concatenating(shift)
                guard pageRect.insetBy(dx: -4, dy: -4).contains(moved.renderBounds) else {
                    return (false, "移动后将超出当前纸面边界，已保留原位", nil)
                }
                newUnion = newUnion.union(moved.renderBounds)
                updatedStrokes.append(moved)
            } else {
                updatedStrokes.append(stroke)
            }
        }
        guard matched > 0 else {
            itemRegistry.remove(id: item.id)
            return (false, "该 AI 项笔迹已不存在", nil)
        }
        let committed = session.document.undoManager.withInkUndoStep {
            session.document.updateInk([pageID: PKDrawing(strokes: updatedStrokes)], actionName: "AI 移动落墨")
        }
        guard committed else { return (false, "写入页面笔迹失败", nil) }
        session.refreshUndoState()
        let updated = itemRegistry.update(
            id: item.id,
            contentBounds: newUnion.isNull ? item.contentBounds.offsetBy(dx: dxPage, dy: dyPage) : newUnion,
            strokeCreationDates: item.strokeCreationDates
        )
        return (true, "已精准移动 \(item.id)（\(matched) 笔）", updated)
    }

    /// 按台账 `itemID` 精确删除纸张页内指定 AI 项全部笔迹（单步可撤销，零残笔，100% 保留用户手写）。
    func deleteAIItemOnPaper(
        itemID: String,
        session: EditorSession
    ) async -> (ok: Bool, detail: String, removedCount: Int) {
        guard !session.document.isReadOnly,
              let item = itemRegistry.item(id: itemID),
              case .paper(let pageID, _) = item.surface else {
            return (false, "未找到目标 AI 项 \(itemID)", 0)
        }
        await flushPendingPaperCommits(for: session)
        if session.document.loadedInk(pageID) == nil {
            _ = await session.document.ink(pageID)
        }
        guard let current = session.document.loadedInk(pageID) else {
            return (false, "当前页笔迹尚未加载", 0)
        }
        let targetDates = item.strokeDateSet
        let kept = current.strokes.filter { !targetDates.contains($0.path.creationDate) }
        let removed = current.strokes.count - kept.count
        guard removed > 0 else {
            itemRegistry.remove(id: item.id)
            return (false, "该 AI 项笔迹已不存在", 0)
        }
        let committed = session.document.undoManager.withInkUndoStep {
            session.document.updateInk([pageID: PKDrawing(strokes: kept)], actionName: "AI 删除落墨")
        }
        guard committed else { return (false, "删除笔迹失败", 0) }
        if var tracked = committedAIStrokeDatesByPage[pageID] {
            tracked.subtract(targetDates)
            committedAIStrokeDatesByPage[pageID] = tracked
        }
        itemRegistry.remove(id: item.id)
        session.refreshUndoState()
        return (true, "已精准删除 \(item.id)（\(removed) 笔）", removed)
    }

    /// 按台账 `itemID` 在单步撤销事务内原子替换纸张页内指定 AI 项（先删旧指纹笔迹、同事务写入新笔迹、沿用同一 `itemID`）。
    func replaceAIItemOnPaper(
        itemID: String,
        synthesized: [SynthesizedStroke],
        newText: String?,
        newColorHex: String?,
        newFontSizePt: Double?,
        newVerticalAlign: WriteInkVerticalAlign?,
        session: EditorSession
    ) async -> (ok: Bool, detail: String, updatedItem: CommittedAIItem?) {
        guard !synthesized.isEmpty, !session.document.isReadOnly,
              let pageStack = session.canvas as? PageStackController, pageStack.isViewLoaded,
              let item = itemRegistry.item(id: itemID),
              case .paper(let pageID, let storedIdx) = item.surface else {
            return (false, "无法替换目标 AI 项 \(itemID)", nil)
        }
        await flushPendingPaperCommits(for: session)
        let pageIndex = session.document.index(of: pageID) ?? storedIdx
        guard session.document.pages.indices.contains(pageIndex),
              let origin = pageStack.convertViewportPointToPage(.zero, pageIndex: pageIndex),
              let axis = pageStack.convertViewportPointToPage(CGPoint(x: 100, y: 0), pageIndex: pageIndex) else {
            return (false, "页面坐标换算失败", nil)
        }
        let targetPage = session.document.pages[pageIndex]
        let pageIsDark = targetPage.isDark(night: pageStack.isNightActive)
        let forceLight = pageIsDark && (targetPage.inkAppearance(night: pageStack.isNightActive) == .light)
        let widthScale = (axis.x - origin.x) / 100
        guard widthScale.isFinite, widthScale > 0 else { return (false, "缩放比例异常", nil) }
        let toPage = CGAffineTransform(a: widthScale, b: 0, c: 0, d: widthScale, tx: origin.x, ty: origin.y)
        let newPKStrokes = Self.convertToPKStrokes(
            synthesized,
            pointTransform: { $0.applying(toPage) },
            widthScale: widthScale,
            forceLightInkOnDarkPaper: forceLight
        )
        guard !newPKStrokes.isEmpty else { return (false, "生成新笔迹失败", nil) }
        let newBounds = newPKStrokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        let pageBounds = CGRect(origin: .zero, size: targetPage.size).insetBy(dx: -4, dy: -4)
        guard !newBounds.isNull, pageBounds.contains(newBounds) else {
            return (false, "新位置超出纸面范围，已保留原内容", nil)
        }
        if session.document.loadedInk(pageID) == nil {
            _ = await session.document.ink(pageID)
        }
        guard let current = session.document.loadedInk(pageID) else {
            return (false, "当前页笔迹尚未加载", nil)
        }
        let oldDates = item.strokeDateSet
        let kept = current.strokes.filter { !oldDates.contains($0.path.creationDate) }
        let merged = PKDrawing(strokes: kept + newPKStrokes)
        let committed = session.document.undoManager.withInkUndoStep {
            session.document.updateInk([pageID: merged], actionName: "AI 修正落墨")
        }
        guard committed else { return (false, "写入替换笔迹失败", nil) }
        if var tracked = committedAIStrokeDatesByPage[pageID] {
            tracked.subtract(oldDates)
            committedAIStrokeDatesByPage[pageID] = tracked
        }
        recordCommittedAIStrokes(newPKStrokes, forPageID: pageID)
        let updated = itemRegistry.update(
            id: item.id,
            contentBounds: newBounds,
            strokeCreationDates: newPKStrokes.map(\.path.creationDate),
            text: newText,
            colorHex: newColorHex,
            fontSizePt: newFontSizePt,
            verticalAlign: newVerticalAlign
        )
        session.refreshUndoState()
        onStrokesCommitted?(newPKStrokes.count, "AI 修正落墨")
        return (true, "已精准修正 \(item.id)（\(newPKStrokes.count) 笔）", updated)
    }

    /// 按台账 `itemID` 精确移动 HTML 画布上的指定 AI 项笔迹。
    func moveAIItemOnHTML(
        itemID: String,
        deltaInViewport: CGPoint,
        controller: AnyObject
    ) async -> (ok: Bool, detail: String, updatedItem: CommittedAIItem?) {
        guard let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller),
              let item = itemRegistry.item(id: itemID),
              case .html = item.surface else {
            return (false, "未找到 HTML 目标 AI 项 \(itemID)", nil)
        }
        await flushPendingHTMLCommits(for: controller)
        let c0 = delegate.convertHTMLViewportPointToContent(.zero)
        let c1 = delegate.convertHTMLViewportPointToContent(deltaInViewport)
        let deltaContent = CGPoint(x: c1.x - c0.x, y: c1.y - c0.y)
        let ok = delegate.moveHTMLAIStrokes(creationDates: item.strokeDateSet, deltaInContent: deltaContent, actionName: "AI 移动落墨")
        guard ok else {
            return (false, "HTML 精准移动 AI 项需要 Wave B 画布代理或目标笔迹不存在", nil)
        }
        let updated = itemRegistry.offsetItem(id: item.id, dx: deltaContent.x, dy: deltaContent.y)
        return (true, "已精准移动 \(item.id)", updated)
    }

    /// 按台账 `itemID` 精确删除 HTML 画布上的指定 AI 项笔迹。
    func deleteAIItemOnHTML(
        itemID: String,
        controller: AnyObject
    ) async -> (ok: Bool, detail: String, removedCount: Int) {
        guard let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller),
              let item = itemRegistry.item(id: itemID),
              case .html(let sceneKey) = item.surface else {
            return (false, "未找到 HTML 目标 AI 项 \(itemID)", 0)
        }
        await flushPendingHTMLCommits(for: controller)
        let removed = delegate.deleteHTMLAIStrokes(creationDates: item.strokeDateSet, actionName: "AI 删除落墨")
        if removed > 0 {
            if var tracked = committedAIStrokeDatesByHTMLScene[sceneKey] {
                tracked.subtract(item.strokeDateSet)
                committedAIStrokeDatesByHTMLScene[sceneKey] = tracked
            }
            itemRegistry.remove(id: item.id)
            return (true, "已精准删除 \(item.id)（\(removed) 笔）", removed)
        }
        return (false, "未找到可删除的 HTML AI 笔迹", 0)
    }

    /// 按台账 `itemID` 原子替换 HTML 画布上的指定 AI 项（直接复用既有 `commitAIHTMLStrokes(..., replacing:)` 单步可撤销！）。
    func replaceAIItemOnHTML(
        itemID: String,
        synthesized: [SynthesizedStroke],
        newText: String?,
        newColorHex: String?,
        newFontSizePt: Double?,
        newVerticalAlign: WriteInkVerticalAlign?,
        controller: AnyObject
    ) async -> (ok: Bool, detail: String, updatedItem: CommittedAIItem?) {
        guard !synthesized.isEmpty,
              let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller),
              let item = itemRegistry.item(id: itemID),
              case .html(let sceneKey) = item.surface else {
            return (false, "无法替换 HTML 目标 AI 项 \(itemID)", nil)
        }
        await flushPendingHTMLCommits(for: controller)
        let p0 = delegate.convertHTMLViewportPointToContent(.zero)
        let p1 = delegate.convertHTMLViewportPointToContent(CGPoint(x: 100, y: 0))
        let widthScale = max(0.25, min(4.0, hypot(p1.x - p0.x, p1.y - p0.y) / 100.0))
        let newPKStrokes = Self.convertToPKStrokes(
            synthesized,
            pointTransform: { delegate.convertHTMLViewportPointToContent($0) },
            widthScale: widthScale,
            encoding: .directUnifiedRenderer
        )
        guard !newPKStrokes.isEmpty else { return (false, "生成新笔迹失败", nil) }
        let committed = delegate.commitAIHTMLStrokes(
            newPKStrokes,
            targetSceneKey: sceneKey,
            actionName: "AI 修正落墨",
            replacing: item.strokeDateSet
        )
        guard committed else { return (false, "HTML 替换笔迹失败", nil) }
        if var tracked = committedAIStrokeDatesByHTMLScene[sceneKey] {
            tracked.subtract(item.strokeDateSet)
            committedAIStrokeDatesByHTMLScene[sceneKey] = tracked
        }
        recordCommittedAIStrokes(newPKStrokes, forHTMLScene: sceneKey)
        let newBounds = newPKStrokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        let updated = itemRegistry.update(
            id: item.id,
            contentBounds: newBounds.isNull ? item.contentBounds : newBounds,
            strokeCreationDates: newPKStrokes.map(\.path.creationDate),
            text: newText,
            colorHex: newColorHex,
            fontSizePt: newFontSizePt,
            verticalAlign: newVerticalAlign
        )
        onStrokesCommitted?(newPKStrokes.count, "AI 修正落墨")
        return (true, "已精准修正 \(item.id)（\(newPKStrokes.count) 笔）", updated)
    }

    func reset() {
        htmlFenceTask?.cancel()
        htmlFenceTask = nil
        animatingPaper.removeAll()
        animatingPaperOrder.removeAll()
        animatingHTML.removeAll()
        animatingHTMLOrder.removeAll()
        pendingPaperBatches.removeAll()
        paperFenceScheduled.removeAll()
        pendingHTMLBatches.removeAll()
        committedAIStrokeDatesByPage.removeAll()
        committedAIStrokeDatesByHTMLScene.removeAll()
        itemRegistry.reset()
        stagingOverlayView.clearAll()
    }

    // MARK: 3. 100% 同源原生 PKStroke 转换器

    static func convertToPKStrokes(
        _ synthesized: [SynthesizedStroke],
        pointTransform: (CGPoint) -> CGPoint,
        widthScale: CGFloat,
        forceLightInkOnDarkPaper: Bool = false,
        encoding: StrokePointEncoding = .nativePencilKit
    ) -> [PKStroke] {
        let nowMs = Int64((Date().timeIntervalSinceReferenceDate * 1000.0).rounded())
        let seedMs = max(nowMs, lastAICreationSeedMs + 1)
        lastAICreationSeedMs = seedMs + Int64(max(1, synthesized.count))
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
            let rawBaseColor = (InkColor(hex: stroke.colorHex)?.uiColor ?? UIColor(red: 0.118, green: 0.310, blue: 0.722, alpha: 1.0))
                .withAlphaComponent(1.0)
            let pureColor = forceLightInkOnDarkPaper
                ? AIStagingStrokeOverlayView.adaptInkColorForDarkCanvasIfNeeded(
                    rawBaseColor,
                    isHighlighter: inkType == .marker
                ).withAlphaComponent(1.0)
                : rawBaseColor
            let ink = PKInk(inkType, color: pureColor)

            let controlPoints: [PKStrokePoint] = stroke.points.map { pt in
                let mappedLocation = pointTransform(pt.location)
                let scaledSize: CGSize
                switch encoding {
                case .nativePencilKit:
                    switch inkType {
                    case .monoline, .fountainPen:
                        // 合成笔迹和动画记录可见线宽。先按纸面比例换算，再补上笔尖自身的固定边距。
                        // 直接缩放笔尖会让细笔画在放大时宽度变为零，落盘后分数线和坐标轴就消失了。
                        scaledSize = InkRestyle.pointSize(for: inkType,
                            drawing: max(0.6, pt.size.width) * widthScale, opacity: pt.opacity)
                    default:
                        scaledSize = CGSize(width: max(0.6, pt.size.width * widthScale),
                                            height: max(0.6, pt.size.height * widthScale))
                    }
                case .directUnifiedRenderer:
                    // HTML 端 UnifiedInkRenderer 直接以 PKStrokePoint.size 为可见直径，严禁叠加 PencilKit +2pt 边距。
                    scaledSize = CGSize(width: max(0.6, pt.size.width * widthScale),
                                        height: max(0.6, pt.size.height * widthScale))
                }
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
            let strokeDate = Date(timeIntervalSinceReferenceDate: Double(seedMs + Int64(index)) / 1000.0)
            let path = PKStrokePath(
                controlPoints: controlPoints,
                creationDate: strokeDate
            )
            return PKStroke(ink: ink, path: path, transform: .identity)
        }
    }
}
