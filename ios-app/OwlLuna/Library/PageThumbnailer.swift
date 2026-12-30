import UIKit
import PencilKit
import ImageIO
import os

/// 书架 3:4 封面卡中原生 PDF / 纸张 / 白板首图的高保真排版策略：
/// - 竖版 PDF / 常规纸页（如 A4、Letter、B5）：顶对齐铺满，保留第 1 页顶部标题与正文清晰可读、无灰边；
/// - 横版 PDF 讲义 / 幻灯片 / 宽屏白板（如 4:3、16:9）：完整等比居中呈现在纸托画框中，左右边缘零裁切。
enum NativeCoverFraming: Equatable, Sendable {
    case topAlignedFill
    case editorialSheetFit

    static let cardAspectRatio: CGFloat = 3.0 / 4.0
    static let sheetFitAspectThreshold: CGFloat = 0.84

    static func resolve(imageSize: CGSize) -> NativeCoverFraming {
        guard imageSize.width > 0, imageSize.height > 0 else { return .topAlignedFill }
        let aspect = imageSize.width / imageSize.height
        return aspect > sheetFitAspectThreshold ? .editorialSheetFit : .topAlignedFill
    }
}

/// Page thumbnails, rendered off the main thread and cached in the package's `thumbs/` folder by ink and appearance, and by
/// whether highlights are even.
enum PageThumbnailer {
    static let pixelWidth: CGFloat = 360
    /// 书架首页封面高清渲染宽度（720px，满足 iPad Pro Retina 3:4 书架卡片清晰度，与 HTML 课件封面齐平）。
    static let coverPixelWidth: CGFloat = 720
    /// 低于该像素宽度的旧版第 1 页磁盘缓存会在书架加载封面时自动无感升级为高清版本。
    static let minimumCoverPixelWidth: Int = 640
    /// 极端超长单页 PDF 的封面像素高度上限，防止异常纵横比占用过高内存。
    private static let maxCoverPixelHeight: CGFloat = 2400

    private static let memory = LRUCache<SharedUIImage>(capacity: 120)
    private static let coverMemory = LRUCache<SharedUIImage>(capacity: 64)
    private static let signposter = OSSignposter(category: "thumbnails")

    struct SharedUIImage: @unchecked Sendable { let image: UIImage }

    /// Light paper shown dark has a thumbnail of its own, beside the one in the paper's colour, and even highlights another.
    static func key(for page: NotebookPage, night: Bool, even: Bool = EvenHighlights.isOn) -> String {
        (page.turnsDark(night) ? page.thumbnailKey + nightSuffix : page.thumbnailKey) + (even ? evenSuffix : "")
    }

    /// The names a page's thumbnails can have now, which the package's clean-up keeps.
    static func keys(for page: NotebookPage, even: Bool = EvenHighlights.isOn) -> [String] {
        [page.thumbnailKey, page.thumbnailKey + nightSuffix].map { $0 + (even ? evenSuffix : "") }
    }

    static let nightSuffix = "-night"
    static let evenSuffix = "-even"

    /// 计算第 1 页高清封面的目标渲染像素宽度（常规页 720px，超长卷轴页自动限高防 OOM）。
    static func effectiveCoverWidth(for pageSize: CGSize) -> CGFloat {
        guard pageSize.width > 0, pageSize.height > 0 else { return coverPixelWidth }
        let projectedHeight = coverPixelWidth * (pageSize.height / pageSize.width)
        guard projectedHeight > maxCoverPixelHeight else { return coverPixelWidth }
        return max(pixelWidth, (maxCoverPixelHeight * pageSize.width / pageSize.height).rounded())
    }

    /// 仅读取图像文件头获取真实像素宽度，零像素解码开销。
    static func imagePixelWidth(at url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int else {
            return nil
        }
        return width
    }

