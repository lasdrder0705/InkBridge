import InkBridgeKit
import SwiftUI
import UIKit
import XCTest
@testable import OwlLuna

@MainActor
final class LessonVectorBoardRenderingTests: XCTestCase {
    func testProblemGeometryUsesPlaybackFractionEvenWithCompletedEndpoints() throws {
        XCTAssertEqual(LessonVectorBoardGeometry.vertexTitle("F1"), "F₁")
        XCTAssertEqual(LessonVectorBoardGeometry.vertexTitle("F_2"), "F₂")
        XCTAssertEqual(LessonVectorBoardGeometry.vertexTitle("AB"), "AB")
        let start = LessonPoint(x: 100, y: 100)
        let end = LessonPoint(x: 300, y: 100)
        var stroke = LessonObject(
            objectID: "chord", origin: .problem, kind: .line,
            geometry: .init(points: [start, end], currentEnd: end), visibleFraction: 0.25, status: .completed
        )
        for kind in [LessonOpKind.line, .arrow] {
            stroke.kind = kind
            XCTAssertEqual(LessonVectorBoardGeometry.polylines(for: stroke).first?.last, CGPoint(x: 150, y: 100))
        }
        stroke.kind = .ring
        stroke.geometry = .init(points: [start], rx: 60, ry: 30)
        let arc = try XCTUnwrap(LessonVectorBoardGeometry.polylines(for: stroke).first)
        XCTAssertEqual(arc.last?.x ?? 0, 160, accuracy: 0.001)
        XCTAssertEqual(arc.last?.y ?? 0, 100, accuracy: 0.001)
        stroke.kind = .circle
        stroke.geometry = .init(points: [start], radius: 60)
        stroke.visibleFraction = 0.5
        let circle = try XCTUnwrap(LessonVectorBoardGeometry.polylines(for: stroke).first)
        XCTAssertEqual(circle.last?.x ?? 0, 100, accuracy: 0.001)
        XCTAssertEqual(circle.last?.y ?? 0, 160, accuracy: 0.001)
        stroke.kind = .poly
        stroke.geometry = .init(points: [start, end, .init(x: 300, y: 300)])
        XCTAssertNotEqual(LessonVectorBoardGeometry.polylines(for: stroke).first?.last, CGPoint(x: 100, y: 100))
        stroke.visibleFraction = 1
        XCTAssertEqual(LessonVectorBoardGeometry.polylines(for: stroke).first?.last, CGPoint(x: 100, y: 100))
        stroke.visibleFraction = 0
        XCTAssertTrue(LessonVectorBoardGeometry.polylines(for: stroke).isEmpty)
    }

    func testUnevenPathRevealsByDistanceAndLabelsAvoidPointsAndEdges() throws {
        let path = [LessonPoint(x: 0, y: 0), LessonPoint(x: 60, y: 0), LessonPoint(x: 60, y: 180)]
        let half = LessonVectorBoardGeometry.highlightedPoints(path, progress: 0.5)
        XCTAssertEqual(half, [.zero, CGPoint(x: 60, y: 0), CGPoint(x: 60, y: 60)])
        let vertex = LessonPoint(x: 200, y: 110)
        let label = LessonRect(x: 184, y: 80, width: 32, height: 22)
        let snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 0, photoLayout: .vectorBoard,
            visibleObjects: [.init(objectID: "base", origin: .problem, kind: .line,
                                   geometry: .init(points: [.init(x: 0, y: 110), .init(x: 400, y: 110)]),
                                   visibleFraction: 1, status: .completed)],
            visibleVertexLabels: [.init(name: "O", vertex: vertex, labelCenter: .init(x: 200, y: 91), box: label)]
        )
        let area = CGSize(width: 400, height: 240)
        var layout = LessonVectorBadgePlacement(snapshot: snapshot, canvasSize: area, scale: 1, origin: .zero)
        let first = layout.place(size: CGSize(width: 32, height: 30), by: CGPoint(x: 200, y: 110))
        let second = layout.place(size: CGSize(width: 42, height: 18), by: CGPoint(x: 200, y: 110))
        let corner = layout.place(size: CGSize(width: 56, height: 20), by: CGPoint(x: 399, y: 238))
        XCTAssertFalse(first.intersects(second))
        XCTAssertFalse(first.intersects(CGRect(x: 184, y: 80, width: 32, height: 22)))
        XCTAssertGreaterThan(first.minY, 110)
        XCTAssertTrue(CGRect(origin: .zero, size: area).insetBy(dx: 7, dy: 7).contains(corner))
    }

    func testProjectionKeepsTheSameViewAndStrokesWithoutFillingOrShowingAPhoto() throws {
        let size = CGSize(width: 640, height: 500)
        let triangle = [LessonPoint(x: 100, y: 100), .init(x: 450, y: 100), .init(x: 275, y: 400)]
        var snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 0, sourceImageAsReference: true, photoLayout: .vectorBoard,
            visibleObjects: [.init(objectID: "triangle", origin: .problem, kind: .poly,
                                   geometry: .init(points: triangle), visibleFraction: 0, status: .completed)]
        )
        let initial = LessonDiagramLayout(size: size, snapshot: snapshot, imageRect: .board550)
        XCTAssertNil(initial.imageFrame)
        XCTAssertFalse(initial.separate)
        snapshot.visibleObjects[0].visibleFraction = 1
        snapshot.activeSyncVisuals = [
            .init(id: "outline", beatID: 1, stepIndex: 0, op: .highlighterStroke, zone: .zoneVisual,
                  colorRole: .strategy, points: triangle + [triangle[0]]),
            .init(id: "point", beatID: 1, stepIndex: 0, op: .pointerTap, zone: .zoneVisual,
                  points: [.init(x: 3, y: 2)]),
            .init(id: "length", beatID: 1, stepIndex: 0, op: .badgeTag, zone: .zoneVisual,
                  points: [.init(x: 275, y: 100)], contentText: "1/2")
        ]
        let frame = LessonDiagramLayout(size: size, snapshot: snapshot, imageRect: .board550)
        XCTAssertEqual(initial.boardFrame, frame.boardFrame)
        let stale = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let content = LessonProjectedDiagram(snapshot: snapshot, backdrop: stale, imageRect: .board550)
            .frame(width: size.width, height: size.height).background(Color.white)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        let bitmap = try XCTUnwrap(renderer.cgImage)
        let scale = frame.boardFrame.width / 550
        func color(_ x: CGFloat, _ y: CGFloat) throws -> [UInt8] {
            let pixel = CGRect(x: floor(frame.boardFrame.minX + x * scale), y: floor(frame.boardFrame.minY + y * scale),
                               width: 1, height: 1)
            let sampled = try XCTUnwrap(bitmap.cropping(to: pixel))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(sampled, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return rgba
        }
        let edge = try color(175, 100)
        XCTAssertGreaterThan(edge[0], edge[2], "原有蓝色边上应出现红色轨迹")
        let blank = try color(275, 250)
        XCTAssertTrue(blank.prefix(3).allSatisfy { $0 > 240 }, "闭合高亮不能填充内部或透出旧底图")
    }
}
