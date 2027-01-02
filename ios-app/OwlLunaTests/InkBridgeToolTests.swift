import XCTest
import PencilKit
import InkBridgeKit
@testable import OwlLuna

@MainActor
final class InkBridgeToolTests: XCTestCase {
    func testBarrelHoldAndReleaseDoNotAlsoPerformTheShortSqueeze() {
        let gesture = PencilBarrelGesture()
        var actions = [PencilBarrelGesture.Event]()
        var prefs = PencilGesturePreferences(squeezeAction: .undo)
        func send(_ phase: UIPencilInteraction.Phase) {
            gesture.handle(phase, preferences: prefs, location: nil) { event, _ in actions.append(event) }
        }
        send(.began)
        XCTAssertTrue(gesture.isErasing)
        send(.ended)
        XCTAssertEqual(actions, [.beginErasing, .endErasing, .shortSqueeze])
        actions.removeAll()
        send(.began)
        gesture.noteContact()
        send(.changed)
        XCTAssertTrue(gesture.isErasing)
        send(.ended)
        XCTAssertFalse(gesture.isErasing)
        XCTAssertEqual(actions, [.beginErasing, .endErasing])

        actions.removeAll()
        send(.began)
        send(.cancelled)
        send(.ended)
        XCTAssertEqual(actions, [.beginErasing, .endErasing])
        prefs.holdToEraseEnabled = false
        send(.began)
        XCTAssertFalse(gesture.isErasing)
        send(.ended)
        XCTAssertEqual(actions.last, .shortSqueeze)
        prefs.squeezeAction = .switchToEraser
        send(.began)
        XCTAssertTrue(gesture.isErasing)
        gesture.cancel()
        send(.ended)
        XCTAssertEqual(actions.suffix(2), [.beginErasing, .endErasing])
        XCTAssertFalse(gesture.isErasing)
    }

