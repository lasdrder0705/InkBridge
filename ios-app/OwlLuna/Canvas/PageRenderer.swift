import UIKit
import PencilKit
import os
import ImageIO
import UniformTypeIdentifiers

/// `CGPDFDocument` is immutable once opened and safe to read from the tiling threads.
struct SharedPDF: @unchecked Sendable {
    let document: CGPDFDocument
}

struct SharedImage: @unchecked Sendable {
    let image: CGImage
}

/// Draws page backgrounds (paper templates, PDF pages, photos) in page-local points. Thread-safe.
enum PageRenderer {
    static let pdfs = LRUCache<SharedPDF>(capacity: 6)
    static let images = LRUCache<SharedImage>(capacity: 12)

    static func paperColor(_ color: PaperColor, night: Bool = false) -> UIColor {
        let (r, g, b) = night ? color.nightRGB : color.rgb
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    /// Fills `rect` (whose size is the page size scaled by `rect.width / page.size.width`) with the page background.
    /// The editor passes `items: false`: there, pictures and stickers are live views that can be moved.
    /// At `night` light paper is drawn dark, as the screen shows it in Dark Mode. What is exported leaves it out.
    /// Without `paper` a page has no colour or ruling of its own; an imported PDF page or a photo is still drawn.
    static func drawBackground(_ page: NotebookPage, assets: URL, in ctx: CGContext, size: CGSize, items: Bool = true, links: LinkTitles? = nil,
                               night: Bool = false, paper: Bool = true) {
        let night = page.turnsDark(night)
        if paper {
            ctx.setFillColor(paperColor(page.effectivePaperColor, night: night).cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
            drawPaper(page, assets: assets, in: ctx, size: size, night: night)
        } else if page.template == nil {
            drawPaper(page, assets: assets, in: ctx, size: size, night: false)
        }
        if items, page.hasItems {
            PageItemRenderer.draw(page.items, pageSize: page.size, assets: assets, in: ctx, size: size, onDark: paper && page.isDark(night: night), links: links)
        }
    }

    /// While a PDF is written to be small, photos and scans go in no finer than this many pixels a point.
    @TaskLocal static var pictureLimit: CGFloat?

    /// The picture as it is, or under `pictureLimit` a copy no finer than that for `size` points, as a JPEG where it has no transparency.
    static func limited(_ image: CGImage, for size: CGSize) -> CGImage {
        guard let limit = pictureLimit, size.width > 0, size.height > 0 else { return image }
        let factor = min(limit * size.width / CGFloat(image.width), limit * size.height / CGFloat(image.height))
        guard factor < 1 else { return image }
        let width = max(Int((CGFloat(image.width) * factor).rounded()), 1), height = max(Int((CGFloat(image.height) * factor).rounded()), 1)
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = ctx.makeImage() else { return image }
        let data = NSMutableData()
        guard opaque, let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return small }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let source = CGImageSourceCreateWithData(data, nil),
              let jpeg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return small }
        return jpeg
    }

    /// The study tape and sticky notes on a page, which go on after the ink. Tape that is lifted isn't drawn.
    static func drawOverInk(_ page: NotebookPage, assets: URL, in ctx: CGContext, size: CGSize, lifted: Set<UUID> = []) {
        if page.hasItems {
            PageItemRenderer.draw(page.items, pageSize: page.size, assets: assets, in: ctx, size: size, overInk: true, lifted: lifted)
        }
        if page.hasStickyNotes && page.size.width > 0 {
            let scale = size.width / page.size.width
            for note in page.stickyNotes {
                let rect = CGRect(
                    x: note.rect.origin.x * scale,
                    y: note.rect.origin.y * scale,
                    width: note.rect.width * scale,
                    height: note.rect.height * scale
                )
                StickyNoteRenderer.draw(note: note, in: ctx, rect: rect)
            }
        }
    }

