import CoreGraphics
import Foundation
import ImageIO
import UIKit
import Vision

// MARK: - 题图 OCR 与几何锚点候选值类型

/// 题图上识别出的单个文字框（统一使用 `sourceUV` 左上角原点 0...1 坐标系）。
public struct LessonOCRTextBox: Codable, Hashable, Sendable {
    public let text: String
    public let boundingBoxUV: CGRect
    public let confidence: Double

    public init(text: String, boundingBoxUV: CGRect, confidence: Double) {
        self.text = text
        self.boundingBoxUV = boundingBoxUV
        self.confidence = confidence
    }
}

/// 几何吸附命中类型。
public enum LessonAnchorSnapKind: String, Codable, Hashable, Sendable {
    /// 两条以上实线支持交点或折点。
    case intersection
    /// 清晰孤立线段端点。
    case endpoint
    /// 附近无高置信唯一交点/端点，以临时定位点呈现等待教师轻点或拖正。
    case unverifiedNearLabel
}

/// 题图几何锚点候选项（供准备态核对条展示、防重复贴字与教师手动微调）。
public struct LessonAnchorCandidate: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// 归一化 `sourceUV` 坐标（左上角为 `(0, 0)`，右下角为 `(1, 1)`，排除 EXIF 旋转歧义）。
    public let sourceUV: CGPoint
    /// 原图中字母文字本身所在框（`sourceUV` 坐标系）。
    public let labelBoxUV: CGRect
    /// 综合置信度（`0...1`）。
    public let confidence: Double
    /// 题图中该顶点旁是否已印有清晰字母（为 `true` 时演示层不重复贴字）。
    public let isAlreadyLabeledInPhoto: Bool
    /// 是否需要教师在准备态核对条确认或拖拽校正（低置信、同名字母、多交点歧义或未吸附时为 `true`）。
    public let needsUserConfirmation: Bool
    public let snapKind: LessonAnchorSnapKind

    public init(
        id: String? = nil,
        name: String,
        sourceUV: CGPoint,
        labelBoxUV: CGRect,
        confidence: Double,
        isAlreadyLabeledInPhoto: Bool = true,
        needsUserConfirmation: Bool,
        snapKind: LessonAnchorSnapKind
    ) {
        self.id = id ?? "photo_anchor_\(name)_\(Int((sourceUV.x * 1000).rounded()))_\(Int((sourceUV.y * 1000).rounded()))"
        self.name = name
        self.sourceUV = sourceUV
        self.labelBoxUV = labelBoxUV
        self.confidence = min(max(confidence, 0), 1)
        self.isAlreadyLabeledInPhoto = isAlreadyLabeledInPhoto
        self.needsUserConfirmation = needsUserConfirmation
        self.snapKind = snapKind
    }
}

/// 提取出的题图几何骨架（供准备态核对条拖动吸附复用，不保留整张位图内存）。
public struct LessonDetectedPhotoGeometry: Sendable {
    public let imagePixelSize: CGSize
    public let candidateVerticesUV: [CGPoint]

    public init(imagePixelSize: CGSize, candidateVerticesUV: [CGPoint]) {
        self.imagePixelSize = imagePixelSize
        self.candidateVerticesUV = candidateVerticesUV
    }
}

/// 题图文字与几何锚点识别汇总结果。
public struct LessonAnchorRecognitionResult: Sendable {
    public let fullText: String
    public let textBoxes: [LessonOCRTextBox]
    public let candidates: [LessonAnchorCandidate]
    public let duplicateLetterNames: [String]
    public let geometry: LessonDetectedPhotoGeometry
    /// 均相对于方向已归正的完整原图，左上角为原点。没有足够证据时不建议裁图。
    public let figureRectUV: CGRect?
    public let problemRectUV: CGRect?
    /// 仅供检索和辅助理解。上下分式和下标等印刷细节以原图题干为准。
    public let problemText: String
    public let isTextOnly: Bool

    public init(
        fullText: String,
        textBoxes: [LessonOCRTextBox],
        candidates: [LessonAnchorCandidate],
        duplicateLetterNames: [String],
        geometry: LessonDetectedPhotoGeometry,
        figureRectUV: CGRect? = nil,
        problemRectUV: CGRect? = nil,
        problemText: String = "",
        isTextOnly: Bool = false
    ) {
        self.fullText = fullText
        self.textBoxes = textBoxes
        self.candidates = candidates
        self.duplicateLetterNames = duplicateLetterNames
        self.geometry = geometry
        self.figureRectUV = figureRectUV
        self.problemRectUV = problemRectUV
        self.problemText = problemText
        self.isTextOnly = isTextOnly
    }
}

