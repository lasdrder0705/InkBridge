import XCTest
import InkBridgeKit
import InkBridgeAuthoring
@testable import OwlLuna

@MainActor
final class ShelfStagingTests: XCTestCase {
    private func writeInklab(
        directory: URL,
        id: String,
        name: String,
        html: String,
        chatID: String,
        chatTitle: String,
        updatedMs: Double,
        notebook: String? = nil,
        revision: String? = nil,
        blank: Bool = false
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var headerObject: [String: Any] = [
            "id": id,
            "name": name,
            "updated": updatedMs
        ]
        if let notebook { headerObject["notebook"] = notebook }
        if let revision { headerObject["revision"] = revision }

        let chatItems: [[String: Any]] = blank ? [] : [
            ["role": "user", "text": chatTitle],
            ["role": "assistant", "text": "已生成互动课件。", "status": "ok"]
        ]
        let payloadObject: [String: Any] = [
            "format": 2,
            "id": id,
            "name": name,
            "example": false,
            "blank": blank,
            "truncated": false,
            "git": [
                "current": "main",
                "branches": [
                    [
                        "name": "main",
                        "head": 1,
                        "workspace": [
                            "activeChat": chatID,
                            "chats": [
                                [
                                    "id": chatID,
                                    "name": chatTitle,
                                    "updatedAt": updatedMs,
                                    "archived": false,
                                    "items": chatItems
                                ]
                            ]
                        ]
                    ]
                ],
                "commits": [
                    [
                        "n": 1,
                        "parents": [],
                        "label": "初始版本",
                        "at": updatedMs,
                        "source": 0,
                        "assets": []
                    ]
                ]
            ],
            "pending": NSNull(),
            "buffer": NSNull(),
            "sources": [html],
            "urls": [],
            "messages": []
        ]

        let headerData = try JSONSerialization.data(withJSONObject: headerObject, options: [.withoutEscapingSlashes])
        let payloadData = try JSONSerialization.data(withJSONObject: payloadObject, options: [.withoutEscapingSlashes])
        var fullData = Data()
        fullData.append(headerData)
        fullData.append(0x0A)
        fullData.append(payloadData)

        let url = directory.appendingPathComponent("\(id).inklab")
        try fullData.write(to: url, options: .atomic)
        return url
    }

    func testNavFilterHasDedicatedAIStagingScope() {
        let filters: Set<IBLibraryNavFilter> = [.all, .recent, .unfiled, .starred, .aiStaging, .trash]
        XCTAssertEqual(filters.count, 6)
        XCTAssertTrue(filters.contains(.aiStaging))
    }

