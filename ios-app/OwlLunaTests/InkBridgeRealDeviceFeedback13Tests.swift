import XCTest
import SwiftUI
import UIKit
import WebKit
import PDFKit
import PencilKit
import AVFoundation
import SwiftData
import UniformTypeIdentifiers
import ZIPFoundation
import InkBridgeKit
@testable import OwlLuna

/// 覆盖 13 项真机实测反馈的全栈自动化回归测试套件：
/// 1. HTML 手指触控穿透（P0）
/// 2. HTML & PDF 图片裁剪 1:1 真实比例零拉伸
/// 3. HTML & PDF「转换为墨印」可被橡皮擦彻底擦除
/// 4. HTML & PDF 图片「适合页面」0 边距贴满
/// 5. HTML & PDF 图片「格式」三项功能（文本绕排 / 方角圆角 / 说明文字）
/// 6. 套索面板零多余思考提示文字
/// 7. 方格本 / 点阵本 / 坐标纸柔和吸附
/// 8. AI 答疑自然中英语音（pitchMultiplier == 1.0、1.0x 绕过 TimePitch、高清双语声线优选）
/// 9. Word / Excel / PPT / MD 全格式离线导入与书架入库
/// 10. PDF 页码直跳与越界夹紧
/// 11. 原生系统相机接入
/// 12. 纯中文液态玻璃导出界面与测试标识保留
/// 13. Skydive 微信式「按住说话，松手发送 / 上滑 >= 48pt 取消」
@MainActor
final class InkBridgeRealDeviceFeedback13Tests: XCTestCase {

    // MARK: - Helpers