    /// 判断磁盘上的第 1 页缩略图是否缺失、损坏或仍为旧版低清（< 640px）缓存，需要升级重渲。
    static func needsCoverUpgrade(at url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return true }
        guard let width = imagePixelWidth(at: url) else { return true }
        return width < minimumCoverPixelWidth
    }

    /// 同步读取内存缓存中的高清第 1 页封面（供书架卡片 `init` 首帧零闪烁展示）。
    static func cachedFirstPageCover(
        root: StorageRoot,
        notebookID: UUID,
        firstPageID: UUID?,
        firstPageThumbKey: String?,
        even: Bool = EvenHighlights.isOn
    ) -> UIImage? {
        guard let firstPageID, let firstPageThumbKey else { return nil }
        let package = NotebookPackage(root: root, id: notebookID)
        let name = firstPageThumbKey + (even ? evenSuffix : "")
        let cacheKey = package.thumbURL(firstPageID, key: name).path(percentEncoded: false)
        return coverMemory.value(cacheKey, create: { nil })?.image
    }

    /// 清空封面高清内存缓存（供测试或显式刷新调用）。
    static func clearCoverMemoryCache() {
        coverMemory.removeAll()
    }

    /// Thumbnail of the saved page (its manifest ink hash). For unsaved ink, use `render(page:ink:assets:)`.
    static func thumbnail(package: NotebookPackage, page: NotebookPage, night: Bool = false, even: Bool = EvenHighlights.isOn) async -> UIImage? {
        let name = key(for: page, night: night, even: even)
        let file = package.thumbURL(page.id, key: name)
        let key = file.path(percentEncoded: false)
        if let hit = memory.value(key, create: { nil }) { return hit.image }
        let assets = package.assetsDirectory
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            if let data = try? Data(contentsOf: file), let image = UIImage(data: data) { return image.preparingForDisplay() ?? image }
            let ink: PKDrawing
            switch await package.readInk(page.id) {
            case .ink(let drawing, _): ink = drawing
            case .empty, .quarantined, .cancelled: ink = PKDrawing()
            }
            let image = render(page: page, ink: ink, assets: assets, night: night, even: even)
            if let png = image.pngData() { try? await package.writeThumbnail(png, pageID: page.id, key: name) }
            return image
        }.value
        if let image { _ = memory.value(key) { SharedUIImage(image: image) } }
        return image
    }

    /// 高清渲染并缓存笔记本第 1 页封面（720px 宽，完整包含 PDF 第 1 页内容、纸张模板、手写笔迹、荧光高亮、胶带与便签）。
    /// 若磁盘已有旧版 360px 低清缓存，自动升级覆盖为 720px 高清 PNG 并复用 `thumbs/` 垃圾回收生命周期。
    static func firstPageCover(
        root: StorageRoot,
        notebookID: UUID,
        night: Bool = false,
        even: Bool = EvenHighlights.isOn
    ) async -> UIImage? {
        let package = NotebookPackage(root: root, id: notebookID)
        guard let page = try? await package.readManifest().manifest.pages.first else { return nil }
        return await coverThumbnail(package: package, page: page, night: night, even: even)
    }

    /// 高清渲染并缓存指定页面封面（宽度 720px）。
    static func coverThumbnail(
        package: NotebookPackage,
        page: NotebookPage,
        night: Bool = false,
        even: Bool = EvenHighlights.isOn
    ) async -> UIImage? {
        let name = key(for: page, night: night, even: even)
        let file = package.thumbURL(page.id, key: name)
        let cacheKey = file.path(percentEncoded: false)
        if let hit = coverMemory.value(cacheKey, create: { nil }) { return hit.image }
        let assets = package.assetsDirectory
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            if !needsCoverUpgrade(at: file),
               let data = try? Data(contentsOf: file),
               let existing = UIImage(data: data) {
                return existing.preparingForDisplay() ?? existing
            }
            let ink: PKDrawing
            switch await package.readInk(page.id) {
            case .ink(let drawing, _): ink = drawing
            case .empty, .quarantined, .cancelled: ink = PKDrawing()
            }
            let rendered = renderCover(page: page, ink: ink, assets: assets, night: night, even: even)
            if let png = rendered.pngData() {
                try? await package.writeThumbnail(png, pageID: page.id, key: name)
            }
            return rendered.preparingForDisplay() ?? rendered
        }.value
        if let image {
            _ = coverMemory.value(cacheKey) { SharedUIImage(image: image) }
            _ = memory.value(cacheKey) { SharedUIImage(image: image) }
        }
        return image
    }

    static func render(page: NotebookPage, ink: PKDrawing, assets: URL, night: Bool = false, even: Bool = EvenHighlights.isOn) -> UIImage {
        let interval = signposter.beginInterval("Thumbnail")
        defer { signposter.endInterval("Thumbnail", interval) }
        return PageRenderer.image(of: page, ink: ink, assets: assets, width: pixelWidth, scale: 1, night: night, evenHighlights: even)
    }

    /// 渲染 720px 高清封面位图（含 PDF 原页 / 纸张模板 / 笔迹 / 胶带 / 便签）。
    static func renderCover(page: NotebookPage, ink: PKDrawing, assets: URL, night: Bool = false, even: Bool = EvenHighlights.isOn) -> UIImage {
        let interval = signposter.beginInterval("CoverThumbnail")
        defer { signposter.endInterval("CoverThumbnail", interval) }
        let effectivePage = Whiteboard.whole(page, ink: ink)
        let targetWidth = effectiveCoverWidth(for: effectivePage.size)
        return PageRenderer.image(of: page, ink: ink, assets: assets, width: targetWidth, scale: 1, night: night, evenHighlights: even)
    }

    /// Makes sure the first page's high-resolution thumbnail exists on disk, for first-page covers.
    static func ensureFirstPage(root: StorageRoot, notebookID: UUID, even: Bool = EvenHighlights.isOn) async {
        _ = await firstPageCover(root: root, notebookID: notebookID, night: false, even: even)
    }
}
