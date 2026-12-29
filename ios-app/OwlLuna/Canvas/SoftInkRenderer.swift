import Accelerate
import CoreGraphics

/// 先将一笔的全部笔尖、连接段合成同一张灰度蒙版，再柔化边缘并一次着色。
/// 用完整笔迹在裁切区外多取样，可使相邻画布瓦片共享相同的渐变。
enum SoftInkRenderer {
    static func markerSoftness(_ width: CGFloat) -> CGFloat {
        min(max(width * 0.115, 0.45), 24)
    }

    /// 用三次一维可分离的方框滤波近似高斯。只处理命中当前视口的区域。
    @discardableResult
    static func draw(
        bounds: CGRect, softness: CGFloat, color: CGColor, alpha: CGFloat, in ctx: CGContext,
        mask drawMask: (CGContext) -> Void
    ) -> Bool {
        guard !bounds.isEmpty, !bounds.isInfinite, softness.isFinite, softness > 0 else { return false }
        let margin = ceil(softness * 3 + 3)
        let visible = bounds.insetBy(dx: -margin, dy: -margin).intersection(ctx.boundingBoxOfClipPath)
        guard !visible.isEmpty else { return true }
        let rect = visible.insetBy(dx: -margin, dy: -margin).integral
        // 放大或长距离拖尾下限制临时像素数量。笔尖越宽，需要的蒙版分辨率越低。
        let scale = min(max(1, hypot(ctx.ctm.a, ctx.ctm.b)), 2, max(1, 5 / softness),
                        sqrt(1_250_000 / (rect.width * rect.height)), 8192 / max(rect.width, rect.height))
        guard scale > 0, scale.isFinite else { return false }
        let w = Int(ceil(rect.width * scale)), h = Int(ceil(rect.height * scale))
        let pitch = (w + 63) & ~63
        let gray = CGColorSpaceCreateDeviceGray()
        func buffer() -> CGContext? {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: pitch,
                      space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        guard let source = buffer(), let result = buffer(), let input = source.data, let output = result.data else {
            return false
        }
        let sampleRect = CGRect(origin: rect.origin, size: CGSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale))
        source.scaleBy(x: scale, y: scale)
        source.translateBy(x: -rect.minX, y: -rect.minY)
        source.setFillColor(gray: 1, alpha: 1)
        source.setStrokeColor(gray: 1, alpha: 1)
        drawMask(source)
        source.flush()

        var a = vImage_Buffer(data: input, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: pitch)
        var b = vImage_Buffer(data: output, height: a.height, width: a.width, rowBytes: pitch)
        let radius = min(max(1, Int(softness * scale)), (min(w, h) - 1) / 2)
        guard radius > 0 else { return false }
        let kernel = UInt32(radius * 2 + 1)
        let flags = vImage_Flags(kvImageBackgroundColorFill)
        guard vImageBoxConvolve_Planar8(&a, &b, nil, 0, 0, kernel, kernel, 0, flags) == kvImageNoError,
              vImageBoxConvolve_Planar8(&b, &a, nil, 0, 0, kernel, kernel, 0, flags) == kvImageNoError,
              vImageBoxConvolve_Planar8(&a, &b, nil, 0, 0, kernel, kernel, 0, flags) == kvImageNoError,
              let image = result.makeImage() else { return false }

        ctx.saveGState()
        ctx.interpolationQuality = .medium
        ctx.clip(to: sampleRect, mask: image)
        ctx.setAlpha(alpha)
        ctx.setFillColor(color)
        ctx.fill(sampleRect)
        ctx.restoreGState()
        return true
    }
}
