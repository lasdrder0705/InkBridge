import CoreGraphics
import Foundation
import Testing
@testable import InkBridgeKit

@Suite("可揭开纸质便签（StickyNoteAnnotation）与 HTML 锚定层持久化回归")
struct StickyNoteModelTests {

    @Test("StickyNotePaperStyle 覆盖 5 款纸墨质感与别名容错解析")
    func paperStyleParsingAndPalette() {
        #expect(StickyNotePaperStyle.allCases.count == 5)
        #expect(StickyNotePaperStyle.allCases == [.warmButter, .sageMint, .skyMist, .blushPeach, .ivoryGrid])
        #expect(StickyNotePaperStyle.ivoryGrid.isGridPattern)
        #expect(!StickyNotePaperStyle.warmButter.isGridPattern)
        #expect(StickyNotePaperStyle.parse("warm_butter") == .warmButter)
        #expect(StickyNotePaperStyle.parse("sageMint") == .sageMint)
        #expect(StickyNotePaperStyle.parse("SKY-MIST") == .skyMist)
        #expect(StickyNotePaperStyle.parse("浅桃粉") == .blushPeach)
        #expect(StickyNotePaperStyle.parse("象牙方格") == .ivoryGrid)
        #expect(StickyNotePaperStyle.parse("unknown_style") == .warmButter)
        #expect(StickyNotePaperStyle.parse(nil) == .warmButter)
        #expect(StickyNotePaperStyle.warmButter.nextStyle == .sageMint)
        #expect(StickyNotePaperStyle.ivoryGrid.nextStyle == .warmButter)
    }

    @Test("StickyNoteAnnotation 完整 JSON 编解码保真（含局部手写二进制 drawingData 与尺寸夹紧）")
    func stickyNoteCodableRoundTrip() throws {
        let fakePKData = Data([0x50, 0x4B, 0x01, 0x02, 0xAB, 0xCD, 0xEF])
        let created = Date(timeIntervalSince1970: 1_760_000_000)
        let updated = Date(timeIntervalSince1970: 1_760_000_120)
        let note = StickyNoteAnnotation(
            rect: CGRect(x: 128, y: 210, width: 300, height: 240),
            style: .sageMint,
            title: "  椭圆推导过程  ",
            typedText: "由定义 |PF1| + |PF2| = 2a",
            drawingData: fakePKData,
            isPeeled: false,
            author: .skydive,
            createdAt: created,
            updatedAt: updated
        )

        #expect(note.title == "椭圆推导过程")
        #expect(note.displayTitle == "椭圆推导过程")
        #expect(note.writableSize.width == 300)
        #expect(note.writableSize.height == 240 - StickyNoteAnnotation.headerHeight)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(note)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(StickyNoteAnnotation.self, from: encoded)

        #expect(decoded == note)
        #expect(decoded.drawingData == fakePKData)
        #expect(decoded.author == .skydive)
        #expect(!decoded.isPeeled)

        // 过小矩形初始化与解码自动夹紧至 minSize，防止渲染坍塌
        let tiny = StickyNoteAnnotation(rect: CGRect(x: 10, y: 20, width: 12, height: 10))
        #expect(tiny.rect.width == StickyNoteAnnotation.minSize.width)
        #expect(tiny.rect.height == StickyNoteAnnotation.minSize.height)
    }

    @Test("StickyNoteAnnotation 揭开/盖回切换保持手写笔迹与打字内容毫发无损")
    func stickyNotePeelAndUnpeelPreservesContent() {
        let inkPayload = Data(repeating: 0x7A, count: 64)
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let t1 = Date(timeIntervalSince1970: 1_760_000_060)
        let t2 = Date(timeIntervalSince1970: 1_760_000_120)

        var note = StickyNoteAnnotation(
            rect: CGRect(x: 80, y: 120, width: 280, height: 220),
            style: .skyMist,
            title: "分部积分",
            typedText: "∫ u dv = uv - ∫ v du",
            drawingData: inkPayload,
            isPeeled: false,
            author: .user,
            createdAt: t0,
            updatedAt: t0
        )

        note.togglePeeled(now: t1)
        #expect(note.isPeeled == true)
        #expect(note.updatedAt == t1)
        #expect(note.drawingData == inkPayload)
        #expect(note.typedText == "∫ u dv = uv - ∫ v du")
        #expect(note.rect == CGRect(x: 80, y: 120, width: 280, height: 220))

        note.togglePeeled(now: t2)
        #expect(note.isPeeled == false)
        #expect(note.updatedAt == t2)
        #expect(note.drawingData == inkPayload)
    }

