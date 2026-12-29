import UIKit
import InkBridgeKit

enum LaserColor: String, CaseIterable, Identifiable {
    case red, green
    var id: String { rawValue }

    var uiColor: UIColor {
        switch self {
        case .red: UIColor(hex: 0xFF3B2F)
        case .green: UIColor(hex: 0x22D36B)
        }
    }

    var displayName: String {
        switch self {
        case .red: String(localized: "Red")
        case .green: String(localized: "Green")
        }
    }
}

/// 连续霓虹激光光束渲染器（HTML 课件与纸张/PDF 双端共用）：
/// 支持 GoodNotes 风格「未抬笔绝不消失、连续补笔合并保留、停笔缓冲后整组平滑渐隐」模式（`uniformStrength`）
/// 以及经典 8 档年龄透明度桶模式。拖尾使用连续柔化的轮廓，单点使用径向渐变。
enum LaserBeamRenderer {
    /// 单组连续激光点上限保护（防止超长时间连续绘制导致点数无限膨胀，恒定维持 120Hz 流畅度）。
    static let maxActiveSamples: Int = 4000

    struct BeamSample {
        let point: CGPoint
        let time: CFTimeInterval
        let isStart: Bool
    }

    private struct SmoothSubsegment {
        let from: CGPoint
        let to: CGPoint
        let control: CGPoint?
        let strength: CGFloat
    }

    /// 按 `>= 2.0pt` 间距门控追加点，消除高频采样微抖簇。
    static func shouldAppend(point: CGPoint, after lastPoint: CGPoint?, minDistance: CGFloat = 2.0) -> Bool {
        guard let lastPoint else { return true }
        return hypot(point.x - lastPoint.x, point.y - lastPoint.y) >= minDistance
    }

    /// 超出 `maxActiveSamples` 时裁剪最早历史点并修复新首点 `isStart = true`，防止跨段误连直线。
    static func trimOverflow(in samples: inout [BeamSample], limit: Int = maxActiveSamples) {
        guard samples.count > limit else { return }
        let dropCount = samples.count - limit
        samples.removeFirst(dropCount)
        if let first = samples.first, !first.isStart {
            samples[0] = BeamSample(point: first.point, time: first.time, isStart: true)
        }
    }

    /// GoodNotes 风格激光生命周期亮度计算：
    /// - 落笔书写期间（`isActivelyDrawing == true`）恒返 `1.0`（绝不衰减、绝不消失）；
    /// - 抬笔后先保持 `holdDuration = max(0.55, trailFadeDuration * 0.62)` 实亮停顿缓冲；
    /// - 超出缓冲后在 `fadeOutDuration = max(0.35, trailFadeDuration * 0.38)` 内整组平滑渐隐至 `0.0`。
    static func uniformGroupStrength(
        isActivelyDrawing: Bool,
        lastLiftTime: CFTimeInterval?,
        trailFadeDuration: CFTimeInterval,
        now: CFTimeInterval = CACurrentMediaTime()
    ) -> CGFloat {
        if isActivelyDrawing { return 1.0 }
        guard let lift = lastLiftTime else { return 0.0 }
        let total = max(trailFadeDuration, 0.3)
        let holdDuration = max(0.55, total * 0.62)
        let fadeOutDuration = max(0.35, total * 0.38)
        let elapsed = max(0.0, now - lift)
        if elapsed <= holdDuration {
            return 1.0
        }
        let fadeProgress = (elapsed - holdDuration) / fadeOutDuration
        if fadeProgress >= 1.0 {
            return 0.0
        }
        return CGFloat(max(0.0, 1.0 - fadeProgress))
    }