// MARK: - Apple Vision + CoreGraphics 题图文字与几何锚点识别器

/// 基于 Apple Vision (`VNRecognizeTextRequest`，中英混合) 与 CoreGraphics 灰度线图分析的题图锚点定位器：
/// - 自动处理 `UIImage.imageOrientation` EXIF 方向，并将 Vision 左下原点归一化坐标正确翻转至 `sourceUV` 左上原点；
/// - 复刻 `BoardTutorMVP/public/photo-anchors.mjs` 的无损线图几何算法：行/列细笔画中心跟踪 + 截端最小二乘直线拟合 +
///   实墨迹支撑交点/折点检测 + 单侧洁净端点检测；
/// - 严格过滤文字框内像素，拒绝将字母中心、穿过字框的线条或虚拟延长线交点误判为顶点；
/// - 吸附半径按图像分辨率与规范 `550` 逻辑尺度等比缩放，输出带 `needsUserConfirmation` 与 `isAlreadyLabeledInPhoto`
///   的候选锚点列表，并支持教师手动拖拽时的磁吸校正。
public enum LessonAnchorRecognizer {

    private struct LineSegment {
        let x: Double
        let y: Double
        let dx: Double
        let dy: Double
        let len: Double
        let width: Double
    }

    private struct VertexCandidate {
        let x: Double
        let y: Double
        let kind: LessonAnchorSnapKind
    }

    private struct OCRBoxPx {
        let text: String
        let x: Double
        let y: Double
        let w: Double
        let h: Double
        let uvRect: CGRect
        let confidence: Double
    }

    // MARK: - 公开异步识别入口（脱离主线程执行）

