// Run on macOS from experiments/HTMLAgent in zsh or bash. No keychain, account or external model.
// LAB_RESOURCES=build/notebook-ui node scripts/bundle.mjs
// swiftc -swift-version 5 -parse-as-library -D LAB_QA native/{Attachment,AuthoringBridges,Host,Library,Model*,NotebookLink,Preview,Research}.swift tests/NotebookUITests.swift -o build/notebook-ui/NotebookUITests
// build/notebook-ui/NotebookUITests
import AppKit
import WebKit

@main @MainActor
private final class NotebookUITests: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared, delegate = NotebookUITests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await self.run()
                print("笔记打开课件的 WebKit 界面回归通过")
                exit(0)
            } catch {
                let ns = error as NSError
                print("失败", error.localizedDescription, ns.userInfo)
                exit(1)
            }
        }
    }

    // This intentionally starts on page 1. Only LabHost's real native preview
    // can advance it to page 3 from the notebook's explicit page number.
    let html = """
    <!doctype html><html lang="zh-CN"><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <title>正弦函数</title>
    <style>
      body{margin:0;padding:6vw;color:#202d48;font-family:-apple-system,sans-serif}
      h1{font-size:clamp(21px,4.5vw,36px);margin:.5em 0 1.6em}
      small{font-weight:600;color:#466aba} p{font-size:clamp(16px,3vw,24px);line-height:1.6}
      svg{display:block;width:100%;margin:6vw 0} text{font:italic 16px Georgia;fill:#1f2d49}
    </style>
    <main>
      <section class="slide active"><h1>单位圆</h1></section>
      <section class="slide" hidden><h1>正弦值</h1></section>
      <section id="sine" class="slide" hidden>
        <small>函数与图像　/　03</small>
        <h1>正弦函数的图像</h1>
        <svg viewBox="0 0 520 256" role="img" aria-label="一个周期的正弦曲线">
          <path d="M12 128H505l-8 -5m8 5l-8 5M44 244V9l-5 8m5 -8l5 8" stroke="#425675" fill="none"/>
          <path d="M44 32H152V128M44 224H368V128" fill="none" stroke="#9faec3" stroke-dasharray="3 6"/>
          <path d="M44 128C80 77.73 116 32 152 32S224 77.73 260 128S332 224 368 224S440 178.27 476 128" fill="none" stroke="#466aba" stroke-width="4"/>
          <circle cx="152" cy="32" r="5" fill="#ce6639"/><circle cx="368" cy="224" r="5" fill="#ce6639"/>
          <text x="19" y="144">O</text><text x="499" y="151">x</text><text x="23" y="15">y</text>
          <text x="21" y="37">1</text><text x="12" y="229">−1</text><text x="140" y="148">π/2</text>
          <text x="251" y="149">π</text><text x="350" y="119">3π/2</text><text x="471" y="151">2π</text>
        </svg>
        <p>观察图像，函数在一个周期内何时取得最大值和最小值？</p>
      </section>
    </main>
    <script>
      window.DeckAPI={goTo(n){document.querySelectorAll('.slide').forEach((s,i)=>{
        s.classList.toggle('active',i===n);s.hidden=i!==n;
      })}};
    </script></html>
    """

    func run() async throws {
        let fm=FileManager.default
        let tmp=fm.temporaryDirectory.appendingPathComponent("NotebookUI-"+UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:tmp) }
        let output=URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("build/qa")
        try fm.createDirectory(at:output,withIntermediateDirectories:true)
        let entry=tmp.appendingPathComponent("index.html")
        try html.write(to:entry,atomically:true,encoding:.utf8)
        for (w,h) in [(1194,834),(768,1024)] {
            let library=LabLibrary(root:tmp.appendingPathComponent("drafts-\(w)"))
            let source=InkAuthoringDocument(id:UUID(),name:"正弦函数",html:html,revision:"v1",
                page:3,hasInk:false,entry:entry,directory:tmp)
            let size=CGSize(width:w,height:h)
            try await exercise(size,source,library,output,reopen:false)
            try await exercise(size,source,library,output,reopen:true)
            guard try await library.list().count==1,try String(contentsOf:entry,encoding:.utf8)==html else {
                throw LabError("创建对话不应创建其它课件或改写原笔记")
            }
            print("通过　\(w)×\(h) 课件、页码、左右停靠、新对话和重开")
        }
        try await exerciseShelfResumeAndCrossProjectDrawer(tmp: tmp)
        try await exerciseSplitUXAndModalOverflow(tmp: tmp)
        try await exerciseFolderTreeVisualAndDSHGoRestore(tmp: tmp, output: output)
    }

    @MainActor
    private final class VisualMockLibraryProvider: InkAuthoringLibraryProvider {
        struct StoredNote {
            var id: UUID
            var title: String
            var entryFileName: String
            var subjectName: String
            var html: String
            var previousHTML: String?
            var revision: String
            var hasInk: Bool
            var modifiedAt: Double
            var directory: URL
            var entry: URL
        }

        var notes: [UUID: StoredNote] = [:]

        private func digest(_ html: String) -> String {
            String(html.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 16)
        }

        func addNote(id: UUID = UUID(), title: String, entryFileName: String, subjectName: String,
                     html: String, hasInk: Bool, modifiedAt: Double, root: URL) throws -> UUID {
            let dir = root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let entry = dir.appendingPathComponent(entryFileName)
            try html.write(to: entry, atomically: true, encoding: .utf8)
            notes[id] = StoredNote(
                id: id, title: title, entryFileName: entryFileName, subjectName: subjectName,
                html: html, previousHTML: nil, revision: digest(html), hasInk: hasInk,
                modifiedAt: modifiedAt, directory: dir, entry: entry
            )
            return id
        }

        func listShelfHTMLCourses() -> [InkAuthoringShelfCourseSummary] {
            notes.values.map { n in
                InkAuthoringShelfCourseSummary(
                    id: n.id, title: n.title, entryFileName: n.entryFileName,
                    subjectID: nil, subjectName: n.subjectName, modifiedAt: n.modifiedAt,
                    hasInk: n.hasInk, isMultiFilePackage: false
                )
            }
        }

        func trashedShelfHTMLCourseIDs() -> Set<UUID> { [] }

        func loadShelfHTMLDocument(notebookID: UUID) async throws -> InkAuthoringDocument {
            guard let n = notes[notebookID] else { throw LabError("找不到目标 HTML 笔记。") }
            return InkAuthoringDocument(
                id: n.id, name: n.title, html: n.html, revision: n.revision,
                page: nil, hasInk: n.hasInk, entry: n.entry, directory: n.directory
            )
        }

        func overwriteShelfHTML(notebookID: UUID, html: String, expectedRevision: String?) async throws -> InkAuthoringDocument {
            guard var n = notes[notebookID] else { throw LabError("找不到目标 HTML 笔记。") }
            n.previousHTML = n.html
            n.html = html
            n.revision = digest(html)
            n.modifiedAt = Date().timeIntervalSince1970 * 1000
            notes[notebookID] = n
            return try await loadShelfHTMLDocument(notebookID: notebookID)
        }

        func createShelfHTML(title: String, html: String, copyingPackageFrom sourceNotebookID: UUID?, subjectID: UUID?) async throws -> InkAuthoringDocument {
            let id = UUID()
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let entry = dir.appendingPathComponent("index.html")
            try html.write(to: entry, atomically: true, encoding: .utf8)
            notes[id] = StoredNote(
                id: id, title: title, entryFileName: "index.html", subjectName: "数学",
                html: html, previousHTML: nil, revision: digest(html), hasInk: false,
                modifiedAt: Date().timeIntervalSince1970 * 1000, directory: dir, entry: entry
            )
            return try await loadShelfHTMLDocument(notebookID: id)
        }

        func loadPreviousShelfHTML(notebookID: UUID) async throws -> String? {
            notes[notebookID]?.previousHTML
        }
    }

    func exerciseFolderTreeVisualAndDSHGoRestore(tmp: URL, output: URL) async throws {
        func uid() -> String { UUID().uuidString.lowercased() }
        func jsonString(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
        func makePayload(id: String, name: String, chats: [String], activeChat: String, source: String) -> String {
            """
            {"format":2,"id":"\(id)","name":"\(name)","example":false,"blank":false,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(activeChat)","chats":[\(chats.joined(separator: ","))]}}],"commits":[{"n":1,"parents":[],"label":"初始版本","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(source))],"urls":[],"messages":[]}
            """
        }
        func makeChat(id: String, name: String, updatedAt: Int, prompt: String, reply: String) -> String {
            #"{"id":"\#(id)","name":"\#(name)","updatedAt":\#(updatedAt),"pinned":false,"archived":false,"unread":false,"folder":"","customName":true,"items":[{"role":"user","text":"\#(prompt)"},{"role":"assistant","text":"\#(reply)","status":"ok"}]}"#
        }

        let shotDir: URL
        if let custom = ProcessInfo.processInfo.environment["LAB_QA_SHOT_DIR"], !custom.isEmpty {
            shotDir = URL(fileURLWithPath: custom, isDirectory: true)
            try FileManager.default.createDirectory(at: shotDir, withIntermediateDirectories: true)
        } else {
            shotDir = output
        }

        func saveSnapshot(_ host: LabHost, _ name: String) async throws {
            try await Task.sleep(for: .milliseconds(250))
            let page = try await host.shell.takeSnapshot(configuration: nil)
            let view = host.previewForTest
            let preview = view.isHidden ? nil : try? await view.takeSnapshot(configuration: nil)
            let image = NSImage(size: host.bounds.size)
            image.lockFocusFlipped(false)
            page.draw(in: host.bounds)
            if let preview {
                let dest = CGRect(x: view.frame.minX, y: host.bounds.height - view.frame.maxY,
                                  width: view.frame.width, height: view.frame.height)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: dest, xRadius: 11, yRadius: 11).addClip()
                preview.draw(in: dest)
                NSGraphicsContext.restoreGraphicsState()
            }
            image.unlockFocus()
            guard let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw LabError("截图编码失败: \(name)")
            }
            try png.write(to: output.appendingPathComponent(name + ".png"))
            if shotDir != output {
                try png.write(to: shotDir.appendingPathComponent(name + ".png"))
            }
        }

        let folderRoot = tmp.appendingPathComponent("folder-tree-visual")
        let library = LabLibrary(root: folderRoot.appendingPathComponent("drafts"))
        let provider = VisualMockLibraryProvider()
        let now = Int(Date().timeIntervalSince1970 * 1000)

        let htmlQuad = "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>专题01_二次函数综合复习</title></head><body><h1>二次函数顶点式与对称轴</h1></body></html>"
        let htmlPhysics = "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>初三物理_电磁感应实验</title></head><body><h1>电磁感应与磁感线演示</h1></body></html>"
        let htmlConic = "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>解析几何_圆锥曲线焦点性质</title></head><body><h1>椭圆焦点与准线</h1></body></html>"
        let htmlReal = "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>实数与数轴互动教学</title></head><body><h1>无理数在数轴上的几何构造</h1></body></html>"
        let htmlStage = "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>随堂小测_勾股定理草稿</title></head><body><h1>勾股定理随堂练习</h1></body></html>"

        let nbQuad = try provider.addNote(title: "专题01_二次函数综合复习", entryFileName: "专题01_二次函数综合复习.html",
                                          subjectName: "数学", html: htmlQuad, hasInk: true, modifiedAt: Double(now - 10_000), root: folderRoot)
        let nbPhysics = try provider.addNote(title: "初三物理_电磁感应实验", entryFileName: "初三物理_电磁感应实验.html",
                                             subjectName: "物理", html: htmlPhysics, hasInk: false, modifiedAt: Double(now - 20_000), root: folderRoot)
        let nbConic = try provider.addNote(title: "解析几何_圆锥曲线焦点性质", entryFileName: "解析几何_圆锥曲线焦点性质.html",
                                           subjectName: "数学", html: htmlConic, hasInk: true, modifiedAt: Double(now - 30_000), root: folderRoot)
        let nbReal = try provider.addNote(title: "实数与数轴互动教学", entryFileName: "实数与数轴互动教学.html",
                                          subjectName: "数学", html: htmlReal, hasInk: false, modifiedAt: Double(now - 40_000), root: folderRoot)
        _ = nbReal

        // 先写暂存草稿，再写 3 篇已实例化 HTML 项目（让「专题01_二次函数综合复习」作为最新活跃项目，启动自动展开 3 条子对话）
        let pStage = uid(), sChat1 = uid()
        _ = try await library.save(
            id: pStage, name: "随堂小测_勾股定理草稿.html",
            payload: makePayload(
                id: pStage, name: "随堂小测_勾股定理草稿.html",
                chats: [
                    makeChat(id: sChat1, name: "生成三道互动选择题", updatedAt: now - 50_000, prompt: "出三道勾股定理逆定理选择题", reply: "已生成带即时几何图解的 3 道随堂选择题。")
                ],
                activeChat: sChat1, source: htmlStage
            )
        )
        try await Task.sleep(for: .milliseconds(15))

        // 文件夹 3：圆锥曲线（1 条对话）
        let pConic = uid(), cChat1 = uid()
        _ = try await library.save(
            id: pConic, name: "解析几何_圆锥曲线焦点性质.html",
            payload: makePayload(
                id: pConic, name: "解析几何_圆锥曲线焦点性质.html",
                chats: [
                    makeChat(id: cChat1, name: "椭圆准线推导演示", updatedAt: now - 35_000, prompt: "展示离心率与焦半径关系", reply: "已生成离心率动态几何构造图。")
                ],
                activeChat: cChat1, source: htmlConic
            ),
            linkedTo: nbConic.uuidString.lowercased(), revision: provider.notes[nbConic]!.revision
        )
        try await Task.sleep(for: .milliseconds(15))

        // 文件夹 2：电磁感应（2 条对话）
        let pPhys = uid(), pChat1 = uid(), pChat2 = uid()
        _ = try await library.save(
            id: pPhys, name: "初三物理_电磁感应实验.html",
            payload: makePayload(
                id: pPhys, name: "初三物理_电磁感应实验.html",
                chats: [
                    makeChat(id: pChat1, name: "加入磁感线方向动画", updatedAt: now - 18_000, prompt: "动态演示导体切割磁感线", reply: "已完成磁感线与电流表指针联动动画。"),
                    makeChat(id: pChat2, name: "滑块控制切割速度", updatedAt: now - 28_000, prompt: "增加运动速度与磁场强度滑块", reply: "已加入双参数实时感应电动势曲线。")
                ],
                activeChat: pChat1, source: htmlPhysics
            ),
            linkedTo: nbPhysics.uuidString.lowercased(), revision: provider.notes[nbPhysics]!.revision
        )
        try await Task.sleep(for: .milliseconds(15))

        // 文件夹 1：二次函数（3 条对话，最新活跃）
        let pQuad = uid(), qChat1 = uid(), qChat2 = uid(), qChat3 = uid()
        _ = try await library.save(
            id: pQuad, name: "专题01_二次函数综合复习.html",
            payload: makePayload(
                id: pQuad, name: "专题01_二次函数综合复习.html",
                chats: [
                    makeChat(id: qChat1, name: "优化顶点式动态图像", updatedAt: now - 5_000, prompt: "给抛物线顶点加上可拖动滑块", reply: "已添加顶点式 h、k 参数滑块并实时同步对称轴与开口变化。"),
                    makeChat(id: qChat2, name: "补充压轴题交互步骤", updatedAt: now - 15_000, prompt: "补充一道中考二次函数面积最值例题", reply: "已加入铅垂法求三角形面积最值的分步演示。"),
                    makeChat(id: qChat3, name: "公式排版居中修正", updatedAt: now - 25_000, prompt: "把分数改为上下结构显示", reply: "已统一替换为标准上下分式排版。")
                ],
                activeChat: qChat1, source: htmlQuad
            ),
            linkedTo: nbQuad.uuidString.lowercased(), revision: provider.notes[nbQuad]!.revision
        )

        let expectedHTMLTitles = [
            "专题01_二次函数综合复习",
            "初三物理_电磁感应实验",
            "解析几何_圆锥曲线焦点性质",
            "实数与数轴互动教学"
        ]

        let verifyFolderGeometryJS = """
        (()=>{
          const app = document.querySelector('#app');
          const sidebar = document.querySelector('#sidebar');
          const chat = document.querySelector('#chat');
          const sRect = sidebar.getBoundingClientRect();
          const chatBefore = getComputedStyle(chat, '::before');
          const noChatMask = !chatBefore || chatBefore.content === 'none' || chatBefore.content === '' || parseFloat(chatBefore.height || '0') === 0;
          const rows = [...document.querySelectorAll('#recent-chats .folder-row')];
          const titles = rows.map(row => {
            const chev = row.querySelector('.folder-chevron').getBoundingClientRect();
            const open = row.querySelector('.folder-open-btn').getBoundingClientRect();
            const titleEl = row.querySelector('.folder-title');
            const title = titleEl.getBoundingClientRect();
            const plus = row.querySelector('.folder-new-chat').getBoundingClientRect();
            const cy = open.top + open.height / 2;
            return {
              text: (titleEl.textContent || '').trim(),
              titleW: Math.round(title.width * 10) / 10,
              titleH: Math.round(title.height * 10) / 10,
              titleLeft: Math.round(title.left * 10) / 10,
              titleRight: Math.round(title.right * 10) / 10,
              chevW: Math.round(chev.width * 10) / 10,
              openW: Math.round(open.width * 10) / 10,
              plusW: Math.round(plus.width * 10) / 10,
              plusRight: Math.round(plus.right * 10) / 10,
              sameLine: Math.abs((chev.top + chev.height / 2) - cy) <= 3 && Math.abs((plus.top + plus.height / 2) - cy) <= 3,
              withinSidebar: title.left >= sRect.left - 0.5 && title.right <= sRect.right + 0.5 && plus.right <= sRect.right + 0.5
            };
          });
          const childrenBorders = [...document.querySelectorAll('#recent-chats .folder-children')]
            .map(c => getComputedStyle(c).borderLeftWidth);
          const allTitlesValid = titles.length >= 5 && titles.every(t =>
            t.text.length > 0 && t.titleW >= 80 && t.titleH >= 14 && t.chevW <= 34 && t.plusW <= 36 && t.sameLine && t.withinSidebar
          );
          const noHardBorder = childrenBorders.every(w => parseFloat(w) === 0);
          return JSON.stringify({
            ok: app.classList.contains('folder-tree-mode') && noChatMask && allTitlesValid && noHardBorder,
            folderTreeMode: app.classList.contains('folder-tree-mode'),
            noChatMask,
            noHardBorder,
            sidebarWidth: Math.round(sRect.width),
            sidebarRight: Math.round(sRect.right),
            titles
          });
        })()
        """

        // 场景 A：全屏 1194×834（液态玻璃侧栏 + 4 篇真实中文名 HTML 文件夹 + 展开子对话 + 暂存草稿）
        do {
            let frame = CGRect(origin: .zero, size: CGSize(width: 1194, height: 834))
            let link = NotebookLink(
                library: library, source: nil, start: .resume,
                libraryProvider: provider,
                connection: WorkshopConnection(),
                submit: { _ in throw LabError("不应提交") }, previous: { nil }, finish: {}
            )
            var ready = false, failure: String?
            link.onReady = { ready = true }
            link.onFailure = { failure = $0 }
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            let host = LabHost(frame: frame, library: library, notebook: link)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.center()
            window.orderFront(nil)
            defer { host.shutDown(); try? link.leave(); window.close() }
            let shell = host.shell
            func waitJS(_ expr: String) async throws {
                for _ in 0..<160 {
                    if let failure { throw LabError(failure) }
                    if ready, (try? await shell.evaluateJavaScript("!!(\(expr))")) as? Bool == true { return }
                    try await Task.sleep(for: .milliseconds(50))
                }
                let dump = try? await shell.evaluateJavaScript("document.querySelector('#recent-chats')?.innerText?.slice(0,300) || ''")
                throw LabError("文件夹树视觉验收超时(1194×834) \(expr) · \(dump as? String ?? "")")
            }

            try await waitJS("""
                document.querySelector('#app.folder-tree-mode:not(.booting)')
                  && document.querySelectorAll('#recent-chats .folder-title').length === 5
                  && document.querySelector('#sidebar').getBoundingClientRect().width >= 300
                """)
            let report = try await shell.evaluateJavaScript(verifyFolderGeometryJS) as? String ?? ""
            guard report.contains("\"ok\":true") else {
                throw LabError("全屏 1194×834 文件夹树几何/视觉校验失败: \(report)")
            }
            for expected in expectedHTMLTitles {
                guard report.contains(expected) else {
                    throw LabError("左侧栏缺失 HTML 项目名「\(expected)」: \(report)")
                }
            }
            try await saveSnapshot(host, "dshgo-sidebar-folders-1194x834")

            // 展开第 2 个文件夹（电磁感应实验）核验子对话无硬竖线且能点击切换
            _ = try await shell.evaluateJavaScript("""
                document.querySelector('#recent-chats .folder-group[data-notebook="\(nbPhysics.uuidString.lowercased())"] .folder-chevron').click()
                """)
            try await waitJS("""
                document.querySelector('#recent-chats .folder-group[data-notebook="\(nbPhysics.uuidString.lowercased())"]')?.classList.contains('open')
                """)
            let afterExpand = try await shell.evaluateJavaScript(verifyFolderGeometryJS) as? String ?? ""
            guard afterExpand.contains("\"ok\":true") else {
                throw LabError("展开多文件夹后几何校验失败: \(afterExpand)")
            }
            print("通过　1194×834 真实 WebKit 文件夹树几何断言（4 篇中文 HTML 项目名 width>=80、无越界、无硬竖线、无顶部遮罩）")
        }

        // 场景 B：1194×834 课件预览+对话双栏（验证 .work .topbar 恢复精致 52px 高度 + 原版 DSHGo 天空光晕）
        do {
            let frame = CGRect(origin: .zero, size: CGSize(width: 1194, height: 834))
            let lessonDoc = InkAuthoringDocument(
                id: nbQuad, name: "专题01_二次函数综合复习", html: htmlQuad,
                revision: provider.notes[nbQuad]!.revision, page: 1, hasInk: true,
                entry: provider.notes[nbQuad]!.entry, directory: provider.notes[nbQuad]!.directory
            )
            let link = NotebookLink(
                library: library, source: lessonDoc, start: .lesson,
                libraryProvider: provider,
                connection: WorkshopConnection(),
                submit: { _ in throw LabError("不应提交") }, previous: { nil }, finish: {}
            )
            var ready = false, failure: String?
            link.onReady = { ready = true }
            link.onFailure = { failure = $0 }
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            let host = LabHost(frame: frame, library: library, notebook: link)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.center()
            window.orderFront(nil)
            defer { host.shutDown(); try? link.leave(); window.close() }
            let shell = host.shell
            for _ in 0..<160 {
                if let failure { throw LabError(failure) }
                if ready, (try? await shell.evaluateJavaScript("!!document.querySelector('#app.lesson:not(.booting)') && document.querySelector('.work .topbar')?.getBoundingClientRect().height > 0 && document.querySelector('#toast')?.hidden === true")) as? Bool == true {
                    break
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            let topbarCheck = try await shell.evaluateJavaScript("""
            (()=>{
              const bar = document.querySelector('.work .topbar').getBoundingClientRect();
              const chatBefore = getComputedStyle(document.querySelector('#chat'), '::before');
              const noChatMask = !chatBefore || chatBefore.content === 'none' || chatBefore.content === '' || parseFloat(chatBefore.height || '0') === 0;
              return JSON.stringify({ ok: bar.height >= 48 && bar.height <= 56 && noChatMask, height: Math.round(bar.height * 10) / 10, noChatMask });
            })()
            """) as? String ?? ""
            guard topbarCheck.contains("\"ok\":true") else {
                throw LabError("1194×834 .work .topbar 高度或顶部遮罩校验失败: \(topbarCheck)")
            }
            try await saveSnapshot(host, "dshgo-lesson-topbar-1194x834")
            print("通过　1194×834 双栏 .work .topbar 精致 52px 高度与 DSHGo 原版天空光晕校验")
        }

        // 场景 C：420×834 分屏宿主模式（验证窄分屏对话通透度 + 顶栏胶囊不挤压 + 展开磨砂玻璃侧栏后 4 篇中文项目名清晰无截断溢出）
        do {
            let frame = CGRect(origin: .zero, size: CGSize(width: 420, height: 834))
            let link = NotebookLink(
                library: library, source: nil, start: .resume,
                presentationMode: .embeddedSplit,
                libraryProvider: provider,
                connection: WorkshopConnection(),
                submit: { _ in throw LabError("不应提交") }, previous: { nil }, finish: {}
            )
            var ready = false, failure: String?
            link.onReady = { ready = true }
            link.onFailure = { failure = $0 }
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            let host = LabHost(frame: frame, library: library, notebook: link)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.center()
            window.orderFront(nil)
            defer { host.shutDown(); try? link.leave(); window.close() }
            let shell = host.shell
            for _ in 0..<160 {
                if let failure { throw LabError(failure) }
                if ready, (try? await shell.evaluateJavaScript("!!document.querySelector('#app.split-host.folder-tree-mode:not(.booting)')")) as? Bool == true {
                    break
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            let splitHeadCheck = try await shell.evaluateJavaScript("""
            (()=>{
              const pill = document.querySelector('.model-pill').getBoundingClientRect();
              const title = document.querySelector('#chat-title').getBoundingClientRect();
              const head = document.querySelector('.chat-head').getBoundingClientRect();
              const ok = pill.width >= 82 && title.width >= 68 && pill.right <= head.right + 1;
              return JSON.stringify({ ok, pillW: Math.round(pill.width), titleW: Math.round(title.width) });
            })()
            """) as? String ?? ""
            guard splitHeadCheck.contains("\"ok\":true") else {
                throw LabError("420px 分屏顶栏模型胶囊或标题被过度挤压: \(splitHeadCheck)")
            }
            try await saveSnapshot(host, "dshgo-split-420-chat")

            _ = try await shell.evaluateJavaScript("document.querySelector('#chat-list').click()")
            for _ in 0..<100 {
                if (try? await shell.evaluateJavaScript("document.querySelector('#app').classList.contains('sidebar-open') && document.querySelectorAll('#recent-chats .folder-title').length === 5")) as? Bool == true {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            let splitReport = try await shell.evaluateJavaScript(verifyFolderGeometryJS) as? String ?? ""
            guard splitReport.contains("\"ok\":true") else {
                throw LabError("420px 分屏侧栏文件夹树几何校验失败: \(splitReport)")
            }
            for expected in expectedHTMLTitles {
                guard splitReport.contains(expected) else {
                    throw LabError("420px 分屏侧栏缺失 HTML 项目名「\(expected)」: \(splitReport)")
                }
            }
            try await saveSnapshot(host, "dshgo-split-420-sidebar")
            print("通过　420px 分屏对话与磨砂玻璃侧栏文件夹树几何断言及视觉截图")
        }
    }

    func exerciseSplitUXAndModalOverflow(tmp: URL) async throws {
        func uid() -> String { UUID().uuidString.lowercased() }
        func jsonString(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
        let tinyPng = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII="
        let uxLibrary = LabLibrary(root: tmp.appendingPathComponent("split-ux"))
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let projectID = uid(), chatID = uid()
        let sampleHTML = "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>分屏实测</title></head><body><h1>分屏实测课件</h1></body></html>"
        let payload = """
        {"format":2,"id":"\(projectID)","name":"分屏实测.html","example":false,"blank":false,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(chatID)","chats":[{"id":"\(chatID)","name":"分屏体验回归","updatedAt":\(now),"pinned":false,"archived":false,"unread":false,"folder":"","customName":true,"items":[{"role":"user","text":"帮我核对这页排版"},{"role":"assistant","text":"已完成核对与优化。","status":"ok","reasoning":[{"text":"**先核对首屏层级与字号**\\n检查是否存在横向溢出。","kind":"text","afterStep":0}],"steps":[{"id":1,"name":"run_browser","title":"视觉截屏检查","status":"ok","detail":"通过","images":[{"src":"\(tinyPng)","label":"1194×834 平板横屏"}]}],"peers":[{"id":"visual-critic","name":"视觉与排版验收官","round":1,"task":"请严格核对首屏视觉层次","status":"ok","elapsedMs":2800,"reasoning":[{"text":"整体对比度清晰，无越界","kind":"text","afterStep":0}],"steps":[{"id":"g1","name":"run_browser","title":"审阅渲染截图","status":"ok","detail":"1 张截图","images":[{"src":"\(tinyPng)","label":"验收横屏"}]}],"text":"综合评分 9.3/10，可交付，阻断问题 0 个。"}]}]}]}}],"commits":[{"n":1,"parents":[],"label":"初始版本","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(sampleHTML))],"urls":[],"messages":[]}
        """
        _ = try await uxLibrary.save(id: projectID, name: "分屏实测.html", payload: payload)

        for width in [420, 460] {
            let frame = CGRect(origin: .zero, size: CGSize(width: width, height: 834))
            let link = NotebookLink(library: uxLibrary, source: nil, start: .resume, connection: WorkshopConnection(),
                                    submit: { _ in throw LabError("不应提交") }, previous: { nil }, finish: {})
            var ready = false, failure: String?
            link.onReady = { ready = true }
            link.onFailure = { failure = $0 }
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            let host = LabHost(frame: frame, library: uxLibrary, notebook: link)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.center()
            window.orderFront(nil)
            defer { host.shutDown(); try? link.leave(); window.close() }
            let shell = host.shell
            func waitJS(_ expr: String) async throws {
                for _ in 0..<160 {
                    if let failure { throw LabError(failure) }
                    if ready, (try? await shell.evaluateJavaScript("!!(\(expr))")) as? Bool == true { return }
                    try await Task.sleep(for: .milliseconds(50))
                }
                let dump = try? await shell.evaluateJavaScript("JSON.stringify({w:innerWidth,open:document.querySelector('#modal')?.open,toast:document.querySelector('#toast')?.textContent})")
                throw LabError("分屏回归超时(\(width)px) \(expr) · \(dump as? String ?? "")")
            }

            func evalStep(_ step: String, _ js: String) async throws -> Any? {
                do {
                    return try await shell.evaluateJavaScript(js)
                } catch {
                    let ns = error as NSError
                    let detail = (ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? error.localizedDescription
                    throw LabError("[\(width)px \(step)] JS 异常: \(detail)")
                }
            }

            try await waitJS("document.querySelector('#app:not(.booting)') && document.querySelector('.answer')")

            // 1. 确认已彻底移除输入框上方 #canvas-sync-strip
            let noStrip = try await evalStep("step1-no-strip", "!document.querySelector('#canvas-sync-strip')") as? Bool == true
            guard noStrip else { throw LabError("不应存在 #canvas-sync-strip") }

            // 2. 思考块默认折叠为单行摘要胶囊 + 步骤内联缩略图可点击放大 + 子代理完整对话可展开
            let threadDump = try await evalStep("step2-dump", """
            (()=>{
              const thoughts = [...document.querySelectorAll('#thread .steps > .thinking-content:not(.peer-card)')];
              const peerThoughts = [...document.querySelectorAll('#thread .peer-card .thinking-content')];
              const peer = document.querySelector('#thread .peer-card');
              const thumb = document.querySelector('#thread .step-thumb img');
              return JSON.stringify({
                topThoughts: thoughts.length,
                topOpen: thoughts[0]?.open,
                topNote: thoughts[0]?.querySelector('.stream-note')?.textContent || '',
                peerThoughts: peerThoughts.length,
                peerExists: !!peer,
                peerOpen: peer?.open,
                thumbSrc: thumb?.src?.slice(0, 30) || ''
              });
            })()
            """) as? String ?? ""
            let threadOK = try await evalStep("step2-ok", """
            (()=>{
              const thoughts = [...document.querySelectorAll('#thread .steps > .thinking-content:not(.peer-card)')];
              const peerThoughts = [...document.querySelectorAll('#thread .peer-card .thinking-content')];
              const peer = document.querySelector('#thread .peer-card');
              const thumb = document.querySelector('#thread .step-thumb img');
              return thoughts.length === 1 && thoughts[0].open === false
                && thoughts[0].querySelector('.stream-note')?.textContent.includes('先核对首屏层级与字号')
                && peerThoughts.length === 1 && peerThoughts[0].open === false
                && !!peer && peer.open === false
                && !!thumb && thumb.src.startsWith('data:image/png');
            })()
            """) as? Bool == true
            guard threadOK else { throw LabError("\(width)px 下思考胶囊默认收起、步骤缩略图或子代理卡片渲染异常: \(threadDump)") }

            // 点击缩略图弹出高清大图查看弹窗并关闭
            _ = try await evalStep("step2-thumb", "document.querySelector('#thread .step-thumb').click()")
            try await waitJS("document.querySelector('#modal')?.open && !!document.querySelector('.step-lightbox-img')")
            _ = try await evalStep("step2-thumb-close", "document.querySelector('#close-modal').click()")
            try await waitJS("!document.querySelector('#modal')?.open")

            // 展开子代理卡片校验完整委派指令、步骤与 9.3/10 完整答复
            _ = try await evalStep("step2-peer-open", "document.querySelector('#thread .peer-card > summary').click()")
            try await waitJS("""
                document.querySelector('#thread .peer-card')?.open === true
                  && document.querySelector('#thread .peer-card .peer-task-text')?.textContent.includes('首屏视觉层次')
                  && document.querySelector('#thread .peer-card .peer-reply-wrap')?.textContent.includes('9.3/10')
                """)

            // 3. 思考强度面板顶部「显示思考过程」开关实时生效（同步隐藏/恢复主对话与子代理思考块）
            _ = try await evalStep("step3-open", "document.querySelector('[data-do=\"thinking\"]').click()")
            try await waitJS("document.querySelector('#modal')?.open && document.querySelector('#thinking-show-reasoning')?.checked === true")
            _ = try await evalStep("step3-off", """
                (()=>{
                  const cb = document.querySelector('#thinking-show-reasoning');
                  cb.checked = false;
                  cb.dispatchEvent(new Event('change'));
                })()
                """)
            try await waitJS("document.querySelectorAll('#thread .thinking-content:not(.peer-card)').length === 0")
            _ = try await evalStep("step3-on", """
                (()=>{
                  const cb = document.querySelector('#thinking-show-reasoning');
                  cb.checked = true;
                  cb.dispatchEvent(new Event('change'));
                })()
                """)
            try await waitJS("document.querySelectorAll('#thread .steps > .thinking-content:not(.peer-card)').length === 1 && document.querySelectorAll('#thread .peer-card .thinking-content').length === 1")
            _ = try await evalStep("step3-close", "document.querySelector('#close-modal').click()")
            try await waitJS("!document.querySelector('#modal')?.open")

            // 4. 注入多条统一模型池长名称档案（使用 AuthoringBridges.swift 真实 defaultModel 字段），打开模型设置弹窗，验证在 420px/460px 下零横向溢出（含展开高级连接设置）！
            _ = try await evalStep("step4-open", """
                window.labUnifiedModelChanged({
                  hasUnifiedProvider: true,
                  profiles: [
                    {
                      id: 'p1',
                      name: '主力视觉与长思考超级模型配置-OpenRouter-Claude-Opus-4.6',
                      provider: 'openai',
                      baseURL: 'https://openrouter.ai/api/v1',
                      defaultModel: 'anthropic/claude-opus-4-6-extended-thinking-20260401',
                      cachedModels: [],
                      auth: 'auto',
                      hasKey: true
                    },
                    {
                      id: 'p2',
                      name: '独立视觉排版验收官高分专用模型-Gemini-3-Pro-Preview',
                      provider: 'google',
                      baseURL: 'https://generativelanguage.googleapis.com/v1beta',
                      defaultModel: 'google/gemini-3-pro-preview-vision-experimental',
                      cachedModels: [],
                      auth: 'auto',
                      hasKey: true
                    }
                  ],
                  config: { provider: 'openai', baseURL: 'https://openrouter.ai/api/v1', model: 'anthropic/claude-opus-4-6-extended-thinking-20260401', connectionID: 'u1', vision: true }
                });
                document.querySelector('#model').click();
                """)
            try await waitJS("""
                document.querySelector('#modal')?.open
                  && document.querySelectorAll('.unified-pool-box .record').length === 2
                  && document.querySelector('.unified-pool-box')?.textContent.includes('anthropic/claude-opus-4-6-extended-thinking-20260401')
                  && document.querySelector('.unified-pool-box')?.textContent.includes('google/gemini-3-pro-preview-vision-experimental')
                """)
            let overflowCheckJS = """
            (()=>{
              const modal = document.querySelector('#modal');
              const body = document.querySelector('#modal-body');
              const bodyRect = body.getBoundingClientRect();
              const records = [...body.querySelectorAll('.unified-pool-box .record')];
              const maxRight = Math.max(0, ...records.map(r => r.getBoundingClientRect().right));
              const ok = modal.scrollWidth <= modal.clientWidth + 1
                && body.scrollWidth <= body.clientWidth + 1
                && getComputedStyle(body).overflowX === 'hidden'
                && maxRight <= bodyRect.right + 1;
              return JSON.stringify({
                ok,
                modalScrollW: modal.scrollWidth, modalClientW: modal.clientWidth,
                bodyScrollW: body.scrollWidth, bodyClientW: body.clientWidth,
                bodyRight: Math.round(bodyRect.right), maxRecordRight: Math.round(maxRight),
                overflowX: getComputedStyle(body).overflowX,
                advancedOpen: !!body.querySelector('details.advanced')?.open
              });
            })()
            """
            let beforeAdv = try await evalStep("step4-before-adv", overflowCheckJS) as? String ?? ""
            guard beforeAdv.contains("\"ok\":true") else { throw LabError("\(width)px 分屏模型弹窗（收起高级）发生横向溢出: \(beforeAdv)") }
            // 展开 .advanced 高级连接设置复测零横向溢出
            _ = try await evalStep("step4-open-adv", "document.querySelector('#modal-body details.advanced > summary').click()")
            try await waitJS("document.querySelector('#modal-body details.advanced')?.open === true")
            let afterAdv = try await evalStep("step4-after-adv", overflowCheckJS) as? String ?? ""
            guard afterAdv.contains("\"ok\":true") else { throw LabError("\(width)px 分屏模型弹窗（展开高级连接设置）发生横向溢出: \(afterAdv)") }
            _ = try await evalStep("step4-close", "document.querySelector('#close-modal').click()")
            try await waitJS("!document.querySelector('#modal')?.open")

            // 5. 验证 Harness 设置：strictReview 默认开启、busySendMode 默认 steer 且可切换
            _ = try await evalStep("step5-open", "document.querySelector('[data-do=\"harness\"]').click()")
            try await waitJS("document.querySelector('#modal')?.open")
            _ = try await evalStep("step5-agent", "document.querySelector('#harness-tab-agent').click()")
            try await waitJS("document.querySelector('#agent-team-toggle')?.checked === true && document.querySelector('#agent-strict-review-toggle')?.checked === true")
            _ = try await evalStep("step5-back", "document.querySelector('#harness-back').click()")
            try await waitJS("!!document.querySelector('#harness-tab-interface')")
            _ = try await evalStep("step5-interface", "document.querySelector('#harness-tab-interface').click()")
            try await waitJS("document.querySelector('#harness-busy-send-mode')?.value === 'steer'")
            _ = try await evalStep("step5-close", "document.querySelector('#close-modal').click()")
            try await waitJS("!document.querySelector('#modal')?.open")

            print("通过　\(width)px 分屏实测：零横向溢出、无堆叠同步条、思考胶囊开关、图片大图、子代理展开与设置项全部正常")
        }
    }

    func exerciseShelfResumeAndCrossProjectDrawer(tmp: URL) async throws {
        func uid() -> String { UUID().uuidString.lowercased() }
        func jsonString(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
        let frame = CGRect(origin: .zero, size: CGSize(width: 1194, height: 834))

        // 1. 空磁盘以 .resume 打开空白新课件，不操作直接离开时零落盘
        let emptyLibrary = LabLibrary(root: tmp.appendingPathComponent("empty-resume"))
        do {
            let link = NotebookLink(library: emptyLibrary, source: nil, start: .resume, connection: WorkshopConnection(),
                                    submit: { _ in throw LabError("不应提交") }, previous: { nil }, finish: {})
            var ready = false, failure: String?
            link.onReady = { ready = true }
            link.onFailure = { failure = $0 }
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            let host = LabHost(frame: frame, library: emptyLibrary, notebook: link)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.center()
            window.orderFront(nil)
            defer { host.shutDown(); try? link.leave(); window.close() }
            let shell = host.shell
            for _ in 0..<160 {
                if let failure { throw LabError(failure) }
                if ready, (try? await shell.evaluateJavaScript("!!document.querySelector('#app:not(.booting)')")) as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let okBlank = try await shell.evaluateJavaScript("""
                document.querySelector('#project-name')?.textContent === '新课件.html'
                  && document.querySelector('#saved')?.textContent === '草稿未落盘'
                """) as? Bool == true
            guard okBlank else { throw LabError("空磁盘 .resume 未打开未落盘空白新课件") }
            _ = try await shell.evaluateJavaScript("document.querySelector('#chat-new')?.click()")
            try await Task.sleep(for: .milliseconds(250))
            try await host.flushBeforeLeaving(stop: false)
            guard try await emptyLibrary.list().isEmpty else {
                throw LabError("未发送消息、未改代码的空白新课件不应自动落盘")
            }
            print("通过　真实 WebKit 空磁盘 .resume 空白新课件不自动落盘")
        }

        // 2. 跨项目 .resume 自动续接 + 左侧栏统一汇总（含已放入笔记）+ 一键无缝切换 + 跨项目置顶
        let multiLibrary = LabLibrary(root: tmp.appendingPathComponent("multi-resume"))
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let linkedID = uid(), linkedChat = uid()
        let stagedID = uid(), stagedChat = uid()
        let linkedHTML = "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>二次函数</title></head><body><h1>二次函数顶点式</h1></body></html>"
        let stagedHTML = "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>抛物线</title></head><body><h1>抛物线焦点演示</h1></body></html>"
        let linkedPayload = """
        {"format":2,"id":"\(linkedID)","name":"二次函数.html","example":false,"blank":false,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(linkedChat)","chats":[{"id":"\(linkedChat)","name":"顶点式分析","updatedAt":\(now - 60_000),"pinned":false,"archived":false,"unread":false,"folder":"","customName":true,"items":[{"role":"user","text":"讲解顶点式对称轴"},{"role":"assistant","text":"已完成顶点式分析","status":"ok"}]}]}}],"commits":[{"n":1,"parents":[],"label":"初始版本","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(linkedHTML))],"urls":[],"messages":[]}
        """
        let stagedPayload = """
        {"format":2,"id":"\(stagedID)","name":"抛物线.html","example":false,"blank":false,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(stagedChat)","chats":[{"id":"\(stagedChat)","name":"焦点与准线","updatedAt":\(now - 10_000),"pinned":false,"archived":false,"unread":false,"folder":"","customName":true,"items":[{"role":"user","text":"画抛物线焦点"},{"role":"assistant","text":"已生成焦点动画","status":"ok"}]}]}}],"commits":[{"n":1,"parents":[],"label":"初始版本","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(stagedHTML))],"urls":[],"messages":[]}
        """
        _ = try await multiLibrary.save(id: linkedID, name: "二次函数.html", payload: linkedPayload, linkedTo: UUID().uuidString.lowercased(), revision: "rev-linked")
        try await Task.sleep(for: .milliseconds(20))
        _ = try await multiLibrary.save(id: stagedID, name: "抛物线.html", payload: stagedPayload)

        let link = NotebookLink(library: multiLibrary, source: nil, start: .resume, connection: WorkshopConnection(),
                                submit: { _ in throw LabError("不应提交") }, previous: { nil }, finish: {})
        var ready = false, failure: String?
        link.onReady = { ready = true }
        link.onFailure = { failure = $0 }
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let host = LabHost(frame: frame, library: multiLibrary, notebook: link)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.center()
        window.orderFront(nil)
        defer { host.shutDown(); try? link.leave(); window.close() }
        let shell = host.shell
        func waitJS(_ expr: String) async throws {
            for _ in 0..<160 {
                if let failure { throw LabError(failure) }
                if ready, (try? await shell.evaluateJavaScript("!!(\(expr))")) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            let dump = try? await shell.evaluateJavaScript("JSON.stringify({title:document.querySelector('#chat-title')?.textContent,chats:[...document.querySelectorAll('#recent-chats .chat-tag')].map(n=>({id:n.dataset.chat,text:n.textContent})),toast:document.querySelector('#toast')?.textContent})")
            throw LabError("跨项目抽屉超时 \(expr) · \(dump as? String ?? "")")
        }

        // 自动续接最新项目（抛物线）且左侧栏同时显示两个项目的历史对话及「已放入笔记」标记
        try await waitJS("""
            document.querySelector('#project-name')?.textContent === '抛物线.html'
              && document.querySelector('#thread')?.textContent.includes('已生成焦点动画')
              && document.querySelectorAll('#recent-chats .chat-tag').length === 2
              && document.querySelector('#recent-chats .chat-tag[data-chat="\(linkedChat)"]')?.textContent.includes('已放入笔记')
            """)
        print("通过　真实 WebKit .resume 自动续接最新对话且左侧栏跨项目汇总显示「已放入笔记」")

        // 一键点击已放入笔记项目的历史对话，无缝切换到对应 book 与 chatID
        _ = try await shell.evaluateJavaScript("document.querySelector('#recent-chats .chat-tag[data-chat=\"\(linkedChat)\"]').click()")
        try await waitJS("""
            document.querySelector('#project-name')?.textContent === '二次函数.html'
              && document.querySelector('#thread')?.textContent.includes('已完成顶点式分析')
              && document.querySelector('#note-publish')?.textContent === '放入书架'
            """)
        print("通过　真实 WebKit 一键跨项目无缝切换至已放入笔记的历史对话")

        // 按关联课件文件名搜索
        _ = try await shell.evaluateJavaScript("(()=>{const f=document.querySelector('#chat-filter');f.value='抛物线';f.dispatchEvent(new Event('input'))})()")
        try await waitJS("document.querySelectorAll('#recent-chats .chat-tag').length === 1 && document.querySelector('#recent-chats .chat-tag').dataset.chat === '\(stagedChat)'")
        _ = try await shell.evaluateJavaScript("(()=>{const f=document.querySelector('#chat-filter');f.value='';f.dispatchEvent(new Event('input'))})()")
        try await waitJS("document.querySelectorAll('#recent-chats .chat-tag').length === 2")

        // 管理非当前独立草稿：打开「…」应有置顶、删除对话和删除独立课件草稿，并能直接置顶
        _ = try await shell.evaluateJavaScript("document.querySelector('#recent-chats .chat-tag[data-chat=\"\(stagedChat)\"]').closest('.drawer-row').querySelector('.row-more').click()")
        try await waitJS("""
            document.querySelector('dialog')?.open
              && !!document.querySelector("[data-chat-action='pin']")
              && !!document.querySelector("[data-chat-action='delete']")
              && !!document.querySelector("[data-chat-action='delete-project']")
            """)
        _ = try await shell.evaluateJavaScript("document.querySelector(\"[data-chat-action='pin']\").click()")
        try await waitJS("""
            !document.querySelector('dialog')?.open
              && document.querySelector('#recent-chats .side-title')?.textContent === '置顶'
              && document.querySelector('#recent-chats .chat-tag')?.dataset.chat === '\(stagedChat)'
            """)
        print("通过　真实 WebKit 跨项目搜索、管理菜单与原地置顶同步生效")
    }

    func exercise(_ size:CGSize,_ source:InkAuthoringDocument,_ library:LabLibrary,
                  _ output:URL,reopen:Bool) async throws {
        let frame=CGRect(origin:.zero,size:size)
        let link=NotebookLink(library:library,source:source,start:.lesson,connection:WorkshopConnection(),
            submit:{_ in throw LabError("不应提交笔记")},previous:{nil},finish:{})
        var ready=false, failure:String?
        link.onReady={ready=true}
        link.onFailure={failure=$0}
        let window=NSWindow(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
        let host=LabHost(frame:frame,library:library,notebook:link)
        window.isReleasedWhenClosed=false
        window.contentView=host
        window.center()
        window.orderFront(nil)
        defer {host.shutDown();try? link.leave();window.close()}
        let shell=host.shell
        func wait(_ expr:String) async throws {
            for _ in 0..<160 {
                if let failure {throw LabError(failure)}
                if ready,(try? await shell.evaluateJavaScript("!!("+expr+")")) as? Bool==true {return}
                try await Task.sleep(for:.milliseconds(50))
            }
            let info=try? await shell.evaluateJavaScript("[innerWidth,innerHeight,document.querySelector('#app').className,document.querySelector('#toast').textContent,document.querySelector('#boot-error').textContent].join(' ')")
            throw LabError("界面超时 \(expr) · \(info as? String ?? "")")
        }
        func click(_ selector:String) async throws {
            try await wait("""
            (()=>{const b=document.querySelector("\(selector)");if(!b||b.disabled)return false;
             const r=b.getBoundingClientRect();return b.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2))})()
            """)
            _=try await shell.evaluateJavaScript("document.querySelector(\"\(selector)\").click()")
        }
        func verify(_ side:String) async throws {
            let right=side=="right"
            try await wait("""
            (()=>{const q=s=>document.querySelector(s),app=q('#app'),chat=q('#chat').getBoundingClientRect(),
                work=q('.work').getBoundingClientRect(),ref=q('#reference');
              return window.inkNotebook===true && innerWidth===\(Int(size.width)) && innerHeight===\(Int(size.height))
                && app.classList.contains('lesson') && app.dataset.dock==='\(side)'
                && chat.width>=270 && work.width>280 && chat.height>innerHeight*.8
                && \(right ? "chat.left>=work.right-1":"chat.right<=work.left+1")
                && q('#work-name').textContent.includes('正弦函数') && (q('#note-publish').textContent==='已同步原 HTML' || q('#note-publish').textContent==='更新原 HTML')
                && ref.offsetWidth>0 && ref.textContent.includes('第 3 页') && q('#side-key').offsetWidth>0
                && q('#preview-notice').textContent.length>0;
            })()
            """)
            for _ in 0..<100 {
                let view=host.previewForTest
                let page=try? await view.evaluateJavaScript("document.querySelector('.slide.active:not([hidden]) h1')?.textContent")
                if !view.isHidden, page as? String=="正弦函数的图像",
                   let x=try await shell.evaluateJavaScript("document.querySelector('#paper').getBoundingClientRect().x") as? Double,
                   abs(view.frame.minX-x)<1.01{return}
                try await Task.sleep(for:.milliseconds(40))
            }
            throw LabError("预览未显示原课件第 3 页，或原生视图未随对话栏移动")
        }
        try await verify(reopen ? "left":"right")
        if reopen {
            try await wait("document.querySelectorAll('#recent-chats .chat-tag').length===2")
        }else{
            // Reproduce a docked keyboard without resizing the WebKit surface.
            for inset in [380, 0, 410, 0] {
                _ = try await shell.evaluateJavaScript("""
                    document.getElementById('prompt').\(inset > 0 ? "focus" : "blur")();
                    window.labKeyboardInset(\(inset))
                    """)
                try await wait("""
                    (() => {
                      const root=document.querySelector('#app').getBoundingClientRect();
                      const field=document.querySelector('#prompt').getBoundingClientRect();
                      return innerHeight===\(Int(size.height)) && root.top===0 && scrollY===0
                        && root.bottom===innerHeight-\(inset) && field.height>0 && field.bottom<=root.bottom;
                    })()
                    """)
            }
            try await verify("right")
            if size.width==1194 {try await capture(host,output,"lesson-right")}
            try await click("#side-key")
            try await verify("left")
            if size.width==768 {try await capture(host,output,"lesson-left")}
            // Pin the first empty chat to distinguish creation from reuse of an
            // untouched placeholder. This exercises real controls without a key.
            try await click("#chat-list")
            try await click("#recent-chats .selected .row-more")
            try await click("[data-chat-action='pin']")
            try await wait("!document.querySelector('dialog').open")
            try await click("#recent-chats .selected .chat-tag")
            try await click("#chat-new")
            try await wait("document.querySelectorAll('#recent-chats .chat-tag').length===2")
            try await verify("left")
        }
        try await host.flushBeforeLeaving(stop:false)
    }

    func capture(_ host:LabHost,_ output:URL,_ name:String) async throws {
        try await Task.sleep(for:.milliseconds(200))
        let page=try await host.shell.takeSnapshot(configuration:nil)
        let view=host.previewForTest, preview=try await view.takeSnapshot(configuration:nil)
        let image=NSImage(size:host.bounds.size)
        image.lockFocusFlipped(false)
        page.draw(in:host.bounds)
        let dest=CGRect(x:view.frame.minX,y:host.bounds.height-view.frame.maxY,width:view.frame.width,height:view.frame.height)
        NSBezierPath(roundedRect:dest,xRadius:11,yRadius:11).addClip()
        preview.draw(in:dest)
        image.unlockFocus()
        guard let tiff=image.tiffRepresentation,let png=NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:])
        else {throw LabError("截图失败")}
        try png.write(to:output.appendingPathComponent(name+".png"))
    }
}