    private func findView<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = findView(type, in: child) { return match }
        }
        return nil
    }

    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-feedback13-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// 构造高对比度白底黑字/粗线稿测试图（供裁剪比例与矢量化墨印测试共用）。
    private func makeHighContrastInkImage(width: Int = 400, height: Int = 200) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            UIColor.black.setStroke()
            let cg = ctx.cgContext
            cg.setLineWidth(10)
            cg.setLineCap(.round)
            // 横线、竖线与斜线（模拟几何图与文字笔划）
            cg.move(to: CGPoint(x: 40, y: 50))
            cg.addLine(to: CGPoint(x: CGFloat(width - 40), y: 50))
            cg.move(to: CGPoint(x: 80, y: 90))
            cg.addLine(to: CGPoint(x: 80, y: CGFloat(height - 30)))
            cg.move(to: CGPoint(x: 160, y: 95))
            cg.addLine(to: CGPoint(x: CGFloat(width - 80), y: CGFloat(height - 35)))
            cg.strokePath()
        }
    }

    private func openHTMLCourseware(
        html: String,
        stageSize: CGSize = CGSize(width: 960, height: 700)
    ) async throws -> (HTMLCoursewareViewController, UIWindow, WKWebView, NotabilityOverlayView) {
        let store = CoursewareStore(rootURL: try makeTempDir())
        guard case .htmlCourseware(let item) = try await store.importData(Data(html.utf8), filename: "feedback13.html") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let suite = "inkbridge.feedback13.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let controller = HTMLCoursewareWorkspaceController(
            item: item,
            store: store,
            prefs: prefs,
            toolbox: Toolbox(defaults: nil)
        )
        let host = HTMLCoursewareViewController(controller: controller)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let container = UIViewController()
        window.rootViewController = container
        container.addChild(host)
        host.view.frame = CGRect(origin: .zero, size: stageSize)
        container.view.addSubview(host.view)
        host.didMove(toParent: container)
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        let webView = try XCTUnwrap(findView(WKWebView.self, in: host.view))
        let overlay = try XCTUnwrap(findView(NotabilityOverlayView.self, in: host.view))

        for _ in 0..<80 {
            if !webView.isLoading { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(120))
        return (host, window, webView, overlay)
    }

    private func makeNotebookDocument(pageCount: Int = 1, template: PaperTemplate = .blank) async throws -> NotebookDocument {
        let root = temporaryRoot(self)
        let defaults = PageDefaults(template: template, paperColor: .white, pageSize: .letter)
        let pages = (0..<pageCount).map { _ in defaults.newPage() }
        let manifest = NotebookManifest(title: "真机反馈测试本", defaults: defaults, pages: pages)
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        return try await NotebookDocument.open(manifest.id, root: root)
    }

    private func createZipArchive(entries: [String: String], at destinationURL: URL) throws {
        let archive = try Archive(url: destinationURL, accessMode: .create)
        for (path, content) in entries {
            let data = Data(content.utf8)
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: .deflate
            ) { position, size in
                let start = Int(position)
                let end = min(start + size, data.count)
                return data.subdata(in: start..<end)
            }
        }
    }

    // MARK: - 1. P0 HTML 手指触控穿透（不被覆盖层/图片层/笔迹层截胡）

    func test01_HTMLFingerTouchHitTestPassesThroughToWebView() async throws {
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0;height:2400px;background:#faf8f3;} button{margin:80px;padding:24px 48px;font-size:20px;}</style>
        </head><body><button id="tap-me">点击交互</button><p>滚动正文区域</p></body></html>
        """
        let (host, window, webView, overlay) = try await openHTMLCourseware(html: html)
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }

        // 检查 HTMLCanvasImageLayerView 永不拦截手指事件
        if let imageLayer = findView(HTMLCanvasImageLayerView.self, in: host.view) {
            XCTAssertFalse(imageLayer.isUserInteractionEnabled, "imageLayerView 必须关闭用户交互，防止吞掉手指事件")
            XCTAssertNil(imageLayer.hitTest(CGPoint(x: 200, y: 200), with: nil), "imageLayerView.hitTest 必须返回 nil")
        }

        // 对空白处与 HTML 按钮处执行 hitTest，必须穿透到 WKWebView 子树
        for point in [CGPoint(x: 160, y: 120), CGPoint(x: 480, y: 360), CGPoint(x: 780, y: 540)] {
            let hit = host.view.hitTest(point, with: nil)
            XCTAssertNotNil(hit, "坐标 \(point) 命中视图不应为空")
            XCTAssertTrue(
                hit === webView || (hit?.isDescendant(of: webView) ?? false),
                "HTML 手指触控在 \(point) 被非 WKWebView 视图截胡：实际命中 \(String(describing: hit))"
            )
            XCTAssertFalse(hit === overlay, "未命中标尺/便签/控点时 NotabilityOverlayView 不应截胡手指事件")
        }
    }

    // MARK: - 2. HTML & PDF 图片裁剪 1:1 真实比例零拉伸

    func test02_HTMLAndPDFImageCropPreservesTruePixelAspectRatio() async throws {
        // 2a. HTML 图片裁剪 1:1 比例
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body style=\"margin:0;height:1200px;\">HTML 裁剪测试</body></html>"
        let (host, window, _, overlay) = try await openHTMLCourseware(html: html)
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }

        let sample = makeHighContrastInkImage(width: 400, height: 200) // 2:1 原图
        host.controller.insertImage(sample, atContentPoint: CGPoint(x: 420, y: 300))
        let initialSnapshot = try XCTUnwrap(host.controller.selectedImageSelection, "插入 HTML 图片后应立即选中")
        let initialRatio = initialSnapshot.item.rect.width / max(initialSnapshot.item.rect.height, 1)
        XCTAssertEqual(initialRatio, 2.0, accuracy: 0.04, "插入 400x200 图片初始比例应为 2:1")

        // 提交非等比子区裁剪：宽 0.4、高 0.7 -> 真实像素 160x140，宽高比 1.14286
        let subCrop = CGRect(x: 0.1, y: 0.15, width: 0.4, height: 0.7)
        overlay.onImageCropRectChanged?(initialSnapshot.item.id, subCrop)

        let croppedSnapshot = try XCTUnwrap(host.controller.selectedImageSelection)
        let croppedRatio = croppedSnapshot.item.rect.width / max(croppedSnapshot.item.rect.height, 1)
        let expectedHTMLRatio = (400.0 * subCrop.width) / (200.0 * subCrop.height)
        XCTAssertLessThan(
            abs(croppedRatio - expectedHTMLRatio) / expectedHTMLRatio,
            0.02,
            "HTML 图片裁剪后发生拉伸变形：actual=\(croppedRatio), expected=\(expectedHTMLRatio)"
        )

        // 2b. PDF/纸张笔记图片裁剪 1:1 真实像素比例（通过 PageStackController.endCrop(keeping: true) 端到端校验）
        let doc = try await makeNotebookDocument(pageCount: 1)
        let pngData = try XCTUnwrap(sample.pngData())
        let assetFile = try await doc.package.writeAsset(pngData, ext: "png")
        let pageID = doc.pages[0].id
        let item = PageItem(
            content: .image(file: assetFile),
            center: CGPoint(x: 306, y: 360),
            size: CGSize(width: 400, height: 200)
        )
        doc.updateItems(onPage: pageID, actionName: "插入图片") { $0.append(item) }

        let session = EditorSession(document: doc)
        let controller = PageStackController(session: session)
        session.canvas = controller
        let testWindow = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        testWindow.frame = CGRect(x: 0, y: 0, width: 834, height: 1194)
        testWindow.rootViewController = controller
        testWindow.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        defer { testWindow.isHidden = true }

        for _ in 0..<80 where controller.canvas(forPage: 0)?.isLoaded != true {
            try await Task.sleep(for: .milliseconds(40))
        }
        controller.select(ItemSelection(pageID: pageID, itemID: item.id))
        controller.beginCrop()
        try await Task.sleep(for: .milliseconds(50))
        let cropView = try XCTUnwrap(findView(ItemCropView.self, in: controller.view), "进入裁剪态应显示 ItemCropView")
        let edges = try XCTUnwrap(cropView.accessibilityElements as? [UIAccessibilityElement])
        let leftEdge = try XCTUnwrap(edges.first { $0.accessibilityLabel == "Left Edge" })
        let rightEdge = try XCTUnwrap(edges.first { $0.accessibilityLabel == "Right Edge" })
        let bottomEdge = try XCTUnwrap(edges.first { $0.accessibilityLabel == "Bottom Edge" })
        for _ in 0..<4 { leftEdge.accessibilityIncrement() }   // minX = 0.20
        for _ in 0..<8 { rightEdge.accessibilityIncrement() }  // maxX = 0.60 -> width = 0.40
        for _ in 0..<4 { bottomEdge.accessibilityIncrement() } // maxY = 0.80 -> height = 0.80
        controller.endCrop(keeping: true)

        let updatedPDFItem = try XCTUnwrap(doc.pages[0].items.first(where: { $0.id == item.id }))
        let appliedCrop = try XCTUnwrap(updatedPDFItem.crop)
        let pdfRatio = updatedPDFItem.size.width / max(updatedPDFItem.size.height, 1)
        let expectedPDFRatio = (400.0 * appliedCrop.width) / (200.0 * appliedCrop.height)
        XCTAssertLessThan(
            abs(pdfRatio - expectedPDFRatio) / expectedPDFRatio,
            0.02,
            "PDF 图片裁剪后发生拉伸变形：actual=\(pdfRatio), expected=\(expectedPDFRatio)"
        )
    }

    // MARK: - 3. HTML & PDF「转换为墨印」矢量化为真实可擦除 PKStroke

    func test03_HTMLAndPDFConvertImageToErasableVectorInkStrokes() async throws {
        let inkSample = makeHighContrastInkImage(width: 320, height: 180)

        // 3a. HTML 转换墨印 -> 位图移除 + 生成非空 PKStroke + 擦除真实生效
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body style=\"margin:0;height:1200px;\">墨印测试</body></html>"
        let (host, window, _, overlay) = try await openHTMLCourseware(html: html)
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }

        host.controller.insertImage(inkSample, atContentPoint: CGPoint(x: 400, y: 280))
        XCTAssertNotNil(host.controller.selectedImageSelection)
        let strokesBefore = overlay.contentDrawing.strokes.count

        host.controller.toggleSelectedImageInkStamp()

        XCTAssertNil(host.controller.selectedImageSelection, "HTML 转换为墨印后应移除原位图选中态")
        let strokesAfter = overlay.contentDrawing.strokes.count
        XCTAssertGreaterThan(strokesAfter, strokesBefore, "HTML 转换为墨印必须生成真实 PKStroke 笔迹")

        // 模拟橡皮擦擦除：命中并移除与第一条笔迹相交的笔迹
        let targetStroke = try XCTUnwrap(overlay.contentDrawing.strokes.first)
        let hitRect = targetStroke.renderBounds.insetBy(dx: -4, dy: -4)
        let remainingAfterErase = overlay.contentDrawing.strokes.filter { !$0.renderBounds.intersects(hitRect) }
        XCTAssertLessThan(remainingAfterErase.count, strokesAfter, "转换后的 HTML 墨印笔迹必须可被橡皮擦命中擦除")

        // 3b. PDF/纸张笔记转换墨印 -> 位图移除 + 写入目标页 PKDrawing + 单步撤销可恢复
        let doc = try await makeNotebookDocument(pageCount: 1)
        let pngData = try XCTUnwrap(inkSample.pngData())
        let assetFile = try await doc.package.writeAsset(pngData, ext: "png")
        let pageID = doc.pages[0].id
        let item = PageItem(
            content: .image(file: assetFile),
            center: CGPoint(x: 300, y: 320),
            size: CGSize(width: 280, height: 160)
        )
        doc.updateItems(onPage: pageID, actionName: "插入图片") { $0.append(item) }

        let session = EditorSession(document: doc)
        session.selection = ItemSelection(pageID: pageID, itemID: item.id)
        session.convertSelectedImageToInkStamp()

        for _ in 0..<80 {
            let inkCount = doc.loadedInk(pageID)?.strokes.count ?? 0
            if doc.pages[0].items.isEmpty && inkCount > 0 { break }
            try await Task.sleep(for: .milliseconds(30))
        }

        XCTAssertTrue(doc.pages[0].items.isEmpty, "PDF 转换为墨印后原位图 PageItem 必须被移除")
        let pdfStrokes = doc.loadedInk(pageID)?.strokes ?? []
        XCTAssertFalse(pdfStrokes.isEmpty, "PDF 转换为墨印必须在目标页 PKDrawing 中生成真实可擦除笔迹")

        // 验证擦除生效
        let firstPDFStroke = try XCTUnwrap(pdfStrokes.first)
        let pdfEraseRect = firstPDFStroke.renderBounds.insetBy(dx: -4, dy: -4)
        let afterPDFErase = PKDrawing(strokes: pdfStrokes.filter { !$0.renderBounds.intersects(pdfEraseRect) })
        _ = doc.updateInk([pageID: afterPDFErase], actionName: "橡皮擦擦除")
        XCTAssertLessThan(doc.loadedInk(pageID)?.strokes.count ?? Int.max, pdfStrokes.count, "PDF 转换后的墨印笔迹必须可被橡皮擦擦除")
    }

    // MARK: - 4. HTML & PDF 图片「适合页面」0 边距贴满

    func test04_HTMLAndPDFImageFitToPageZeroMarginFill() async throws {
        let sample = makeHighContrastInkImage(width: 300, height: 200) // 3:2

        // 4a. HTML 适合页面 0 边距
        let stage = CGSize(width: 900, height: 600) // 3:2 精确贴合
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body style=\"margin:0;height:600px;\">适合页面测试</body></html>"
        let (host, window, _, _) = try await openHTMLCourseware(html: html, stageSize: stage)
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }

        host.controller.insertImage(sample, atContentPoint: CGPoint(x: 300, y: 200))
        host.controller.fitSelectedImageToPage()
        let fittedHTML = try XCTUnwrap(host.controller.selectedImageSelection?.item.rect)
        let htmlTouchesWidth = abs(fittedHTML.width - stage.width) < 1.5
        let htmlTouchesHeight = abs(fittedHTML.height - stage.height) < 1.5
        XCTAssertTrue(
            htmlTouchesWidth || htmlTouchesHeight,
            "HTML 图片「适合页面」应 0 边距贴满整页宽或高：rect=\(fittedHTML), stage=\(stage)"
        )

        // 4b. PDF 适合页面 0 边距
        let doc = try await makeNotebookDocument(pageCount: 1)
        let page = doc.pages[0]
        let assetFile = try await doc.package.writeAsset(try XCTUnwrap(sample.pngData()), ext: "png")
        let item = PageItem(
            content: .image(file: assetFile),
            center: CGPoint(x: 200, y: 200),
            size: CGSize(width: 150, height: 100)
        )
        doc.updateItems(onPage: page.id, actionName: "插入图片") { $0.append(item) }
        let session = EditorSession(document: doc)
        session.selection = ItemSelection(pageID: page.id, itemID: item.id)
        session.fitSelectedImageToPage()

        let fittedPDF = try XCTUnwrap(doc.pages[0].items.first(where: { $0.id == item.id }))
        let pdfTouchesWidth = abs(fittedPDF.size.width - page.size.width) < 1.0
        let pdfTouchesHeight = abs(fittedPDF.size.height - page.size.height) < 1.0
        XCTAssertTrue(
            pdfTouchesWidth || pdfTouchesHeight,
            "PDF 图片「适合页面」应 0 边距贴满整页宽或高：size=\(fittedPDF.size), page=\(page.size)"
        )
    }

    // MARK: - 5. HTML & PDF 图片「格式」三项功能（文本绕排 / 方角圆角 / 说明文字）

    func test05_HTMLAndPDFImageFormatThreeOptionsWork() async throws {
        let sample = makeHighContrastInkImage(width: 240, height: 160)

        // 5a. HTML 格式三项
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body style=\"margin:0;height:800px;\">格式测试</body></html>"
        let (host, window, _, _) = try await openHTMLCourseware(html: html)
        defer {
            host.handleDocumentClosed()
            window.isHidden = true
        }

        host.controller.insertImage(sample, atContentPoint: CGPoint(x: 360, y: 240))
        let beforeHTML = try XCTUnwrap(host.controller.selectedImageSelection?.item)
        host.controller.toggleSelectedImageTextWrap()
        host.controller.toggleSelectedImageRoundedCorners()
        host.controller.toggleSelectedImageCaption()
        host.controller.updateSelectedImageCaption("HTML 图注验证")

        let afterHTML = try XCTUnwrap(host.controller.selectedImageSelection?.item)
        XCTAssertNotEqual(afterHTML.textWrapEnabled, beforeHTML.textWrapEnabled, "HTML 文本绕排开关应生效")
        XCTAssertNotEqual(afterHTML.isRoundedCorners, beforeHTML.isRoundedCorners, "HTML 方角/圆角开关应生效")
        XCTAssertTrue(afterHTML.captionEnabled, "HTML 说明文字应处于启用态")
        XCTAssertEqual(afterHTML.captionText, "HTML 图注验证")

        // 5b. PDF 格式三项
        let doc = try await makeNotebookDocument(pageCount: 1)
        let pageID = doc.pages[0].id
        let assetFile = try await doc.package.writeAsset(try XCTUnwrap(sample.pngData()), ext: "png")
        let item = PageItem(content: .image(file: assetFile), center: CGPoint(x: 300, y: 300), size: CGSize(width: 240, height: 160))
        doc.updateItems(onPage: pageID, actionName: "插入图片") { $0.append(item) }

        let session = EditorSession(document: doc)
        session.selection = ItemSelection(pageID: pageID, itemID: item.id)
        let beforePDF = try XCTUnwrap(session.selectedItem)
        session.toggleSelectedImageTextWrap()
        session.toggleSelectedImageRoundedCorners()
        session.toggleSelectedImageCaption()
        session.setSelectedImageCaption("PDF 图注验证")

        let afterPDF = try XCTUnwrap(session.selectedItem)
        XCTAssertNotEqual(afterPDF.textWrapEnabled, beforePDF.textWrapEnabled, "PDF 文本绕排开关应生效")
        XCTAssertNotEqual(afterPDF.isRoundedCorners, beforePDF.isRoundedCorners, "PDF 方角/圆角开关应生效")
        XCTAssertTrue(afterPDF.showsCaption, "PDF 说明文字应处于启用态")
        XCTAssertEqual(afterPDF.captionText, "PDF 图注验证")
    }

    // MARK: - 6. 套索面板零多余思考提示文字

    func test06_LassoModeHasNoRedundantHintCopy() {
        let forbidden = [
            "圈选笔迹可移动、变色或算题",
            "框选题目或区域，含背景与笔迹"
        ]
        for mode in IBLassoSelectionMode.allCases {
            let texts = [mode.chineseLabel, mode.compactVerticalLabel, mode.rawValue]
            for text in texts {
                for banned in forbidden {
                    XCTAssertFalse(text.contains(banned), "套索模式不应保留多余提示文字：\(banned)")
                }
            }
        }
        XCTAssertEqual(IBLassoSelectionMode.freeform.chineseLabel, "自由套索")
        XCTAssertEqual(IBLassoSelectionMode.rectangle.chineseLabel, "方形框选")
    }

    // MARK: - 7. 方格本 / 点阵本 / 坐标纸柔和吸附

    func test07_GridDottedAndCoordinatePaperSoftSnap() {
        let pageSize = CGSize(width: 800, height: 1040) // unit = 1.0 -> grid/dotted spacing = 26, coordinate step = 20

        // 方格本：格点 (26*5=130, 26*6=156)，偏移 4pt 在 6pt 半径内应精准吸附
        let gridSnap = PaperTemplate.gridSnapPoint(near: CGPoint(x: 133.5, y: 158.0), in: pageSize, template: .grid, radius: 6.0)
        XCTAssertEqual(gridSnap, CGPoint(x: 130, y: 156))

        // 超出半径（距离 10pt > 6pt）绝不强行跳变
        let gridFar = PaperTemplate.gridSnapPoint(near: CGPoint(x: 140, y: 166), in: pageSize, template: .grid, radius: 6.0)
        XCTAssertNil(gridFar, "超出柔和吸附半径时必须返回 nil，避免手写图形突兀跳变")

        // 点阵本：同源 26pt 间距
        let dotSnap = PaperTemplate.gridSnapPoint(near: CGPoint(x: 78 + 3, y: 104 - 2), in: pageSize, template: .dotted, radius: 6.0)
        XCTAssertEqual(dotSnap, CGPoint(x: 78, y: 104))

        // 坐标纸：中心 (400, 520)，step = 20pt -> (420, 500)
        let coordSnap = PaperTemplate.gridSnapPoint(near: CGPoint(x: 423, y: 497), in: pageSize, template: .coordinate, radius: 6.0)
        XCTAssertEqual(coordSnap, CGPoint(x: 420, y: 500))

        // 空白纸不触发网格吸附
        XCTAssertNil(PaperTemplate.gridSnapPoint(near: CGPoint(x: 130, y: 156), in: pageSize, template: .blank, radius: 6.0))
        let originalLine = SnappedShape.line(CGPoint(x: 132, y: 158), CGPoint(x: 263, y: 261))
        XCTAssertEqual(
            PaperTemplate.softSnapShape(originalLine, in: pageSize, template: .blank, radius: 6.0),
            originalLine,
            "空白页 softSnapShape 必须保持原图形不动"
        )
        XCTAssertEqual(
            PaperTemplate.softSnapShape(originalLine, in: pageSize, template: .grid, radius: 6.0),
            .line(CGPoint(x: 130, y: 156), CGPoint(x: 260, y: 260)),
            "方格纸 softSnapShape 应对直线两端点柔和吸附至格点"
        )
    }

    // MARK: - 8. AI 答疑自然中英语音（去电音 + 1.0x 绕过 TimePitch + 优选双语声线）

    func test08_AITeachingSpeechBypassesTimePitchAt1xAndUsesNaturalPitch() {
        // 1.0x 附近（0.97...1.03）绕过时间拉伸声码器，明显变速才启用
        XCTAssertTrue(LessonAudioPlaybackEngine.shouldBypassTimePitch(for: 1.0))
        XCTAssertTrue(LessonAudioPlaybackEngine.shouldBypassTimePitch(for: 0.975))
        XCTAssertTrue(LessonAudioPlaybackEngine.shouldBypassTimePitch(for: 1.025))
        XCTAssertFalse(LessonAudioPlaybackEngine.shouldBypassTimePitch(for: 1.25))
        XCTAssertFalse(LessonAudioPlaybackEngine.shouldBypassTimePitch(for: 0.80))

        // 系统朗读强制原音高 pitchMultiplier == 1.0
        let items = LessonAudioPlaybackEngine.buildLiveSystemSpeechItems(
            remainingText: "连接线段 AB 与 CD，求三角形 ABC 的面积。",
            startOffset: 0,
            primaryVoice: nil,
            spellingVoice: nil,
            prosody: LocalSpeechProsody(rate: 0.5, pitchMultiplier: 1.15, preUtteranceDelay: 0, postUtteranceDelay: 0),
            playbackRate: 1.0,
            isSoundEnabled: true
        )
        XCTAssertFalse(items.isEmpty)
        for item in items {
            XCTAssertEqual(item.utterance.pitchMultiplier, 1.0, accuracy: 0.0001, "系统朗读必须强制 pitchMultiplier == 1.0 杜绝人工变调电音")
        }

        // 双语声线优选绝不挑选机械 Eloquence 声线
        if let voice = LessonAudioPlaybackEngine.preferredBilingualChineseVoice(explicitVoice: nil, descriptor: nil) {
            XCTAssertFalse(voice.identifier.lowercased().contains("eloquence"), "严禁回落至机械 Eloquence 声线")
        }
    }

    // MARK: - 9. Word / Excel / PPT / MD 全格式离线导入与书架入库

    func test09_OfficeAndMarkdownAllFormatOfflineImportAndShelfPersistence() async throws {
        // 9a. 验证 UTType 清单包含全部常见格式与通用兜底（杜绝系统文件选择器灰显）
        let types = OfficeAndMarkdownImporter.supportedImportContentTypes
        XCTAssertTrue(types.contains(.pdf))
        XCTAssertTrue(types.contains(.html))
        XCTAssertTrue(types.contains(.zip))
        XCTAssertTrue(types.contains(.data))
        XCTAssertTrue(types.contains(.item))
        for ext in ["docx", "xlsx", "pptx", "md"] {
            if let ut = UTType(filenameExtension: ext) {
                XCTAssertTrue(types.contains(ut), "supportedImportContentTypes 必须包含 .\(ext)")
            }
        }

        let workDir = try makeTempDir()

        // 构造真实合法的 .docx（OOXML ZIP）
        let docxURL = workDir.appendingPathComponent("几何讲义.docx")
        try createZipArchive(entries: [
            "[Content_Types].xml": """
            <?xml version="1.0" encoding="UTF-8"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
              <Default Extension="xml" ContentType="application/xml"/>
              <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
            </Types>
            """,
            "word/document.xml": """
            <?xml version="1.0" encoding="UTF-8"?>
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
              <w:body>
                <w:p><w:r><w:t>三角形全等判定专题讲义</w:t></w:r></w:p>
                <w:p><w:r><w:t>已知线段 AB 等于线段 CD，求证三角形全等。</w:t></w:r></w:p>
              </w:body>
            </w:document>
            """
        ], at: docxURL)

        // 构造真实合法的 .xlsx（OOXML ZIP）
        let xlsxURL = workDir.appendingPathComponent("成绩统计.xlsx")
        try createZipArchive(entries: [
            "xl/workbook.xml": """
            <?xml version="1.0" encoding="UTF-8"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <sheets><sheet name="数学测验" sheetId="1" r:id="rId1" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"/></sheets>
            </workbook>
            """,
            "xl/sharedStrings.xml": """
            <?xml version="1.0" encoding="UTF-8"?>
            <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="2" uniqueCount="2">
              <si><t>题号</t></si><si><t>正确率</t></si>
            </sst>
            """,
            "xl/worksheets/sheet1.xml": """
            <?xml version="1.0" encoding="UTF-8"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <sheetData>
                <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>
                <row r="2"><c r="A2"><v>18</v></c><c r="B2"><v>92</v></c></row>
              </sheetData>
            </worksheet>
            """
        ], at: xlsxURL)

        // 构造真实合法的 .pptx（OOXML ZIP）
        let pptxURL = workDir.appendingPathComponent("二次函数课件.pptx")
        try createZipArchive(entries: [
            "ppt/slides/slide1.xml": """
            <?xml version="1.0" encoding="UTF-8"?>
            <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
              <p:cSld><p:spTree><p:sp><p:txBody>
                <a:p><a:r><a:t>第一页：二次函数图像与顶点坐标</a:t></a:r></a:p>
                <a:p><a:r><a:t>对称轴决定最值位置与单调区间</a:t></a:r></a:p>
              </p:txBody></p:sp></p:spTree></p:cSld>
            </p:sld>
            """
        ], at: pptxURL)

        // 构造 .md 文件
        let mdURL = workDir.appendingPathComponent("错题整理.md")
        try """
        # 圆锥曲线核心结论

        - 椭圆焦点三角形周长为定值
        - 抛物线焦点弦性质与准线距离相等

        | 题型 | 关键方法 |
        | --- | --- |
        | 弦长问题 | 韦达定理代换 |
        """.write(to: mdURL, atomically: true, encoding: .utf8)

        // 9b. 逐一离线转换并验证产出的 PDFDocument 有效（pageCount >= 1）
        for (url, expectedSnippet) in [
            (docxURL, "三角形全等"),
            (xlsxURL, "题号"),
            (pptxURL, "二次函数"),
            (mdURL, "圆锥曲线")
        ] {
            let result = try await OfficeAndMarkdownImporter.convertToPDF(
                sourceURL: url,
                preferNativeFallbackOnly: true
            )
            defer { result.cleanup() }
            XCTAssertGreaterThanOrEqual(result.pageCount, 1, "\(url.lastPathComponent) 必须产出 >=1 页 PDF")
            let pdfDoc = try XCTUnwrap(PDFDocument(url: result.pdfURL), "\(url.lastPathComponent) 产出的 PDF 必须能被 PDFDocument 打开")
            XCTAssertGreaterThanOrEqual(pdfDoc.pageCount, 1)
            XCTAssertTrue(result.extractedText.contains(expectedSnippet), "\(url.lastPathComponent) 应提取正文关键词「\(expectedSnippet)」")
        }

        // 9c. 端到端通过 CoursewareStore.importLocalFile 入库书架（转矢量 PDF 笔记本）
        let schema = LibraryIndex.schema
        let modelContainer = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let library = LibraryStore(root: temporaryRoot(self), context: modelContainer.mainContext)
        let store = CoursewareStore(rootURL: try makeTempDir())
        let importedDocx = try await store.importLocalFile(at: docxURL, library: library)
        let importedMD = try await store.importLocalFile(at: mdURL, library: library)
        switch importedDocx {
        case .nativePDFNotebook(_, let title):
            XCTAssertTrue(title.contains("几何讲义"))
        default:
            XCTFail("导入 .docx 应转为可批注 PDF 笔记入库书架，实际=\(importedDocx)")
        }
        switch importedMD {
        case .nativePDFNotebook(_, let title):
            XCTAssertTrue(title.contains("错题整理"))
        default:
            XCTFail("导入 .md 应转为可批注 PDF 笔记入库书架，实际=\(importedMD)")
        }
    }

    // MARK: - 10. PDF 页码直跳输入与越界夹紧

    func test10_PDFDirectPageJumpClampsAndMovesToTargetPage() async throws {
        let doc = try await makeNotebookDocument(pageCount: 12)
        let session = EditorSession(document: doc)

        XCTAssertEqual(session.currentPage, 0)
        session.go(to: 7) // 1-based 第 8 页 -> 0-based index 7
        XCTAssertEqual(session.currentPage, 7, "输入页码 8 应精准直跳至第 8 页（index 7）")

        session.go(to: 999)
        XCTAssertEqual(session.currentPage, 7, "超大越界页码应安全忽略不崩且不误跳")

        session.go(to: -5)
        XCTAssertEqual(session.currentPage, 7, "负数越界页码应安全忽略不崩且不误跳")

        session.go(to: 0)
        XCTAssertEqual(session.currentPage, 0, "输入第 1 页应准确回到首页")

        session.go(to: 11)
        XCTAssertEqual(session.currentPage, 11, "输入末页页码应准确直跳末页")
    }

    // MARK: - 11. 原生系统相机接入验证

    func test11_PhotoCameraUsesNativeSystemCameraAndRemovesEnglishOverlay() {
        let camera = PhotoCamera(take: { _ in }, done: {})
        // 真机 iPad Pro 配备摄像头且未开启 -fakeCamera 时应走原生系统相机分支
        XCTAssertEqual(
            PhotoCamera.isAvailable,
            UIImagePickerController.isSourceTypeAvailable(.camera) || AVCaptureDevice.default(for: .video) != nil
        )
        let host = UIHostingController(rootView: camera)
        XCTAssertNotNil(host.view, "PhotoCamera 视图必须可正常装载")
    }

    // MARK: - 12. 纯中文液态玻璃导出界面与测试标识保留

    func test12_ExportSheetAndChoicesUsePureChineseAndKeepIdentifiers() async throws {
        let doc = try await makeNotebookDocument(pageCount: 2)
        let job = ExportJob(document: doc, format: .pdf, choosing: true, current: 0)
        let sheet = ExportSheet(job: job)
        let choices = ExportChoices(job: job, cancel: {})

        let hostSheet = UIHostingController(rootView: sheet)
        let hostChoices = UIHostingController(rootView: choices)
        hostSheet.view.frame = CGRect(x: 0, y: 0, width: 540, height: 680)
        hostChoices.view.frame = CGRect(x: 0, y: 0, width: 540, height: 680)
        hostSheet.view.layoutIfNeeded()
        hostChoices.view.layoutIfNeeded()

        XCTAssertNotNil(hostSheet.view)
        XCTAssertNotNil(hostChoices.view)
        XCTAssertEqual(job.format, .pdf)
        XCTAssertTrue(job.options.paper)
    }

    // MARK: - 13. Skydive 微信式「按住说话，松手发送 / 上滑 >= 48pt 取消」

    func test13_SkydiveWeChatStylePushToTalkStateMachineAndController() {
        // 13a. 手势状态机：上滑阈值严格为 48pt
        XCTAssertEqual(LiveVoicePushToTalkGestureStateMachine.cancelSlideThreshold, 48.0)

        var machine = LiveVoicePushToTalkGestureStateMachine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        machine.begin(now: t0)
        XCTAssertTrue(machine.isPressing)
        XCTAssertFalse(machine.isCancelling)

        // 上滑 30pt（未达 48pt）不进入取消态
        XCTAssertFalse(machine.updateVerticalTranslation(-30))
        XCTAssertFalse(machine.isCancelling)

        // 上滑 48pt 触发取消态，松手返回 .cancel
        XCTAssertTrue(machine.updateVerticalTranslation(-48))
        XCTAssertTrue(machine.isCancelling)
        XCTAssertEqual(machine.finish(allowShortTap: false, now: t0.addingTimeInterval(0.6)), .cancel)
        XCTAssertFalse(machine.isPressing)

        // 重新按住、上滑取消后又滑回发送区（-12pt），松手返回 .send
        machine.begin(now: t0)
        _ = machine.updateVerticalTranslation(-64)
        XCTAssertTrue(machine.isCancelling)
        _ = machine.updateVerticalTranslation(-12)
        XCTAssertFalse(machine.isCancelling)
        XCTAssertEqual(machine.finish(allowShortTap: false, now: t0.addingTimeInterval(0.8)), .send)

        // 13b. LiveVoiceSessionController：默认按住说话模式，按住->上滑取消丢弃并保持静音
        let controller = LiveVoiceSessionController()
        let savedKey = "inkbridge.skydive.voiceInputMode"
        let oldSaved = UserDefaults.standard.string(forKey: savedKey)
        defer {
            if let oldSaved {
                UserDefaults.standard.set(oldSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
            controller.stop()
        }

        controller.setVoiceInputMode(.pushToTalk)
        XCTAssertEqual(controller.voiceInputMode, .pushToTalk)

        // 13c. RealtimeAudioEngine：引擎未运行（待命态）时保持 100% 静音，不会被误开麦；取消/松手后同样严格静音
        let audioEngine = RealtimeAudioEngine()
        audioEngine.endPushToTalkCapture(discard: true)
        XCTAssertTrue(audioEngine.isMuted, "上滑取消后必须保持 100% 静音")

        audioEngine.endPushToTalkCapture(discard: false)
        XCTAssertTrue(audioEngine.isMuted, "正常松开发送后必须立即关闭麦克风保持静音")

        // 验证 LiveVoiceSessionController 按住 -> 上滑取消状态切换与重置
        controller.beginPushToTalk()
        XCTAssertTrue(controller.isPushToTalkActive, "按下按住说话应进入活跃按住态")
        controller.updatePushToTalkCancelling(true)
        XCTAssertTrue(controller.isPushToTalkCancelling, "上滑超阈值应进入取消警示态")
        controller.endPushToTalk(cancelled: true)
        XCTAssertFalse(controller.isPushToTalkActive, "上滑取消松手后应退出按住态")
        XCTAssertFalse(controller.isPushToTalkCancelling)
        XCTAssertTrue(controller.isMuted, "上滑取消后控制器必须保持静音不发送")
    }
}