    private func sandbox() throws -> (UserDefaults, CoursewareStore) {
        let suite = "InkBridgeToolTests-\(UUID())"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: url)
        }
        return (try XCTUnwrap(UserDefaults(suiteName: suite)), CoursewareStore(rootURL: url))
    }

    private func editor(_ defaults: UserDefaults, _ store: CoursewareStore) -> HTMLCoursewareWorkspaceController {
        HTMLCoursewareWorkspaceController(
            item: HTMLCoursewareItem(title: "测试", kind: .htmlBundle), store: store,
            prefs: InkBridgePreferencesStore(defaults: defaults), toolbox: Toolbox(defaults: defaults)
        )
    }

    func testEraserRestoresBothModesAndUsesThePaperToolbox() throws {
        let (defaults, store) = try sandbox()
        XCTAssertEqual(editor(defaults, store).eraserStyle.mode, .wholeStroke)
        for mode in [IBEraserMode.partial, .wholeStroke] {
            let first = editor(defaults, store)
            first.selectTool(.eraser)
            let style = IBEraserStyleState(mode: mode, size: mode == .partial ? 9 : 37, highlighterOnly: true)
            first.eraserStyle = style
            first.selectTool(.pen)
            first.toggleEraser()
            XCTAssertEqual(first.eraserStyle, style)
            first.toggleEraser()
            first.beginTemporaryEraser()
            XCTAssertEqual(first.eraserStyle, style)
            first.endTemporaryEraser()
            XCTAssertEqual(first.activeTool, .pen)
            XCTAssertEqual(Toolbox(defaults: defaults).eraser, style.eraser)
            let second = editor(defaults, store)
            second.selectTool(.eraser)
            XCTAssertEqual(second.eraserStyle, style)
        }
        let paper = Toolbox(defaults: defaults)
        paper.setEraser(Eraser(kind: .part, width: 23, highlighterOnly: false))
        XCTAssertEqual(editor(defaults, store).eraserStyle, IBEraserStyleState(mode: .partial, size: 23))
    }

    func testBrushMemoryIsIndependentOfTheActiveFavoriteAndOtherTools() throws {
        let (defaults, store) = try sandbox()
        let first = editor(defaults, store)
        let favorites = store.favoriteToolBar
        var styles = [ToolBrushKind: IBWritingStyleState]()
        for (i, kind) in ToolBrushKind.allCases.enumerated() {
            first.setBrushKind(kind)
            let style = IBWritingStyleState(
                brushKind: kind, color: InkColor(red: 0.12, green: 0.24, blue: 0.43, alpha: 0.24 + Double(i) * 0.07),
                lineWidth: kind == .highlighter ? 3 : 15 + Double(i),
                isPressureSensitive: i.isMultiple(of: 2), dashStyle: i.isMultiple(of: 2) ? .dotted : .dashed
            )
            first.updateWritingStyle(style)
            styles[kind] = style
        }
        first.selectTool(.highlighter)
        first.selectTool(.eraser)
        XCTAssertEqual(store.favoriteToolBar, favorites)
        let second = editor(defaults, store)
        XCTAssertEqual(second.writingStyle, styles[.highlighter])
        second.selectTool(.pen)
        XCTAssertEqual(second.writingStyle, styles[.reed])
        second.setBrushKind(.pencil)
        second.beginTemporaryEraser()
        second.endTemporaryEraser()
        XCTAssertEqual(second.writingStyle, styles[.pencil])
        second.selectTool(.highlighter)
        second.switchToPreviousTool()
        XCTAssertEqual(second.writingStyle, styles[.pencil])
        for kind in ToolBrushKind.allCases {
            var popover = second.writingStyle
            popover.brushKind = kind
            second.updateWritingStyle(popover)
            XCTAssertEqual(second.writingStyle, styles[kind])
        }
        let favorite = try XCTUnwrap(favorites.slots.first)
        second.applyFavoriteSlot(favorite)
        second.setBrushWidth(7.5)
        XCTAssertEqual(editor(defaults, store).writingStyle.lineWidth, 7.5)
        XCTAssertEqual(store.favoriteToolBar.slots.first, favorite)
    }

    func testTapeAndLaserRestoreAllProperties() throws {
        let (defaults, store) = try sandbox()
        let first = editor(defaults, store)
        first.tapeStyle = .blueprintGrid
        first.tapeWidth = 71
        first.laserSettings = LaserSettings(mode: .dot, color: .emerald, dotDiameter: 25,
                                            trailFadeDurationSeconds: 2.4, showOuterHalo: false)
        let second = editor(defaults, store)
        XCTAssertEqual(second.tapeStyle, .blueprintGrid)
        XCTAssertEqual(second.tapeWidth, 71)
        XCTAssertEqual(second.laserSettings, first.laserSettings)
    }

    private func line(x: CGFloat, marker: Bool = false) -> PKStroke {
        let points = stride(from: 20, through: 180, by: 4).map { y in
            PKStrokePoint(location: CGPoint(x: x, y: CGFloat(y)), timeOffset: Double(y) / 1000,
                          size: CGSize(width: marker ? 22 : 6, height: 6), opacity: marker ? 0.5 : 1,
                          force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(marker ? .marker : .monoline, color: .black),
                        path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }

    private func event(_ phase: PencilStrokePhase, x: CGFloat, y: CGFloat = 100) -> PencilCaptureEvent {
        let p = PencilSamplePoint(location: CGPoint(x: x, y: y), timestamp: CACurrentMediaTime(),
                                  normalizedForce: 0.5, rawForce: 1, maximumPossibleForce: 2,
                                  altitudeAngle: .pi / 2, azimuthAngle: 0, azimuthUnitVector: .zero,
                                  rollAngle: 0, isPredicted: false)
        return PencilCaptureEvent(phase: phase, coalescedSamples: [p], predictedSamples: [], primarySample: p)
    }

    private func pixelAlpha(_ layer: CALayer, x: CGFloat, y: CGFloat) throws -> Int {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: -x, y: -y)
        layer.render(in: ctx)
        return Int(try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)[3])
    }

    private func inkEvent(_ phase: PencilStrokePhase, x: CGFloat, force: CGFloat, tick: Int) -> PencilCaptureEvent {
        var sample = event(phase, x: x).primarySample
        sample.timestamp = Double(tick) / 120
        sample.normalizedForce = force
        sample.rawForce = force * sample.maximumPossibleForce
        return PencilCaptureEvent(phase: phase, coalescedSamples: [sample], predictedSamples: [], primarySample: sample)
    }

    func testInkEntryUsesStrokeWidthDuringContactAndAfterReopen() throws {
        for kind in [ToolBrushKind.ballpoint, .fountainPen] {
            let overlay = NotabilityOverlayView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
            overlay.inkStabilization = 0
            overlay.brush = CanvasBrushConfiguration(brushKind: kind, lineWidth: 20)
            overlay.layoutIfNeeded()
            overlay.handlePencilEvent(inkEvent(.began, x: 40, force: 0.012, tick: 0))
            // 轻落笔半径约 6pt，旧的句号保底宽度会覆盖到 8.4pt。
            for tick in 1...2 {
                overlay.subviews.forEach { $0.layer.displayIfNeeded() }
                XCTAssertGreaterThan(try pixelAlpha(overlay.layer, x: 40, y: 100), 150)
                XCTAssertLessThan(try pixelAlpha(overlay.layer, x: 40, y: 107), 12)
                overlay.handlePencilEvent(inkEvent(.moved, x: 40 + 0.1 * CGFloat(tick), force: 0.8, tick: tick))
            }
            for tick in 3...12 {
                overlay.handlePencilEvent(inkEvent(.moved, x: 40 + 4 * CGFloat(tick), force: 0.12, tick: tick))
            }
            func presentedInk() throws -> [Int] {
                try profile(width: 200, height: 200, row: 100) { ctx in
                    overlay.drawActiveWritingForPresentation(in: ctx)
                }
            }
            XCTAssertGreaterThan(try presentedInk()[50], 150)
            overlay.handlePencilEvent(inkEvent(.ended, x: 90, force: 0.12, tick: 13))
            XCTAssertEqual(try presentedInk()[50], 0)
            let reopened = try PKDrawing(data: overlay.contentDrawing.dataRepresentation())
            let path = try XCTUnwrap(reopened.strokes.first?.path)
            XCTAssertGreaterThan(path.count, 4)
            XCTAssertLessThanOrEqual(path[0].size.width, path[1].size.width)
            XCTAssertLessThan(path[0].size.width, 14)
            let pixels = try profile(width: 200, height: 200, row: 107) { ctx in
                UnifiedInkRenderer.drawStroke(reopened.strokes[0], transform: .identity, in: ctx)
            }
            XCTAssertLessThan(pixels[40], 12)
        }
    }

    func testTapKeepsPeakForceAndNibAspectWithoutLeakingIntoNextStroke() throws {
        for kind in [ToolBrushKind.ballpoint, .highlighter, .reed] {
            let overlay = NotabilityOverlayView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
            overlay.inkStabilization = 0
            overlay.brush = CanvasBrushConfiguration(brushKind: kind, lineWidth: 10)
            overlay.handlePencilEvent(inkEvent(.began, x: 40, force: 0.01, tick: 0))
            overlay.handlePencilEvent(inkEvent(.moved, x: 40.1, force: 0.8, tick: 1))
            overlay.handlePencilEvent(inkEvent(.ended, x: 40.1, force: 0.01, tick: 2))
            let dot = try XCTUnwrap(overlay.contentDrawing.strokes.first?.path.first)
            let aspect: CGFloat = kind == .highlighter ? 0.36 : (kind == .reed ? 0.38 : 1)
            XCTAssertEqual(dot.size.width, 11.2, accuracy: 0.01)
            XCTAssertEqual(dot.size.height, 11.2 * aspect, accuracy: 0.01)
            overlay.pressureCurve = .off
            overlay.handlePencilEvent(inkEvent(.began, x: 80, force: 0.8, tick: 3))
            overlay.handlePencilEvent(inkEvent(.ended, x: 120, force: 0.01, tick: 4))
            let line = try XCTUnwrap(overlay.contentDrawing.strokes.last)
            XCTAssertTrue(line.path.allSatisfy { abs($0.size.width - 10) < 0.01 })
        }
    }

    func testEachEraseIsVisibleBeforeLiftAcrossTilesAndCommitsOnlyOnce() throws {
        let frame = CGRect(x: 0, y: 0, width: 620, height: 220)
        let transform = InkAnchorTransform(contentToScreen: .identity, screenToContent: .identity,
                                           visibleContainerClipRect: frame, isGlobalBlackboard: false)
        for mode in CanvasEraserMode.allCases {
            let drawing = PKDrawing(strokes: [line(x: 52), line(x: 376)])
            let overlay = NotabilityOverlayView(frame: frame)
            let tiles = UnifiedInkCanvasView(frame: frame)
            overlay.syncLayerState(drawing: drawing, tapes: [], textBoxes: [], transform: transform)
            overlay.activeTool = .eraser
            overlay.eraserMode = mode
            overlay.eraserWidth = 26
            tiles.renderFullDrawing(drawing, transform: .identity)
            var commits = [PKDrawing]()
            overlay.onDrawingCommitted = { new, _ in commits.append(new) }
            overlay.onDirtyDrawingPreviewUpdated = { preview, dirty in
                tiles.renderDirtyRect(dirty, drawing: preview, transform: .identity)
            }
            overlay.onLiveDrawingPreviewUpdated = { tiles.renderFullDrawing($0, transform: .identity) }

            XCTAssertGreaterThan(try pixelAlpha(tiles.layer, x: 376, y: 100), 150)
            overlay.handlePencilEvent(event(.began, x: 52))
            overlay.handlePencilEvent(event(.moved, x: 380))
            overlay.handlePencilEvent(event(.moved, x: 580))
            XCTAssertEqual(try pixelAlpha(tiles.layer, x: 52, y: 100), 0)
            XCTAssertEqual(try pixelAlpha(tiles.layer, x: 376, y: 100), 0, "No further hit or lift")
            XCTAssertEqual(try pixelAlpha(tiles.layer, x: 376, y: 48) > 0, mode == .partial)
            XCTAssertTrue(commits.isEmpty)
            overlay.handlePencilEvent(event(.cancelled, x: 580))
            XCTAssertTrue(commits.isEmpty)
            XCTAssertNil(overlay.eraserPreview)
            XCTAssertGreaterThan(try pixelAlpha(tiles.layer, x: 376, y: 100), 150)

            overlay.handlePencilEvent(event(.began, x: 52))
            overlay.handlePencilEvent(event(.moved, x: 380))
            XCTAssertEqual(try pixelAlpha(tiles.layer, x: 376, y: 100), 0, "Stationary tip")
            overlay.activeTool = .pen
            overlay.handlePencilEvent(event(.ended, x: 380))
            XCTAssertEqual(commits.count, 1)
            XCTAssertNil(overlay.eraserPreview)
            let final = try XCTUnwrap(commits.first)
            XCTAssertEqual(final.strokes.count, mode == .partial ? 4 : 0)
            tiles.renderFullDrawing(final, transform: .identity)
            XCTAssertEqual(try pixelAlpha(tiles.layer, x: 376, y: 100), 0)
        }
    }

    private func profile(width: Int, height: Int, row: Int, draw: (CGContext) -> Void) throws -> [Int] {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx)
        let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        return (0..<width).map { Int(bytes[(row * width + $0) * 4 + 3]) }
    }

    func testMarkerHasContinuousEdgesOnBothSidesOfTileBoundaryAfterReopen() throws {
        let saved = PKDrawing(strokes: [line(x: 256, marker: true)])
        let reopened = try PKDrawing(data: saved.dataRepresentation())
        let pixels = try profile(width: 512, height: 210, row: 72) { ctx in
            UnifiedInkRenderer.drawStroke(reopened.strokes[0], transform: .identity, in: ctx)
        }
        XCTAssertEqual(pixels[256], 128, accuracy: 2)
        XCTAssertEqual(pixels[230], 0)
        XCTAssertGreaterThan(Set(pixels[256...280]).count, 8)
        for x in 256..<280 { XCTAssertGreaterThanOrEqual(pixels[x], pixels[x + 1]) }
        let tiles = UnifiedInkCanvasView(frame: CGRect(x: 0, y: 0, width: 512, height: 210))
        tiles.renderFullDrawing(reopened, transform: .identity)
        for x in 254...257 {
            XCTAssertEqual(try pixelAlpha(tiles.layer, x: CGFloat(x), y: 72), pixels[x], accuracy: 3)
        }
        let missed = try profile(width: 512, height: 210, row: 35) { ctx in
            UnifiedInkRenderer.drawStroke(reopened.strokes[0], transform: .init(translationX: 0, y: 60), in: ctx)
        }
        XCTAssertEqual(missed[256], 0)
    }

    func testLaserKeepsWhiteCoreAndVividRedEdgesOnWhiteAtPadAndProjectorScale() throws {
        let points = [LaserBeamRenderer.BeamSample(point: CGPoint(x: 64, y: 8), time: 0, isStart: true),
                      LaserBeamRenderer.BeamSample(point: CGPoint(x: 64, y: 120), time: 0, isStart: false)]
        for swatch in [InkColor.laserRed, try XCTUnwrap(IBPalette.laserColors.first).inkColor] {
            for weight: CGFloat in [1, 1080.0 / 480] {
                for halo in [false, true] {
                    for mode in LaserPointerMode.allCases {
                        let ctx = try XCTUnwrap(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
                            bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                        ctx.setFillColor(UIColor.white.cgColor)
                        ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
                        LaserBeamRenderer.draw(samples: points, head: mode == .dot ? CGPoint(x: 64, y: 64) : nil,
                            mode: mode, color: swatch.uiColor, dotDiameter: 14, showGlowHalo: halo,
                            trailFadeDuration: 1.5, weight: weight, now: 0, uniformStrength: 1, in: ctx)
                        let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
                        let center = 64 * 512 + 64 * 4
                        XCTAssertGreaterThan(min(bytes[center], bytes[center + 1], bytes[center + 2]), 230,
                                             "光点与拖尾都应保留白芯")
                        let edge = Int((mode == .dot ? 4.5 : 2.5) * weight)
                        for i in [center - (edge + 1) * 4, center + edge * 4] {
                            XCTAssertGreaterThan(bytes[i], 240)
                            XCTAssertLessThan(max(bytes[i + 1], bytes[i + 2]), 65, "白芯两侧应保持鲜红")
                        }
                    }
                }
            }
        }
    }

    func testLaserLeavesOtherPresetColorsUnchanged() throws {
        for swatch in IBPalette.laserColors.dropFirst() {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8,
                bytesPerRow: 192, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let color = swatch.inkColor
            LaserBeamRenderer.draw(samples: [], head: CGPoint(x: 24, y: 24), mode: .dot, color: color.uiColor,
                                   dotDiameter: 14, showGlowHalo: false, trailFadeDuration: 1.5, in: ctx)
            let pixels = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            let edge = 24 * 192 + 28 * 4
            for (channel, value) in [color.red, color.green, color.blue].enumerated() {
                XCTAssertEqual(Double(pixels[edge + channel]), value * 255, accuracy: 2)
            }
        }
    }

    func testLaserSpotAndTrailHaveSmoothFalloffAndRespectHaloSwitch() throws {
        for isSpot in [false, true] {
            func render(halo: Bool) throws -> [Int] {
                try profile(width: 180, height: 150, row: 80) { ctx in
                    let points = [LaserBeamRenderer.BeamSample(point: CGPoint(x: 65, y: 10), time: 0, isStart: true),
                                  LaserBeamRenderer.BeamSample(point: CGPoint(x: 65, y: 132), time: 0, isStart: false)]
                    LaserBeamRenderer.draw(samples: points, head: isSpot ? CGPoint(x: 65, y: 80) : nil,
                                           mode: isSpot ? .dot : .trail, color: .red, dotDiameter: 24,
                                           showGlowHalo: halo, trailFadeDuration: 1.5,
                                           now: 0, uniformStrength: 1, in: ctx)
                }
            }
            let on = try render(halo: true), off = try render(halo: false)
            XCTAssertGreaterThan(on[65], 220)
            XCTAssertGreaterThan(Set(on[68...99]).count, 12)
            for x in 68..<99 { XCTAssertGreaterThanOrEqual(on[x], on[x + 1]) }
            let edge = isSpot ? 80 : 74
            XCTAssertGreaterThan(on[edge], 0)
            XCTAssertEqual(off[edge], 0)
            XCTAssertEqual(on[99], 0)
        }
    }

    func testPaperHighlightFeathersWithoutChangingTheStrokeAndErasesInPlace() throws {
        let bounds = CGRect(x: 0, y: 0, width: 520, height: 240)
        let marker = line(x: 154, marker: true)
        let wash = HighlightWashView(frame: bounds)
        wash.softHighlights = true
        wash.keepsEvenColor = false
        wash.place(frame: bounds, offset: .zero, scale: 1)
        wash.show([marker])
        let mark = try XCTUnwrap(wash.marks.first)
        let center = CGPoint(x: mark.outline.boundingBoxOfPath.midX, y: mark.outline.boundingBoxOfPath.midY)
        let levels = try (0...30).map { i in
            try pixelAlpha(wash.layer, x: center.x + CGFloat(i), y: center.y)
        }
        XCTAssertGreaterThan(levels[0], 120)
        XCTAssertGreaterThan(Set(levels).count, 5)
        XCTAssertEqual(levels.last, 0)
        wash.rub(from: center, to: center, width: 28)
        XCTAssertEqual(try pixelAlpha(wash.layer, x: center.x, y: center.y), 0)
        wash.show([marker])
        XCTAssertEqual(try pixelAlpha(wash.layer, x: center.x, y: center.y), levels[0])
        wash.keepsEvenColor = true
        wash.rub(from: center, to: center, width: nil)
        XCTAssertEqual(try pixelAlpha(wash.layer, x: center.x, y: center.y), 0)
    }

    func testNativeOverlayKeepsTheOriginalInkWhenSwitchingTools() throws {
        let frame = CGRect(x: 0, y: 0, width: 440, height: 230)
        let canvas = PageCanvasView(frame: frame)
        canvas.layGround()
        canvas.softHighlights = true
        let marker = line(x: 154, marker: true)
        let original = PKDrawing(strokes: [line(x: 55), marker])
        canvas.ink = original
        let wash = try XCTUnwrap(canvas.wash)
        XCTAssertEqual(wash.marks.count, 1)
        XCTAssertFalse(wash.keepsEvenColor)
        for eraser in [PKEraserTool(.vector), PKEraserTool(.fixedWidthBitmap, width: 25)] {
            canvas.take(eraser, ruler: false, highlighterOnly: false)
            let ground = try XCTUnwrap(canvas.ground)
            let center = CGPoint(x: 154 * ground.zoomScale, y: 100 * ground.zoomScale)
            let touch = ObjectIdentifier(canvas)
            canvas.follow(touch, isPencil: true, phase: .began, alone: true, way: [center], on: ground)
            XCTAssertFalse(wash.marks[0].outline.contains(CGPoint(x: 154, y: 100)))
            canvas.follow(touch, isPencil: true, phase: .cancelled, alone: true, way: [], on: ground)
            XCTAssertTrue(wash.marks[0].outline.contains(CGPoint(x: 154, y: 100)))
            canvas.take(PKInkingTool(.pen, color: .blue, width: 3), ruler: false, highlighterOnly: false)
            XCTAssertEqual(canvas.ink.strokes.count, 2)
            let restored = try XCTUnwrap(canvas.ink.strokes.last)
            XCTAssertEqual(restored.ink.inkType, .marker)
            XCTAssertEqual(restored.ink.color.cgColor.alpha, marker.ink.color.cgColor.alpha)
            XCTAssertEqual(restored.path.count, marker.path.count)
        }
    }
}

