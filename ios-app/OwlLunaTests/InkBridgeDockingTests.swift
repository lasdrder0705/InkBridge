import SwiftUI
import XCTest
import InkBridgeKit
@testable import OwlLuna

@MainActor
final class InkBridgeDockingTests: XCTestCase {
    func testSideDockFollowsReleaseAndStaysAtTheEdgeWhileDraggingVertically() {
        for size in [CGSize(width: 1366, height: 1024), CGSize(width: 1024, height: 1366),
                     CGSize(width: 520, height: 740)] {
            for dock in [IBFloatingToolboxDock.leading, .trailing] {
                let left = dock == .leading
                let x = left ? 24.0 : size.width - 24.0
                let delta = CGSize(width: left ? -200 : 200, height: 60)
                for start in [IBFloatingToolboxDock.top, .bottom, .floatingHorizontal] {
                    let release = CGPoint(x: x, y: size.height * 0.42)
                    XCTAssertEqual(IBToolboxDocking.target(at: release, in: size, from: start, translation: delta), dock)
                }
                for y in [18, size.height * 0.55, size.height - 12] {
                    let release = CGPoint(x: x, y: y)
                    XCTAssertEqual(IBToolboxDocking.target(at: release, in: size, from: dock,
                                                          translation: CGSize(width: 1, height: 30)), dock)
                }
                for width: CGFloat in [40, 42, 46] {
                    let center = IBToolboxDocking.sideCenter(in: size.width, dock: dock, mainWidth: width, translation: 0)
                    let gap = (left ? center : size.width - center) - width / 2
                    XCTAssertEqual(gap, IBToolboxDocking.sideInset)
                }
            }
            for target in [IBFloatingToolboxDock.top, .bottom, .floatingHorizontal] {
                let y = target == .top ? 8 : target == .bottom ? size.height - 8 : size.height / 2
                let release = CGPoint(x: size.width / 2, y: y)
                XCTAssertEqual(IBToolboxDocking.target(at: release, in: size, from: .leading,
                                                      translation: CGSize(width: size.width / 2 - 25, height: 30)), target)
            }
        }
    }

    @ViewBuilder
    private func bar(fullscreen: Bool, tool: IBEditorTool = .pen, expandedDock: IBFloatingToolboxDock? = nil,
                     withWidthScale: Bool = false) -> some View {
        if fullscreen {
            let toolbar = FloatingFullscreenToolboxView(
                activeTool: tool, penColor: .blue, pencilColor: .gray, highlighterColor: .yellow,
                activeInkColor: .blue, eraserMode: .wholeStroke, laserMode: .trail, isRulerActive: false,
                canUndo: true, canRedo: true, isAIEnabled: false, isProjecting: false, isPageDrawerOpen: false,
                favorites: .constant(FavoriteToolBarCollection()), onUndo: {}, onRedo: {}, onSelectTool: { _ in },
                onOpenStylePopover: { _ in }, onSelectFavoriteSlot: { _ in }, onAddCurrentToolToFavorites: {},
                onToggleAI: {}, onTogglePageManager: {}, onToggleProjection: {}, onExitFullscreen: {}
            )
            if let expandedDock {
                toolbar.initiallyExpanded(at: expandedDock, withWidthScale: withWidthScale)
            } else {
                toolbar
            }
        } else {
            let toolbar = NotabilityFloatingChromeView(
                activeTool: tool, penColor: .blue, pencilColor: .gray, highlighterColor: .yellow,
                activeInkColor: .notabilityBlue, activeLineWidth: 2, eraserMode: .wholeStroke,
                eraserSize: 20, tapeStyle: .classicCream, laserSettings: LaserSettings(),
                isRulerActive: false, canUndo: true, canRedo: true, isAIEnabled: false, isProjecting: false,
                isPageDrawerOpen: false, isStylePopoverOpen: false, showsLeftFavoritesBar: false,
                onBackToLibrary: {}, onUndo: {}, onRedo: {}, onSelectTool: { _ in }, onOpenStylePopover: { _ in },
                onSelectQuickColor: { _ in }, onSelectQuickLineWidth: { _ in }, onSelectEraserMode: { _ in },
                onSelectEraserSize: { _ in }, onSelectTapeStyle: { _ in }, onRevealAllTapes: {}, onCoverAllTapes: {},
                onSelectLaserColor: { _ in }, onSelectLaserMode: { _ in }, onLassoSendToAI: {}, onAddTextBox: {},
                onToggleAI: {}, onTogglePageManager: {}, onToggleProjection: {}, onShare: {}, onInsert: {},
                onToggleLeftFavoritesBar: {}, onEnterMinimalFullscreen: {}, onSwitchToClassicBar: {}, onOpenSettings: {}
            )
            if let expandedDock {
                toolbar.initiallyExpanded(at: expandedDock, withWidthScale: withWidthScale)
            } else {
                toolbar
            }
        }
    }

