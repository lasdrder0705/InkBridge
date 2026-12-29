import CoreGraphics
import Foundation
@testable import InkBridgeKit
import XCTest

final class AspectAlignedProjectionMathTests: XCTestCase {

    func testFitTo16By9ProjectorOnIPadProViewport() {
        let projector = CGSize(width: 1920, height: 1080)
        let ipadViewport = CGSize(width: 1366, height: 972)

        let layout = AspectAlignedProjectionMath.calculateLayout(
            projectorSize: projector,
            ipadViewportSize: ipadViewport,
            mode: .fitToProjectorAspect
        )

        XCTAssertEqual(layout.aspectBadgeLabel, "16:9")
        XCTAssertEqual(layout.projectorAspectRatio, 16.0 / 9.0, accuracy: 1e-5)

        // 16:9 比 iPad 视口更宽，因此对齐框铺满宽度、上下居中留白
        XCTAssertEqual(layout.projectionGuideRect.width, ipadViewport.width, accuracy: 1e-4)
        XCTAssertEqual(layout.projectionGuideRect.width / layout.projectionGuideRect.height, 16.0 / 9.0, accuracy: 1e-5)
        XCTAssertEqual(layout.projectionGuideRect.midX, ipadViewport.width * 0.5, accuracy: 1e-4)
        XCTAssertEqual(layout.projectionGuideRect.midY, ipadViewport.height * 0.5, accuracy: 1e-4)

        // 对齐框四个顶点经 aspectFitTransform 与 aspectFillTransform 均精确贴合投影仪四角（零黑边、零裁切）
        let topLeft = CGPoint(x: layout.projectionGuideRect.minX, y: layout.projectionGuideRect.minY)
        let bottomRight = CGPoint(x: layout.projectionGuideRect.maxX, y: layout.projectionGuideRect.maxY)

        let fitTL = topLeft.applying(layout.aspectFitTransform)
        let fitBR = bottomRight.applying(layout.aspectFitTransform)
        XCTAssertEqual(fitTL.x, 0, accuracy: 1e-3)
        XCTAssertEqual(fitTL.y, 0, accuracy: 1e-3)
        XCTAssertEqual(fitBR.x, 1920, accuracy: 1e-3)
        XCTAssertEqual(fitBR.y, 1080, accuracy: 1e-3)

        let fillBR = bottomRight.applying(layout.aspectFillTransform)
        XCTAssertEqual(fillBR.x, 1920, accuracy: 1e-3)
        XCTAssertEqual(fillBR.y, 1080, accuracy: 1e-3)
    }

    func testFitTo16By10And4By3Projectors() {
        let ipadViewport = CGSize(width: 1366, height: 972) // ratio ~1.405

        // 2560x1600 (16:10 = 1.6 > 1.405) -> 贴满宽度
        let layout1610 = AspectAlignedProjectionMath.calculateLayout(
            projectorSize: CGSize(width: 2560, height: 1600),
            ipadViewportSize: ipadViewport,
            mode: .fitToProjectorAspect
        )
        XCTAssertEqual(layout1610.aspectBadgeLabel, "16:10")
        XCTAssertEqual(layout1610.projectionGuideRect.width, ipadViewport.width, accuracy: 1e-4)
        XCTAssertEqual(layout1610.projectionGuideRect.height, ipadViewport.width / 1.6, accuracy: 1e-4)

        // 1024x768 (4:3 = 1.333 < 1.405) -> 贴满高度，左右居中留白
        let layout43 = AspectAlignedProjectionMath.calculateLayout(
            projectorSize: CGSize(width: 1024, height: 768),
            ipadViewportSize: ipadViewport,
            mode: .fitToProjectorAspect
        )
        XCTAssertEqual(layout43.aspectBadgeLabel, "4:3")
        XCTAssertEqual(layout43.projectionGuideRect.height, ipadViewport.height, accuracy: 1e-4)
        XCTAssertEqual(layout43.projectionGuideRect.width, ipadViewport.height * (4.0 / 3.0), accuracy: 1e-4)
        XCTAssertGreaterThan(layout43.projectionGuideRect.minX, 0)
    }