    /// 对给定题图执行中英混合 OCR 与几何顶点吸附定位。
    public static func recognize(image: UIImage) async throws -> LessonAnchorRecognitionResult {
        guard let oriented = renderUprightCGImage(from: image, maxDimension: 1600) else {
            return LessonAnchorRecognitionResult(
                fullText: "",
                textBoxes: [],
                candidates: [],
                duplicateLetterNames: [],
                geometry: LessonDetectedPhotoGeometry(imagePixelSize: .zero, candidateVerticesUV: [])
            )
        }

        // Vision 可能在首次加载语言资源时长时间等候系统服务。使用可取消的数据流，
        // 换题或讲解启动后，即使系统识别还没返回也不会卡住主线程或改动新题。
        let (results, continuation) = AsyncThrowingStream<LessonAnchorRecognitionResult, Error>.makeStream()
        let worker = Task.detached(priority: .userInitiated) {
            do {
                continuation.yield(try recognizeSync(uprightImage: oriented))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        defer { worker.cancel() }
        for try await result in results { return result }
        throw CancellationError()
    }

    /// 供教师在准备态手动拖拽点位时吸附至真实线端/交点（最大吸附半径按分辨率对应约 8 逻辑单位，与 `photo-anchors.mjs` 一致）。
    public static func snap(
        pointUV: CGPoint,
        in geometry: LessonDetectedPhotoGeometry,
        maxRadiusLogical: Double = 8.0
    ) -> CGPoint? {
        guard pointUV.x.isFinite, pointUV.y.isFinite,
              (0.0...1.0).contains(pointUV.x),
              (0.0...1.0).contains(pointUV.y),
              !geometry.candidateVerticesUV.isEmpty else {
            return nil
        }

        let w = max(Double(geometry.imagePixelSize.width), 1.0)
        let h = max(Double(geometry.imagePixelSize.height), 1.0)
        let scale = 550.0 / max(w, h)
        let px = Double(pointUV.x) * w * scale
        let py = Double(pointUV.y) * h * scale

        var bestUV: CGPoint?
        var firstDist = Double.infinity
        var secondDist = Double.infinity

        for v in geometry.candidateVerticesUV {
            let vx = Double(v.x) * w * scale
            let vy = Double(v.y) * h * scale
            let d = hypot(px - vx, py - vy)
            if d < firstDist {
                secondDist = firstDist
                firstDist = d
                bestUV = v
            } else if d < secondDist {
                secondDist = d
            }
        }

        guard let bestUV,
              firstDist <= maxRadiusLogical,
              secondDist > firstDist + max(3.0, firstDist * 0.4) else {
            return nil
        }
        return bestUV
    }

    // MARK: - 坐标与方向转换工具（可复用与单测）

    /// 将 Vision 左下原点归一化框安全转换为 `sourceUV` 左上原点归一化框。
    public static func visionBoundingBoxToSourceUV(_ visionBox: CGRect) -> CGRect {
        let minX = min(max(visionBox.origin.x, 0), 1)
        let width = min(max(visionBox.size.width, 0), 1 - minX)
        let flippedY = 1.0 - visionBox.origin.y - visionBox.size.height
        let minY = min(max(flippedY, 0), 1)
        let height = min(max(visionBox.size.height, 0), 1 - minY)
        return CGRect(x: minX, y: minY, width: width, height: height)
    }

    /// 将 `UIImage.Orientation` 映射为 `CGImagePropertyOrientation`。
    public static func cgImageOrientation(for orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }

    // MARK: - 核心同步执行管线

    private static func recognizeSync(uprightImage cgImage: CGImage) throws -> LessonAnchorRecognitionResult {
        let w = cgImage.width
        let h = cgImage.height
        let imageSize = CGSize(width: w, height: h)

        // 纯色图片没有可识别文字。保留深色、有纹理的素材走 OCR，避免误把黑底白字丢掉。
        let thumbnailSize = 32
        var sample = [UInt8](repeating: 0, count: thumbnailSize * thumbnailSize)
        if let context = CGContext(data: &sample, width: thumbnailSize, height: thumbnailSize,
                                   bitsPerComponent: 8, bytesPerRow: thumbnailSize,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: thumbnailSize, height: thumbnailSize))
            if sample.min() == sample.max() {
                return LessonAnchorRecognitionResult(fullText: "", textBoxes: [], candidates: [], duplicateLetterNames: [],
                    geometry: LessonDetectedPhotoGeometry(imagePixelSize: imageSize, candidateVerticesUV: []))
            }
        }

        try Task.checkCancellation()
        let (textBoxes, slope) = try runVisionTextRecognition(on: cgImage)
        try Task.checkCancellation()
        let fullText = textBoxes
            .sorted { lhs, rhs in
                let dy = abs(lhs.boundingBoxUV.minY - rhs.boundingBoxUV.minY)
                if dy > 0.025 { return lhs.boundingBoxUV.minY < rhs.boundingBoxUV.minY }
                return lhs.boundingBoxUV.minX < rhs.boundingBoxUV.minX
            }
            .map(\.text)
            .joined(separator: "\n")

        // 2. 基于 CoreGraphics RGBA 灰度墨迹图提取直线段与真实交点/端点
        let ink = inkMask(in: cgImage)
        let (detectedVertices, detectedSegments) = detectGeometryVertices(in: cgImage, ink: ink)
        let layout = LessonImageAnalysis.analyze(ink: ink, width: w, height: h, textBoxes: textBoxes, lineSlope: slope)

        // 3. 将 OCR 文字框转换至像素坐标并过滤位于文字区域内的伪顶点
        let wf = Double(w)
        let hf = Double(h)
        // 参考 550 逻辑画板单位按分辨率缩放像素容差
        let pitch = 550.0 / max(wf, hf) // 每个像素对应的逻辑单位
        let pxPerLogical = max(wf, hf) / 550.0

        var ocrBoxesPx: [OCRBoxPx] = []
        ocrBoxesPx.reserveCapacity(textBoxes.count)
        var singleLetterCounts: [String: Int] = [:]

        for box in textBoxes {
            let trimmed = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let pxBox = OCRBoxPx(
                text: trimmed,
                x: Double(box.boundingBoxUV.minX) * wf,
                y: Double(box.boundingBoxUV.minY) * hf,
                w: Double(box.boundingBoxUV.width) * wf,
                h: Double(box.boundingBoxUV.height) * hf,
                uvRect: box.boundingBoxUV,
                confidence: box.confidence
            )
            ocrBoxesPx.append(pxBox)
            if isIsolatedVertexLetterName(trimmed) {
                singleLetterCounts[trimmed, default: 0] += 1
            }
        }

        let textMaskMarginPx = 1.5 * pxPerLogical
        let visibleVertices = detectedVertices.filter { v in
            !ocrBoxesPx.contains { box in
                v.x >= box.x - textMaskMarginPx && v.x <= box.x + box.w + textMaskMarginPx &&
                v.y >= box.y - textMaskMarginPx && v.y <= box.y + box.h + textMaskMarginPx
            }
        }

        // 4. 在孤立单字母周围按分辨率缩放半径吸附至最近唯一真实顶点（防把公式字母或跨线字母当顶点）
        let duplicateLetters = singleLetterCounts.filter { $0.value > 1 }.map(\.key).sorted()
        let candidates = associateIsolatedLetters(
            ocrBoxes: ocrBoxesPx,
            singleLetterCounts: singleLetterCounts,
            visibleVertices: visibleVertices,
            segments: detectedSegments,
            width: wf,
            height: hf,
            pitch: pitch,
            pxPerLogical: pxPerLogical
        )

        let verticesUV = visibleVertices.map { v in
            CGPoint(
                x: min(max(v.x / wf, 0), 1),
                y: min(max(v.y / hf, 0), 1)
            )
        }

        return LessonAnchorRecognitionResult(
            fullText: fullText,
            textBoxes: textBoxes,
            candidates: candidates,
            duplicateLetterNames: duplicateLetters,
            geometry: LessonDetectedPhotoGeometry(imagePixelSize: imageSize, candidateVerticesUV: verticesUV),
            figureRectUV: layout.figureRectUV,
            problemRectUV: layout.problemRectUV,
            problemText: layout.problemText,
            isTextOnly: layout.isTextOnly
        )
    }