extension InkBridgeToolTests {
    func testIndependentScrollRegionRenderingErasingAndDiskRoundTrip() async throws {
        let (_, store) = try sandbox()
        let outcome = try await store.importData(Data("<html><body>Test</body></html>".utf8), filename: "deck.html")
        guard case .htmlCourseware(let item) = outcome else { return XCTFail("Missing test deck") }
        let frame = CGRect(x: 0, y: 0, width: 600, height: 260)
        let panel = CGRect(x: 300, y: 10, width: 260, height: 204)
        let pane = HTMLBridgeScrollRegion(containerId: "solution", containerRect: panel)
        let left = line(x: 50), right = line(x: 410)
        let ink = PKDrawing(strokes: [left, right])
        let box = TextAnnotation(rect: CGRect(x: 315, y: 100, width: 100, height: 40), text: "x")
        var layer = HTMLSceneLayerState(sceneKey: "slide:11", drawingData: ink.dataRepresentation(), textBoxes: [box])
        var layout = CoursewareScrollLayout(regions: [pane])
        layout.registerNew(ink.strokes)
        layout.registerItem(box.id, rect: box.rect)
        layer.scrollAnchors = layout.saved(drawing: ink, layer: layer)
        XCTAssertEqual(layer.scrollAnchors.count, 2)
        let result = store.saveSceneLayer(layer, for: item.id, immediately: true)
        XCTAssertNil(result?.errorMessage)
        let stored = store.loadSceneLayer(itemID: item.id, sceneKey: layer.sceneKey)
        let loaded = try PKDrawing(data: stored.drawingData)
        XCTAssertEqual(stored.scrollAnchors, layer.scrollAnchors)
        layout = CoursewareScrollLayout(regions: [pane], drawing: loaded, stored: stored.scrollAnchors)
        layout.regions[0].scrollY = 80
        let projected = layout.projected(loaded)
        XCTAssertEqual(projected.strokes[0].renderBounds.midY, loaded.strokes[0].renderBounds.midY)
        XCTAssertEqual(projected.strokes[1].renderBounds.midY, loaded.strokes[1].renderBounds.midY - 80, accuracy: 0.05)
        XCTAssertEqual(layout.displayed(box.rect, id: box.id).minY, 20)
        XCTAssertEqual(layout.stored(layout.displayed(box.rect, id: box.id), id: box.id), box.rect)
        XCTAssertEqual(layout.stored(projected).strokes[1].renderBounds.midY, loaded.strokes[1].renderBounds.midY, accuracy: 0.05)

        let tiles = UnifiedInkCanvasView(frame: frame)
        tiles.scrollLayout = layout
        tiles.renderFullDrawing(projected, transform: .identity)
        XCTAssertGreaterThan(try pixelAlpha(tiles.layer, x: 50, y: 165), 120)
        XCTAssertGreaterThan(try pixelAlpha(tiles.layer, x: 410, y: 55), 120)
        XCTAssertEqual(try pixelAlpha(tiles.layer, x: 410, y: 5), 0)
        XCTAssertEqual(try pixelAlpha(tiles.layer, x: 410, y: 165), 0)
        for mode in CanvasEraserMode.allCases {
            let hidden = CanvasStrokeEngine.erase(in: projected, along: [CGPoint(x: 410, y: -25)], mode: mode,
                                                   radius: 8, highlighterOnly: false, scrollLayout: layout)
            XCTAssertFalse(hidden.didChange)
            let visible = CanvasStrokeEngine.erase(in: projected, along: [CGPoint(x: 410, y: 55)], mode: mode,
                                                    radius: 8, highlighterOnly: false, scrollLayout: layout)
            XCTAssertTrue(visible.didChange)
            let edited = layout.stored(visible.drawing)
            let anchors = layout.saved(drawing: edited, layer: stored)
            XCTAssertEqual(anchors.count, edited.strokes.count, "Only the left stroke is unbound, the box is bound")
        }
        // 显式隐藏容器时应裁切隐藏其锚定笔迹；恢复可见后完整重现
        let hiddenPane = HTMLBridgeScrollRegion(
            containerId: pane.containerId,
            containerRect: pane.containerRect,
            scrollX: pane.scrollX,
            scrollY: pane.scrollY,
            isHidden: true
        )
        _ = layout.update(regions: [hiddenPane])
        tiles.scrollLayout = layout
        tiles.renderFullDrawing(layout.projected(loaded), transform: .identity)
        XCTAssertGreaterThan(try pixelAlpha(tiles.layer, x: 50, y: 55), 120)
        XCTAssertEqual(try pixelAlpha(tiles.layer, x: 410, y: 55), 0)
        XCTAssertNil(ShapeGeometry.hit(at: CGPoint(x: 410, y: 55), in: loaded, tolerance: 12, scrollLayout: layout))
        _ = layout.update(regions: [pane])
        tiles.scrollLayout = layout
        tiles.renderFullDrawing(layout.projected(loaded), transform: .identity)
        XCTAssertGreaterThan(try pixelAlpha(tiles.layer, x: 410, y: 165), 120)
    }

