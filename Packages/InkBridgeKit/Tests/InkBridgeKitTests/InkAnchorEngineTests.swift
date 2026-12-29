import CoreGraphics
import Foundation
@testable import InkBridgeKit
import XCTest

final class InkAnchorEngineTests: XCTestCase {

    func testBridgeScriptContainsEssentialCapabilitiesWithoutDOMMutation() {
        let js = InkHTMLBridgeScript.source
        XCTAssertTrue(js.contains("window.__INK_BRIDGE_INSTALLED__"))
        XCTAssertTrue(js.contains("requestAnimationFrame"))
        XCTAssertTrue(js.contains("document.addEventListener('scroll'"))
        XCTAssertTrue(js.contains("window.InkBridge"))
        XCTAssertTrue(js.contains("aria-selected=\"true\""))
        XCTAssertTrue(js.contains("aria-current"))
        XCTAssertTrue(js.contains(".is-active"))
        XCTAssertTrue(js.contains("window.webkit.messageHandlers"))
        XCTAssertTrue(js.contains("window.parent.postMessage"))
        XCTAssertTrue(js.contains("__inkBridgeHitTest"))
        // 确认零 DOM 写入副作用
        XCTAssertFalse(js.contains(".setAttribute("))
        XCTAssertFalse(js.contains(".appendChild("))
        XCTAssertFalse(js.contains(".classList.add("))

        // 确认显式章节 ID 与纯 URL #hash 路由均使用无损 encodeURIComponent，不做折叠/截断
        XCTAssertTrue(js.contains("'explicit:' + encodeURIComponent(rawExplicit)"))
        XCTAssertTrue(js.contains("var hashEncoded = encodeURIComponent(rawHash);"))
        XCTAssertFalse(js.contains("'explicit:' + normalizeSceneSegment("))

        // 确认包根目录导出的 InkHTMLBridge.js 与 Swift 常量保持逐字节一致
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let exportedJSURL = packageRoot.appendingPathComponent("InkHTMLBridge.js")
        if let exported = try? String(contentsOf: exportedJSURL, encoding: .utf8) {
            XCTAssertEqual(exported, js)
        }
    }

    func testSlidesRestoreIndependentInkWithoutClaimingMixedLegacyLayers() throws {
        let oldKeys = ["doc:平行线", "heading:相似三角形"]
        var engine = InkAnchorEngine(document: HTMLCoursewareDocument(title: "课堂", entryPath: "index.html"))
        for key in oldKeys {
            engine.switchScene(to: key)
            engine.updateDrawingData(Data(key.utf8))
        }

        let a = try HTMLBridgeMessage.decode(fromJSONString:
            #"{"type":"ready","sceneKey":"slide:1","sceneTitle":"第 2 页 · 相似三角形","sceneSource":"slide","rawSceneId":"1"}"#)
        let b = HTMLBridgeMessage(type: .sceneChange, sceneKey: "slide:2", sceneTitle: "第 3 页 · 相似三角形",
                                  sceneSource: .slide, rawSceneId: "2")
        XCTAssertEqual(a.sceneSource, .slide)
        XCTAssertTrue(engine.apply(bridgeMessage: a).didChangeScene)
        XCTAssertTrue(engine.currentEditingLayer.isEmpty)
        engine.updateDrawingData(Data([1]))
        XCTAssertTrue(engine.apply(bridgeMessage: b).didChangeScene)
        XCTAssertTrue(engine.currentEditingLayer.isEmpty)
        engine.updateDrawingData(Data([2]))

        let saved = try JSONEncoder().encode(engine.document)
        engine = InkAnchorEngine(document: try JSONDecoder().decode(HTMLCoursewareDocument.self, from: saved))
        engine.apply(bridgeMessage: a)
        XCTAssertEqual(engine.currentEditingLayer.drawingData, Data([1]))
        engine.setGlobalBlackboardActive(true)
        engine.updateDrawingData(Data([3]))
        engine.apply(bridgeMessage: b)
        XCTAssertEqual(engine.currentEditingLayer.drawingData, Data([3]))
        engine.setGlobalBlackboardActive(false)
        XCTAssertEqual(engine.currentEditingLayer.drawingData, Data([2]))
        for key in oldKeys {
            XCTAssertEqual(engine.layer(for: key)?.drawingData, Data(key.utf8))
        }
    }

    func testFullscreenChangeMessageCodingAndBackwardCompatibility() throws {
        XCTAssertEqual(HTMLBridgeMessage.EventType.fullscreenChange.rawValue, "fullscreenChange")
        XCTAssertEqual(HTMLBridgeMessageType.fullscreenChange, .fullscreenChange)

        // 1. 完整 fullscreenChange 消息解码
        let fullJSON = """
        {
          "type": "fullscreenChange",
          "isFullscreen": true,
          "sceneKey": "nav:sec-1",
          "sceneTitle": "第 1 节",
          "sceneSource": "activeNavigation",
          "viewport": {
            "scrollX": 0,
            "scrollY": 120,
            "containerId": "document",
            "containerRect": { "x": 0, "y": 0, "width": 1366, "height": 1024 },
            "contentWidth": 1366,
            "contentHeight": 2400,
            "zoom": 1.0,
            "isDocumentScroll": true,
            "viewportWidth": 1366,
            "viewportHeight": 1024
          },
          "timestampMs": 1734700000999
        }
        """
        let decodedFull = try HTMLBridgeMessage.decode(fromJSONString: fullJSON)
        XCTAssertEqual(decodedFull.type, .fullscreenChange)
        XCTAssertEqual(decodedFull.isFullscreen, true)
        XCTAssertEqual(decodedFull.sceneKey, "nav:sec-1")
        XCTAssertEqual(decodedFull.viewport.scrollY, 120)

        // 2. 极简 fullscreenChange 消息解码（缺省其余字段亦必须成功）
        let minimalJSON = #"{"type":"fullscreenChange","isFullscreen":false}"#
        let decodedMinimal = try HTMLBridgeMessage.decode(fromJSONString: minimalJSON)
        XCTAssertEqual(decodedMinimal.type, .fullscreenChange)
        XCTAssertEqual(decodedMinimal.isFullscreen, false)
        XCTAssertEqual(decodedMinimal.sceneKey, "")

        // 3. 历史消息缺少 isFullscreen 字段时向后兼容，默认为 nil
        let legacyJSON = #"{"type":"ready","sceneKey":"doc:default","sceneTitle":"测试","sceneSource":"fallback","viewport":{"scrollX":0,"scrollY":0,"containerId":"document","containerRect":{"x":0,"y":0,"width":1024,"height":768},"contentWidth":1024,"contentHeight":768,"zoom":1,"isDocumentScroll":true,"viewportWidth":1024,"viewportHeight":768},"timestampMs":100}"#
        let decodedLegacy = try HTMLBridgeMessage.decode(fromJSONString: legacyJSON)
        XCTAssertEqual(decodedLegacy.type, .ready)
        XCTAssertNil(decodedLegacy.isFullscreen)

        // 4. 编解码往返一致
        let original = HTMLBridgeMessage(
            type: .fullscreenChange,
            sceneKey: "doc:demo",
            sceneTitle: "3.1 平方根",
            sceneSource: .fallback,
            viewport: HTMLBridgeViewportState(scrollY: 80, viewportWidth: 1366, viewportHeight: 1024),
            timestampMs: 42,
            isFullscreen: true
        )
        let encoded = try JSONEncoder().encode(original)
        let roundTrip = try HTMLBridgeMessage.decode(from: encoded)
        XCTAssertEqual(roundTrip, original)
        XCTAssertEqual(roundTrip.isFullscreen, true)

        // 5. InkAnchorEngine 收到 fullscreenChange 时保持当前章节与视口不变
        var engine = InkAnchorEngine(
            document: HTMLCoursewareDocument(title: "平方根", entryPath: "index.html", activeSceneKey: "nav:sec-1"),
            viewportState: HTMLBridgeViewportState(scrollY: 260, viewportWidth: 1366, viewportHeight: 1024)
        )
        let effect = engine.apply(bridgeMessage: decodedMinimal)
        XCTAssertFalse(effect.didChangeScene)
        XCTAssertEqual(engine.document.activeSceneKey, "nav:sec-1")
        XCTAssertEqual(engine.viewportState.scrollY, 260, accuracy: 1e-6)
    }

    func testEarlyFullscreenShimSourceAndBridgeFullscreenInterception() {
        let shim = InkHTMLBridgeScript.earlyFullscreenShimSource
        let bridge = InkHTMLBridgeScript.source

        for script in [shim, bridge] {
            XCTAssertTrue(script.contains("__INK_BRIDGE_FULLSCREEN_SHIM_INSTALLED__"))
            XCTAssertTrue(script.contains("'requestFullscreen'"))
            XCTAssertTrue(script.contains("'webkitRequestFullscreen'"))
            XCTAssertTrue(script.contains("'exitFullscreen'"))
            XCTAssertTrue(script.contains("'webkitExitFullscreen'"))
            XCTAssertTrue(script.contains("'fullscreenElement'"))
            XCTAssertTrue(script.contains("'webkitFullscreenElement'"))
            XCTAssertTrue(script.contains("'fullscreenEnabled'"))
            XCTAssertTrue(script.contains("'webkitFullscreenEnabled'"))
            XCTAssertTrue(script.contains("type: 'fullscreenChange'"))
            XCTAssertTrue(script.contains("isFullscreen: Boolean(isFullscreen)"))
            XCTAssertTrue(script.contains("'fullscreenchange'"))
            XCTAssertTrue(script.contains("'webkitfullscreenchange'"))
            XCTAssertTrue(script.contains("Promise.resolve()"))
            XCTAssertTrue(script.contains("window.__inkBridgeSetFullscreen"))
            XCTAssertTrue(script.contains("window.webkit.messageHandlers"))
            // 严格零 DOM 写入副作用
            XCTAssertFalse(script.contains(".setAttribute("))
            XCTAssertFalse(script.contains(".appendChild("))
            XCTAssertFalse(script.contains(".classList.add("))
        }

        // 确认悬浮卡片/弹窗隔离检测、零回流快路径与 MutationObserver 80ms 节流完整且零 DOM 副作用
        XCTAssertTrue(bridge.contains("function detectActiveModalOverlay()"))
        XCTAssertTrue(bridge.contains("sceneKey: 'modal:' + normalized"))
        XCTAssertTrue(bridge.contains("sceneSource: 'modal'"))
        XCTAssertTrue(bridge.contains("transitionend"))
        XCTAssertTrue(bridge.contains("'aria-modal'"))
        XCTAssertTrue(bridge.contains("'aria-hidden'"))
        XCTAssertTrue(bridge.contains("'open'"))
        XCTAssertTrue(bridge.contains("var MUTATION_THROTTLE_MS = 80;"))
        XCTAssertTrue(bridge.contains("function scheduleThrottledMutationSceneCheck()"))
        XCTAssertTrue(bridge.contains("if (!isExplicitDialog && style.position !== 'fixed')"))
        XCTAssertTrue(bridge.contains("collectSemanticModalCandidates(seen)"))
        XCTAssertTrue(bridge.contains("if (matched.length === 0)"))
        // 确认 SPA 镜像 hash 统一与 history.pushState/replaceState 无侵入钩子
        XCTAssertTrue(bridge.contains("isHighPriority: true"))
        XCTAssertTrue(bridge.contains("isHighPriority: false"))
        XCTAssertTrue(bridge.contains("function isHashMirroringActiveStage(decodedHash)"))
        XCTAssertTrue(bridge.contains("window.__INK_BRIDGE_HISTORY_HOOKED__"))
        XCTAssertTrue(bridge.contains("'pushState', 'replaceState'"))
    }

    func testSPASceneKeyConsistencyBetweenInitialLoadAndHashReturn() {
        let stage1Key = "nav:section-1-0-从面积认识平方根"
        let stage4Key = "nav:section-4-8-实数的运算"
        let doc = HTMLCoursewareDocument(
            title: "实数",
            entryPath: "course.html",
            activeSceneKey: HTMLCoursewareDocument.defaultSceneKey
        )
        var engine = InkAnchorEngine(document: doc)

        // 1. 首次打开（无 location.hash）-> nav:section-1-0-从面积认识平方根，写下 36×2 = 72 笔迹
        let firstLoadEffect = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .ready,
            sceneKey: stage1Key,
            sceneTitle: "从面积认识平方根",
            sceneSource: .activeNavigation,
            rawSceneId: "section-1/0/从面积认识平方根",
            legacySceneKey: nil,
            viewport: HTMLBridgeViewportState(scrollY: 140)
        ))
        XCTAssertTrue(firstLoadEffect.didChangeScene)
        let firstPageDrawing = Data([0x36, 0x02, 0x72])
        engine.updateDrawingData(firstPageDrawing)
        XCTAssertEqual(engine.currentEditingLayer.drawingData, firstPageDrawing)