    // MARK: - Vision OCR（中英混合 + 单字母子框细分）

    private static func runVisionTextRecognition(on cgImage: CGImage) throws -> ([LessonOCRTextBox], CGFloat) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.010

        let desired = ["zh-Hans", "en-US"]
        if let supported = try? request.supportedRecognitionLanguages() {
            let filtered = desired.filter { supported.contains($0) }
            if !filtered.isEmpty {
                request.recognitionLanguages = filtered
            }
        } else {
            request.recognitionLanguages = desired
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try handler.perform([request])

        guard let observations = request.results, !observations.isEmpty else {
            return ([], 0)
        }

        var boxes: [LessonOCRTextBox] = []
        var slopes: [CGFloat] = []
        boxes.reserveCapacity(observations.count)

        for obs in observations.prefix(512) {
            guard let top = obs.topCandidates(1).first else { continue }
            let rawText = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }
            let confidence = Double(top.confidence)
            let uvRect = visionBoundingBoxToSourceUV(obs.boundingBox)
            guard uvRect.width > 0, uvRect.height > 0 else { continue }
            // 实拍纸面可能略有倾斜。用多行文字上边沿的中位斜率拼回同行，保留原图坐标。
            let dx = (obs.topRight.x - obs.topLeft.x) * CGFloat(cgImage.width)
            let dy = (obs.topLeft.y - obs.topRight.y) * CGFloat(cgImage.height)
            if rawText.count >= 4, dx > 0, abs(dy) < 0.3 * dx { slopes.append(dy / dx) }

            // 若 Vision 将同一行相距较远的孤立顶点字母合并（如 "A   B"），按空白拆出各自子框
            let parts = rawText.split(whereSeparator: \.isWhitespace)
            if parts.count > 1, parts.count <= 4, parts.allSatisfy({ isIsolatedVertexLetterName(String($0)) }) {
                var searchStart = top.string.startIndex
                var emittedSubBox = false
                for part in parts {
                    if let range = top.string.range(of: String(part), range: searchStart..<top.string.endIndex),
                       let subObs = try? top.boundingBox(for: range) {
                        let subUV = visionBoundingBoxToSourceUV(subObs.boundingBox)
                        if subUV.width > 0, subUV.height > 0 {
                            boxes.append(LessonOCRTextBox(
                                text: String(part),
                                boundingBoxUV: subUV,
                                confidence: confidence
                            ))
                            emittedSubBox = true
                        }
                        searchStart = range.upperBound
                    }
                }
                if emittedSubBox {
                    continue
                }
            }

            boxes.append(LessonOCRTextBox(
                text: rawText,
                boundingBoxUV: uvRect,
                confidence: confidence
            ))
        }