    func testOpenAuthoringDefaultsToResumeAndOpenStagedTargetsProject() async throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url.appendingPathComponent("shelf"))
        let draftsDir = root.url.appendingPathComponent("drafts")
        let subject = store.createSubject(name: "数学")
        let presenter = CourseAuthoringPresenter(workspaceURL: draftsDir)

        presenter.openAuthoring(in: store, subject: subject.id)
        let resumed = try XCTUnwrap(presenter.request)
        XCTAssertEqual(resumed.start, .resume)
        XCTAssertEqual(resumed.subject, subject.id)

        presenter.close(resumed)
        presenter.didDismiss { _ in }
        XCTAssertNil(presenter.request)

        let id = UUID().uuidString.lowercased()
        let chatID = UUID().uuidString.lowercased()
        _ = try writeInklab(
            directory: draftsDir,
            id: id,
            name: "parabola.html",
            html: "<!doctype html><html><head><title>抛物线焦点</title></head><body><main>演示</main></body></html>",
            chatID: chatID,
            chatTitle: "制作高二抛物线焦点互动课件",
            updatedMs: Date().timeIntervalSince1970 * 1000
        )

        await presenter.refreshStaged()
        let staged = try XCTUnwrap(presenter.staged.first)
        XCTAssertEqual(staged.id, id)

        presenter.openStaged(staged, in: store)
        let targeted = try XCTUnwrap(presenter.request)
        XCTAssertEqual(targeted.draftID, id)
        XCTAssertEqual(targeted.start, .resume)
        presenter.close(targeted)
        presenter.didDismiss { _ in }
    }

    func testStagingFilterSearchMoveToNotesAndDeleteRoundTrip() async throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url.appendingPathComponent("shelf"))
        let draftsDir = root.url.appendingPathComponent("drafts")
        let divider = store.createDivider(name: "高二数学")
        let subject = store.createSubject(name: "解析几何", dividerId: divider.id)

        let nowMs = Date().timeIntervalSince1970 * 1000
        let parabolaID = UUID().uuidString.lowercased()
        let parabolaChat = UUID().uuidString.lowercased()
        let parabolaHTML = "<!doctype html><html><head><title>抛物线焦点性质</title></head><body><h1>抛物线</h1></body></html>"
        let parabolaURL = try writeInklab(
            directory: draftsDir,
            id: parabolaID,
            name: "parabola-demo.html",
            html: parabolaHTML,
            chatID: parabolaChat,
            chatTitle: "讲清楚准线与焦点的几何关系",
            updatedMs: nowMs
        )

        let legacyID = UUID().uuidString.lowercased()
        let legacyChat = UUID().uuidString.lowercased()
        let legacyHTML = "<!doctype html><html><head><title>新课件</title></head><body><p>旧草稿</p></body></html>"
        let legacyURL = try writeInklab(
            directory: draftsDir,
            id: legacyID,
            name: "新课件.html",
            html: legacyHTML,
            chatID: legacyChat,
            chatTitle: "随便试试",
            updatedMs: nowMs - 60_000
        )

        let unfiledID = UUID().uuidString.lowercased()
        let unfiledChat = UUID().uuidString.lowercased()
        let unfiledHTML = "<!doctype html><html><head><title>电路欧姆定律</title></head><body><p>物理实验</p></body></html>"
        _ = try writeInklab(
            directory: draftsDir,
            id: unfiledID,
            name: "ohm-law.html",
            html: unfiledHTML,
            chatID: unfiledChat,
            chatTitle: "做一个串联并联仿真实验",
            updatedMs: nowMs - 120_000
        )

        let alreadyLinkedID = UUID().uuidString.lowercased()
        _ = try writeInklab(
            directory: draftsDir,
            id: alreadyLinkedID,
            name: "linked.html",
            html: "<!doctype html><html><head><title>已入库课件</title></head><body></body></html>",
            chatID: UUID().uuidString.lowercased(),
            chatTitle: "历史对话",
            updatedMs: nowMs + 10_000,
            notebook: UUID().uuidString.lowercased(),
            revision: "rev-existing"
        )

        let presenter = CourseAuthoringPresenter(workspaceURL: draftsDir)
        await presenter.refreshStaged()

        XCTAssertEqual(presenter.staged.map(\.id), [parabolaID, legacyID, unfiledID])
        XCTAssertFalse(presenter.staged.contains { $0.id == alreadyLinkedID })

        // 按标题、文件名、对话摘要过滤
        XCTAssertEqual(AIStagingFilter.filter(presenter.staged, query: "抛物线").map(\.id), [parabolaID])
        XCTAssertEqual(AIStagingFilter.filter(presenter.staged, query: "ohm-law").map(\.id), [unfiledID])
        XCTAssertEqual(AIStagingFilter.filter(presenter.staged, query: "准线与焦点").map(\.id), [parabolaID])
        XCTAssertEqual(AIStagingFilter.filter(presenter.staged, query: "新课件.html").map(\.id), [legacyID])
        XCTAssertTrue(AIStagingFilter.filter(presenter.staged, query: "不存在的关键词").isEmpty)

        // 1) 一键放入指定主题：写入书架、移出暂存，且保留原 .inklab 与对话历史
        let parabolaStaged = try XCTUnwrap(presenter.staged.first { $0.id == parabolaID })
        let addedToSubject = try await presenter.moveStagedToNotes(parabolaStaged, in: store, subject: subject)
        XCTAssertEqual(addedToSubject.subjectId, subject.id)
        XCTAssertEqual(addedToSubject.dividerId, divider.id)
        let savedSource = try await store.authoringSource(for: addedToSubject.id)
        XCTAssertTrue(savedSource.html.contains("抛物线焦点性质"))
        XCTAssertFalse(presenter.staged.contains { $0.id == parabolaID })
        XCTAssertTrue(FileManager.default.fileExists(atPath: parabolaURL.path), "放入笔记后原 .inklab 与对话历史必须保留")
        let updatedDiskContent = try String(contentsOf: parabolaURL, encoding: .utf8)
        XCTAssertTrue(updatedDiskContent.contains(addedToSubject.id.uuidString.lowercased()))
        XCTAssertTrue(updatedDiskContent.contains(savedSource.revision), "关联修订哈希必须与书架原稿一致以便后续续聊")
        XCTAssertTrue(updatedDiskContent.contains("讲清楚准线与焦点的几何关系"))

        // 2) 默认一键放入未分类
        let unfiledStaged = try XCTUnwrap(presenter.staged.first { $0.id == unfiledID })
        let addedUnfiled = try await presenter.moveStagedToNotes(unfiledStaged, in: store, subject: nil)
        XCTAssertNil(addedUnfiled.subjectId)
        XCTAssertNil(addedUnfiled.dividerId)
        XCTAssertFalse(presenter.staged.contains { $0.id == unfiledID })

        // 3) 删除遗留旧草稿
        let legacyStaged = try XCTUnwrap(presenter.staged.first { $0.id == legacyID })
        try await presenter.deleteStaged(legacyStaged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        XCTAssertTrue(presenter.staged.isEmpty)
    }

    func testMoveStagedRefusesWhenCatalogIsSuspended() async throws {
        let root = temporaryRoot(self)
        let shelfRoot = root.url.appendingPathComponent("shelf")
        try FileManager.default.createDirectory(at: shelfRoot, withIntermediateDirectories: true)
        try Data("{broken json".utf8).write(to: shelfRoot.appendingPathComponent("catalog.json"))
        let store = CoursewareStore(rootURL: shelfRoot)
        XCTAssertTrue(store.isCatalogSaveSuspended)

        let draftsDir = root.url.appendingPathComponent("drafts")
        let id = UUID().uuidString.lowercased()
        let url = try writeInklab(
            directory: draftsDir,
            id: id,
            name: "draft.html",
            html: "<!doctype html><html><head><title>保护测试</title></head><body>ok</body></html>",
            chatID: UUID().uuidString.lowercased(),
            chatTitle: "保护测试对话",
            updatedMs: Date().timeIntervalSince1970 * 1000
        )

        let presenter = CourseAuthoringPresenter(workspaceURL: draftsDir)
        await presenter.refreshStaged()
        let staged = try XCTUnwrap(presenter.staged.first)

        do {
            _ = try await presenter.moveStagedToNotes(staged, in: store, subject: nil)
            XCTFail("Expected catalog suspension error")
        } catch {
            // Expected
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        await presenter.refreshStaged()
        XCTAssertEqual(presenter.staged.map(\.id), [id])
    }
}