    func testLocalZoomAndScrollNormalizedViewportAndFullPageMode() {
        let docSize = CGSize(width: 1366, height: 2732)
        let ipadViewport = CGSize(width: 1366, height: 972)
        let projector = CGSize(width: 1920, height: 1080)

        let zoomedLayout = AspectAlignedProjectionMath.calculateLayout(
            projectorSize: projector,
            ipadViewportSize: ipadViewport,
            mode: .fitToProjectorAspect,
            documentSize: docSize,
            userZoomScale: 2.0,
            userContentOffset: CGPoint(x: 200, y: 400)
        )

        // 缩放 2 倍后，投影框覆盖文档宽度应为 1366 / 2 = 683，即归一化宽度 0.5
        XCTAssertEqual(zoomedLayout.normalizedViewport.width, 0.5, accuracy: 1e-4)
        XCTAssertEqual(zoomedLayout.normalizedViewport.minX, 200.0 / 1366.0, accuracy: 1e-4)
        XCTAssertGreaterThan(zoomedLayout.normalizedViewport.minY, 400.0 / 2732.0)

        let fullPageLayout = AspectAlignedProjectionMath.calculateLayout(
            projectorSize: projector,
            ipadViewportSize: ipadViewport,
            mode: .fullPage,
            documentSize: docSize,
            userZoomScale: 2.0,
            userContentOffset: CGPoint(x: 200, y: 400)
        )
        XCTAssertEqual(fullPageLayout.normalizedViewport, CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testLaserPointMappingRoundTripAndVisibility() {
        let layout = AspectAlignedProjectionMath.calculateLayout(
            projectorSize: CGSize(width: 1920, height: 1080),
            ipadViewportSize: CGSize(width: 1366, height: 972),
            mode: .fitToProjectorAspect
        )

        // 投影框中心点应精确落到外接屏正中央 (960, 540)
        let centerIPad = CGPoint(x: layout.projectionGuideRect.midX, y: layout.projectionGuideRect.midY)
        let centerLaser = AspectAlignedProjectionMath.mapLaserPointToProjector(ipadPoint: centerIPad, layout: layout)
        XCTAssertTrue(centerLaser.isVisibleOnProjector)
        XCTAssertEqual(centerLaser.projectorPoint.x, 960, accuracy: 1e-3)
        XCTAssertEqual(centerLaser.projectorPoint.y, 540, accuracy: 1e-3)
        XCTAssertEqual(centerLaser.normalizedPoint.x, 0.5, accuracy: 1e-4)
        XCTAssertEqual(centerLaser.normalizedPoint.y, 0.5, accuracy: 1e-4)

        let inverse = AspectAlignedProjectionMath.mapProjectorPointToIPad(
            projectorPoint: centerLaser.projectorPoint,
            layout: layout
        )
        XCTAssertEqual(inverse.x, centerIPad.x, accuracy: 1e-3)
        XCTAssertEqual(inverse.y, centerIPad.y, accuracy: 1e-3)

        // 位于上下灰边区域的点应标记为不可见于外接屏
        let outsideIPad = CGPoint(x: 683, y: 5)
        let outsideLaser = AspectAlignedProjectionMath.mapLaserPointToProjector(ipadPoint: outsideIPad, layout: layout)
        XCTAssertFalse(outsideLaser.isVisibleOnProjector)
    }

    func testFullPageLaserCoordinatesProvideBothFullScreenAndPageNormalized() {
        let pad = CGSize(width: 1200, height: 900)
        let display = CGSize(width: 1920, height: 1080)
        let layout = AspectAlignedProjectionMath.calculateLayout(
            projectorSize: display,
            ipadViewportSize: pad,
            mode: .fullPage,
            documentSize: pad
        )

        // 1200x900 投至 1920x1080：缩放 1.2 -> 1440x1080，左右各留白 240
        XCTAssertEqual(layout.projectedContentRectOnProjector.origin.x, 240, accuracy: 1e-3)
        XCTAssertEqual(layout.projectedContentRectOnProjector.size.width, 1440, accuracy: 1e-3)
        XCTAssertEqual(layout.projectedContentRectOnProjector.size.height, 1080, accuracy: 1e-3)

        let hit = AspectAlignedProjectionMath.mapLaserPointToProjector(
            ipadPoint: CGPoint(x: 120, y: 450),
            layout: layout
        )
        XCTAssertTrue(hit.isVisibleOnProjector)
        // 精确外屏横坐标：240 + 120 * 1.2 = 384.0
        XCTAssertEqual(hit.projectorPoint.x, 384.0, accuracy: 1e-3)
        XCTAssertEqual(hit.projectorPoint.y, 540.0, accuracy: 1e-3)
        // 整屏归一化：384 / 1920 = 0.2（仅乘以 display.width 即得 384.0）
        XCTAssertEqual(hit.normalizedPoint.x, 0.2, accuracy: 1e-5)
        XCTAssertEqual(hit.normalizedPoint.x * display.width, 384.0, accuracy: 1e-3)
        // 页面内归一化：120 / 1200 = 0.1（套入 pageFrame 240 + 0.1 * 1440 亦精确得 384.0）
        XCTAssertEqual(hit.pageNormalizedPoint.x, 0.1, accuracy: 1e-5)
        let pageMappedX = layout.projectedContentRectOnProjector.minX
            + hit.pageNormalizedPoint.x * layout.projectedContentRectOnProjector.width
        XCTAssertEqual(pageMappedX, 384.0, accuracy: 1e-3)
    }

    func testFullPageModeKeepsViewportVisibilityForTallAndWideWebpages() {
        let pad = CGSize(width: 1200, height: 900)
        let display = CGSize(width: 1920, height: 1080)

        for docSize in [
            CGSize(width: 1200, height: 900),
            CGSize(width: 1200, height: 3200),
            CGSize(width: 3200, height: 900)
        ] {
            let layout = AspectAlignedProjectionMath.calculateLayout(
                projectorSize: display,
                ipadViewportSize: pad,
                mode: .fullPage,
                documentSize: docSize
            )
            // 全页模式对齐框严格覆盖可视截取区域 1200x900，绝不因长/宽文档被挤缩
            XCTAssertEqual(layout.projectionGuideRect, CGRect(origin: .zero, size: pad))
            XCTAssertEqual(layout.projectedContentRectOnProjector.origin.x, 240, accuracy: 1e-3)
            XCTAssertEqual(layout.projectedContentRectOnProjector.size.width, 1440, accuracy: 1e-3)
            XCTAssertEqual(layout.projectedContentRectOnProjector.size.height, 1080, accuracy: 1e-3)

            let hit = AspectAlignedProjectionMath.mapLaserPointToProjector(
                ipadPoint: CGPoint(x: 120, y: 450),
                layout: layout
            )
            XCTAssertTrue(hit.isVisibleOnProjector)
            XCTAssertEqual(hit.projectorPoint.x, 384.0, accuracy: 1e-3)
            XCTAssertEqual(hit.projectorPoint.y, 540.0, accuracy: 1e-3)
        }
    }
}