    static func drawPaper(_ page: NotebookPage, assets: URL, in ctx: CGContext, size: CGSize, night: Bool) {
        switch page.background {
        case .template where page.isBoard:
            drawBoardPaper(page.template ?? .blank, color: page.paperColor, origin: page.cut ?? .zero, scale: size.width / max(page.size.width, 1), in: ctx,
                           night: night)
        case .template:
            drawTemplate(page.template ?? .blank, color: page.paperColor, in: ctx, size: size, night: night)
            if let day = page.day {
                PageMasthead.draw(day: day, template: page.template ?? .blank, paper: page.paperColor, in: ctx, size: size, night: night)
            }
        case .pdf(let file, let index):
            let url = assets.appending(path: file)
            guard let pdf = pdfs.value(url.path(percentEncoded: false), create: {
                CGPDFDocument(url as CFURL).map(SharedPDF.init)
            }), let pdfPage = pdf.document.page(at: index + 1) else { return }
            drawPDFPage(pdfPage, in: ctx, size: size, marks: PDFMarks.has(pdfPage) ? .file(url, index: index) : nil)
        case .image(let file):
            let url = assets.appending(path: file)
            guard let image = images.value(url.path(percentEncoded: false), create: {
                UIImage(contentsOfFile: url.path(percentEncoded: false))?.cgImage.map(SharedImage.init)
            }) else { return }
            ctx.saveGState()
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(limited(image.image, for: size), in: CGRect(origin: .zero, size: size))
            ctx.restoreGState()
        case .unknown:
            break
        }
    }

    static func displaySize(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        let rotation = ((page.rotationAngle % 360) + 360) % 360
        return rotation == 90 || rotation == 270 ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// With `marks`, what another app left on the page is drawn over it: highlights, comments, filled-in forms.
    static func drawPDFPage(_ page: CGPDFPage, in ctx: CGContext, size: CGSize, marks: PDFMarks.Source? = nil) {
        let box = page.getBoxRect(.cropBox)
        let display = displaySize(of: page)
        let rotation = ((page.rotationAngle % 360) + 360) % 360
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: size.width / display.width, y: -size.height / display.height)
        ctx.clip(to: CGRect(origin: .zero, size: display))
        ctx.saveGState()
        switch rotation {
        case 90:
            ctx.translateBy(x: 0, y: display.height)
            ctx.rotate(by: -.pi / 2)
        case 180:
            ctx.translateBy(x: display.width, y: display.height)
            ctx.rotate(by: .pi)
        case 270:
            ctx.translateBy(x: display.width, y: 0)
            ctx.rotate(by: .pi / 2)
        default:
            break
        }
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.clip(to: box)
        ctx.interpolationQuality = .high
        ctx.drawPDFPage(page)
        ctx.restoreGState()
        if let marks { PDFMarks.draw(marks, in: ctx) }
        ctx.restoreGState()
    }