    private func stroke(points rawPoints: [CGPoint], seedTime: TimeInterval) -> PKStroke {
        let controlPoints = rawPoints.enumerated().map { idx, pt in
            PKStrokePoint(location: pt, timeOffset: Double(idx) * 0.01,
                          size: CGSize(width: 6, height: 6), opacity: 1,
                          force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.monoline, color: .systemRed),
                        path: PKStrokePath(controlPoints: controlPoints, creationDate: Date(timeIntervalSince1970: seedTime)))
    }

    func testScrollLayoutMajorityVoteNestedPriorityAndSidebarCollapseTranslation() throws {
        // 复现 iPad 录屏布局：左侧目录宽 260 + 左栏可滚动 [260..760] + 左栏内嵌套滚动卡 [280..740, y:260..480] + 右栏固定图像 [760..1260]
        let leftPane = HTMLBridgeScrollRegion(containerId: "id:left-pane", containerRect: CGRect(x: 260, y: 52, width: 500, height: 740))
        let nestedProof = HTMLBridgeScrollRegion(containerId: "id:nested-proof", containerRect: CGRect(x: 280, y: 260, width: 460, height: 220))
        let rightFixed = HTMLBridgeScrollRegion(containerId: "id:right-diagram", containerRect: CGRect(x: 760, y: 52, width: 500, height: 740))

        // 故意以「外层在前、内层在后」传入，验证 CoursewareScrollLayout 防御性最内层优先！
        var layout = CoursewareScrollLayout(regions: [leftPane, nestedProof, rightFixed])

        // 1. 起笔微落在左栏右边缘（x=757），主体 8 点落在右栏图像（x=768..838）-> 多数投票必须归属右栏！
        let edgeStartRightStroke = stroke(points: [
            CGPoint(x: 757, y: 180),
            CGPoint(x: 768, y: 180), CGPoint(x: 778, y: 181), CGPoint(x: 788, y: 182),
            CGPoint(x: 798, y: 183), CGPoint(x: 808, y: 184), CGPoint(x: 818, y: 185),
            CGPoint(x: 828, y: 186), CGPoint(x: 838, y: 187)
        ], seedTime: 1001)
        // 2. 落在左栏外层（非嵌套区）的笔迹
        let leftOnlyStroke = stroke(points: [
            CGPoint(x: 320, y: 140), CGPoint(x: 360, y: 140), CGPoint(x: 400, y: 140)
        ], seedTime: 1002)
        // 3. 落在嵌套解析卡内的笔迹（起笔轻微越界到左栏，但多数在嵌套解析卡内）
        let nestedStroke = stroke(points: [
            CGPoint(x: 274, y: 310),
            CGPoint(x: 300, y: 310), CGPoint(x: 330, y: 310), CGPoint(x: 360, y: 310), CGPoint(x: 390, y: 310)
        ], seedTime: 1003)
        // 4. 两栏各 2 点且只越界 5pt，容差内平票回退起点所在栏（左栏）。
        let tieStroke = stroke(points: [
            CGPoint(x: 740, y: 200), CGPoint(x: 750, y: 200),
            CGPoint(x: 762, y: 200), CGPoint(x: 765, y: 200)
        ], seedTime: 1004)
        // 5. 起笔贴近左栏左边 4pt（在 6pt 边界容差内）的短笔迹 -> 稳稳归属左栏
        let toleranceLeftStroke = stroke(points: [CGPoint(x: 256, y: 160), CGPoint(x: 258, y: 162)], seedTime: 1005)
        // 6. 落在顶部栏远端（y=18，远超容差）的笔迹 -> 保持文档级未锚定（clip 为 nil）
        let topBarStroke = stroke(points: [CGPoint(x: 420, y: 18), CGPoint(x: 480, y: 18)], seedTime: 1006)

        // 7. 同样平票，但末端越界 20pt，必须保留整笔，不能按起点分栏裁切。
        let overflowTieStroke = stroke(points: [
            CGPoint(x: 740, y: 200), CGPoint(x: 750, y: 200),
            CGPoint(x: 770, y: 200), CGPoint(x: 780, y: 200)
        ], seedTime: 1007)
        let allStrokes = [edgeStartRightStroke, leftOnlyStroke, nestedStroke, tieStroke, toleranceLeftStroke, topBarStroke, overflowTieStroke]
        let drawing = PKDrawing(strokes: allStrokes)
        layout.registerNew(drawing.strokes)

        // 验证 registerItem 同样使用最内层优先（嵌套卡内文本框锚定到 id:nested-proof）
        let nestedTextId = UUID()
        let nestedTextRect = CGRect(x: 310, y: 300, width: 120, height: 48)
        layout.registerItem(nestedTextId, rect: nestedTextRect)

        let anchors = layout.saved(drawing: drawing, layer: HTMLSceneLayerState(
            sceneKey: "nav:ch3__tab:例题",
            textBoxes: [TextAnnotation(id: nestedTextId, rect: nestedTextRect, text: "关键步")]
        ))
        XCTAssertEqual(anchors["0"]?.containerId, "id:right-diagram")
        XCTAssertEqual(anchors["1"]?.containerId, "id:left-pane")
        XCTAssertEqual(anchors["2"]?.containerId, "id:nested-proof")
        XCTAssertEqual(anchors["3"]?.containerId, "id:left-pane")
        XCTAssertEqual(layout.clip(for: drawing.strokes[3])?.maxX, 760)
        XCTAssertEqual(anchors["4"]?.containerId, "id:left-pane")
        XCTAssertNil(anchors["5"], "远在分栏外的顶部栏笔迹应保持未锚定")
        XCTAssertNil(anchors["6"], "明显跨栏的笔迹不能跟随单个分栏滚动")
        XCTAssertNil(layout.clip(for: drawing.strokes[6]))
        XCTAssertEqual(anchors[nestedTextId.uuidString]?.containerId, "id:nested-proof")

        // 场景 A：左栏向下滚动 140pt，右栏固定不动 -> 左栏笔迹上移 140pt，右栏笔迹纹丝不动！
        layout.regions = [
            HTMLBridgeScrollRegion(containerId: "id:nested-proof", containerRect: CGRect(x: 280, y: 120, width: 460, height: 220), scrollY: 60),
            HTMLBridgeScrollRegion(containerId: "id:left-pane", containerRect: CGRect(x: 260, y: 52, width: 500, height: 740), scrollY: 140),
            rightFixed
        ]
        let afterScroll = layout.projected(drawing)
        XCTAssertEqual(afterScroll.strokes[6].transform, drawing.strokes[6].transform)
        let rightPtAfterScroll = try XCTUnwrap(afterScroll.strokes[0].path.last).location.applying(afterScroll.strokes[0].transform)
        XCTAssertEqual(rightPtAfterScroll.x, 838, accuracy: 0.01)
        XCTAssertEqual(rightPtAfterScroll.y, 187, accuracy: 0.01, "左栏滚动时右栏固定图像上的红笔字必须纹丝不动")
        let leftPtAfterScroll = try XCTUnwrap(afterScroll.strokes[1].path.first).location.applying(afterScroll.strokes[1].transform)
        XCTAssertEqual(leftPtAfterScroll.y, 0, accuracy: 0.01)
        let nestedPtAfterScroll = try XCTUnwrap(afterScroll.strokes[2].path.last).location.applying(afterScroll.strokes[2].transform)
        XCTAssertEqual(nestedPtAfterScroll.y, 310 - 140 - 60, accuracy: 0.01)
        XCTAssertEqual(layout.displayed(nestedTextRect, id: nestedTextId).minY, 300 - 140 - 60, accuracy: 0.01)

        // 场景 B：折叠左侧 260pt 目录栏 -> 左栏平移扩宽到 [0..630]，右栏平移扩宽到 [630..1260]
        layout.regions = [
            HTMLBridgeScrollRegion(containerId: "id:nested-proof", containerRect: CGRect(x: 20, y: 120, width: 590, height: 220), scrollY: 60),
            HTMLBridgeScrollRegion(containerId: "id:left-pane", containerRect: CGRect(x: 0, y: 52, width: 630, height: 740), scrollY: 140),
            HTMLBridgeScrollRegion(containerId: "id:right-diagram", containerRect: CGRect(x: 630, y: 52, width: 630, height: 740), scrollY: 0)
        ]
        let afterCollapse = layout.projected(drawing)
        let leftPtCollapsed = try XCTUnwrap(afterCollapse.strokes[1].path.first).location.applying(afterCollapse.strokes[1].transform)
        let rightPtCollapsed = try XCTUnwrap(afterCollapse.strokes[0].path.last).location.applying(afterCollapse.strokes[0].transform)
        // 左栏笔迹随左栏左移 260pt（320 -> 60），绝不错位掉进右栏 [630..1260]
        XCTAssertEqual(leftPtCollapsed.x, 320 - 260, accuracy: 0.01)
        XCTAssertLessThan(leftPtCollapsed.x, 630)
        // 右栏笔迹随右栏左移 130pt（838 -> 708），紧贴右栏新位置
        XCTAssertEqual(rightPtCollapsed.x, 838 - 130, accuracy: 0.01)
        XCTAssertGreaterThan(rightPtCollapsed.x, 630)
        // 严格按新 containerRect 裁剪：左栏笔迹的裁剪框右边界绝不超过 630，且左栏滚出顶部区域（y=0 < 52）像素必为 0
        XCTAssertEqual(layout.clip(for: drawing.strokes[1])?.maxX ?? -1, 630, accuracy: 0.01)
        XCTAssertEqual(layout.clip(for: drawing.strokes[0])?.minX ?? -1, 630, accuracy: 0.01)
        let canvas = UnifiedInkCanvasView(frame: CGRect(x: 0, y: 0, width: 1260, height: 800))
        canvas.scrollLayout = layout
        canvas.renderFullDrawing(afterCollapse, transform: .identity)
        XCTAssertEqual(try pixelAlpha(canvas.layer, x: 60, y: 10), 0, "左栏滚出顶部的笔迹必须严格裁剪不溢入顶栏")
        XCTAssertGreaterThan(try pixelAlpha(canvas.layer, x: 708, y: 187), 120, "右栏笔迹应精准跟随右栏平移并可见")
    }
}
