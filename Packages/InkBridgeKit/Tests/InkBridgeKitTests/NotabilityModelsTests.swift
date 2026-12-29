import CoreGraphics
import Foundation
@testable import InkBridgeKit
import XCTest

final class NotabilityModelsTests: XCTestCase {

    func testNoteDocumentTypeMetadataAndCodable() throws {
        XCTAssertTrue(NoteDocumentType.htmlBundle.isHTMLBased)
        XCTAssertTrue(NoteDocumentType.htmlLiveURL.isHTMLBased)
        XCTAssertFalse(NoteDocumentType.paper.isHTMLBased)
        XCTAssertFalse(NoteDocumentType.pdf.isHTMLBased)

        let encoded = try JSONEncoder().encode(NoteDocumentType.allCases)
        let decoded = try JSONDecoder().decode([NoteDocumentType].self, from: encoded)
        XCTAssertEqual(decoded, NoteDocumentType.allCases)
    }

    func testInkColorHexParsingAndSerialization() {
        let blue = InkColor(hex: "#1E78FF")
        XCTAssertNotNil(blue)
        XCTAssertEqual(blue?.hexString, "#1E78FF")

        let shortHex = InkColor(hex: "F0A")
        XCTAssertNotNil(shortHex)
        XCTAssertEqual(shortHex?.hexString, "#FF00AA")

        let translucent = InkColor(hex: "#1E78FF80")
        XCTAssertNotNil(translucent)
        XCTAssertEqual(translucent?.alpha ?? 0, 128.0 / 255.0, accuracy: 0.005)
        XCTAssertEqual(translucent?.hexString, "#1E78FF80")

        XCTAssertNil(InkColor(hex: "invalid"))
    }

    func testFavoriteToolBarEnforcesMaxTwelveSlots() {
        var bar = FavoriteToolBarCollection(slots: [])
        for idx in 0..<15 {
            let slot = FavoriteToolSlot(
                label: "笔 \(idx)",
                brushKind: idx % 2 == 0 ? .fountainPen : .highlighter,
                color: .notabilityBlue,
                lineWidth: Double(idx + 1),
                isPressureSensitive: idx % 2 == 0,
                dashStyle: idx % 3 == 0 ? .dashed : .solid
            )
            let inserted = bar.addSlot(slot)
            if idx < FavoriteToolSlot.maxSlotCount {
                XCTAssertTrue(inserted)
            } else {
                XCTAssertFalse(inserted)
            }
        }

        XCTAssertEqual(bar.slots.count, 12)
        XCTAssertTrue(bar.isFull)

        let firstID = bar.slots[0].id
        bar.moveSlot(from: 0, to: 3)
        XCTAssertEqual(bar.slots[3].id, firstID)

        bar.removeSlot(id: firstID)
        XCTAssertEqual(bar.slots.count, 11)
        XCTAssertFalse(bar.isFull)
    }

    func testFavoriteToolSlotLineWidthClampingAndDashPattern() {
        XCTAssertEqual(FavoriteToolSlot.classicDefaults[0].brushKind, .ballpoint)
        XCTAssertEqual(FavoriteToolSlot.classicDefaults[1].brushKind, .ballpoint)
        XCTAssertTrue(FavoriteToolSlot.classicDefaults[0].isPressureSensitive)
        XCTAssertTrue(FavoriteToolSlot.classicDefaults[1].isPressureSensitive)
        XCTAssertEqual(FavoriteToolSlot.classicDefaults[0].lineWidth, 2.0, accuracy: 1e-6)
        XCTAssertEqual(FavoriteToolSlot.classicDefaults[1].lineWidth, 2.2, accuracy: 1e-6)
        XCTAssertEqual(FavoriteToolSlot.classicDefaults[2].lineWidth, 2.0, accuracy: 1e-6)

        let finePen = FavoriteToolSlot(brushKind: .fountainPen, color: .graphite, lineWidth: 0.3)
        let ultraFinePen = FavoriteToolSlot(brushKind: .fountainPen, color: .graphite, lineWidth: 0.4)
        XCTAssertEqual(finePen.lineWidth, 0.3, accuracy: 1e-6)
        XCTAssertEqual(ultraFinePen.lineWidth, 0.4, accuracy: 1e-6)

        let clampedThin = FavoriteToolSlot(brushKind: .monoline, color: .graphite, lineWidth: 0.01, dashStyle: .dashed)
        let clampedThick = FavoriteToolSlot(brushKind: .watercolor, color: .emerald, lineWidth: 999, dashStyle: .dotted)
        XCTAssertEqual(clampedThin.lineWidth, FavoriteToolSlot.minLineWidth)
        XCTAssertEqual(FavoriteToolSlot.minLineWidth, 0.3, accuracy: 1e-6)
        XCTAssertEqual(clampedThick.lineWidth, FavoriteToolSlot.maxLineWidth)

        XCTAssertTrue(StrokeDashStyle.solid.dashPattern(forLineWidth: 2).isEmpty)
        XCTAssertEqual(StrokeDashStyle.dashed.dashPattern(forLineWidth: 2).count, 2)
        XCTAssertEqual(StrokeDashStyle.dotted.dashPattern(forLineWidth: 2).count, 2)
    }

