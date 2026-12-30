import XCTest
import UIKit
import PencilKit
@testable import OwlLuna

/// 原生 PDF / 纸张书架封面预览回归测试：
/// 覆盖第 1 页 720px 高清渲染、非白图校验、竖版/横版纵横比与排版裁切策略、旧版 360px 缓存自动无感升级以及手写更新后的缓存刷新。
@MainActor
final class PDFCoverPreviewTests: XCTestCase {

    override func setUp() {
        super.setUp()
        PageThumbnailer.clearCoverMemoryCache()
    }

    override func tearDown() {
        PageThumbnailer.clearCoverMemoryCache()
        super.tearDown()
    }

    func testPDFPage1HighResolutionCoverRenderNonBlankAndAspectRatio() async throws {
        let root = makeTempRoot()
        let pdfURL = makePortraitA4PDF(in: root.url)
        let notebookID = UUID()
        let package = NotebookPackage(root: root, id: notebookID)
        let assetName = try await package.importAsset(from: pdfURL, ext: "pdf")
        let pages = try PDFImport.pages(at: package.assetURL(assetName), file: assetName)
        XCTAssertEqual(pages.count, 2)

        var coverSpec = CoverSpec.defaultCloth(for: notebookID)
        coverSpec.style = .firstPage
        let manifest = NotebookManifest(
            id: notebookID,
            title: "微积分讲义",
            cover: coverSpec,
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .a4),
            pages: pages
        )
        try await package.create(manifest)

        let rendered = try await XCTUnwrapAsync(
            await PageThumbnailer.firstPageCover(root: root, notebookID: notebookID, night: false, even: false)
        )
        let cg = try XCTUnwrap(rendered.cgImage)

        // 1) 高清像素宽度（720px）与 A4 纵横比校验
        XCTAssertEqual(cg.width, Int(PageThumbnailer.coverPixelWidth), "书架 PDF 封面应渲染为 720px 高清宽度")
        XCTAssertGreaterThanOrEqual(cg.width, PageThumbnailer.minimumCoverPixelWidth)
        let expectedAspect = PageSize.a4.points.width / PageSize.a4.points.height
        let actualAspect = CGFloat(cg.width) / CGFloat(cg.height)
        XCTAssertEqual(actualAspect, expectedAspect, accuracy: 0.02, "PDF 第 1 页封面必须严格保持原页面纵横比")

        // 2) 非白图校验：顶部深蓝横幅与中部红色图形必须真实可见
        let topSample = sampleRGBA(in: cg, normalizedX: 0.5, normalizedY: 0.08)
        XCTAssertGreaterThan(topSample.b, 0.50, "顶部深蓝标题横幅应真实渲染而非白图")
        XCTAssertLessThan(topSample.r, 0.35)

        let centerSample = sampleRGBA(in: cg, normalizedX: 0.5, normalizedY: 0.50)
        XCTAssertGreaterThan(centerSample.r, 0.65, "页面中部红色图形应真实渲染")
        XCTAssertLessThan(centerSample.g, 0.35)