    private final class Readout {
        var pen = CGRect.null
        var width: CGFloat = 0
        var frames: [String: CGRect] = [:]
    }

    private func measuredFrames(fullscreen: Bool, dock: IBFloatingToolboxDock, tool: IBEditorTool,
                                in size: CGSize, withAuthoring: Bool = false, classic: Bool = false,
                                withWidthScale: Bool = false) async throws -> [String: CGRect] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let readout = Readout()
        let subject = Group {
            if classic {
                ClassicNotabilityToolbarView(documentTitle: "测试 HTML 课件", activeTool: tool)
            } else {
                bar(fullscreen: fullscreen, tool: tool, expandedDock: dock, withWidthScale: withWidthScale)
            }
        }
            .environment(\.openCourseAuthoring, withAuthoring ? CourseAuthoringAction(owner: ObjectIdentifier(readout)) {} : nil)
            .frame(width: size.width, height: size.height)
            .overlayPreferenceValue(IBToolbarButtonAnchorsKey.self) { anchors in
                GeometryReader { proxy in
                    let frames = anchors.mapValues { proxy[$0] }
                    Color.clear.onChange(of: frames, initial: true) { _, value in readout.frames = value }
                }
            }
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: subject)
        let stage = UIViewController()
        window.rootViewController = stage
        stage.addChild(host)
        host.safeAreaRegions = []
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.backgroundColor = .white
        stage.view.addSubview(host.view)
        host.didMove(toParent: stage)
        window.isHidden = false
        var previous: [String: CGRect] = [:]
        for _ in 0..<12 {
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
            if (classic || readout.frames["quick-properties"] != nil) && !readout.frames.isEmpty && previous == readout.frames { break }
            previous = readout.frames
        }
        if size.height == 820 && ((!fullscreen && dock == .leading) || (fullscreen && dock == .trailing)) {
            let crop = CGRect(x: dock == .leading ? 0 : size.width - 184, y: 0, width: 184, height: size.height)
            let image = UIGraphicsImageRenderer(size: crop.size).image { context in
                context.cgContext.translateBy(x: -crop.minX, y: -crop.minY)
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            let side = fullscreen ? "Fullscreen-Right" : "Standard-Left"
            attachment.name = (withWidthScale ? "QuickWidth-" : "QuickProperties-") + side
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        return readout.frames
    }

    func testHTMLAuthoringButtonKeepsDockedToolbarInsideShortWindows() async throws {
        for dock in [IBFloatingToolboxDock.leading, .trailing, .top, .bottom] {
            let vertical = dock == .leading || dock == .trailing
            let size = vertical ? CGSize(width: 560, height: 674) : CGSize(width: 680, height: 540)
            let frames = try await measuredFrames(fullscreen: false, dock: dock, tool: .pen, in: size, withAuthoring: true)
            let main = try XCTUnwrap(frames["quick-main"])
            let grip = try XCTUnwrap(frames["quick-handle"])
            let window = try XCTUnwrap(frames["quick-tool-window"])
            let edit = try XCTUnwrap(frames["quick-authoring"])
            XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(edit))
            XCTAssertTrue(main.insetBy(dx: -1, dy: -1).contains(grip))
            XCTAssertEqual(vertical ? grip.maxY : grip.maxX, vertical ? window.minY : window.minX, accuracy: 1)
            XCTAssertGreaterThanOrEqual(main.minX, -1)
            XCTAssertGreaterThanOrEqual(main.minY, -1)
            XCTAssertLessThanOrEqual(main.maxX, size.width+1)
            XCTAssertLessThanOrEqual(main.maxY, size.height+1)
            XCTAssertLessThanOrEqual(vertical ? main.height : main.width, (vertical ? size.height : size.width)-12)
        }
    }

    func testClassicHTMLToolbarControlsRemainSeparate() async throws {
        for width: CGFloat in [360, 520, 680, 834, 936, 1194] {
            let frames = try await measuredFrames(fullscreen: false, dock: .top, tool: .pen,
                in: CGSize(width: width, height: 540), withAuthoring: true, classic: true)
            let ai = try XCTUnwrap(frames["ai"])
            let insert = try XCTUnwrap(frames["insert"])
            let edit = try XCTUnwrap(frames["quick-authoring"])
            XCTAssertGreaterThanOrEqual(edit.minX, ai.maxX - 1)
            XCTAssertLessThanOrEqual(edit.maxX, insert.minX + 1)
            XCTAssertGreaterThanOrEqual(edit.width, 32)
            XCTAssertGreaterThanOrEqual(insert.minX - ai.maxX, 33, "width \(width)")
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(frames["library"]).minX, -1, "width \(width)")
            XCTAssertLessThanOrEqual(try XCTUnwrap(frames["settings"]).maxX, width + 1, "width \(width)")
        }
    }

    // The second row (or column) swaps its controls in place. The toolbar and
    // its hit area must not grow when the twelve-step width selector opens.
    private func checkWritingBar(fullscreen: Bool, dock: IBFloatingToolboxDock, tool: IBEditorTool,
                                 size: CGSize) async throws {
        let vertical = dock == .leading || dock == .trailing
        let normal = try await measuredFrames(fullscreen: fullscreen, dock: dock, tool: tool, in: size)
        let detailed = try await measuredFrames(fullscreen: fullscreen, dock: dock, tool: tool, in: size, withWidthScale: true)
        let context = "fullscreen=\(fullscreen), dock=\(dock), tool=\(tool), size=\(size)"
        let main = try XCTUnwrap(normal["quick-main"], context)
        let properties = try XCTUnwrap(normal["quick-properties"], context)
        for key in ["quick-main", "quick-properties"] {
            let frame = try XCTUnwrap(normal[key], context)
            let after = try XCTUnwrap(detailed[key], context)
            XCTAssertEqual(frame.minX, after.minX, accuracy: 1, context)
            XCTAssertEqual(frame.minY, after.minY, accuracy: 1, context)
            XCTAssertEqual(frame.width, after.width, accuracy: 1, context)
            XCTAssertEqual(frame.height, after.height, accuracy: 1, context)
            XCTAssertEqual(vertical ? frame.width : frame.height, 46, accuracy: 1, context)
            XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(frame), "\(context) \(key): \(frame)")
        }
        if vertical {
            let left = dock == .leading
            XCTAssertEqual(left ? main.minX : size.width - main.maxX, IBToolboxDocking.sideInset, accuracy: 1, context)
            XCTAssertEqual(left ? properties.minX : properties.maxX, left ? main.maxX : main.minX, accuracy: 1, context)
            XCTAssertEqual(main.minY, properties.minY, accuracy: 1, context)
            XCTAssertEqual(main.height, properties.height, accuracy: 1, context)
            let content = try XCTUnwrap(normal["quick-content"], context)
            if size.height < 300 {
                XCTAssertGreaterThan(content.height, properties.height, context)
            } else {
                XCTAssertLessThanOrEqual(content.height, properties.height + 1, context)
            }
        } else {
            let above = dock == .bottom
            XCTAssertEqual(above ? properties.maxY : properties.minY, above ? main.minY : main.maxY, accuracy: 1, context)
            XCTAssertEqual(main.minX, properties.minX, accuracy: 1, context)
            XCTAssertEqual(main.width, properties.width, accuracy: 1, context)
        }
        for key in ["quick-colors", "quick-presets", "style-popover-anchor"] {
            let frame = try XCTUnwrap(normal[key], "\(key), \(context)")
            XCTAssertNil(detailed[key], "\(key), \(context)")
            if key != "style-popover-anchor" {
                XCTAssertGreaterThan(vertical ? frame.height : frame.width, vertical ? frame.width : frame.height, context)
                XCTAssertEqual(vertical ? frame.midX : frame.midY, vertical ? properties.midX : properties.midY, accuracy: 1, context)
            }
        }
        for key in ["quick-fine", "quick-steps", "quick-width-back"] {
            XCTAssertNil(normal[key], "\(key), \(context)")
            let frame = try XCTUnwrap(detailed[key], "\(key), \(context)")
            XCTAssertFalse(frame.isEmpty, context)
            XCTAssertTrue(properties.insetBy(dx: -1, dy: -1).contains(frame), "\(key), \(context)")
        }
        let steps = try XCTUnwrap(detailed["quick-steps"], context)
        let back = try XCTUnwrap(detailed["quick-width-back"], context)
        XCTAssertGreaterThan(vertical ? steps.height : steps.width, vertical ? steps.width : steps.height, context)
        XCTAssertFalse(steps.intersects(back), context)
    }

    func testSidePropertiesAndWidthScaleExpandInwardWithoutShiftingMainBar() async throws {
        for fullscreen in [false, true] {
            for dock in [IBFloatingToolboxDock.leading, .trailing] {
                for height: CGFloat in [820, 260] {
                    let size = CGSize(width: 500, height: height)
                    let tool: IBEditorTool = height < 300 ? .highlighter : .pen
                    try await checkWritingBar(fullscreen: fullscreen, dock: dock, tool: tool, size: size)
                }
            }
        }
    }

    func testAllOtherSideToolsKeepOneNarrowUprightColumn() async throws {
        for (index, tool) in IBEditorTool.allCases.filter({ $0 != .pen && $0 != .highlighter }).enumerated() {
            let dock: IBFloatingToolboxDock = index.isMultiple(of: 2) ? .leading : .trailing
            let frames = try await measuredFrames(fullscreen: index.isMultiple(of: 2), dock: dock,
                                                  tool: tool, in: CGSize(width: 420, height: 530), withWidthScale: true)
            let properties = try XCTUnwrap(frames["quick-properties"], tool.rawValue)
            XCTAssertEqual(properties.width, 46, accuracy: 1, tool.rawValue)
            XCTAssertGreaterThan(properties.height, properties.width, tool.rawValue)
            XCTAssertLessThanOrEqual(properties.height, 498, tool.rawValue)
            for key in ["quick-fine", "quick-steps", "quick-width-back"] {
                XCTAssertEqual(frames[key] != nil, tool.isWritingTool, "\(key), \(tool.rawValue)")
            }
        }
    }

    func testTopAndBottomStillShowHorizontalProperties() async throws {
        for fullscreen in [false, true] {
            for dock in [IBFloatingToolboxDock.top, .bottom, .floatingHorizontal] {
                let floating = dock == .floatingHorizontal
                try await checkWritingBar(fullscreen: fullscreen, dock: dock, tool: floating ? .pencil : .pen,
                                          size: floating ? CGSize(width: 680, height: 540) : CGSize(width: 1120, height: 760))
            }
        }
    }

    func testEachWidthStepFollowsItsVisualAxisEvenInShortWindows() {
        for vertical in [false, true] {
            for height: CGFloat in [180, 800] {
                let stride = IBQuickWidthScale.stride(vertical: vertical, maxHeight: height)
                for index in 0..<12 {
                    let distance = (CGFloat(index) + 0.5) * stride
                    let point = vertical ? CGPoint(x: 14, y: distance) : CGPoint(x: distance, y: 14)
                    XCTAssertEqual(IBQuickWidthScale.index(at: point, vertical: vertical, stride: stride), index)
                }
            }
        }
    }

    func testBothToolbarsReopenWithThePenAtTheSavedSide() async throws {
        let normal = IBNotabilityFloatingBarState.load()
        let fullscreen = IBFloatingToolboxState.load()
        defer { normal.save(); fullscreen.save() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for isFull in [false, true] {
            for dock in [IBFloatingToolboxDock.leading, .trailing] {
                IBNotabilityFloatingBarState(xRatio: 0.5, yRatio: 0.45, dock: dock, isCollapsed: false).save()
                IBFloatingToolboxState(xRatio: 0.5, yRatio: 0.45, dock: dock, isCollapsed: false).save()
                let readout = Readout()
                let subject = bar(fullscreen: isFull)
                    .overlayPreferenceValue(IBToolbarButtonAnchorsKey.self) { anchors in
                        GeometryReader { proxy in
                            if let pen = anchors["pen"] {
                                Color.clear.onChange(of: proxy[pen], initial: true) { _, frame in
                                    readout.pen = frame
                                    readout.width = proxy.size.width
                                }
                            }
                        }
                    }
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
                let window = UIWindow(windowScene: scene)
                defer { window.isHidden = true }
                let host = UIHostingController(rootView: subject)
                window.rootViewController = host
                window.makeKeyAndVisible()
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(380))
                let distance = dock == .leading ? readout.pen.midX : readout.width - readout.pen.midX
                XCTAssertFalse(readout.pen.isNull)
                XCTAssertEqual(distance, IBToolboxDocking.sideInset + 23, accuracy: 2,
                               "fullscreen=\(isFull), dock=\(dock) pen=\(readout.pen) stage=\(readout.width)")
            }
        }
    }
}
