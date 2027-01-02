import XCTest
import PDFKit
import SwiftData
import InkBridgeAuthoring
@testable import OwlLuna

@MainActor
final class AuthoringPDFShelfImportTests: XCTestCase {
    private var container: ModelContainer?

    private func makeLibrary() throws -> LibraryStore {
        let schema = LibraryIndex.schema
        let container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        self.container = container
        return LibraryStore(root: temporaryRoot(self), context: container.mainContext)
    }

    private func makeSamplePDFData(pages: Int = 2) -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { ctx in
            for idx in 1...pages {
                ctx.beginPage()
                let title = "InkBridge Harness PDF 第 \(idx) 页" as NSString
                title.draw(at: CGPoint(x: 48, y: 64), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 18, weight: .semibold),
                    .foregroundColor: UIColor.label
                ])
            }
        }
    }

    func testImportShelfPDFCreatesRealNotebookInLibrary() async throws {
        let library = try makeLibrary()
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        store.syncSubjectsWithLibrary(library)
        let subject = store.createSubject(name: "微积分")
        let adapter = CoursewareLibraryAuthoringAdapter(store: store, session: nil, defaultSubjectID: subject.id)

        let pdfData = makeSamplePDFData(pages: 2)
        let createdID = try await adapter.importShelfPDF(title: "导数专题讲义.pdf", data: pdfData, subjectID: nil)

        let notebookID = try XCTUnwrap(createdID, "放入书架应真实导入 LibraryStore 并返回新 PDF 笔记 UUID")
        let records = try library.context.fetch(FetchDescriptor<NotebookRecord>())
        let record = try XCTUnwrap(records.first(where: { $0.id == notebookID }), "书架中应存在刚导入的 PDF 笔记记录")
        XCTAssertEqual(record.pageCount, 2)
        XCTAssertEqual(record.title, "导数专题讲义")
        XCTAssertTrue(library.root.packageIDs().contains(notebookID))
    }

    func testImportShelfPDFReturnsNilWhenLibraryUnattachedAndRejectsEmptyData() async throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let adapter = CoursewareLibraryAuthoringAdapter(store: store, session: nil, defaultSubjectID: nil)

        do {
            _ = try await adapter.importShelfPDF(title: "空文档.pdf", data: Data(), subjectID: nil)
            XCTFail("空数据必须报错")
        } catch {}

        let pdfData = makeSamplePDFData(pages: 1)
        let result = try await adapter.importShelfPDF(title: "独立测试.pdf", data: pdfData, subjectID: nil)
        XCTAssertNil(result, "未绑定 LibraryStore 时返回 nil 以允许宿主安全退化至系统分享面板")
    }
}