        // 3) 磁盘缓存与内存零闪烁同步缓存命中校验
        let firstPage = try XCTUnwrap(pages.first)
        let thumbKey = PageThumbnailer.key(for: firstPage, night: false, even: false)
        let thumbFile = package.thumbURL(firstPage.id, key: thumbKey)
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbFile.path(percentEncoded: false)))
        XCTAssertEqual(PageThumbnailer.imagePixelWidth(at: thumbFile), Int(PageThumbnailer.coverPixelWidth))
        XCTAssertFalse(PageThumbnailer.needsCoverUpgrade(at: thumbFile))

        let syncCached = PageThumbnailer.cachedFirstPageCover(
            root: root,
            notebookID: notebookID,
            firstPageID: firstPage.id,
            firstPageThumbKey: firstPage.thumbnailKey,
            even: false
        )
        XCTAssertNotNil(syncCached, "高清封面渲染完成后同步内存缓存必须即刻命中，避免书架滚动闪烁")
    }

    func testLandscapePDFSlideCoverAspectAndEditorialFraming() async throws {
        // 1) 排版裁切策略判定：竖版 A4 / Letter 走顶对齐铺满，横版 16:9 / 4:3 走完整纸托居中绝不裁边
        XCTAssertEqual(NativeCoverFraming.resolve(imageSize: CGSize(width: 720, height: 1019)), .topAlignedFill)
        XCTAssertEqual(NativeCoverFraming.resolve(imageSize: CGSize(width: 720, height: 932)), .topAlignedFill)
        XCTAssertEqual(NativeCoverFraming.resolve(imageSize: CGSize(width: 720, height: 540)), .editorialSheetFit)
        XCTAssertEqual(NativeCoverFraming.resolve(imageSize: CGSize(width: 720, height: 405)), .editorialSheetFit)

        // 2) 真实 16:9 横版 PDF 讲义渲染校验（左右边缘绿色色块完整保留，纵横比精确 16:9）
        let root = makeTempRoot()
        let slideSize = CGSize(width: 960, height: 540)
        let pdfURL = root.url.appending(path: "slides-16x9.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: slideSize)).writePDF(to: pdfURL) { ctx in
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: slideSize))
            UIColor(red: 0.12, green: 0.62, blue: 0.34, alpha: 1).setFill()
            ctx.fill(CGRect(x: 24, y: 180, width: 140, height: 180))
            ctx.fill(CGRect(x: slideSize.width - 164, y: 180, width: 140, height: 180))
        }

        let notebookID = UUID()
        let package = NotebookPackage(root: root, id: notebookID)
        let assetName = try await package.importAsset(from: pdfURL, ext: "pdf")
        let pages = try PDFImport.pages(at: package.assetURL(assetName), file: assetName)
        let manifest = NotebookManifest(
            id: notebookID,
            title: "线性代数幻灯片",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter),
            pages: pages
        )
        try await package.create(manifest)

        let rendered = try await XCTUnwrapAsync(
            await PageThumbnailer.firstPageCover(root: root, notebookID: notebookID, night: false, even: false)
        )
        let cg = try XCTUnwrap(rendered.cgImage)
        XCTAssertEqual(cg.width, Int(PageThumbnailer.coverPixelWidth))
        XCTAssertEqual(CGFloat(cg.width) / CGFloat(cg.height), 16.0 / 9.0, accuracy: 0.02)

        let leftEdge = sampleRGBA(in: cg, normalizedX: 0.08, normalizedY: 0.50)
        let rightEdge = sampleRGBA(in: cg, normalizedX: 0.92, normalizedY: 0.50)
        XCTAssertGreaterThan(leftEdge.g, 0.45, "横版幻灯片左侧内容必须完整保留")
        XCTAssertGreaterThan(rightEdge.g, 0.45, "横版幻灯片右侧内容必须完整保留")
    }

    func testLegacyLowResCoverCacheAutoUpgradesAndInkUpdateRefreshesCache() async throws {
        let root = makeTempRoot()
        let pdfURL = makePortraitA4PDF(in: root.url)
        let notebookID = UUID()
        let package = NotebookPackage(root: root, id: notebookID)
        let assetName = try await package.importAsset(from: pdfURL, ext: "pdf")
        let pages = try PDFImport.pages(at: package.assetURL(assetName), file: assetName)
        let firstPage = try XCTUnwrap(pages.first)

        let manifest = NotebookManifest(
            id: notebookID,
            title: "旧缓存升级验证",
            defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .a4),
            pages: pages
        )
        try await package.create(manifest)

        // 1) 模拟旧版 360px 低清缓存落盘
        let legacyImage = PageThumbnailer.render(page: firstPage, ink: PKDrawing(), assets: package.assetsDirectory, night: false, even: false)
        let legacyKey = PageThumbnailer.key(for: firstPage, night: false, even: false)
        let legacyFile = package.thumbURL(firstPage.id, key: legacyKey)
        try await package.writeThumbnail(try XCTUnwrap(legacyImage.pngData()), pageID: firstPage.id, key: legacyKey)
        XCTAssertEqual(PageThumbnailer.imagePixelWidth(at: legacyFile), Int(PageThumbnailer.pixelWidth))
        XCTAssertTrue(PageThumbnailer.needsCoverUpgrade(at: legacyFile), "360px 旧缓存必须被识别为需要高清升级")

        // 2) ensureFirstPage 自动把磁盘上的 360px 低清 PNG 无感升级为 720px 高清图
        PageThumbnailer.clearCoverMemoryCache()
        await PageThumbnailer.ensureFirstPage(root: root, notebookID: notebookID, even: false)
        XCTAssertEqual(PageThumbnailer.imagePixelWidth(at: legacyFile), Int(PageThumbnailer.coverPixelWidth))
        XCTAssertFalse(PageThumbnailer.needsCoverUpgrade(at: legacyFile))

        // 3) 在 PDF 第 1 页底部空白区落一笔绿色粗笔迹并更新 manifest.inkHash，验证封面缓存立即更新且叠加真实笔迹
        let greenStroke = makeHorizontalStroke(
            y: firstPage.size.height * 0.84,
            fromX: firstPage.size.width * 0.15,
            toX: firstPage.size.width * 0.85,
            color: UIColor(red: 0.08, green: 0.68, blue: 0.26, alpha: 1.0),
            width: 24
        )
        let drawing = PKDrawing(strokes: [greenStroke])
        let receipt = try await package.write(SaveSnapshot(manifest: manifest, ink: [firstPage.id: drawing]))
        let updatedFirstPage = try XCTUnwrap(receipt.manifest.pages.first)

        let updatedCover = try await XCTUnwrapAsync(
            await PageThumbnailer.firstPageCover(root: root, notebookID: notebookID, night: false, even: false)
        )
        let updatedCG = try XCTUnwrap(updatedCover.cgImage)
        let inkSample = sampleRGBA(in: updatedCG, normalizedX: 0.50, normalizedY: 0.84)
        XCTAssertGreaterThan(inkSample.g, 0.45, "更新笔迹后的 PDF 封面必须真实叠加上新落墨的绿色手写笔迹")
        XCTAssertLessThan(inkSample.r, 0.45)

        let updatedKey = PageThumbnailer.key(for: updatedFirstPage, night: false, even: false)
        XCTAssertNotEqual(updatedKey, legacyKey)
        XCTAssertTrue(FileManager.default.fileExists(atPath: package.thumbURL(firstPage.id, key: updatedKey).path(percentEncoded: false)))
    }

    func testUltraTallPDFCoverWidthClampsSafely() {
        XCTAssertEqual(PageThumbnailer.effectiveCoverWidth(for: PageSize.a4.points), PageThumbnailer.coverPixelWidth)
        let clamped = PageThumbnailer.effectiveCoverWidth(for: CGSize(width: 400, height: 4000))
        XCTAssertGreaterThanOrEqual(clamped, PageThumbnailer.pixelWidth)
        XCTAssertLessThanOrEqual(clamped, PageThumbnailer.coverPixelWidth)
    }

    // MARK: - Helpers

    private func makeTempRoot() -> StorageRoot {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "PDFCoverPreviewTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return StorageRoot(url: dir)
    }

    private func makePortraitA4PDF(in directory: URL) -> URL {
        let url = directory.appending(path: "sample-a4.pdf")
        let size = PageSize.a4.points
        let rect = CGRect(origin: .zero, size: size)
        try? UIGraphicsPDFRenderer(bounds: rect).writePDF(to: url) { ctx in
            // Page 1: 顶部深蓝横幅 + 中部红色图形 + 底部留白
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(rect)
            UIColor(red: 0.10, green: 0.28, blue: 0.78, alpha: 1).setFill()
            ctx.fill(CGRect(x: 36, y: 30, width: size.width - 72, height: 86))
            UIColor(red: 0.85, green: 0.16, blue: 0.18, alpha: 1).setFill()
            ctx.fill(CGRect(x: size.width * 0.25, y: size.height * 0.40, width: size.width * 0.50, height: size.height * 0.20))

            // Page 2
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(rect)
        }
        return url
    }

    private func makeHorizontalStroke(y: CGFloat, fromX: CGFloat, toX: CGFloat, color: UIColor, width: CGFloat) -> PKStroke {
        let ink = PKInk(.monoline, color: color)
        let steps = 12
        let points: [PKStrokePoint] = (0...steps).map { idx in
            let t = CGFloat(idx) / CGFloat(steps)
            return PKStrokePoint(
                location: CGPoint(x: fromX + (toX - fromX) * t, y: y),
                timeOffset: TimeInterval(idx) * 0.01,
                size: CGSize(width: width, height: width),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi * 0.4
            )
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        return PKStroke(ink: ink, path: path, transform: .identity)
    }

    private func sampleRGBA(in image: CGImage, normalizedX: CGFloat, normalizedY: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let w = image.width
        let h = image.height
        let px = min(max(Int((CGFloat(w) * normalizedX).rounded()), 0), max(w - 1, 0))
        let py = min(max(Int((CGFloat(h) * normalizedY).rounded()), 0), max(h - 1, 0))
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return (0, 0, 0, 0)
        }
        ctx.draw(image, in: CGRect(x: -px, y: -(h - 1 - py), width: w, height: h))
        return (
            CGFloat(pixel[0]) / 255.0,
            CGFloat(pixel[1]) / 255.0,
            CGFloat(pixel[2]) / 255.0,
            CGFloat(pixel[3]) / 255.0
        )
    }

    private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }
}