        slopes.sort()
        return (boxes, slopes.count >= 3 ? slopes[slopes.count / 2] : 0)
    }

    // MARK: - CoreGraphics 细线拟合、实支撑交点与洁净端点提取（对齐 photo-anchors.mjs）

    private static func inkMask(in cgImage: CGImage) -> [UInt8] {
        let w = cgImage.width
        let h = cgImage.height
        guard min(w, h) >= 32, max(w, h) <= 4096, w * h <= 2048 * 2048 else {
            return []
        }

        let bytesPerPixel = 4
        let bytesPerRow = w * bytesPerPixel
        var rgba = [UInt8](repeating: 255, count: h * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return []
        }

        // 透明区域按白纸底处理（与 photo-anchors.mjs 一致）
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let pixelCount = w * h

        // 计算局部纸底亮度，兼容白底截图与轻微偏灰的实拍作业纸
        var lumaHist = [Int](repeating: 0, count: 256)
        for i in stride(from: 0, to: rgba.count, by: 16) {
            let luma = (Int(rgba[i]) + 2 * Int(rgba[i + 1]) + Int(rgba[i + 2])) >> 2
            lumaHist[luma] += 1
        }
        let sampledTotal = lumaHist.reduce(0, +)
        var acc = 0
        var paperLuma = 255
        let targetRank = Int(Double(sampledTotal) * 0.78)
        for level in 0..<256 {
            acc += lumaHist[level]
            if acc >= targetRank {
                paperLuma = level
                break
            }
        }
        // 深色背景直接跳过（避免反色黑板或纯暗图误识别噪声）
        guard paperLuma >= 120 else { return [] }

        let adaptiveDarkThreshold = max(240, min(360, Int(Double(paperLuma) * 4.0 * 0.34)))
        var ink = [UInt8](repeating: 0, count: pixelCount)
        var inkCount = 0
        var j = 0
        for i in 0..<pixelCount {
            let r = Int(rgba[j])
            let g = Int(rgba[j + 1])
            let b = Int(rgba[j + 2])
            let a = Int(rgba[j + 3])
            j += 4
            let dark = 4 * paperLuma - r - 2 * g - b
            if dark * a > adaptiveDarkThreshold * 255 {
                ink[i] = 1
                inkCount += 1
            }
        }

        // 过稀或过密纹理（如纯文字密排页/自然景物照片）跳过几何直线拟合
        guard inkCount >= 16, Double(inkCount) <= Double(pixelCount) * 0.22 else {
            return []
        }
        return ink
    }

    private static func detectGeometryVertices(in cgImage: CGImage, ink: [UInt8]) -> ([VertexCandidate], [LineSegment]) {
        let w = cgImage.width, h = cgImage.height
        let wf = Double(w), hf = Double(h)
        let pitch = 550.0 / max(wf, hf)
        guard !ink.isEmpty, pitch <= 4.0 else { return ([], []) }

        let minRun = max(16, Int(ceil(26.0 / pitch)))
        let thick = max(4, Int(ceil(5.0 / pitch)))
        var segments: [LineSegment] = []

        final class Track {
            let startCoord: Int
            var ys: [Double] = []
            var totalWidth: Double = 0
            var last: Double = 0
            var used = false

            init(startCoord: Int) {
                self.startCoord = startCoord
            }
        }

        func finishTrack(_ track: Track, flip: Bool) {
            let n = track.ys.count
            guard n >= minRun else { return }
            let cut = min(n / 6, thick)
            let spanCount = n - 2 * cut
            guard spanCount >= 4 else { return }
            let mid = Double(n - 1) / 2.0
            var sum = 0.0
            var xy = 0.0
            var xx = 0.0
            for idx in cut..<(n - cut) {
                let d = Double(idx) - mid
                let v = track.ys[idx]
                sum += v
                xy += d * v
                xx += d * d
            }
            guard xx > 1e-9 else { return }
            let slope = xy / xx
            guard abs(slope) <= 1.05 else { return }
            let base = sum / Double(spanCount) - mid * slope

            var err = 0.0
            for idx in cut..<(n - cut) {
                let residual = track.ys[idx] - base - slope * Double(idx)
                err += residual * residual
            }
            let maxResidual = max(0.55, 0.22 / pitch)
            guard err / Double(spanCount) <= maxResidual * maxResidual else { return }

            let sx = flip ? base : Double(track.startCoord)
            let sy = flip ? Double(track.startCoord) : base
            let dx = flip ? slope : 1.0
            let dy = flip ? 1.0 : slope
            segments.append(LineSegment(
                x: sx,
                y: sy,
                dx: dx,
                dy: dy,
                len: Double(n - 1),
                width: track.totalWidth / Double(n)
            ))
        }

        func scan(flip: Bool) -> Bool {
            let rows = flip ? h : w
            let cols = flip ? w : h
            let strideStep = flip ? 1 : w
            var live: [Track] = []
            var held = [Track?](repeating: nil, count: cols + 4)
            var fresh = [Track?](repeating: nil, count: cols + 4)
            var runs = 0

            for x in 0...rows {
                var current: [Track] = []
                var y = 0
                var idx = flip ? x * w : x

                if x < rows {
                    while y < cols {
                        if ink[idx] == 0 {
                            y += 1
                            idx += strideStep
                            continue
                        }
                        let first = y
                        while y < cols && ink[idx] != 0 {
                            y += 1
                            idx += strideStep
                        }
                        let runLen = y - first
                        if runLen > thick { continue }
                        runs += 1
                        if runs > 120_000 { return false }

                        let center = Double(first + y - 1) / 2.0
                        let key = Int(center.rounded()) + 2
                        var matched: Track? = nil
                        let lowKey = max(0, key - 2)
                        let highKey = min(cols + 3, key + 2)
                        for probe in lowKey...highKey {
                            guard let p = held[probe], !p.used, abs(center - p.last) <= 1.5 else { continue }
                            if matched != nil {
                                matched = nil
                                break
                            }
                            matched = p
                        }

                        // 转弯分段，防止折线或字符笔画被拟合为单一长线
                        if let existing = matched, existing.ys.count >= 8 {
                            let count = existing.ys.count
                            let predicted = existing.ys[0] + (center - existing.ys[0]) * Double(count / 2) / Double(count)
                            if abs(predicted - existing.ys[count / 2]) > max(1.15, 0.4 / pitch) {
                                matched = nil
                            }
                        }

                        let active = matched ?? Track(startCoord: x)
                        active.used = true
                        active.last = center
                        active.ys.append(center)
                        active.totalWidth += Double(runLen)
                        current.append(active)
                        if key >= 0 && key < fresh.count {
                            fresh[key] = active
                        }
                    }
                }

                for track in live where !track.used {
                    finishTrack(track, flip: flip)
                }
                if segments.count > 180 { return false }

                for track in current {
                    track.used = false
                }
                for k in held.indices { held[k] = nil }
                swap(&held, &fresh)
                live = current
            }
            return true
        }

        guard scan(flip: false), scan(flip: true) else {
            return ([], [])
        }

        // 收集实支撑交点与单侧洁净端点
        var vertices: [VertexCandidate] = []
        let margin = max(3.0, (4.0 / pitch).rounded())
        let dedupeRadiusPx = max(2.0, 2.0 / pitch)

        func addVertex(_ x: Double, _ y: Double, kind: LessonAnchorSnapKind) {
            guard vertices.count <= 128,
                  x >= margin, y >= margin,
                  x < wf - margin, y < hf - margin else {
                return
            }
            let duplicate = vertices.contains { hypot($0.x - x, $0.y - y) < dedupeRadiusPx }
            if !duplicate {
                vertices.append(VertexCandidate(x: x, y: y, kind: kind))
            }
        }

        func isDarkPixel(_ x: Double, _ y: Double) -> Bool {
            let ix = Int(x.rounded())
            let iy = Int(y.rounded())
            guard ix >= 1, ix < w - 1, iy >= 1, iy < h - 1 else { return false }
            let k = iy * w + ix
            return ink[k] != 0 || ink[k - 1] != 0 || ink[k + 1] != 0 || ink[k - w] != 0 || ink[k + w] != 0
        }

        func isInkSupported(_ s: LineSegment, t: Double) -> Bool {
            let end = max(0.0, min(s.len, t))
            if abs(t - end) > max(4.0, 7.0 / pitch) { return false }
            var cursor = t
            let step: Double = end > t ? 1.0 : (end < t ? -1.0 : 0.0)
            while true {
                if !isDarkPixel(s.x + cursor * s.dx, s.y + cursor * s.dy) {
                    return false
                }
                if abs(cursor - end) < 1.0 || step == 0 {
                    return true
                }
                cursor += step
            }
        }

        // 1) 两线段真实交点（排除近平行与无墨迹虚延长）
        for i in 0..<segments.count {
            let a = segments[i]
            let normA = hypot(a.dx, a.dy)
            for j in 0..<i {
                let b = segments[j]
                let det = a.dx * b.dy - a.dy * b.dx
                if abs(det) < 0.42 * normA * hypot(b.dx, b.dy) { continue }
                let rx = b.x - a.x
                let ry = b.y - a.y
                let u = (rx * b.dy - ry * b.dx) / det
                let v = (rx * a.dy - ry * a.dx) / det
                if isInkSupported(a, t: u) && isInkSupported(b, t: v) {
                    addVertex(a.x + u * a.dx, a.y + u * a.dy, kind: .intersection)
                }
            }
        }

        // 2) 洁净端点（仅一侧有线）
        let endpointRadius = max(5, Int(ceil(7.0 / pitch)))
        for s in segments {
            let norm = hypot(s.dx, s.dy)
            guard norm > 1e-6 else { continue }
            for sign in [-1.0, 1.0] {
                let t = sign < 0 ? 0.0 : s.len
                let px = s.x + s.dx * t
                let py = s.y + s.dy * t
                guard px >= Double(endpointRadius),
                      py >= Double(endpointRadius),
                      px < wf - Double(endpointRadius),
                      py < hf - Double(endpointRadius),
                      isDarkPixel(px, py) else {
                    continue
                }
                let k = sign / norm
                var isClean = true
                let yMin = Int(ceil(py - Double(endpointRadius)))
                let yMax = Int(floor(py + Double(endpointRadius)))
                let xMin = Int(ceil(px - Double(endpointRadius)))
                let xMax = Int(floor(px + Double(endpointRadius)))

                outer: for row in yMin...yMax {
                    for col in xMin...xMax {
                        if ink[row * w + col] == 0 { continue }
                        let dx = Double(col) - px
                        let dy = Double(row) - py
                        if (dx * s.dx + dy * s.dy) * k > 1.35 ||
                            abs((dx * s.dy - dy * s.dx) * k) > s.width / 2.0 + 1.1 {
                            isClean = false
                            break outer
                        }
                    }
                }
                if isClean {
                    addVertex(px, py, kind: .endpoint)
                }
            }
        }

        guard vertices.count <= 128 else { return ([], segments) }
        return (vertices, segments)
    }

    // MARK: - 孤立字母与顶点关联（过滤公式邻近框与跨线框）

    private static func associateIsolatedLetters(
        ocrBoxes: [OCRBoxPx],
        singleLetterCounts: [String: Int],
        visibleVertices: [VertexCandidate],
        segments: [LineSegment],
        width: Double,
        height: Double,
        pitch: Double,
        pxPerLogical: Double
    ) -> [LessonAnchorCandidate] {
        func nearestUnambiguousVertex(to point: CGPoint, maxRadiusPx: Double) -> (vertex: VertexCandidate, distance: Double, isAmbiguous: Bool)? {
            var best: VertexCandidate?
            var first = Double.infinity
            var second = Double.infinity
            for v in visibleVertices {
                let d = hypot(Double(point.x) - v.x, Double(point.y) - v.y)
                if d < first {
                    second = first
                    first = d
                    best = v
                } else if d < second {
                    second = d
                }
            }
            guard let best, first <= maxRadiusPx else { return nil }
            let unambiguous = second > first + max(3.0 * pxPerLogical, first * 0.4)
            return (best, first, !unambiguous)
        }

        // 记录吸附到同一顶点的冲突检测
        var vertexClaimedIndex: [Int: Int] = [:]
        var provisional: [(box: OCRBoxPx, vertexIndex: Int?, snapKind: LessonAnchorSnapKind, uv: CGPoint, needsConfirm: Bool, confidence: Double)] = []

        for box in ocrBoxes {
            guard isIsolatedVertexLetterName(box.text) else { continue }
            guard box.confidence >= 0.45 else { continue }
            let logicalH = box.h * pitch
            guard logicalH >= 4.0, logicalH <= 42.0 else { continue }
            let aspect = box.w / max(box.h, 1.0)
            guard aspect >= 0.12, aspect <= 1.8 else { continue }

            // 与另一个 OCR 框紧邻时极可能是算式或句子的一部分（如 "AB = CD"），跳过
            let isPartOfFormulaOrSentence = ocrBoxes.contains { other in
                if other.x == box.x && other.y == box.y && other.text == box.text { return false }
                let hGap = max(box.x - (other.x + other.w), other.x - (box.x + box.w))
                let vGap = max(box.y - (other.y + other.h), other.y - (box.y + box.h))
                return hGap < box.h && vGap < 0.42 * box.h
            }
            if isPartOfFormulaOrSentence { continue }

            let centerX = box.x + box.w / 2.0
            let centerY = box.y + box.h / 2.0

            // 线段直接穿过字母框中心区域时，难以可靠区分标签与底图线
            let crossedByStroke = segments.contains { s in
                let segDX = s.dx * s.len
                let segDY = s.dy * s.len
                let u = (centerX - s.x) / max(box.w, 1.0)
                let v = (centerY - s.y) / max(box.h, 1.0)
                let a = segDX / max(box.w, 1.0)
                let c = segDY / max(box.h, 1.0)
                let denom = a * a + c * c
                guard denom > 1e-9 else { return false }
                let t = max(0.0, min(1.0, (u * a + v * c) / denom))
                return hypot(u - t * a, v - t * c) < 0.5
            }

            let isDuplicateName = (singleLetterCounts[box.text] ?? 0) > 1
            let snapRadiusPx = min(30.0 * pxPerLogical, 2.0 * box.h + 3.0 * pxPerLogical)

            if !crossedByStroke,
               let match = nearestUnambiguousVertex(to: CGPoint(x: centerX, y: centerY), maxRadiusPx: snapRadiusPx),
               let vIndex = visibleVertices.firstIndex(where: { $0.x == match.vertex.x && $0.y == match.vertex.y }) {
                let snappedUV = CGPoint(
                    x: min(max(match.vertex.x / width, 0), 1),
                    y: min(max(match.vertex.y / height, 0), 1)
                )
                let distanceFactor = max(0.5, 1.0 - (match.distance / max(snapRadiusPx, 1.0)) * 0.35)
                let combinedConfidence = min(1.0, box.confidence * distanceFactor)
                let needsConfirm = isDuplicateName || match.isAmbiguous || box.confidence < 0.72 || combinedConfidence < 0.68

                let idx = provisional.count
                if let previousClaim = vertexClaimedIndex[vIndex] {
                    // 两个不同字母争夺同一交点 → 均标记为需教师手动确认
                    provisional[previousClaim].needsConfirm = true
                    provisional.append((box, vIndex, match.vertex.kind, snappedUV, true, combinedConfidence * 0.75))
                } else {
                    vertexClaimedIndex[vIndex] = idx
                    provisional.append((box, vIndex, match.vertex.kind, snappedUV, needsConfirm, combinedConfidence))
                }
            } else if box.confidence >= 0.70 {
                // 清晰孤立字母但未吸附到唯一真实交点（例如拍照倾斜或圆上切点）：
                // 生成临时定位点并强制 needsUserConfirmation = true，供教师在核对条拖正（规范第 04.5 节）
                let labelCenterUV = CGPoint(
                    x: min(max(centerX / width, 0), 1),
                    y: min(max(centerY / height, 0), 1)
                )
                provisional.append((box, nil, .unverifiedNearLabel, labelCenterUV, true, box.confidence * 0.5))
            }
        }

        return provisional
            .map { item in
                LessonAnchorCandidate(
                    name: item.box.text,
                    sourceUV: item.uv,
                    labelBoxUV: item.box.uvRect,
                    confidence: item.confidence,
                    isAlreadyLabeledInPhoto: true,
                    needsUserConfirmation: item.needsConfirm,
                    snapKind: item.snapKind
                )
            }
            .sorted { lhs, rhs in
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.confidence > rhs.confidence
            }
    }

    private static func isIsolatedVertexLetterName(_ text: String) -> Bool {
        guard text.count == 1, let ch = text.first else { return false }
        return ch.isASCII && ch.isUppercase && ch.isLetter
    }

    // MARK: - EXIF 方向归一化渲染（确保 Vision 与 CoreGraphics 坐标 100% 统一）

    private static func renderUprightCGImage(from image: UIImage, maxDimension: CGFloat) -> CGImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image.cgImage }

        let pixelScale = max(image.scale, 1.0)
        var targetW = size.width * pixelScale
        var targetH = size.height * pixelScale
        let longest = max(targetW, targetH)
        if longest > maxDimension && longest > 0 {
            let ratio = maxDimension / longest
            targetW = (targetW * ratio).rounded()
            targetH = (targetH * ratio).rounded()
        }
        let intW = max(1, Int(targetW))
        let intH = max(1, Int(targetH))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: intW, height: intH), format: format)
        let rendered = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: intW, height: intH))
            image.draw(in: CGRect(x: 0, y: 0, width: intW, height: intH))
        }
        return rendered.cgImage
    }
}