    @Test("旧版 HTMLSceneLayerState 与 HTMLCoursewareDocument 缺失 stickyNotes 字段时 100% 向下兼容")
    func legacyHTMLSceneLayerDecodesWithoutStickyNotes() throws {
        let legacyJSON = """
        {
          "sceneKey": "slide:3",
          "sceneTitle": "第 3 页",
          "drawingData": "",
          "tapes": [],
          "textBoxes": [],
          "pinnedAICards": [],
          "lastScrollOffset": [0, 120],
          "updatedAt": "2026-01-01T00:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let layer = try decoder.decode(HTMLSceneLayerState.self, from: Data(legacyJSON.utf8))

        #expect(layer.sceneKey == "slide:3")
        #expect(layer.stickyNotes.isEmpty)
        #expect(layer.isEmpty)
        #expect(layer.layerSchemaVersion == 1)

        // 旧版不完整 StickyNoteAnnotation JSON（缺失可选字段）亦安全容错解码
        let minimalNoteJSON = """
        {
          "rect": [[20, 40], [260, 200]]
        }
        """
        let decodedMinimal = try decoder.decode(StickyNoteAnnotation.self, from: Data(minimalNoteJSON.utf8))
        #expect(decodedMinimal.style == .warmButter)
        #expect(decodedMinimal.isPeeled == false)
        #expect(decodedMinimal.author == .user)
        #expect(decodedMinimal.typedText.isEmpty)
        #expect(decodedMinimal.drawingData.isEmpty)
    }

    @Test("InkAnchorEngine 便签增删改、揭开/盖回、跨章节隔离、黑板层与清空层回归")
    func inkAnchorEngineStickyNoteLifecycle() throws {
        let doc = HTMLCoursewareDocument(title: "高等数学课件", entryPath: "index.html")
        var engine = InkAnchorEngine(document: doc)

        let note1 = StickyNoteAnnotation(
            rect: CGRect(x: 100, y: 150, width: 280, height: 224),
            style: .warmButter,
            title: "换元步骤",
            drawingData: Data([0x01, 0x02, 0x03]),
            author: .skydive
        )
        engine.upsertStickyNote(note1)

        #expect(engine.currentEditingLayer.stickyNotes.count == 1)
        #expect(!engine.currentEditingLayer.isEmpty)
        #expect(engine.stickyNote(id: note1.id)?.title == "换元步骤")

        // 揭开 -> 盖回
        let peeled = engine.toggleStickyNotePeeled(id: note1.id)
        #expect(peeled == true)
        #expect(engine.stickyNote(id: note1.id)?.isPeeled == true)
        #expect(engine.stickyNote(id: note1.id)?.drawingData == Data([0x01, 0x02, 0x03]))

        let setBack = engine.setStickyNotePeeled(false, id: note1.id)
        #expect(setBack == true)
        #expect(engine.stickyNote(id: note1.id)?.isPeeled == false)

        // 切换到章节 2，验证便签按 sceneKey 严格隔离
        _ = engine.switchScene(to: "slide:2")
        #expect(engine.currentEditingLayer.stickyNotes.isEmpty)
        let note2 = StickyNoteAnnotation(
            rect: CGRect(x: 40, y: 80, width: 240, height: 180),
            style: .ivoryGrid,
            title: "第二页草稿",
            author: .user
        )
        engine.upsertStickyNote(note2)
        #expect(engine.currentEditingLayer.stickyNotes.count == 1)

        // 切回默认页，原便签完整保留
        _ = engine.switchScene(to: HTMLCoursewareDocument.defaultSceneKey)
        #expect(engine.currentEditingLayer.stickyNotes.count == 1)
        #expect(engine.currentEditingLayer.stickyNotes.first?.id == note1.id)

        // 整份文档持久化编解码
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(engine.document)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let restoredDoc = try decoder.decode(HTMLCoursewareDocument.self, from: data)
        #expect(restoredDoc.layers[HTMLCoursewareDocument.defaultSceneKey]?.stickyNotes.count == 1)
        #expect(restoredDoc.layers["slide:2"]?.stickyNotes.first?.style == .ivoryGrid)

        // 删除与清空
        engine.removeStickyNote(id: note1.id)
        #expect(engine.currentEditingLayer.stickyNotes.isEmpty)
        #expect(engine.currentEditingLayer.isEmpty)

        _ = engine.switchScene(to: "slide:2")
        engine.clearCurrentLayer()
        #expect(engine.currentEditingLayer.stickyNotes.isEmpty)
        #expect(engine.currentEditingLayer.isEmpty)
    }

    @Test("StickyNoteViewportSummary 携带 contentInkMaxY 与归一化坐标供 Skydive 跨轮续写")
    func stickyNoteViewportSummaryCodable() throws {
        let summary = StickyNoteViewportSummary(
            id: UUID(),
            title: "推导过程",
            style: .blushPeach,
            isPeeled: false,
            author: .skydive,
            normalizedRect: CGRect(x: 0.55, y: 0.2, width: 0.32, height: 0.4),
            viewportRect: CGRect(x: 563, y: 154, width: 328, height: 307),
            writableSize: CGSize(width: 328, height: 275),
            contentInkMaxY: 118.5,
            hasInk: true,
            typedTextPreview: "设 x = a cos θ"
        )
        let encoded = try JSONEncoder().encode(summary)
        let decoded = try JSONDecoder().decode(StickyNoteViewportSummary.self, from: encoded)
        #expect(decoded == summary)
        #expect(decoded.contentInkMaxY == 118.5)
        #expect(decoded.hasInk)
    }
}