        // 2. 切换至 3.4 章节（页面执行 replaceState('#34a')，桥接统一输出 nav:section-4-8-...）
        let switchTo34 = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: stage4Key,
            sceneTitle: "实数的运算",
            sceneSource: .activeNavigation,
            rawSceneId: "section-4/8/实数的运算",
            legacySceneKey: "hash:34a__\(stage4Key.dropFirst(4))",
            viewport: HTMLBridgeViewportState(scrollY: 0)
        ))
        XCTAssertTrue(switchTo34.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, stage4Key)
        XCTAssertTrue(engine.currentEditingLayer.drawingData.isEmpty)

        // 3. 切回 3.1 首页（页面执行 replaceState('#31a')，桥接仍输出同一 nav:section-1-0-...）
        let returnTo31 = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: stage1Key,
            sceneTitle: "从面积认识平方根",
            sceneSource: .activeNavigation,
            rawSceneId: "section-1/0/从面积认识平方根",
            legacySceneKey: "hash:31a__\(stage1Key.dropFirst(4))",
            viewport: HTMLBridgeViewportState(scrollY: 0)
        ))
        XCTAssertTrue(returnTo31.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, stage1Key)
        XCTAssertEqual(engine.currentEditingLayer.drawingData, firstPageDrawing)
        XCTAssertEqual(engine.layer(for: stage1Key)?.drawingData, firstPageDrawing)
    }

    func testNavSceneMigratesHistoricalHashCompositeLayerWithoutOverwritingExistingNavLayer() {
        let nav32Key = "nav:section-2-2-从阴影正方形走向-2"
        let legacy32Key = "hash:32a__section-2-2-从阴影正方形走向-2"
        let nav31Key = "nav:section-1-0-从面积认识平方根"
        let legacy31Key = "hash:31a__section-1-0-从面积认识平方根"

        let legacy32Tape = TapeAnnotation(rect: CGRect(x: 10, y: 20, width: 80, height: 24), label: "无理数")
        let legacy32Text = TextAnnotation(rect: CGRect(x: 30, y: 60, width: 120, height: 32), text: "面积为 2")
        let legacy32Card = PinnedAICard(
            rect: CGRect(x: 100, y: 120, width: 260, height: 180),
            title: "逼近估值",
            recognizedExpressionLatex: "\\sqrt{2}",
            finalAnswerLatex: "1.414",
            renderedHTML: "<html></html>"
        )
        let legacy32Layer = HTMLSceneLayerState(
            sceneKey: legacy32Key,
            sceneTitle: "从阴影正方形走向√2",
            drawingData: Data([0x32, 0xAA, 0xBB]),
            tapes: [legacy32Tape],
            textBoxes: [legacy32Text],
            pinnedAICards: [legacy32Card],
            lastScrollOffset: CGPoint(x: 0, y: 210)
        )

        // 3.1a 的 nav: 层本身已有 20KB 笔记，同时历史 hash:31a__... 也有残留；绝不可被旧键覆盖
        let existingNav31Data = Data(repeating: 0x7A, count: 2048)
        let existingNav31Layer = HTMLSceneLayerState(
            sceneKey: nav31Key,
            sceneTitle: "从面积认识平方根",
            drawingData: existingNav31Data
        )
        let staleLegacy31Layer = HTMLSceneLayerState(
            sceneKey: legacy31Key,
            sceneTitle: "从面积认识平方根",
            drawingData: Data([0x01])
        )

        let doc = HTMLCoursewareDocument(
            title: "实数",
            entryPath: "course.html",
            activeSceneKey: nav31Key,
            layers: [
                nav31Key: existingNav31Layer,
                legacy31Key: staleLegacy31Layer,
                legacy32Key: legacy32Layer
            ]
        )
        var engine = InkAnchorEngine(document: doc)

        // 1. 直接验证 reconcileLegacySceneLayer 对空 nav: 保留所有字段（含 lastScrollOffset）并删除旧键
        let didMigrate32 = engine.reconcileLegacySceneLayer(
            sceneKey: nav32Key,
            sceneTitle: "从阴影正方形走向√2",
            rawSceneId: "section-2/2/从阴影正方形走向√2",
            legacySceneKey: legacy32Key
        )
        XCTAssertTrue(didMigrate32)
        XCTAssertNil(engine.layer(for: legacy32Key))
        let migrated32 = engine.layer(for: nav32Key)
        XCTAssertEqual(migrated32?.drawingData, Data([0x32, 0xAA, 0xBB]))
        XCTAssertEqual(migrated32?.tapes, [legacy32Tape])
        XCTAssertEqual(migrated32?.textBoxes, [legacy32Text])
        XCTAssertEqual(migrated32?.pinnedAICards, [legacy32Card])
        XCTAssertEqual(migrated32?.lastScrollOffset.y ?? -1, 210, accuracy: 1e-6)

        // 2. 通过 apply(bridgeMessage:) 再次在空 nav: 上端到端验证迁移自动触发
        let nav33Key = "nav:section-3-5-立方根"
        let legacy33Key = "hash:33a__section-3-5-立方根"
        let doc2 = HTMLCoursewareDocument(
            title: "实数",
            entryPath: "course.html",
            activeSceneKey: nav31Key,
            layers: [
                nav31Key: existingNav31Layer,
                legacy31Key: staleLegacy31Layer,
                legacy33Key: HTMLSceneLayerState(sceneKey: legacy33Key, drawingData: Data([0x33, 0xCC]))
            ]
        )
        var engine2 = InkAnchorEngine(document: doc2)
        let effect33 = engine2.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: nav33Key,
            sceneTitle: "立方根",
            sceneSource: .activeNavigation,
            rawSceneId: "section-3/5/立方根",
            legacySceneKey: legacy33Key,
            viewport: HTMLBridgeViewportState(scrollY: 40)
        ))
        XCTAssertTrue(effect33.didChangeScene)
        XCTAssertEqual(engine2.currentEditingLayer.sceneKey, nav33Key)
        XCTAssertEqual(engine2.currentEditingLayer.drawingData, Data([0x33, 0xCC]))
        XCTAssertNil(engine2.layer(for: legacy33Key))

        // 3. 切回已有非空笔迹的 nav31Key（同时携带 stale legacy31Key）：绝不覆盖原 2048 字节笔迹
        let effect31 = engine2.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: nav31Key,
            sceneTitle: "从面积认识平方根",
            sceneSource: .activeNavigation,
            rawSceneId: "section-1/0/从面积认识平方根",
            legacySceneKey: legacy31Key,
            viewport: HTMLBridgeViewportState(scrollY: 0)
        ))
        XCTAssertTrue(effect31.didChangeScene)
        XCTAssertEqual(engine2.currentEditingLayer.drawingData, existingNav31Data)
    }

    func testStaticNavigationHashRoutingPreservesLosslessIsolationForSlashAndDash() {
        let doc = HTMLCoursewareDocument(title: "纯 Hash 路由", entryPath: "index.html", activeSceneKey: "doc:default")
        var engine = InkAnchorEngine(document: doc)

        let slashKey = "hash:q%2F1__首页"
        let dashKey = "hash:q-1__首页"

        _ = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: slashKey,
            sceneTitle: "首页",
            sceneSource: .hash,
            rawSceneId: "q/1",
            legacySceneKey: "hash:q-1__首页",
            viewport: HTMLBridgeViewportState()
        ))
        engine.updateDrawingData(Data([0xA1]))

        let switchDash = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: dashKey,
            sceneTitle: "首页",
            sceneSource: .hash,
            rawSceneId: "q-1",
            legacySceneKey: "hash:q-1__首页",
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertTrue(switchDash.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, dashKey)
        XCTAssertTrue(engine.currentEditingLayer.drawingData.isEmpty)
        XCTAssertEqual(engine.layer(for: slashKey)?.drawingData, Data([0xA1]))
    }

    func testModalOverlaySceneLayerIsolationAndMainPageRestoration() throws {
        // 1. 验证 sceneSource == "modal" 编解码与向后兼容未知值兜底
        let modalJSON = """
        {
          "type": "sceneChange",
          "sceneKey": "modal:example-modal-例-1",
          "sceneTitle": "例 1：求平方根",
          "sceneSource": "modal",
          "rawSceneId": "example-modal-例 1",
          "viewport": {
            "scrollX": 0,
            "scrollY": 64,
            "containerId": "el:div.modal-body[1]",
            "containerRect": { "x": 220, "y": 140, "width": 760, "height": 540 },
            "contentWidth": 760,
            "contentHeight": 1280,
            "zoom": 1.0,
            "isDocumentScroll": false,
            "viewportWidth": 1366,
            "viewportHeight": 1024
          },
          "timestampMs": 1734700001234
        }
        """
        let modalMsg = try HTMLBridgeMessage.decode(fromJSONString: modalJSON)
        XCTAssertEqual(modalMsg.type, .sceneChange)
        XCTAssertEqual(modalMsg.sceneKey, "modal:example-modal-例-1")
        XCTAssertEqual(modalMsg.sceneSource, .modal)
        XCTAssertFalse(modalMsg.viewport.isDocumentScroll)
        XCTAssertEqual(modalMsg.viewport.scrollY, 64, accuracy: 1e-6)

        let unknownSourceJSON = #"{"type":"sceneChange","sceneKey":"future:1","sceneSource":"futureUnknownSource"}"#
        let unknownMsg = try HTMLBridgeMessage.decode(fromJSONString: unknownSourceJSON)
        XCTAssertEqual(unknownMsg.sceneSource, .fallback)

        // 2. 主页面书写笔迹 -> 打开悬浮卡片（modal:...）隔离图层 -> 在弹窗独立批注 -> 关闭弹窗秒恢复主页面笔迹 -> 再次打开弹窗恢复弹窗批注
        let doc = HTMLCoursewareDocument(
            title: "3.1 平方根",
            entryPath: "index.html",
            activeSceneKey: "heading:3-1-平方根"
        )
        var engine = InkAnchorEngine(
            document: doc,
            viewportState: HTMLBridgeViewportState(
                scrollX: 0,
                scrollY: 320,
                containerId: "document",
                containerRect: CGRect(x: 0, y: 0, width: 1366, height: 1024),
                isDocumentScroll: true,
                viewportWidth: 1366,
                viewportHeight: 1024
            )
        )
        let mainDrawing = Data([0x10, 0x20, 0x30])
        engine.updateDrawingData(mainDrawing)

        // 打开「例 1」悬浮弹窗：自动切换至 modal 隔离图层，主页面笔迹不出现在弹窗层，主页面滚动位置被保留
        let openModalEffect = engine.apply(bridgeMessage: modalMsg)
        XCTAssertTrue(openModalEffect.didChangeScene)
        XCTAssertEqual(openModalEffect.previousSceneKey, "heading:3-1-平方根")
        XCTAssertEqual(openModalEffect.currentSceneKey, "modal:example-modal-例-1")
        XCTAssertTrue(engine.currentEditingLayer.drawingData.isEmpty)
        XCTAssertEqual(engine.layer(for: "heading:3-1-平方根")?.drawingData, mainDrawing)
        XCTAssertEqual(engine.layer(for: "heading:3-1-平方根")?.lastScrollOffset.y ?? -1, 320, accuracy: 1e-6)

        // 在悬浮弹窗上独立书写批注
        let modalDrawing = Data([0x99, 0x88])
        engine.updateDrawingData(modalDrawing)
        XCTAssertEqual(engine.currentEditingLayer.drawingData, modalDrawing)

        // 关闭悬浮弹窗：sceneKey 切回主页面，主页面原有笔迹即刻完整恢复，弹窗批注独立留存
        let closeModalMsg = HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "heading:3-1-平方根",
            sceneTitle: "3.1 平方根",
            sceneSource: .visibleHeading,
            viewport: HTMLBridgeViewportState(
                scrollX: 0,
                scrollY: 320,
                containerId: "document",
                containerRect: CGRect(x: 0, y: 0, width: 1366, height: 1024),
                isDocumentScroll: true,
                viewportWidth: 1366,
                viewportHeight: 1024
            )
        )
        let closeModalEffect = engine.apply(bridgeMessage: closeModalMsg)
        XCTAssertTrue(closeModalEffect.didChangeScene)
        XCTAssertEqual(closeModalEffect.currentSceneKey, "heading:3-1-平方根")
        XCTAssertEqual(engine.currentEditingLayer.drawingData, mainDrawing)
        XCTAssertEqual(engine.layer(for: "modal:example-modal-例-1")?.drawingData, modalDrawing)

        // 再次打开同一「例 1」弹窗：之前的弹窗批注自动恢复
        let reopenEffect = engine.apply(bridgeMessage: modalMsg)
        XCTAssertTrue(reopenEffect.didChangeScene)
        XCTAssertEqual(reopenEffect.currentSceneKey, "modal:example-modal-例-1")
        XCTAssertEqual(engine.currentEditingLayer.drawingData, modalDrawing)
    }

    func testLegacySceneLayerMigrationWhenOpeningSlashChapterFirst() throws {
        // 预置旧版 v1 持久化数据（缺省 layerSchemaVersion 与 sourceSceneIdentity，解码应自动回退为 v1）
        let legacyJSON = Data(#"""
        {
          "sceneKey": "explicit:q-1",
          "sceneTitle": "q/1",
          "drawingData": "qg=="
        }
        """#.utf8)
        let legacyLayer = try JSONDecoder().decode(HTMLSceneLayerState.self, from: legacyJSON)
        XCTAssertEqual(legacyLayer.layerSchemaVersion, 1)
        XCTAssertNil(legacyLayer.sourceSceneIdentity)
        XCTAssertEqual(legacyLayer.drawingData, Data([0xAA]))

        let doc = HTMLCoursewareDocument(
            title: "旧版课件迁移测试",
            entryPath: "old.html",
            activeSceneKey: "explicit:q-1",
            layers: ["explicit:q-1": legacyLayer]
        )
        var engine = InkAnchorEngine(document: doc)

        // 先打开 q/1（新版无损键 explicit:q%2F1）
        let effect1 = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .ready,
            sceneKey: "explicit:q%2F1",
            sceneTitle: "q/1",
            sceneSource: .explicit,
            rawSceneId: "q/1",
            legacySceneKey: "explicit:q-1",
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertTrue(effect1.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, "explicit:q%2F1")
        XCTAssertEqual(engine.currentEditingLayer.drawingData, Data([0xAA]))
        XCTAssertEqual(engine.currentEditingLayer.layerSchemaVersion, 2)
        XCTAssertEqual(engine.currentEditingLayer.sourceSceneIdentity, "q/1")
        // 旧键已移出，避免后续 q-1 错挂
        XCTAssertNil(engine.layer(for: "explicit:q-1"))

        // 再切换到 q-1：应为干净空层（0 字节），q/1 仍保留 1 字节
        let effect2 = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "explicit:q-1",
            sceneTitle: "q-1",
            sceneSource: .explicit,
            rawSceneId: "q-1",
            legacySceneKey: "explicit:q-1",
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertTrue(effect2.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, "explicit:q-1")
        XCTAssertTrue(engine.currentEditingLayer.drawingData.isEmpty)
        XCTAssertEqual(engine.layer(for: "explicit:q%2F1")?.drawingData, Data([0xAA]))
    }

    func testLegacySceneLayerCollisionGuardWhenOpeningDashChapterFirst() {
        // 预置旧版 v1 碰撞数据：键为 explicit:q-1，但实际标题是 q/1
        let legacyLayer = HTMLSceneLayerState(
            sceneKey: "explicit:q-1",
            sceneTitle: "q/1",
            drawingData: Data([0xBB]),
            sourceSceneIdentity: nil,
            layerSchemaVersion: 1
        )
        let doc = HTMLCoursewareDocument(
            title: "防错挂测试",
            entryPath: "old.html",
            activeSceneKey: "explicit:q-1",
            layers: ["explicit:q-1": legacyLayer]
        )
        var engine = InkAnchorEngine(document: doc)

        // 用户先打开 q-1：绝不可把 q/1 的历史笔迹静默展示给 q-1，应自动安全归位到 explicit:q%2F1
        let effect1 = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .ready,
            sceneKey: "explicit:q-1",
            sceneTitle: "q-1",
            sceneSource: .explicit,
            rawSceneId: "q-1",
            legacySceneKey: "explicit:q-1",
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertTrue(effect1.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, "explicit:q-1")
        XCTAssertTrue(engine.currentEditingLayer.drawingData.isEmpty)
        XCTAssertEqual(engine.layer(for: "explicit:q%2F1")?.drawingData, Data([0xBB]))
        XCTAssertEqual(engine.layer(for: "explicit:q%2F1")?.layerSchemaVersion, 2)
        XCTAssertEqual(engine.layer(for: "explicit:q%2F1")?.sourceSceneIdentity, "q/1")

        // 随后切到 q/1：原历史笔迹完好保留
        _ = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "explicit:q%2F1",
            sceneTitle: "q/1",
            sceneSource: .explicit,
            rawSceneId: "q/1",
            legacySceneKey: "explicit:q-1",
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, "explicit:q%2F1")
        XCTAssertEqual(engine.currentEditingLayer.drawingData, Data([0xBB]))
    }

    func testSceneChangePreservesOldScrollOffsetBeforeApplyingNewViewport() {
        var engine = InkAnchorEngine(
            document: HTMLCoursewareDocument(title: "章节滚动测试", entryPath: "index.html", activeSceneKey: "A")
        )
        engine.updateDrawingData(Data([0x01]))
        engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .scroll,
            sceneKey: "A",
            viewport: HTMLBridgeViewportState(scrollX: 15, scrollY: 420)
        ))
        let effect = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "B",
            viewport: HTMLBridgeViewportState(scrollX: 0, scrollY: 120)
        ))

        XCTAssertTrue(effect.didChangeScene)
        XCTAssertEqual(effect.previousSceneKey, "A")
        XCTAssertEqual(effect.currentSceneKey, "B")
        XCTAssertEqual(engine.layer(for: "A")?.lastScrollOffset.y ?? -1, 420, accuracy: 1e-6)
        XCTAssertEqual(engine.layer(for: "A")?.lastScrollOffset.x ?? -1, 15, accuracy: 1e-6)
        XCTAssertEqual(engine.layer(for: "B")?.lastScrollOffset.y ?? -1, 120, accuracy: 1e-6)
    }

    func testManualDraftLayerSurvivesSameSceneScrollAndFollowsRealNavigation() {
        var engine = InkAnchorEngine(
            document: HTMLCoursewareDocument(title: "草稿层隔离", entryPath: "index.html", activeSceneKey: "B")
        )
        engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .scroll,
            sceneKey: "B",
            viewport: HTMLBridgeViewportState(scrollY: 120)
        ))

        // 用户手动新建并切入草稿层，写一笔
        engine.switchScene(to: "draft:1")
        XCTAssertTrue(engine.isManualLayerLocked)
        engine.updateDrawingData(Data([0x02, 0x03]))

        // 同章滚动不应把书写目标切回正文 B，草稿笔迹完整保留
        let scrollEffect = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .scroll,
            sceneKey: "B",
            viewport: HTMLBridgeViewportState(scrollY: 140)
        ))
        XCTAssertFalse(scrollEffect.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, "draft:1")
        XCTAssertEqual(engine.currentEditingLayer.drawingData, Data([0x02, 0x03]))
        XCTAssertEqual(engine.layer(for: "draft:1")?.drawingData, Data([0x02, 0x03]))
        XCTAssertEqual(engine.layer(for: "B")?.lastScrollOffset.y ?? -1, 140, accuracy: 1e-6)

        // 当策略为 keepManualUntilExplicitUnlock 时，即使网页切章仍保持草稿层
        engine.manualLayerPolicy = .keepManualUntilExplicitUnlock
        let lockedNavEffect = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "C",
            viewport: HTMLBridgeViewportState(scrollY: 50)
        ))
        XCTAssertFalse(lockedNavEffect.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, "draft:1")
        XCTAssertEqual(engine.lastWebSceneKey, "C")

        // 显式解锁切回网页章节 C
        _ = engine.unlockManualLayerAndFollowWebScene()
        XCTAssertFalse(engine.isManualLayerLocked)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, "C")

        // 默认策略下再次切入草稿层，随后网页真正导航至 D 时跟随切章
        engine.manualLayerPolicy = .followOnWebSceneChange
        engine.switchScene(to: "draft:2")
        XCTAssertTrue(engine.isManualLayerLocked)
        let followNavEffect = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "D",
            viewport: HTMLBridgeViewportState(scrollY: 80)
        ))
        XCTAssertTrue(followNavEffect.didChangeScene)
        XCTAssertFalse(engine.isManualLayerLocked)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, "D")
        XCTAssertEqual(engine.layer(for: "D")?.lastScrollOffset.y ?? -1, 80, accuracy: 1e-6)
    }

    func testBridgeMessageJSONDecodingForInternalStageScroll() throws {
        let rawJSON = """
        {
          "type": "scroll",
          "sceneKey": "nav:sec-1-1-直线的相交",
          "sceneTitle": "1.1 直线的相交",
          "sceneSource": "activeNavigation",
          "viewport": {
            "scrollX": 24,
            "scrollY": 380,
            "containerId": "el:div.stage-scroll[0]",
            "containerRect": { "x": 268, "y": 68, "width": 1098, "height": 904 },
            "contentWidth": 1098,
            "contentHeight": 3200,
            "zoom": 1.25,
            "isDocumentScroll": false,
            "viewportWidth": 1366,
            "viewportHeight": 972
          },
          "features": {
            "hasMath": true,
            "mathCount": 14,
            "interactiveCount": 26,
            "hasInternalScrollContainer": true
          },
          "timestampMs": 1734700000123
        }
        """

        let message = try HTMLBridgeMessage.decode(fromJSONString: rawJSON)
        XCTAssertEqual(message.type, .scroll)
        XCTAssertEqual(message.sceneKey, "nav:sec-1-1-直线的相交")
        XCTAssertEqual(message.sceneSource, .activeNavigation)
        XCTAssertFalse(message.viewport.isDocumentScroll)
        XCTAssertEqual(message.viewport.containerRect, CGRect(x: 268, y: 68, width: 1098, height: 904))
        XCTAssertEqual(message.viewport.scrollY, 380)
        XCTAssertEqual(message.viewport.zoom, 1.25)
        XCTAssertEqual(message.features?.hasInternalScrollContainer, true)
    }

    func testDocumentScrollAndZoomBidirectionalCoordinateTransform() {
        let doc = HTMLCoursewareDocument(title: "第18题与第19题", entryPath: "index.html")
        let viewport = HTMLBridgeViewportState(
            scrollX: 40,
            scrollY: 520,
            containerId: "document",
            containerRect: CGRect(x: 0, y: 0, width: 1200, height: 900),
            contentWidth: 1200,
            contentHeight: 4800,
            zoom: 1.5,
            isDocumentScroll: true,
            viewportWidth: 1200,
            viewportHeight: 900
        )
        let engine = InkAnchorEngine(document: doc, viewportState: viewport)

        let screenPt = CGPoint(x: 300, y: 450)
        let contentPt = engine.screenToContent(screenPt)
        // contentX = 300 / 1.5 + 40 = 240, contentY = 450 / 1.5 + 520 = 820
        XCTAssertEqual(contentPt.x, 240, accuracy: 1e-6)
        XCTAssertEqual(contentPt.y, 820, accuracy: 1e-6)

        let roundTrip = engine.contentToScreen(contentPt)
        XCTAssertEqual(roundTrip.x, screenPt.x, accuracy: 1e-6)
        XCTAssertEqual(roundTrip.y, screenPt.y, accuracy: 1e-6)
    }

    func testInternal100dvhStageContainerCoordinateTransformAndClip() {
        let doc = HTMLCoursewareDocument(title: "相交线与平行线", entryPath: "course.html")
        let stageViewport = HTMLBridgeViewportState(
            scrollX: 0,
            scrollY: 420,
            containerId: "el:div.stage-scroll[0]",
            containerRect: CGRect(x: 268, y: 68, width: 1098, height: 904),
            contentWidth: 1098,
            contentHeight: 2800,
            zoom: 2.0,
            isDocumentScroll: false,
            viewportWidth: 1366,
            viewportHeight: 972
        )
        let engine = InkAnchorEngine(document: doc, viewportState: stageViewport)

        // 位于舞台内部的点
        let screenPoint = CGPoint(x: 468, y: 268) // 相对舞台左上角 (200, 200)
        XCTAssertTrue(engine.isScreenPointInActiveContainer(screenPoint))
        XCTAssertFalse(engine.isScreenPointInActiveContainer(CGPoint(x: 100, y: 268))) // 在侧边栏内

        let contentPoint = engine.screenToContent(screenPoint)
        // (468 - 268) / 2 + 0 = 100; (268 - 68) / 2 + 420 = 520
        XCTAssertEqual(contentPoint.x, 100, accuracy: 1e-6)
        XCTAssertEqual(contentPoint.y, 520, accuracy: 1e-6)

        let backToScreen = engine.contentToScreen(contentPoint)
        XCTAssertEqual(backToScreen.x, screenPoint.x, accuracy: 1e-6)
        XCTAssertEqual(backToScreen.y, screenPoint.y, accuracy: 1e-6)

        let rect = CGRect(x: 368, y: 168, width: 200, height: 100)
        let contentRect = engine.screenRectToContent(rect)
        XCTAssertEqual(contentRect.origin.x, 50, accuracy: 1e-6)
        XCTAssertEqual(contentRect.origin.y, 470, accuracy: 1e-6)
        XCTAssertEqual(contentRect.size.width, 100, accuracy: 1e-6)
        XCTAssertEqual(contentRect.size.height, 50, accuracy: 1e-6)
    }

    func testMultiSceneLayerIsolationAndGlobalBlackboardSwitch() {
        let doc = HTMLCoursewareDocument(
            title: "高一数学压轴讲义",
            entryPath: "index.html",
            activeSceneKey: "nav:q18"
        )
        var engine = InkAnchorEngine(document: doc)

        let q18Drawing = Data([0xAA, 0xBB, 0xCC])
        let q18Tape = TapeAnnotation(rect: CGRect(x: 40, y: 80, width: 160, height: 30), label: "偶函数定义")
        let q18Text = TextAnnotation(rect: CGRect(x: 40, y: 140, width: 200, height: 40), text: "注意定义域对称")
        let q18Card = PinnedAICard(
            rect: CGRect(x: 420, y: 120, width: 320, height: 240),
            title: "极值求解",
            recognizedExpressionLatex: "f(x)=a\\cdot 3^{x+1}",
            finalAnswerLatex: "a=\\frac{1}{3}",
            renderedHTML: "<html></html>"
        )

        engine.updateDrawingData(q18Drawing)
        engine.upsertTape(q18Tape)
        engine.upsertTextBox(q18Text)
        engine.upsertPinnedAICard(q18Card)

        // 切换到第 19 题，图层完全独立
        let msgQ19 = HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "nav:q19",
            sceneTitle: "第 19 题",
            sceneSource: .activeNavigation,
            viewport: HTMLBridgeViewportState(scrollX: 0, scrollY: 120, viewportWidth: 1200, viewportHeight: 900)
        )
        let effect = engine.apply(bridgeMessage: msgQ19)
        XCTAssertTrue(effect.didChangeScene)
        XCTAssertEqual(effect.previousSceneKey, "nav:q18")
        XCTAssertEqual(effect.currentSceneKey, "nav:q19")
        XCTAssertTrue(engine.currentEditingLayer.isEmpty)

        let q19Drawing = Data([0x11, 0x22])
        engine.updateDrawingData(q19Drawing)
        XCTAssertEqual(engine.currentEditingLayer.drawingData, q19Drawing)

        // 开启「全局悬浮黑板层」：不随滚动移动，且不影响底层章节笔迹
        XCTAssertTrue(engine.toggleGlobalBlackboard())
        let blackboardData = Data([0xFF, 0xEE])
        engine.updateDrawingData(blackboardData)
        XCTAssertEqual(engine.currentTransform().contentToScreen, .identity)
        XCTAssertEqual(engine.screenToContent(CGPoint(x: 500, y: 300)), CGPoint(x: 500, y: 300))
        XCTAssertEqual(engine.currentEditingLayer.drawingData, blackboardData)

        // 关闭全局悬浮黑板层并切回第 18 题：所有原图层数据完整恢复
        engine.setGlobalBlackboardActive(false)
        let restored = engine.switchScene(to: "nav:q18")
        XCTAssertEqual(restored.drawingData, q18Drawing)
        XCTAssertEqual(restored.tapes.count, 1)
        XCTAssertEqual(restored.textBoxes.count, 1)
        XCTAssertEqual(restored.pinnedAICards.count, 1)
        XCTAssertEqual(engine.layer(for: "nav:q19")?.drawingData, q19Drawing)
        XCTAssertEqual(engine.document.globalBlackboardLayer.drawingData, blackboardData)
    }

    // MARK: - 原生 WKWebView.scrollView 联合缩放/滚动与裁剪安全单测

    func testNativeWebViewTransformZoom24xDrawThenZoomBackTo1xZeroDrift() {
        let viewportBounds = CGRect(x: 0, y: 0, width: 1366, height: 972)
        // 文档滚动模式：先放大至 2.4x 并平移至 (480, 720)
        let docViewport = HTMLBridgeViewportState(
            scrollX: 200,
            scrollY: 300,
            containerId: "document",
            containerRect: viewportBounds,
            zoom: 2.4,
            isDocumentScroll: true,
            viewportWidth: 1366,
            viewportHeight: 972
        )
        let t24 = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: docViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 2.4,
            nativeContentOffset: CGPoint(x: 480, y: 720),
            cachedBaseContainerRect: nil,
            viewportBounds: viewportBounds
        )
        let screenPointAt24 = CGPoint(x: 600, y: 420)
        let contentPoint = screenPointAt24.applying(t24.screenToContent)
        // content = ((600 + 480) / 2.4, (420 + 720) / 2.4) = (450, 475)
        XCTAssertEqual(contentPoint.x, 450, accuracy: 1e-5)
        XCTAssertEqual(contentPoint.y, 475, accuracy: 1e-5)

        // 缩回 1.0x 且滚动归零：屏幕落点必须精确回到 (450, 475)，零跳变零漂移
        let t10 = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: docViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 1.0,
            nativeContentOffset: .zero,
            cachedBaseContainerRect: nil,
            viewportBounds: viewportBounds
        )
        let screenAt10 = contentPoint.applying(t10.contentToScreen)
        XCTAssertEqual(screenAt10.x, 450, accuracy: 1e-5)
        XCTAssertEqual(screenAt10.y, 475, accuracy: 1e-5)
        // 再次放大回 2.4x 原偏移：精确回到 (600, 420)
        let roundTrip24 = contentPoint.applying(t24.contentToScreen)
        XCTAssertEqual(roundTrip24.x, screenPointAt24.x, accuracy: 1e-5)
        XCTAssertEqual(roundTrip24.y, screenPointAt24.y, accuracy: 1e-5)
    }

    func testNativeWebViewTransformDrawAt1xThenZoomTo24xLocksOntoTarget() {
        let viewportBounds = CGRect(x: 0, y: 0, width: 1366, height: 972)
        let baseStage = CGRect(x: 268, y: 68, width: 1098, height: 904)
        let stageViewport = HTMLBridgeViewportState(
            scrollX: 0,
            scrollY: 0,
            containerId: "el:div.stage-scroll[0]",
            containerRect: baseStage,
            zoom: 1.0,
            isDocumentScroll: false,
            viewportWidth: 1366,
            viewportHeight: 972
        )

        // 1.0x 在屏幕 (568, 368) 落笔 -> 内容坐标 (300, 300)
        let t1 = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: stageViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 1.0,
            nativeContentOffset: .zero,
            cachedBaseContainerRect: baseStage,
            viewportBounds: viewportBounds
        )
        let contentPt = CGPoint(x: 568, y: 368).applying(t1.screenToContent)
        XCTAssertEqual(contentPt.x, 300, accuracy: 1e-5)
        XCTAssertEqual(contentPt.y, 300, accuracy: 1e-5)

        // 捏合放大至 2.4x、滚动偏移 (640, 320)：页面同一点 (568, 368) 在屏幕的新位置为 (568 * 2.4 - 640, 368 * 2.4 - 320)
        let t24 = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: stageViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 2.4,
            nativeContentOffset: CGPoint(x: 640, y: 320),
            cachedBaseContainerRect: baseStage,
            viewportBounds: viewportBounds
        )
        let screenAt24 = contentPt.applying(t24.contentToScreen)
        XCTAssertEqual(screenAt24.x, 568 * 2.4 - 640, accuracy: 1e-5)
        XCTAssertEqual(screenAt24.y, 368 * 2.4 - 320, accuracy: 1e-5)
        // 验证矩阵互逆
        let inverseCheck = screenAt24.applying(t24.screenToContent)
        XCTAssertEqual(inverseCheck.x, contentPt.x, accuracy: 1e-5)
        XCTAssertEqual(inverseCheck.y, contentPt.y, accuracy: 1e-5)
    }

    func testNativeWebViewTransformZoom2xCombinedWithInternalScroll() {
        let viewportBounds = CGRect(x: 0, y: 0, width: 1366, height: 972)
        let baseStage = CGRect(x: 268, y: 68, width: 1098, height: 904)
        // 缩放期间浏览器上报的 containerRect 可能是畸变值，cachedBaseContainerRect 必须优先生效
        let distortedRect = CGRect(x: 10, y: 10, width: 500, height: 400)
        let stageViewport = HTMLBridgeViewportState(
            scrollX: 30,
            scrollY: 220,
            containerId: "el:div.stage-scroll[0]",
            containerRect: distortedRect,
            zoom: 2.0,
            isDocumentScroll: false,
            viewportWidth: 1366,
            viewportHeight: 972
        )

        let t = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: stageViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 2.0,
            nativeContentOffset: CGPoint(x: 400, y: 120),
            cachedBaseContainerRect: baseStage,
            viewportBounds: viewportBounds
        )

        // content (130, 320):
        // screenX = (130 + 268 - 30) * 2 - 400 = 368 * 2 - 400 = 336
        // screenY = (320 + 68 - 220) * 2 - 120 = 168 * 2 - 120 = 216
        let contentPt = CGPoint(x: 130, y: 320)
        let screenPt = contentPt.applying(t.contentToScreen)
        XCTAssertEqual(screenPt.x, 336, accuracy: 1e-5)
        XCTAssertEqual(screenPt.y, 216, accuracy: 1e-5)

        let recovered = screenPt.applying(t.screenToContent)
        XCTAssertEqual(recovered.x, contentPt.x, accuracy: 1e-5)
        XCTAssertEqual(recovered.y, contentPt.y, accuracy: 1e-5)

        // 水平与垂直均存在滚动：裁剪框应与放大平移后的舞台矩形相交于 viewportBounds
        // left = max(0, 268*2 - 400) = 136, right = min(1366, 1366*2 - 400) = 1366
        // top = max(0, 68*2 - 120) = 16, bottom = min(972, 972*2 - 120) = 972
        XCTAssertEqual(t.visibleContainerClipRect.origin.x, 136, accuracy: 1e-5)
        XCTAssertEqual(t.visibleContainerClipRect.origin.y, 16, accuracy: 1e-5)
        XCTAssertEqual(t.visibleContainerClipRect.size.width, 1230, accuracy: 1e-5)
        XCTAssertEqual(t.visibleContainerClipRect.size.height, 956, accuracy: 1e-5)
    }

    func testNativeWebViewTransformDocumentScrollDoesNotDoubleApplyBridgeScroll() {
        let viewportBounds = CGRect(x: 0, y: 0, width: 1366, height: 972)
        // JS 上报了 scrollX=150, scrollY=800，原生 scrollView 也有 contentOffset=(300, 1600) @ 2x
        let docViewport = HTMLBridgeViewportState(
            scrollX: 150,
            scrollY: 800,
            containerId: "document",
            containerRect: viewportBounds,
            zoom: 2.0,
            isDocumentScroll: true,
            viewportWidth: 1366,
            viewportHeight: 972
        )
        let t = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: docViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 2.0,
            nativeContentOffset: CGPoint(x: 300, y: 1600),
            cachedBaseContainerRect: nil,
            viewportBounds: viewportBounds
        )

        // 绝不双倍叠加 viewport.scrollX/Y：content(250, 900) -> (250*2 - 300, 900*2 - 1600) = (200, 200)
        let mapped = CGPoint(x: 250, y: 900).applying(t.contentToScreen)
        XCTAssertEqual(mapped.x, 200, accuracy: 1e-5)
        XCTAssertEqual(mapped.y, 200, accuracy: 1e-5)
        XCTAssertEqual(t.visibleContainerClipRect, .zero)
    }

    func testNativeWebViewTransformNoClipWhenUnscrolledAndLowerHalfSafeWhenZoomed() {
        let viewportBounds = CGRect(x: 0, y: 0, width: 1366, height: 972)
        let baseStage = CGRect(x: 268, y: 68, width: 1098, height: 904)

        // 1. 100dvh 页面放大至 2.4x 但未滚动内部容器（sx=0, sy=0）：visibleContainerClipRect 必须为 .zero（绝不裁切下半屏/侧边栏/标题）
        let unscrolledViewport = HTMLBridgeViewportState(
            scrollX: 0,
            scrollY: 0,
            containerId: "el:div.stage-scroll[0]",
            containerRect: baseStage,
            zoom: 2.4,
            isDocumentScroll: false,
            viewportWidth: 1366,
            viewportHeight: 972
        )
        let tUnscrolled = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: unscrolledViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 2.4,
            nativeContentOffset: CGPoint(x: 500, y: 900),
            cachedBaseContainerRect: baseStage,
            viewportBounds: viewportBounds
        )
        XCTAssertEqual(tUnscrolled.visibleContainerClipRect, .zero)

        // 2. 仅垂直滚动内部容器（sx=0, sy=300）且放大至 2.4x 移至下半屏：水平全宽放行，下半屏点 (800, 880) 严格位于裁剪框内不消失
        let scrolledYViewport = HTMLBridgeViewportState(
            scrollX: 0,
            scrollY: 300,
            containerId: "el:div.stage-scroll[0]",
            containerRect: baseStage,
            zoom: 2.4,
            isDocumentScroll: false,
            viewportWidth: 1366,
            viewportHeight: 972
        )
        let tScrolledY = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: scrolledYViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 2.4,
            nativeContentOffset: CGPoint(x: 200, y: 900),
            cachedBaseContainerRect: baseStage,
            viewportBounds: viewportBounds
        )
        // top = max(0, 68 * 2.4 - 900) = 0, bottom = min(972, 972 * 2.4 - 900) = 972
        XCTAssertEqual(tScrolledY.visibleContainerClipRect, CGRect(x: 0, y: 0, width: 1366, height: 972))
        XCTAssertTrue(tScrolledY.visibleContainerClipRect.contains(CGPoint(x: 800, y: 880)))

        // 3. 全局悬浮黑板模式始终为 identity + .zero
        let tBlackboard = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: scrolledYViewport,
            isGlobalBlackboard: true,
            nativeZoomScale: 2.4,
            nativeContentOffset: CGPoint(x: 200, y: 900),
            cachedBaseContainerRect: baseStage,
            viewportBounds: viewportBounds
        )
        XCTAssertEqual(tBlackboard.contentToScreen, .identity)
        XCTAssertEqual(tBlackboard.screenToContent, .identity)
        XCTAssertEqual(tBlackboard.visibleContainerClipRect, .zero)
        XCTAssertTrue(tBlackboard.isGlobalBlackboard)
    }

    // MARK: - N8 章节身份解耦与 Stage Manager pageZoom 零漂移单测

    func testN8SameSceneScrollDoesNotMigrateOrRelocateV2LayerWithDisplayTitle() {
        var engine = InkAnchorEngine(document: HTMLCoursewareDocument(title: "Demo", entryPath: "index.html"))
        var msg = HTMLBridgeMessage(
            type: .ready,
            sceneKey: "hash:q%2F1",
            sceneTitle: "Intro",
            sceneSource: .hash,
            rawSceneId: "q/1",
            legacySceneKey: "hash:q-1"
        )
        engine.apply(bridgeMessage: msg)
        engine.updateDrawingData(Data([42]))

        // 同章滚动绝不可把 v2 图层按可见标题 "Intro" 误判为旧版碰撞而搬迁至 hash:Intro
        msg.type = .scroll
        msg.viewport.scrollY = 100
        let effect = engine.apply(bridgeMessage: msg)
        XCTAssertFalse(effect.didChangeScene)
        XCTAssertEqual(effect.previousSceneKey, "hash:q%2F1")
        XCTAssertEqual(effect.currentSceneKey, "hash:q%2F1")
        XCTAssertEqual(engine.currentEditingLayer.drawingData, Data([42]))
        XCTAssertEqual(engine.currentEditingLayer.sourceSceneIdentity, "q/1")
        XCTAssertEqual(engine.currentEditingLayer.layerSchemaVersion, 2)
        XCTAssertNil(engine.layer(for: "hash:Intro"))
    }

    func testN8ThreeChaptersSharingIntroTitleRemainIsolatedAndLegacyConflictKeysNeverOverwrite() {
        // 1. 三个新章标题全为 "Intro"，顺序落笔并滚动，三份标记全部独立保留在各自键下
        var engine = InkAnchorEngine(document: HTMLCoursewareDocument(title: "Demo", entryPath: "index.html"))
        for i in 1...3 {
            let key = "hash:chapter\(i)"
            var m = HTMLBridgeMessage(
                type: .sceneChange,
                sceneKey: key,
                sceneTitle: "Intro",
                sceneSource: .hash,
                rawSceneId: "chapter\(i)",
                legacySceneKey: key
            )
            let enterEffect = engine.apply(bridgeMessage: m)
            XCTAssertTrue(enterEffect.didChangeScene)
            engine.updateDrawingData(Data([UInt8(i)]))

            m.type = .scroll
            m.viewport.scrollY = 80
            let scrollEffect = engine.apply(bridgeMessage: m)
            XCTAssertFalse(scrollEffect.didChangeScene)
        }

        let nonEmpty = engine.document.layers
            .filter { !$0.value.drawingData.isEmpty }
            .mapValues { Array($0.drawingData) }
        XCTAssertEqual(nonEmpty, [
            "hash:chapter1": [1],
            "hash:chapter2": [2],
            "hash:chapter3": [3]
        ])

        // 2. 即便是真正的旧版 v1 冲突搬迁，多次冲突也必须递增唯一键，绝不覆盖前一个冲突副本
        let v1ConflictDoc = HTMLCoursewareDocument(
            title: "Legacy Conflict",
            entryPath: "index.html",
            activeSceneKey: "hash:chapter1",
            layers: [
                "hash:Intro": HTMLSceneLayerState(sceneKey: "hash:Intro", sceneTitle: "Intro", drawingData: Data([0x01]), sourceSceneIdentity: nil, layerSchemaVersion: 1),
                "hash:chapter2": HTMLSceneLayerState(sceneKey: "hash:chapter2", sceneTitle: "Intro", drawingData: Data([0x02]), sourceSceneIdentity: nil, layerSchemaVersion: 1),
                "hash:chapter3": HTMLSceneLayerState(sceneKey: "hash:chapter3", sceneTitle: "Intro", drawingData: Data([0x03]), sourceSceneIdentity: nil, layerSchemaVersion: 1)
            ]
        )
        var conflictEngine = InkAnchorEngine(document: v1ConflictDoc)
        _ = conflictEngine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "hash:chapter2",
            sceneTitle: "Chapter 2",
            sceneSource: .hash,
            rawSceneId: "chapter2",
            legacySceneKey: "hash:chapter2"
        ))
        _ = conflictEngine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: "hash:chapter3",
            sceneTitle: "Chapter 3",
            sceneSource: .hash,
            rawSceneId: "chapter3",
            legacySceneKey: "hash:chapter3"
        ))
        XCTAssertEqual(conflictEngine.layer(for: "hash:Intro")?.drawingData, Data([0x01]))
        XCTAssertEqual(conflictEngine.layer(for: "legacy-conflict:hash:Intro")?.drawingData, Data([0x02]))
        XCTAssertEqual(conflictEngine.layer(for: "legacy-conflict:hash:Intro#2")?.drawingData, Data([0x03]))
    }

    func testNativeWebViewTransformWithStageManagerPageZoomAndDocumentReferenceViewportWidth() throws {
        let viewportBounds = CGRect(x: 0, y: 0, width: 960, height: 720)
        // 文档滚动模式：Stage Manager 缩小窗口至 pageZoom = 0.75，同时捏合放大 nativeZoomScale = 2.0 -> 综合倍率 S = 1.5
        let docViewport = HTMLBridgeViewportState(
            scrollX: 0,
            scrollY: 0,
            containerId: "document",
            containerRect: viewportBounds,
            zoom: 1.0,
            isDocumentScroll: true,
            viewportWidth: 960,
            viewportHeight: 720
        )
        let tDoc = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: docViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 2.0,
            nativeContentOffset: CGPoint(x: 150, y: 300),
            cachedBaseContainerRect: nil,
            viewportBounds: viewportBounds,
            pageZoom: 0.75
        )
        // S = 2.0 * 0.75 = 1.5; content(200, 400) -> screen(200 * 1.5 - 150, 400 * 1.5 - 300) = (150, 300)
        let docScreen = CGPoint(x: 200, y: 400).applying(tDoc.contentToScreen)
        XCTAssertEqual(docScreen.x, 150, accuracy: 1e-5)
        XCTAssertEqual(docScreen.y, 300, accuracy: 1e-5)
        let docRecovered = docScreen.applying(tDoc.screenToContent)
        XCTAssertEqual(docRecovered.x, 200, accuracy: 1e-5)
        XCTAssertEqual(docRecovered.y, 400, accuracy: 1e-5)

        // 100dvh 内部舞台：pageZoom = 0.8, nativeZoomScale = 1.0, scrollY = 100
        let baseStage = CGRect(x: 200, y: 50, width: 1000, height: 800)
        let stageViewport = HTMLBridgeViewportState(
            scrollX: 0,
            scrollY: 100,
            containerId: "el:div.stage-scroll[0]",
            containerRect: baseStage,
            zoom: 1.0,
            isDocumentScroll: false,
            viewportWidth: 960,
            viewportHeight: 720
        )
        let tStage = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: stageViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 1.0,
            nativeContentOffset: .zero,
            cachedBaseContainerRect: baseStage,
            viewportBounds: viewportBounds,
            pageZoom: 0.8
        )
        // S = 0.8; content(100, 200) -> screen((100 + 200) * 0.8, (200 + 50 - 100) * 0.8) = (240, 120)
        let stageScreen = CGPoint(x: 100, y: 200).applying(tStage.contentToScreen)
        XCTAssertEqual(stageScreen.x, 240, accuracy: 1e-5)
        XCTAssertEqual(stageScreen.y, 120, accuracy: 1e-5)
        // clipRect top = 50 * 0.8 = 40, bottom = min(720, 850 * 0.8) = 680
        XCTAssertEqual(tStage.visibleContainerClipRect.minY, 40, accuracy: 1e-5)
        XCTAssertEqual(tStage.visibleContainerClipRect.maxY, 680, accuracy: 1e-5)

        // HTMLCoursewareDocument.referenceViewportWidth 编解码与向后兼容
        let docWithRef = HTMLCoursewareDocument(
            title: "窗口化锚定课件",
            entryPath: "index.html",
            referenceViewportWidth: 1366.0
        )
        let encoded = try JSONEncoder().encode(docWithRef)
        let decoded = try JSONDecoder().decode(HTMLCoursewareDocument.self, from: encoded)
        XCTAssertEqual(decoded.referenceViewportWidth, 1366.0)

        let legacyDocJSON = Data(#"{"title":"旧文档","entryPath":"index.html"}"#.utf8)
        let decodedLegacyDoc = try JSONDecoder().decode(HTMLCoursewareDocument.self, from: legacyDocJSON)
        XCTAssertNil(decodedLegacyDoc.referenceViewportWidth)
    }

    func testCompositeSubTabSceneIsolationAndFirstTabLegacyNoteMigration() throws {
        // 验证桥接脚本包含核心多栏/折叠监听与子题组合识别能力，且仍保持零 DOM 副作用
        let js = InkHTMLBridgeScript.source
        XCTAssertTrue(js.contains("ResizeObserver"))
        XCTAssertTrue(js.contains("extractPrimaryNavigationToken"))
        XCTAssertTrue(js.contains("extractInPageSubTabToken"))
        XCTAssertTrue(js.contains("'__tab:'"))
        XCTAssertFalse(js.contains(".setAttribute("))
        XCTAssertFalse(js.contains(".appendChild("))
        XCTAssertFalse(js.contains(".classList.add("))

        let legacyChapterKey = "nav:题型三-二次函数与几何最值"
        let firstTabKey = "nav:题型三-二次函数与几何最值__tab:例题"
        let variant1Key = "nav:题型三-二次函数与几何最值__tab:变式3-1"
        let variant2Key = "nav:题型三-二次函数与几何最值__tab:变式3-2"

        let legacyAnchor = HTMLScrollAnchor(containerId: "id:left-pane", origin: CGPoint(x: 260, y: 52))
        let legacyTape = TapeAnnotation(rect: CGRect(x: 300, y: 120, width: 140, height: 28), label: "二次函数顶点式")
        let legacyText = TextAnnotation(rect: CGRect(x: 320, y: 180, width: 160, height: 40), text: "先求对称轴")
        let legacyDrawing = Data([0xE1, 0xE2, 0xE3, 0xE4])

        // 模拟用户 iPad 原本在旧单层 nav:<chapter> 写下的历史笔记
        let legacyLayer = HTMLSceneLayerState(
            sceneKey: legacyChapterKey,
            sceneTitle: "题型三：二次函数与几何最值",
            drawingData: legacyDrawing,
            tapes: [legacyTape],
            textBoxes: [legacyText],
            scrollAnchors: ["0": legacyAnchor],
            lastScrollOffset: CGPoint(x: 0, y: 95)
        )
        let doc = HTMLCoursewareDocument(
            title: "二次函数综合",
            entryPath: "index.html",
            activeSceneKey: legacyChapterKey,
            layers: [legacyChapterKey: legacyLayer]
        )
        var engine = InkAnchorEngine(document: doc)

        // 1. 若用户先切到第 2 个子标签 [变式3-1]（legacySceneKey == nil）：绝不能抢走旧单层历史笔记！
        let toVariant1 = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: variant1Key,
            sceneTitle: "题型三：二次函数与几何最值 · 变式3-1",
            sceneSource: .activeNavigation,
            rawSceneId: "题型三：二次函数与几何最值 / 变式3-1",
            legacySceneKey: nil,
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertTrue(toVariant1.didChangeScene)
        XCTAssertTrue(engine.currentEditingLayer.isEmpty)
        XCTAssertEqual(engine.layer(for: legacyChapterKey)?.drawingData, legacyDrawing)
        let variant1Ink = Data([0x31, 0x01])
        engine.updateDrawingData(variant1Ink)

        // 2. 切到第 3 个子标签 [变式3-2]（legacySceneKey == nil）：同样干净隔离
        let toVariant2 = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: variant2Key,
            sceneTitle: "题型三：二次函数与几何最值 · 变式3-2",
            sceneSource: .activeNavigation,
            rawSceneId: "题型三：二次函数与几何最值 / 变式3-2",
            legacySceneKey: nil,
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertTrue(toVariant2.didChangeScene)
        XCTAssertTrue(engine.currentEditingLayer.isEmpty)
        let variant2Ink = Data([0x32, 0x02])
        engine.updateDrawingData(variant2Ink)

        // 3. 回到第 1 个子标签 [例题]（携带 legacySceneKey = nav:<chapter>）：无损承接原历史笔记与全部 scrollAnchors！
        let toExample = engine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .sceneChange,
            sceneKey: firstTabKey,
            sceneTitle: "题型三：二次函数与几何最值 · 例题",
            sceneSource: .activeNavigation,
            rawSceneId: "题型三：二次函数与几何最值 / 例题",
            legacySceneKey: legacyChapterKey,
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertTrue(toExample.didChangeScene)
        XCTAssertEqual(engine.currentEditingLayer.sceneKey, firstTabKey)
        XCTAssertEqual(engine.currentEditingLayer.drawingData, legacyDrawing)
        XCTAssertEqual(engine.currentEditingLayer.tapes, [legacyTape])
        XCTAssertEqual(engine.currentEditingLayer.textBoxes, [legacyText])
        XCTAssertEqual(engine.currentEditingLayer.scrollAnchors["0"], legacyAnchor)
        XCTAssertNil(engine.layer(for: legacyChapterKey))

        // 三个子题图层严格隔离互不干扰
        XCTAssertEqual(engine.layer(for: variant1Key)?.drawingData, variant1Ink)
        XCTAssertEqual(engine.layer(for: variant2Key)?.drawingData, variant2Ink)

        // 4. 验证 hash: 路由带 __tab: 首标签也能安全承接旧单层 hash:<id> 笔记，且绝不覆盖已有新层
        let oldHashKey = "hash:chapter3"
        let hashFirstTab = "hash:chapter3__tab:例题"
        let hashDoc = HTMLCoursewareDocument(
            title: "Hash 分题",
            entryPath: "index.html",
            activeSceneKey: oldHashKey,
            layers: [oldHashKey: HTMLSceneLayerState(sceneKey: oldHashKey, drawingData: Data([0x77, 0x88]))]
        )
        var hashEngine = InkAnchorEngine(document: hashDoc)
        let migratedHash = hashEngine.apply(bridgeMessage: HTMLBridgeMessage(
            type: .ready,
            sceneKey: hashFirstTab,
            sceneTitle: "第三章 · 例题",
            sceneSource: .hash,
            rawSceneId: "chapter3 / 例题",
            legacySceneKey: oldHashKey,
            viewport: HTMLBridgeViewportState()
        ))
        XCTAssertTrue(migratedHash.didChangeScene)
        XCTAssertEqual(hashEngine.currentEditingLayer.drawingData, Data([0x77, 0x88]))
        XCTAssertNil(hashEngine.layer(for: oldHashKey))
    }

    func testExtractContextBridgeCapabilitiesAndZeroMutation() {
        let js = InkHTMLBridgeScript.source
        XCTAssertTrue(js.contains("window.__inkBridgeExtractContext = function (captureRect, inkMarks)"))
        XCTAssertTrue(js.contains("var EXTRACT_CONTEXT_MAX_CHARS = 6000;"))
        XCTAssertTrue(js.contains(#"annotation[encoding="application/x-tex"]"#))
        XCTAssertTrue(js.contains("data-latex"))
        XCTAssertTrue(js.contains("mjx-assistive-mml"))
        XCTAssertTrue(js.contains("targetElements:"))
        XCTAssertTrue(js.contains("visibleOutline:"))
        XCTAssertTrue(js.contains("interactiveState:"))
        XCTAssertTrue(js.contains("inkDomMatches:"))
        XCTAssertTrue(js.contains("trimContextToBudget"))
        // 严格确认零 DOM 写入副作用
        XCTAssertFalse(js.contains(".setAttribute("))
        XCTAssertFalse(js.contains(".appendChild("))
        XCTAssertFalse(js.contains(".classList.add("))
    }

    func testNativeWebViewTransformZoomOutBounceAndRightMarginZeroDrift() {
        let viewportBounds = CGRect(x: 0, y: 0, width: 960, height: 720)
        let docViewport = HTMLBridgeViewportState(
            scrollX: 0,
            scrollY: 0,
            containerId: "document",
            containerRect: viewportBounds,
            contentWidth: 960,
            contentHeight: 2400,
            zoom: 1.0,
            isDocumentScroll: true,
            viewportWidth: 960,
            viewportHeight: 720
        )

        // 1. 1.0x 右侧边缘落笔（x=950, y=220）与页面中心点（x=480, y=360）
        let t10 = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: docViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 1.0,
            nativeContentOffset: .zero,
            cachedBaseContainerRect: nil,
            viewportBounds: viewportBounds
        )
        let rightEdgeContent = CGPoint(x: 950, y: 220).applying(t10.screenToContent)
        let centerContent = CGPoint(x: 480, y: 360).applying(t10.screenToContent)
        XCTAssertEqual(rightEdgeContent, CGPoint(x: 950, y: 220))
        XCTAssertTrue(t10.visibleContainerClipRect.isEmpty, "文档滚动模式不应误设左右裁剪框")

        // 2. 双指缩小至 0.585x 伴负偏置（-114, -80，对应缩小态居中/弹性回弹呈现层几何）
        let tZoomOut = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: docViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 0.585,
            nativeContentOffset: CGPoint(x: -114, y: -80),
            cachedBaseContainerRect: nil,
            viewportBounds: viewportBounds
        )
        let rightEdgeZoomedOut = rightEdgeContent.applying(tZoomOut.contentToScreen)
        let centerZoomedOut = centerContent.applying(tZoomOut.contentToScreen)
        XCTAssertEqual(rightEdgeZoomedOut.x, 950 * 0.585 + 114, accuracy: 1e-4)
        XCTAssertEqual(rightEdgeZoomedOut.y, 220 * 0.585 + 80, accuracy: 1e-4)
        XCTAssertEqual(centerZoomedOut.x, 480 * 0.585 + 114, accuracy: 1e-4)
        XCTAssertEqual(centerZoomedOut.y, 360 * 0.585 + 80, accuracy: 1e-4)
        // 往返变换零误差
        let roundTrip = rightEdgeZoomedOut.applying(tZoomOut.screenToContent)
        XCTAssertEqual(roundTrip.x, rightEdgeContent.x, accuracy: 1e-4)
        XCTAssertEqual(roundTrip.y, rightEdgeContent.y, accuracy: 1e-4)

        // 3. 放大至 1.6x 并滚动（320, 140）：右侧边距点严格按比例对齐且往返零误差
        let tZoomIn = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: docViewport,
            isGlobalBlackboard: false,
            nativeZoomScale: 1.6,
            nativeContentOffset: CGPoint(x: 320, y: 140),
            cachedBaseContainerRect: nil,
            viewportBounds: viewportBounds
        )
        let rightEdgeZoomedIn = rightEdgeContent.applying(tZoomIn.contentToScreen)
        XCTAssertEqual(rightEdgeZoomedIn.x, 950 * 1.6 - 320, accuracy: 1e-4)
        XCTAssertEqual(rightEdgeZoomedIn.y, 220 * 1.6 - 140, accuracy: 1e-4)
        let roundTripIn = rightEdgeZoomedIn.applying(tZoomIn.screenToContent)
        XCTAssertEqual(roundTripIn.x, rightEdgeContent.x, accuracy: 1e-4)
        XCTAssertEqual(roundTripIn.y, rightEdgeContent.y, accuracy: 1e-4)
    }

    func testNativeWebViewTransformFullZoomSpectrumAndGPUDeltaCompositionInvariance() {
        let viewportBounds = CGRect(x: 0, y: 0, width: 1280, height: 960)
        let docViewport = HTMLBridgeViewportState(
            scrollX: 0,
            scrollY: 0,
            containerId: "document",
            containerRect: viewportBounds,
            contentWidth: 1280,
            contentHeight: 3600,
            zoom: 1.0,
            isDocumentScroll: true,
            viewportWidth: 1280,
            viewportHeight: 960
        )

        let sampleContentPoints: [CGPoint] = [
            CGPoint(x: 146, y: 274),   // 左侧按钮
            CGPoint(x: 624, y: 536),   // 中部坐标轴中心
            CGPoint(x: 1058, y: 495),  // 右侧双曲线
            CGPoint(x: 1220, y: 2450)  // 底部跨屏内容
        ]

        // 模拟完整用户操作序列：1x -> 放大 1.6x -> 放大 2.8x 带滚动 -> 缩小 0.561x 回弹中 -> 0.719x -> 0.971x -> 回归 1.0x
        let states: [(zoom: CGFloat, offset: CGPoint, pageZoom: CGFloat)] = [
            (1.0, .zero, 1.0),
            (1.6, CGPoint(x: 340, y: 520), 1.0),
            (2.8, CGPoint(x: 980, y: 1640), 1.0),
            (0.561, CGPoint(x: -226, y: -112), 1.0),
            (0.719, CGPoint(x: -142, y: -73), 1.0),
            (0.971, CGPoint(x: -17, y: -9), 1.0),
            (1.0, CGPoint(x: 0, y: 480), 1.0),
            (2.2, CGPoint(x: 410, y: 890), 0.75)
        ]

        var settledTransform = CGAffineTransform.identity
        for state in states {
            let t = InkAnchorEngine.computeNativeWebViewTransform(
                viewport: docViewport,
                isGlobalBlackboard: false,
                nativeZoomScale: state.zoom,
                nativeContentOffset: state.offset,
                cachedBaseContainerRect: nil,
                viewportBounds: viewportBounds,
                pageZoom: state.pageZoom
            )
            let delta = settledTransform.inverted().concatenating(t.contentToScreen)
            let effectiveScale = state.zoom * state.pageZoom

            for pt in sampleContentPoints {
                let directScreen = pt.applying(t.contentToScreen)
                XCTAssertEqual(directScreen.x, pt.x * effectiveScale - state.offset.x, accuracy: 1e-4)
                XCTAssertEqual(directScreen.y, pt.y * effectiveScale - state.offset.y, accuracy: 1e-4)

                // GPU 增量仿射变换必须与全量矢量重绘逐像素等价
                let viaGPUDelta = pt.applying(settledTransform).applying(delta)
                XCTAssertEqual(viaGPUDelta.x, directScreen.x, accuracy: 1e-4)
                XCTAssertEqual(viaGPUDelta.y, directScreen.y, accuracy: 1e-4)

                // 逆变换无损还原
                let recovered = directScreen.applying(t.screenToContent)
                XCTAssertEqual(recovered.x, pt.x, accuracy: 1e-4)
                XCTAssertEqual(recovered.y, pt.y, accuracy: 1e-4)
            }
            settledTransform = t.contentToScreen
        }
    }
}
