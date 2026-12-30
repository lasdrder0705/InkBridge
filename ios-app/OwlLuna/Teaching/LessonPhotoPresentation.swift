import InkBridgeKit
import UIKit

/// 题干与插图来自同一张转正后的照片。只取像素视图，不重绘公式、坐标轴或顶点标签。
struct LessonPhotoPresentation {
    let layout: LessonPhotoLayout
    let figure: UIImage?
    let statement: UIImage?
    let figureUV: LessonRect?
    let problemUV: LessonRect?

    init(original: UIImage, recognition: LessonAnchorRecognitionResult?) {
        self.init(original: original, figure: recognition?.figureRectUV.map(Self.rect),
                  problem: recognition?.problemRectUV.map(Self.rect), textOnly: recognition?.isTextOnly == true)
    }

    init(original: UIImage, source: LessonSource) {
        self.init(original: original, figure: source.photoFigureUV, problem: source.photoProblemUV,
                  textOnly: source.photoLayout == .textOnly)
    }

    private init(original: UIImage, figure: LessonRect?, problem: LessonRect?, textOnly: Bool) {
        let text = Self.crop(original, to: problem)
        let diagram = Self.crop(original, to: figure)
        statement = text?.image
        problemUV = text?.uv
        if let diagram {
            self.figure = diagram.image
            figureUV = diagram.uv
            layout = .extractedFigure
        } else if textOnly, text != nil {
            self.figure = nil
            figureUV = nil
            layout = .textOnly
        } else {
            self.figure = original
            figureUV = nil
            layout = .fullPhoto
        }
    }

    /// 核对条在完整原图上编辑，进入讲解时才将确认点换算到局部图内。
    func localPoint(_ original: LessonPoint) -> LessonPoint? {
        guard original.isFinite, layout != .textOnly else { return nil }
        guard let rect = figureUV else { return original }
        let u = (original.x - rect.x) / rect.width
        let v = (original.y - rect.y) / rect.height
        guard (0...1).contains(u), (0...1).contains(v) else { return nil }
        return LessonPoint(x: u, y: v)
    }

    private static func rect(_ box: CGRect) -> LessonRect {
        LessonRect(x: box.minX, y: box.minY, width: box.width, height: box.height)
    }

    private static func crop(_ image: UIImage, to uv: LessonRect?) -> (image: UIImage, uv: LessonRect)? {
        guard let uv, uv.isValidPositive, let cg = image.cgImage, image.imageOrientation == .up else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        // 恢复历史时防止浮点舍入导致裁片每次多出一列/一行像素。
        let x0 = floor(uv.minX * w + 1e-6), y0 = floor(uv.minY * h + 1e-6)
        let x1 = ceil(uv.maxX * w - 1e-6), y1 = ceil(uv.maxY * h - 1e-6)
        let pixels = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard pixels.width >= 12, pixels.height >= 12, let tile = cg.cropping(to: pixels) else { return nil }
        return (UIImage(cgImage: tile, scale: image.scale, orientation: .up),
                LessonRect(x: pixels.minX / w, y: pixels.minY / h, width: pixels.width / w, height: pixels.height / h))
    }
}