    /// Renders a page (background plus ink clipped to the page) to an image `width` points wide. Thread-safe.
    /// A whiteboard is drawn as the part of it that has something on it.
    /// Without `paper` the picture is clear where the page has nothing on it. Without the background it keeps PencilKit's highlights.
    static func image(of page: NotebookPage, ink: PKDrawing, assets: URL, width: CGFloat, scale: CGFloat = 1,
                      includeBackground: Bool = true, links: LinkTitles? = nil, lifted: Set<UUID> = [], night: Bool = false, paper: Bool = true,
                      evenHighlights: Bool = EvenHighlights.isOn, softHighlights: Bool = false) -> UIImage {
        let page = Whiteboard.whole(page, ink: ink)
        let factor = width / max(page.size.width, 1)
        let size = CGSize(width: width, height: (page.size.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat(scale: scale, opaque: paper || !includeBackground)
        let onPaper = includeBackground && paper
        let appearance = UITraitCollection(userInterfaceStyle: onPaper ? page.inkAppearance(night: night) : .light)
        let onDark = onPaper && page.isDark(night: night)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            if includeBackground {
                drawBackground(page, assets: assets, in: context.cgContext, size: size, links: links, night: night, paper: paper)
            } else {
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            drawInk(ink, within: page.inkRect, in: context.cgContext, size: size, scale: scale, appearance: appearance, onDark: onDark,
                    even: evenHighlights && includeBackground, seeThrough: includeBackground && !paper,
                    softHighlights: softHighlights && includeBackground)
            if includeBackground { drawOverInk(page, assets: assets, in: context.cgContext, size: size, lifted: lifted) }
        }
    }

    /// 仅光栅化页面静态背景（纸张模板 / PDF 页面 / 底图 / 底部贴图与文本框），供外接投屏缓存复用，
    /// 彻底避免每次落笔重绘整页 PDF 与底纸。Thread-safe.
    static func backgroundImage(
        of page: NotebookPage,
        assets: URL,
        width: CGFloat,
        scale: CGFloat = 1,
        links: LinkTitles? = nil,
        night: Bool = false,
        paper: Bool = true
    ) -> UIImage {
        let factor = width / max(page.size.width, 1)
        let size = CGSize(width: width, height: (page.size.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat(scale: scale, opaque: paper)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            drawBackground(page, assets: assets, in: context.cgContext, size: size, links: links, night: night, paper: paper)
        }
    }

    /// 线程安全的前缀笔迹指纹（FNV-1a）：同时覆盖 creationDate、点数、renderBounds、transform、inkType 与 RGBA 颜色，
    /// 彻底防堵「原地改色/套索移动/AI 移笔后再追加新笔」以及「像素橡皮将末笔拆成两段同 creationDate」造成的增量缓存脏图。
    static func strokePrefixFingerprint(of strokes: [PKStroke], count: Int) -> UInt64 {
        let limit = min(max(count, 0), strokes.count)
        guard limit > 0 else { return 0 }
        var hash: UInt64 = 14_695_981_039_346_656_037
        @inline(__always) func mix(_ value: UInt64) {
            hash ^= value
            hash &*= 1_099_511_628_211
        }
        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        for idx in 0..<limit {
            let stroke = strokes[idx]
            mix(stroke.path.creationDate.timeIntervalSinceReferenceDate.bitPattern)
            mix(UInt64(bitPattern: Int64(stroke.path.count)))
            let b = stroke.renderBounds
            if !b.isNull, b.minX.isFinite, b.minY.isFinite, b.width.isFinite, b.height.isFinite {
                mix(UInt64(bitPattern: Int64((b.minX * 100).rounded())))
                mix(UInt64(bitPattern: Int64((b.minY * 100).rounded())))
                mix(UInt64(bitPattern: Int64((b.width * 100).rounded())))
                mix(UInt64(bitPattern: Int64((b.height * 100).rounded())))
            }
            let t = stroke.transform
            mix(UInt64(bitPattern: Int64((t.a * 1000).rounded())))
            mix(UInt64(bitPattern: Int64((t.b * 1000).rounded())))
            mix(UInt64(bitPattern: Int64((t.c * 1000).rounded())))
            mix(UInt64(bitPattern: Int64((t.d * 1000).rounded())))
            mix(UInt64(bitPattern: Int64((t.tx * 100).rounded())))
            mix(UInt64(bitPattern: Int64((t.ty * 100).rounded())))
            for byte in stroke.ink.inkType.rawValue.utf8 {
                mix(UInt64(byte))
            }
            var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, a: CGFloat = 0
            let resolved = stroke.ink.color.resolvedColor(with: lightTraits)
            if !resolved.getRed(&r, green: &g, blue: &bl, alpha: &a) {
                var w: CGFloat = 0
                if resolved.getWhite(&w, alpha: &a) { r = w; g = w; bl = w }
            }
            mix(UInt64(bitPattern: Int64((r * 1000).rounded())))
            mix(UInt64(bitPattern: Int64((g * 1000).rounded())))
            mix(UInt64(bitPattern: Int64((bl * 1000).rounded())))
            mix(UInt64(bitPattern: Int64((a * 1000).rounded())))
        }
        return hash
    }

    /// 外接投屏专用分层增量合成（超低内存双图模型：`background` 纯净底页 + `bakedCanvas` 已合入全部历史笔迹但无胶带便签的页面）：
    /// - 复用已缓存的静态底页 `background`（0 次重绘 PDF/底纸）；
    /// - 当提供 `previousBakedCanvas` 且仅新增少量非荧光笔迹 `appendedNonMarkerStrokes` 时，
    ///   $O(1)$ 直接把新增笔迹叠绘至 `previousBakedCanvas`（彻底跳过前 $N-1$ 条旧笔与荧光笔重算，色准 100% 一致）；
    /// - 无限白板未裁切全幅模式（`page.isBoard && page.cut == nil`）因 `Whiteboard.whole` 会随笔迹动态重算原点，
    ///   强制走全量绘制以防坐标原点偏移错位；
    /// - 无胶带/便签时直接零拷贝返回 `bakedCanvas` 作为最终外屏帧。Thread-safe.
    static func compositeProjectedPage(
        page: NotebookPage,
        ink: PKDrawing,
        cachedBackground: UIImage?,
        previousBakedCanvas: UIImage?,
        appendedNonMarkerStrokes: [PKStroke]?,
        assets: URL,
        width: CGFloat,
        scale: CGFloat = 1,
        links: LinkTitles? = nil,
        lifted: Set<UUID> = [],
        night: Bool = false,
        paper: Bool = true,
        evenHighlights: Bool = EvenHighlights.isOn,
        softHighlights: Bool = false
    ) -> (background: UIImage, bakedCanvas: UIImage, composite: UIImage, usedIncrementalInk: Bool) {
        let isDynamicWholeBoard = page.isBoard && page.cut == nil
        let page = Whiteboard.whole(page, ink: ink)
        let factor = width / max(page.size.width, 1)
        let size = CGSize(width: width, height: (page.size.height * factor).rounded())
        let appearance = UITraitCollection(userInterfaceStyle: paper ? page.inkAppearance(night: night) : .light)
        let onDark = paper && page.isDark(night: night)

        let bg: UIImage
        if !isDynamicWholeBoard,
           let cachedBackground,
           abs(cachedBackground.size.width - size.width) < 1,
           abs(cachedBackground.size.height - size.height) < 1 {
            bg = cachedBackground
        } else {
            bg = backgroundImage(of: page, assets: assets, width: width, scale: scale, links: links, night: night, paper: paper)
        }

        let canUseIncremental: Bool
        if !isDynamicWholeBoard,
           let prevCanvas = previousBakedCanvas,
           let appended = appendedNonMarkerStrokes,
           !appended.isEmpty,
           abs(prevCanvas.size.width - size.width) < 1,
           abs(prevCanvas.size.height - size.height) < 1,
           !appended.contains(where: { $0.ink.inkType == .marker }) {
            canUseIncremental = true
        } else {
            canUseIncremental = false
        }

        let format = UIGraphicsImageRendererFormat(scale: scale, opaque: paper)
        let bakedCanvas: UIImage
        if canUseIncremental, let prevCanvas = previousBakedCanvas, let appended = appendedNonMarkerStrokes {
            let deltaDrawing = PKDrawing(strokes: appended)
            bakedCanvas = UIGraphicsImageRenderer(size: size, format: format).image { context in
                prevCanvas.draw(in: CGRect(origin: .zero, size: size))
                drawInk(deltaDrawing, within: page.inkRect, in: context.cgContext, size: size, scale: scale,
                        appearance: appearance, onDark: onDark, even: false, seeThrough: !paper, softHighlights: false)
            }
        } else {
            bakedCanvas = UIGraphicsImageRenderer(size: size, format: format).image { context in
                bg.draw(in: CGRect(origin: .zero, size: size))
                drawInk(ink, within: page.inkRect, in: context.cgContext, size: size, scale: scale,
                        appearance: appearance, onDark: onDark,
                        even: evenHighlights, seeThrough: !paper, softHighlights: softHighlights)
            }
        }

        let hasOverInkContent = page.hasStickyNotes || (page.hasItems && page.items.contains(where: { $0.isOverInk && !lifted.contains($0.id) }))
        let composite: UIImage
        if hasOverInkContent {
            composite = UIGraphicsImageRenderer(size: size, format: format).image { context in
                bakedCanvas.draw(in: CGRect(origin: .zero, size: size))
                drawOverInk(page, assets: assets, in: context.cgContext, size: size, lifted: lifted)
            }
        } else {
            composite = bakedCanvas
        }
        return (bg, bakedCanvas, composite, canUseIncremental)
    }

    /// Lays `rect` of the ink over what a context running down the page holds, filling `size` of it, `scale` pixels a point.
    /// With `even` the highlights go first as flat layers and the rest of the ink over them. `seeThrough`, for a picture
    /// without paper, multiplies them in as their ink at their strength, so what the picture is laid on still shows through.
    static func drawInk(_ ink: PKDrawing, within rect: CGRect, in ctx: CGContext, size: CGSize, scale: CGFloat, appearance: UITraitCollection,
                        onDark: Bool, even: Bool, seeThrough: Bool = false, softHighlights: Bool = false) {
        let factor = size.width / max(rect.width, 1)
        if even || softHighlights {
            let shown = ink.strokes.filter { $0.ink.inkType == .marker && $0.renderBounds.intersects(rect) }
            EvenHighlights.draw(EvenHighlights.marks(of: shown, toPage: InkVectors.toPage(from: rect, size: size), onDark: onDark || seeThrough,
                                                     appearance: appearance.userInterfaceStyle), in: ctx, onDark: onDark,
                                softHighlights: softHighlights, keepsEvenColor: even)
        }
        for run in inkRuns(ink, within: rect, multiplying: !onDark, leavingOutHighlights: even || softHighlights) {
            autoreleasepool {
                var picture: UIImage?
                appearance.performAsCurrent { picture = run.ink.image(from: rect, scale: factor * scale) }
                UIGraphicsPushContext(ctx)
                picture?.draw(in: CGRect(origin: .zero, size: size), blendMode: run.multiplies ? .multiply : .normal, alpha: 1)
                UIGraphicsPopContext()
            }
        }
    }

    /// The ink as one picture, or cut where the highlighter starts and stops so it can be multiplied over what is under it.
    /// `leavingOutHighlights` gives the rest of the ink as one picture.
    static func inkRuns(_ ink: PKDrawing, within rect: CGRect, multiplying: Bool, leavingOutHighlights: Bool = false) -> [(ink: PKDrawing, multiplies: Bool)] {
        let strokes = ink.strokes
        guard !strokes.isEmpty else { return [] }
        if leavingOutHighlights {
            let rest = strokes.filter { $0.ink.inkType != .marker }
            return rest.isEmpty ? [] : [(rest.count == strokes.count ? ink : PKDrawing(strokes: rest), false)]
        }
        guard multiplying, strokes.contains(where: { $0.ink.inkType == .marker }) else { return [(ink, false)] }
        var runs: [(strokes: [PKStroke], multiplies: Bool)] = []
        for stroke in strokes where stroke.renderBounds.intersects(rect) {
            let marker = stroke.ink.inkType == .marker
            if runs.last?.multiplies == marker { runs[runs.count - 1].strokes.append(stroke) } else { runs.append(([stroke], marker)) }
        }
        return runs.map { (PKDrawing(strokes: $0.strokes), $0.multiplies) }
    }
}

extension UIGraphicsImageRendererFormat {
    /// A plain format (not the screen's `preferred()`) at `scale`.
    convenience init(scale: CGFloat, opaque: Bool = false) {
        self.init()
        self.scale = scale
        self.opaque = opaque
    }
}