    /// 计算当前轨迹与光点的紧致脏矩形（供局部 `setNeedsDisplay(dirtyRect)` 刷新使用）。
    static func boundingRect(
        samples: [BeamSample],
        head: CGPoint?,
        dotDiameter: CGFloat,
        weight: CGFloat = 1.0
    ) -> CGRect {
        var box = CGRect.null
        for s in samples {
            let r = CGRect(x: s.point.x, y: s.point.y, width: 0.1, height: 0.1)
            box = box.isNull ? r : box.union(r)
        }
        if let head {
            let r = CGRect(x: head.x, y: head.y, width: 0.1, height: 0.1)
            box = box.isNull ? r : box.union(r)
        }
        guard !box.isNull else { return .null }
        let pad = max(dotDiameter * 2.2, 34.0) * max(weight, 1.0)
        return box.insetBy(dx: -pad, dy: -pad)
    }

    /// 仅增强激光红的饱和度和亮度，保留原色相，其余光束沿用原配色。
    private static func vividRed(_ color: UIColor) -> UIColor? {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil),
              min(hue, 1 - hue) <= 0.03, saturation >= 0.6, brightness >= 0.6 else { return nil }
        return UIColor(hue: hue, saturation: max(saturation, 0.96), brightness: 1, alpha: 1)
    }

    static func draw(
        samples: [BeamSample],
        head: CGPoint?,
        mode: LaserPointerMode,
        color: UIColor,
        dotDiameter: CGFloat,
        showGlowHalo: Bool,
        trailFadeDuration: CFTimeInterval,
        weight: CGFloat = 1.0,
        now: CFTimeInterval = CACurrentMediaTime(),
        uniformStrength: CGFloat? = nil,
        in ctx: CGContext
    ) {
        let life = max(trailFadeDuration, 0.3)
        let opaqueColor = color.withAlphaComponent(1.0)
        let radius = max(dotDiameter * 0.5, 4.0) * weight
        let baseBeamWidth = max(radius * 0.92, 4.8 * weight)
        let clipBounds = ctx.boundingBoxOfClipPath

        // 1A. GoodNotes 统一实亮/整组渐隐模式（未抬笔绝不消失，抬笔缓冲后整组平滑渐隐）
        if mode == .trail, let uniform = uniformStrength {
            let s = min(max(uniform, 0.0), 1.0)
            if s > 0.01 && !samples.isEmpty {
                let strokes = splitIntoStrokes(samples)
                let combinedPath = CGMutablePath()
                var hasPathSegments = false
                var singlePoints: [CGPoint] = []

                for stroke in strokes {
                    if stroke.count == 1 {
                        singlePoints.append(stroke[0].point)
                    } else if stroke.count >= 2 {
                        appendSmoothPath(for: stroke, into: combinedPath)
                        hasPathSegments = true
                    }
                }

                if hasPathSegments {
                    let beamWidth = max(1.6 * weight, baseBeamWidth * (0.28 + 0.72 * s))
                    drawBeam(path: combinedPath, width: beamWidth, strength: s, color: opaqueColor,
                             halo: showGlowHalo, lineCap: .round, in: ctx)
                    strokePathInTightLayer(
                        path: combinedPath, lineWidth: max(1.0 * weight, baseBeamWidth * 0.34 * s),
                        alpha: pow(s, 1.55) * 0.94, color: .white, lineCap: .round,
                        clipBounds: clipBounds, in: ctx
                    )
                }

                for pt in singlePoints {
                    let tipR = max(1.0 * weight, baseBeamWidth * (0.28 + 0.72 * s) * 0.5)
                    drawSpot(at: pt, radius: tipR, color: opaqueColor, alpha: pow(s, 1.08),
                             halo: showGlowHalo, in: ctx)
                }
            }
        } else if mode == .trail && samples.count >= 2 {
            // 1B. 经典逐点年龄衰减拖尾模式（保留完全兼容）
            let strokes = splitIntoStrokes(samples)
            let bucketCount = 8

            for stroke in strokes where stroke.count >= 2 {
                let subsegments = buildSmoothSubsegments(for: stroke, now: now, life: life)
                guard !subsegments.isEmpty else { continue }

                // 将属于同一透明度桶的相邻连续子段合并为各自独立的连续 CGMutablePath（段间零断口、零重叠圆帽）
                let bucketPaths = (0..<bucketCount).map { _ in CGMutablePath() }
                var bucketHasData = Array(repeating: false, count: bucketCount)
                var lastEndByBucket = Array<CGPoint?>(repeating: nil, count: bucketCount)

                for seg in subsegments {
                    guard seg.strength > 0.01 else { continue }
                    let idx = min(max(Int(seg.strength * CGFloat(bucketCount)), 0), bucketCount - 1)
                    let path = bucketPaths[idx]
                    let needsMove: Bool
                    if let prevEnd = lastEndByBucket[idx] {
                        needsMove = hypot(prevEnd.x - seg.from.x, prevEnd.y - seg.from.y) > 0.25
                    } else {
                        needsMove = true
                    }
                    if needsMove {
                        path.move(to: seg.from)
                    }
                    if let ctrl = seg.control {
                        path.addQuadCurve(to: seg.to, control: ctrl)
                    } else {
                        path.addLine(to: seg.to)
                    }
                    lastEndByBucket[idx] = seg.to
                    bucketHasData[idx] = true
                }

                for idx in 0..<bucketCount where bucketHasData[idx] {
                    let s = (CGFloat(idx) + 0.5) / CGFloat(bucketCount)
                    let width = max(1.6 * weight, baseBeamWidth * (0.28 + 0.72 * s))
                    drawBeam(path: bucketPaths[idx], width: width, strength: s, color: opaqueColor,
                             halo: showGlowHalo, lineCap: .butt, in: ctx)
                }

                // 所有彩色光束画完再叠加白芯，保留分段间的连续高光。
                for idx in 1..<bucketCount where bucketHasData[idx] {
                    let s = (CGFloat(idx) + 0.5) / CGFloat(bucketCount)
                    strokePathInTightLayer(
                        path: bucketPaths[idx], lineWidth: max(1.0 * weight, baseBeamWidth * 0.34 * s),
                        alpha: pow(s, 1.55) * 0.94, color: .white, clipBounds: clipBounds, in: ctx
                    )
                }

                // 抬笔后在笔段最新末端补一枚圆润收口点
                if head == nil, let tip = stroke.last {
                    let tipS = CGFloat(max(0, 1 - (now - tip.time) / life))
                    if tipS > 0.04 {
                        let tipR = max(1.0 * weight, baseBeamWidth * (0.28 + 0.72 * tipS) * 0.5)
                        drawSpot(at: tip.point, radius: tipR, color: opaqueColor, alpha: pow(tipS, 1.08),
                                 halo: showGlowHalo, in: ctx)
                    }
                }
            }
        }

        if let head {
            drawSpot(at: head, radius: radius, color: opaqueColor, alpha: 1, halo: showGlowHalo, in: ctx)
        }
    }

    private static func drawBeam(
        path: CGPath, width: CGFloat, strength: CGFloat, color: UIColor,
        halo: Bool, lineCap: CGLineCap, in ctx: CGContext
    ) {
        let alpha = pow(strength, 1.08)
        let red = vividRed(color)
        let beam = red ?? color
        let drewHalo = halo && SoftInkRenderer.draw(
            bounds: path.boundingBoxOfPath.insetBy(dx: -width, dy: -width),
            softness: width * 0.51, color: beam.cgColor, alpha: alpha, in: ctx, mask: { mask in
                mask.addPath(path)
                mask.setLineWidth(width * 1.58)
                mask.setLineCap(lineCap)
                mask.setLineJoin(.round)
                mask.strokePath()
            }
        )
        // 红色在白芯两侧保留实色，避免白底将光晕冲淡。
        if drewHalo && red == nil { return }
        strokePathInTightLayer(path: path, lineWidth: width, alpha: drewHalo ? alpha : alpha * 0.92, color: beam,
                               lineCap: lineCap, clipBounds: ctx.boundingBoxOfClipPath, in: ctx)
    }

    static func drawSpot(
        at center: CGPoint, radius: CGFloat, color: UIColor, alpha: CGFloat, halo: Bool, in ctx: CGContext
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(alpha)
        let red = vividRed(color)
        let beam = red ?? color
        if halo {
            let colors: [CGColor] = [
                UIColor.white.cgColor, UIColor.white.cgColor, beam.cgColor,
                beam.withAlphaComponent(red == nil ? 0.85 : 1).cgColor,
                beam.withAlphaComponent(0.40).cgColor, beam.withAlphaComponent(0.10).cgColor,
                beam.withAlphaComponent(0).cgColor
            ]
            let stops: [CGFloat] = red == nil
                ? [0, 0.12, 0.23, 0.34, 0.51, 0.76, 1]
                : [0, 0.12, 0.23, 0.40, 0.61, 0.80, 1]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors as CFArray, locations: stops) {
                ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: radius * 2.35, options: [])
                return
            }
        }
        ctx.setFillColor(beam.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        let core = radius * 0.44
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - core, y: center.y - core, width: core * 2, height: core * 2))
    }

    private static func appendSmoothPath(for stroke: [BeamSample], into path: CGMutablePath) {
        let n = stroke.count
        guard n >= 2 else { return }
        if n == 2 {
            path.move(to: stroke[0].point)
            path.addLine(to: stroke[1].point)
            return
        }
        let firstMid = CGPoint(
            x: (stroke[0].point.x + stroke[1].point.x) * 0.5,
            y: (stroke[0].point.y + stroke[1].point.y) * 0.5
        )
        path.move(to: stroke[0].point)
        path.addLine(to: firstMid)
        for i in 1..<(n - 1) {
            let nextMid = CGPoint(
                x: (stroke[i].point.x + stroke[i + 1].point.x) * 0.5,
                y: (stroke[i].point.y + stroke[i + 1].point.y) * 0.5
            )
            path.addQuadCurve(to: nextMid, control: stroke[i].point)
        }
        path.addLine(to: stroke[n - 1].point)
    }

    private static func strokePathInTightLayer(
        path: CGPath,
        lineWidth: CGFloat,
        alpha: CGFloat,
        color: UIColor,
        lineCap: CGLineCap = .butt,
        clipBounds: CGRect,
        in ctx: CGContext
    ) {
        let pad = lineWidth * 0.6 + 2.0
        var tightRect = path.boundingBoxOfPath.insetBy(dx: -pad, dy: -pad)
        if !clipBounds.isNull && !clipBounds.isInfinite && !clipBounds.isEmpty {
            tightRect = tightRect.intersection(clipBounds)
        }
        guard !tightRect.isNull, tightRect.width > 0.25, tightRect.height > 0.25 else { return }

        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(in: tightRect, auxiliaryInfo: nil)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineJoin(.round)
        ctx.setLineCap(lineCap)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private static func splitIntoStrokes(_ samples: [BeamSample]) -> [[BeamSample]] {
        var result: [[BeamSample]] = []
        var current: [BeamSample] = []
        for sample in samples {
            if sample.isStart && !current.isEmpty {
                result.append(current)
                current = [sample]
            } else {
                current.append(sample)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func buildSmoothSubsegments(
        for stroke: [BeamSample],
        now: CFTimeInterval,
        life: CFTimeInterval
    ) -> [SmoothSubsegment] {
        let n = stroke.count
        guard n >= 2 else { return [] }
        func strength(at idx: Int) -> CGFloat {
            CGFloat(max(0, min(1, 1 - (now - stroke[idx].time) / life)))
        }
        if n == 2 {
            return [SmoothSubsegment(from: stroke[0].point, to: stroke[1].point, control: nil, strength: (strength(at: 0) + strength(at: 1)) * 0.5)]
        }

        var segments: [SmoothSubsegment] = []
        segments.reserveCapacity(n)
        let firstMid = CGPoint(
            x: (stroke[0].point.x + stroke[1].point.x) * 0.5,
            y: (stroke[0].point.y + stroke[1].point.y) * 0.5
        )
        segments.append(SmoothSubsegment(from: stroke[0].point, to: firstMid, control: nil, strength: (strength(at: 0) + strength(at: 1)) * 0.5))

        for i in 1..<(n - 1) {
            let prevMid = CGPoint(
                x: (stroke[i - 1].point.x + stroke[i].point.x) * 0.5,
                y: (stroke[i - 1].point.y + stroke[i].point.y) * 0.5
            )
            let nextMid = CGPoint(
                x: (stroke[i].point.x + stroke[i + 1].point.x) * 0.5,
                y: (stroke[i].point.y + stroke[i + 1].point.y) * 0.5
            )
            segments.append(SmoothSubsegment(from: prevMid, to: nextMid, control: stroke[i].point, strength: strength(at: i)))
        }

        let lastMid = CGPoint(
            x: (stroke[n - 2].point.x + stroke[n - 1].point.x) * 0.5,
            y: (stroke[n - 2].point.y + stroke[n - 1].point.y) * 0.5
        )
        segments.append(SmoothSubsegment(from: lastMid, to: stroke[n - 1].point, control: nil, strength: (strength(at: n - 2) + strength(at: n - 1)) * 0.5))
        return segments
    }
}

/// The presentation laser: supports GoodNotes-style persistent-while-drawing + grouped hold-and-fade trail, dot mode, 5 InkBridge colors, configurable diameter & halo.
final class LaserTrailView: UIView {
    var color = LaserColor.red.uiColor
    /// 光点 / 渐隐拖尾双模式。
    var mode: LaserPointerMode = .trail
    /// 光斑基础直径（默认 14pt，支持 8~24pt 调节）。
    var dotDiameter: CGFloat = 14
    /// 是否显示外圈柔和光晕。
    var showGlowHalo: Bool = true
    /// 停笔后缓冲 + 整组渐隐总时长（默认 1.5s：约 0.95s 实亮缓冲 + 0.55s 平滑渐隐）。
    var trailFadeDuration: CFTimeInterval = 1.5
    /// Scales the dot and its tail, for a screen seen from across a room.
    var weight: CGFloat = 1
    /// 只读轨迹钩子（供实时语音看屏协同获取当前激光笔圈选/指向坐标，绝不改变原渲染与渐隐行为）。
    var onLaserTrajectoryUpdate: ((_ points: [CGPoint], _ viewportBounds: CGRect, _ isEnded: Bool) -> Void)?

    private var samples: [LaserBeamRenderer.BeamSample] = []
    private var liveStrokePoints: [CGPoint] = []
    private var lastTrajectoryNotifyTime: CFTimeInterval = 0
    private var head: CGPoint?
    private var isActivelyDrawing: Bool = false
    private var lastLiftTime: CFTimeInterval?
    private var currentUniformStrength: CGFloat = 1.0
    private var link: CADisplayLink?
    private var lastDirtyRect: CGRect = .null

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        isAccessibilityElement = false
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var isTracking: Bool { head != nil }

    func apply(settings: LaserSettings) {
        color = settings.color.uiColor
        mode = settings.mode
        dotDiameter = CGFloat(min(max(settings.dotDiameter, 6), 36))
        showGlowHalo = settings.showOuterHalo
        trailFadeDuration = max(settings.trailFadeDurationSeconds, 0.3)
        if mode == .dot {
            samples.removeAll()
        }
        if !isHidden {
            setNeedsDirtyDisplay()
        }
    }

    func begin(at point: CGPoint) {
        head = point
        isActivelyDrawing = true
        lastLiftTime = nil
        currentUniformStrength = 1.0
        liveStrokePoints = [point]
        lastTrajectoryNotifyTime = CACurrentMediaTime()
        if mode == .trail {
            samples.append(LaserBeamRenderer.BeamSample(point: point, time: CACurrentMediaTime(), isStart: true))
            LaserBeamRenderer.trimOverflow(in: &samples)
        } else {
            samples.removeAll()
        }
        start()
    }

    func move(to point: CGPoint) {
        guard head != nil else { return begin(at: point) }
        head = point
        isActivelyDrawing = true
        lastLiftTime = nil
        currentUniformStrength = 1.0
        if LaserBeamRenderer.shouldAppend(point: point, after: liveStrokePoints.last, minDistance: 3.0) {
            liveStrokePoints.append(point)
            if liveStrokePoints.count > 600 { liveStrokePoints.removeFirst(liveStrokePoints.count - 600) }
        }
        if mode == .trail {
            let lastPt = samples.last?.point
            if LaserBeamRenderer.shouldAppend(point: point, after: lastPt, minDistance: 2.0) {
                samples.append(LaserBeamRenderer.BeamSample(point: point, time: CACurrentMediaTime(), isStart: false))
                LaserBeamRenderer.trimOverflow(in: &samples)
            }
        }
        let now = CACurrentMediaTime()
        if now - lastTrajectoryNotifyTime >= 0.25 {
            lastTrajectoryNotifyTime = now
            publishLaserTrajectory(isEnded: false)
        }
        setNeedsDirtyDisplay()
    }

    func end() {
        publishLaserTrajectory(isEnded: true)
        liveStrokePoints.removeAll(keepingCapacity: true)
        head = nil
        isActivelyDrawing = false
        if mode == .dot {
            samples.removeAll()
            lastLiftTime = nil
            rest()
        } else {
            lastLiftTime = CACurrentMediaTime()
            currentUniformStrength = 1.0
            start()
        }
    }

    func clear() {
        liveStrokePoints.removeAll(keepingCapacity: true)
        head = nil
        isActivelyDrawing = false
        lastLiftTime = nil
        currentUniformStrength = 1.0
        samples.removeAll()
        rest()
    }

    private func publishLaserTrajectory(isEnded: Bool) {
        let pts = liveStrokePoints.isEmpty ? (head.map { [$0] } ?? []) : liveStrokePoints
        guard !pts.isEmpty else { return }
        onLaserTrajectoryUpdate?(pts, bounds, isEnded)
        LaserTrajectoryBus.shared.publish(sourceView: self, points: pts, viewportBounds: bounds, isEnded: isEnded)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { clear() }
    }

    private func setNeedsDirtyDisplay() {
        let current = LaserBeamRenderer.boundingRect(
            samples: samples,
            head: head,
            dotDiameter: dotDiameter,
            weight: weight
        )
        let dirty: CGRect
        if lastDirtyRect.isNull {
            dirty = current
        } else if current.isNull {
            dirty = lastDirtyRect
        } else {
            dirty = lastDirtyRect.union(current)
        }
        lastDirtyRect = current
        let clipped = dirty.intersection(bounds)
        if !clipped.isNull && !clipped.isEmpty {
            setNeedsDisplay(clipped)
        }
    }

    private func start() {
        isHidden = false
        setNeedsDirtyDisplay()
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// With no trail left the view is hidden and lets go of its screen-sized bitmap.
    private func rest() {
        link?.invalidate()
        link = nil
        lastDirtyRect = .null
        isHidden = true
        layer.contents = nil
    }

    @objc private func tick() {
        // 落笔书写期间严禁过期移除任何点、严禁衰减，由 move() 直接驱动绘制
        if isActivelyDrawing || head != nil {
            return
        }
        let strength = LaserBeamRenderer.uniformGroupStrength(
            isActivelyDrawing: false,
            lastLiftTime: lastLiftTime,
            trailFadeDuration: trailFadeDuration,
            now: CACurrentMediaTime()
        )
        if strength <= 0.001 || samples.isEmpty {
            samples.removeAll()
            lastLiftTime = nil
            currentUniformStrength = 1.0
            rest()
            return
        }
        if abs(strength - currentUniformStrength) > 0.005 {
            currentUniformStrength = strength
            setNeedsDirtyDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        LaserBeamRenderer.draw(
            samples: samples,
            head: head,
            mode: mode,
            color: color,
            dotDiameter: dotDiameter,
            showGlowHalo: showGlowHalo,
            trailFadeDuration: trailFadeDuration,
            weight: weight,
            uniformStrength: currentUniformStrength,
            in: ctx
        )
    }
}