    func testPencilGesturePreferencesFollowSystemVsCustom() throws {
        let defaults = PencilGesturePreferences()
        XCTAssertEqual(defaults.holdToSnapDelaySeconds, 0.75, accuracy: 1e-9)

        var prefs = PencilGesturePreferences(
            followSystemSettings: true,
            squeezeAction: .showRadialPalette,
            doubleTapAction: .switchToEraser,
            holdToSnapMode: .geometricShapes,
            holdToSnapDelaySeconds: 9.0,
            longPressAction: .toggleAIAssistant
        )

        XCTAssertEqual(prefs.holdToSnapDelaySeconds, 1.5)
        XCTAssertEqual(prefs.effectiveSqueezeAction, .followSystem)
        XCTAssertEqual(prefs.effectiveDoubleTapAction, .followSystem)
        XCTAssertEqual(prefs.effectiveLongPressAction, .followSystem)

        prefs.followSystemSettings = false
        XCTAssertEqual(prefs.effectiveSqueezeAction, .showRadialPalette)
        XCTAssertEqual(prefs.effectiveDoubleTapAction, .switchToEraser)
        XCTAssertEqual(prefs.effectiveLongPressAction, .toggleAIAssistant)

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(PencilGesturePreferences.self, from: data)
        XCTAssertEqual(decoded, prefs)
    }

    func testHoldToEraseDefaultsAndMigrationPreserveOtherPencilGestures() throws {
        XCTAssertTrue(PencilGesturePreferences().holdToEraseEnabled)
        let previous = PencilGesturePreferences(
            followSystemSettings: true, squeezeAction: .undo, doubleTapAction: .redo,
            holdToSnapMode: .straightLinesOnly, holdToSnapDelaySeconds: 0.5,
            longPressAction: .toggleTape, enableHapticFeedback: false, enableHoverPreview: false
        )
        let encoded = try JSONEncoder().encode(previous)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "holdToEraseEnabled")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        var restored = try JSONDecoder().decode(PencilGesturePreferences.self, from: legacyData)
        XCTAssertEqual(restored, previous)
        restored.holdToEraseEnabled = false
        restored.followSystemSettings = false
        let saved = try JSONEncoder().encode(restored)
        let reopened = try JSONDecoder().decode(PencilGesturePreferences.self, from: saved)
        XCTAssertFalse(reopened.holdToEraseEnabled)
        XCTAssertEqual(reopened.effectiveSqueezeAction, .undo)
        XCTAssertEqual(reopened.effectiveDoubleTapAction, .redo)
        XCTAssertEqual(reopened.effectiveLongPressAction, .toggleTape)
    }

    func testTapeLaserAndPaperStyleModels() throws {
        var tape = TapeAnnotation(rect: CGRect(x: 10, y: 20, width: 120, height: 32), style: .blueprintGrid, label: "定理")
        XCTAssertFalse(tape.isRevealed)
        tape.toggleReveal()
        XCTAssertTrue(tape.isRevealed)

        let laser = LaserSettings(mode: .trail, color: .laserRed, dotDiameter: 100, trailFadeDurationSeconds: 0.05)
        XCTAssertEqual(laser.dotDiameter, 36.0)
        XCTAssertEqual(laser.trailFadeDurationSeconds, 0.3)

        let paper = PaperStyle.mathGrid
        let encoded = try JSONEncoder().encode(paper)
        let decoded = try JSONDecoder().decode(PaperStyle.self, from: encoded)
        XCTAssertEqual(decoded, paper)
    }

    func testPinnedAICardDisplayModeAndLegacyBackwardCompatibleDecoding() throws {
        // 旧版持久化 JSON 不含 displayMode 与 assetKind，必须向后兼容默认解码为 .fullCard / nil
        let legacyJSON = Data(#"""
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "rect": [[20, 40], [320, 240]],
          "title": "旧版 AI 卡片",
          "recognizedExpressionLatex": "x^2",
          "finalAnswerLatex": "0",
          "renderedHTML": "<html></html>",
          "isCollapsed": false,
          "createdAt": 0
        }
        """#.utf8)
        let decodedLegacy = try JSONDecoder().decode(PinnedAICard.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.displayMode, .fullCard)
        XCTAssertNil(decodedLegacy.assetKind)
        XCTAssertNil(decodedLegacy.plotSpec)
        XCTAssertNil(decodedLegacy.parameterValues)

        // 新版独立视觉资产卡片（含 plotSpec 与已调参数值）编码往返一致
        let plotSpec = AIPlotSpec(
            title: "含参二次函数",
            curves: [AIPlotCurve(fn: "x^2", parametricFn: "a*(x - h)^2 + k")],
            parameters: [
                AIPlotParameter(name: "a", label: "a", value: 1.5, defaultValue: 1.0, min: -4, max: 4, step: 0.25),
                AIPlotParameter(name: "h", label: "h", value: -1.0, defaultValue: 0.0, min: -5, max: 5, step: 0.25)
            ]
        )
        let standalone = PinnedAICard(
            rect: CGRect(x: 80, y: 120, width: 440, height: 310),
            title: "二次函数图像",
            recognizedExpressionLatex: "y = x^2",
            finalAnswerLatex: "",
            renderedHTML: "<html>plot</html>",
            displayMode: .standaloneAsset,
            assetKind: "functionPlot",
            plotSpec: plotSpec,
            parameterValues: ["a": 1.5, "h": -1.0]
        )
        let data = try JSONEncoder().encode(standalone)
        let roundTrip = try JSONDecoder().decode(PinnedAICard.self, from: data)
        XCTAssertEqual(roundTrip, standalone)
        XCTAssertEqual(roundTrip.displayMode, .standaloneAsset)
        XCTAssertEqual(roundTrip.assetKind, "functionPlot")
        XCTAssertEqual(roundTrip.plotSpec?.parameters.count, 2)
        XCTAssertEqual(roundTrip.parameterValues?["a"], 1.5)
        XCTAssertEqual(roundTrip.parameterValues?["h"], -1.0)
    }
}
