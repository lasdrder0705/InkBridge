import Foundation

/// Exercises the native boundary with local synthetic records. No networking.
@main @MainActor
struct NotebookTests {
    static func expect(_ value:Bool, _ label:String) throws {
        guard value else { throw LabError(label) }
        print("通过", label)
    }
    static func reject(_ label:String,_ operation:() async throws -> Void) async throws {
        do {try await operation()} catch {print("通过",label);return}
        throw LabError("应当拒绝："+label)
    }

    static func recentConversations() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let library = LabLibrary(root: tmp)
        func id() -> String { UUID().uuidString.lowercased() }
        let paused = id(), pausedChat = id(), older = id(), olderChat = id()
        let locked = id(), lockedChat = id()
        let user = #"{"role":"user","text":"这段正文不应作为标题"}"#
        let completed = user + #",{"role":"assistant","text":"完成","status":"ok"}"#
        let stopped = user + #",{"role":"assistant","text":"任务已停止。","status":"error"}"#
        let demo = user + #",{"role":"assistant","text":"本机演示","demo":true,"status":"ok"}"#
        func chat(_ key:String, _ time:Int, _ items:String, archived:Bool = false) -> String {
            #"{"id":"\#(key)","name":"对话\#(time)","updatedAt":\#(time),"archived":\#(archived),"items":[\#(items)]}"#
        }
        // 31 版旧稿的工作区在分支内，当前打开的对话可能刚新建，还没有提问。
        func payload(_ key:String, _ chats:[String], other:String = "", media:String = "") -> String {
            let active = id()
            let items = ([chat(active, 900, "")] + chats).joined(separator: ",")
            return """
            {"format":2,"id":"\(key)","name":"新课件.html","example":false,"blank":true,"truncated":false,"git":{"current":"备课","branches":[{"name":"main","head":1,"workspace":{"chats":[\(other)]}},{"name":"备课","head":1,"workspace":{"activeChat":"\(active)","chats":[\(items)]}}],"commits":[{"n":1,"parents":[],"label":"初始版本","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":["<html><body>课件</body></html>"],"urls":[\(media)],"messages":[]}
            """
        }
        let first = payload(paused, [chat(id(), 800, completed, archived: true), chat(id(), 650, demo),
                                     chat(id(), 220, completed), chat(pausedChat, 500, stopped)],
                            other: chat(id(), 990, completed))
        _ = try await library.save(id: paused, name: "课件一", payload: first)
        _ = try await library.save(id: older, name: "课件二", payload: payload(older, [chat(olderChat, 300, completed)]))
        let empty = id(), sample = id(), bound = id(), broken = id()
        _ = try await library.save(id: empty, name: "没有提问", payload: payload(empty, [chat(id(), 999, #"{"role":"notice","text":"欢迎"}"#)]))
        _ = try await library.save(id: sample, name: "示例", payload: payload(sample, [chat(id(), 999, demo)]))
        _ = try await library.save(id: bound, name: "已绑定", payload: payload(bound, [chat(id(), 999, completed)]), linkedTo: id(), revision: "版本")
        _ = try await library.save(id: broken, name: "损坏", payload: String(payload(broken, [chat(id(), 990, completed)]).dropLast()))
        let damaged = id()
        let missing = payload(damaged, [chat(id(), 990, completed)]).replacingOccurrences(of: #""source":0"#, with: #""source":9"#)
        _ = try await library.save(id: damaged, name: "版本引用失效", payload: missing)
        _ = try await library.save(id: id(), name: "编号不符", payload: first)
        _ = try await library.save(id: locked, name: "窗口占用", payload: payload(locked, [chat(lockedChat, 700, user)]))
        let session = library.newSession()
        _ = try await library.reserve(locked, session: session, notebook: nil, existing: true)
        let rows = try await library.recentConversations()
        try expect(rows == [
            InkRecentConversation(id: paused, chatID: pausedChat, title: "对话500", name: "课件一", updated: 500, needsReview: true),
            InkRecentConversation(id: older, chatID: olderChat, title: "对话300", name: "课件二", updated: 300, needsReview: false)
        ], "书架按当前分支的真实会话时间找回旧版停止任务，排除示例、归档、空稿、损坏、绑定及占用中的草稿")
        try expect(try await library.recentConversations(limit: 0).isEmpty, "零条历史不读取会话")
        try expect(try await library.recentConversations(limit: 1) == [rows[0]], "每个草稿只列最近一条会话")
        library.endSession(session)
        let released = try await library.recentConversations(limit: 1).first
        try expect(released?.chatID == lockedChat && released?.needsReview == true, "其他窗口关闭后可恢复未收到回答的提问")
        let nextSession = library.newSession()
        defer { library.endSession(nextSession) }
        _ = try await library.reserve(older, session: nextSession, notebook: nil, existing: true)
        try expect(try await !library.recentConversations().contains(where: { $0.id == older }), "索引缓存不绕过新窗口的草稿锁")
        let replacement = id()
        let large = payload(paused, [chat(replacement, 850, completed)], media: "\"data:image/png;base64," + String(repeating: "A", count: 9*1024*1024) + "\"")
        _ = try await library.save(id: paused, name: "新版", payload: large)
        let top = try await library.recentConversations(limit: 1).first
        try expect(top?.chatID == replacement && top?.needsReview == false && top?.name == "新版", "保存刷新缓存，源码和图片超出元数据读取上限时仍能显示会话")
        try await library.delete(id: paused)
        try expect(try await !library.recentConversations().contains(where: { $0.id == paused }), "删除后索引不会保留旧会话")
    }

    static func concurrentWindows() async throws {
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:tmp)}
        let library=LabLibrary(root:tmp)
        let notebook=UUID(),owner=notebook.uuidString.lowercased(),id=UUID().uuidString.lowercased()
        let scratch=UUID().uuidString.lowercased(),chat=UUID().uuidString.lowercased()
        let payload="""
        {"id":"\(id)","format":2,"sources":["<p>示例</p>"],"git":{"branches":[{"workspace":{"activeChat":"\(chat)","chats":[{"id":"\(chat)","items":[{"text":"讲一讲"}]}]}}]}}
        """
        _=try await library.save(id:id,name:"同一课件",payload:payload,linkedTo:owner,revision:"v1")
        _=try await library.save(id:scratch,name:"草稿",payload:"独立课件")
        let source=InkAuthoringDocument(id:notebook,name:"同一课件",html:"<p>示例</p>",revision:"v1",page:nil,
                                         hasInk:false,entry:tmp.appendingPathComponent("index.html"),directory:tmp)
        func window()->NotebookLink {
            NotebookLink(library:library,source:source,start:.lesson,connection:WorkshopConnection(),
                         submit:{_ in notebook},previous:{nil},finish:{})
        }
        let first=window(),second=window()
        let firstOpened=try await first.initial()["note"] as! [String:Any]
        try expect(firstOpened["id"] as? String==id && firstOpened["resume"] as? Bool==true,
                   "第一窗口严格 1:1 复用已有规范 .inklab")
        try await reject("同一 HTML 项目已被第一窗口占用时，第二窗口拒绝进入而绝不克隆分裂重复 .inklab") {
            _=try await second.initial()
        }
        try expect(try await library.list().filter { $0.notebook == owner }.count == 1,
                   "并发打开不产生第二份重复 .inklab")
        try expect(try await first.select(id),"第一窗口原稿未被挤占")
        _=try await first.save(id,name:"主稿",payload:"第一窗口")
        let reload=try await first.initial()["note"] as! [String:Any]
        try expect(reload["id"] as? String==id,"重载保持当前窗口的草稿绑定")
        _=try await first.select(scratch)
        let secondShelf=NotebookLink(library:library,source:nil,start:.drafts,connection:WorkshopConnection(),
                                     submit:{_ in notebook},previous:{nil},finish:{})
        _=try await secondShelf.initial()
        try await reject("列表过期也不能删除另一窗口使用的草稿"){try await secondShelf.delete(scratch)}
        try await reject("不能接管另一窗口正在写入的草稿"){_=try await secondShelf.select(scratch)}
        try await reject("不能读取另一窗口正在写入的草稿"){_=try await secondShelf.read(scratch)}
        try await reject("未选中过的草稿拒绝后台写入"){_=try await secondShelf.save(scratch,name:"错误",payload:"错误")}
        let oldPrefs = #"{"steps":12,"harness":{"team":false,"peerSteps":4,"globalPrompt":"完整保留"},"turns":8}"#
        let prefsFile = tmp.appendingPathComponent(".workshop-preferences.json")
        try Data(oldPrefs.utf8).write(to:prefsFile)
        let loaded = try await library.preferences(session:first.sessionID)
        try expect(!loaded.contains("steps") && !loaded.contains("peerSteps") && loaded.contains("完整保留") && loaded.contains("turns"),
                   "恢复旧版设置时移除任务上限并保留其余偏好")
        let migrated = try await library.preferences(#"{"dockSide":"left","autoSyncBoundHTML":true,"autoCompact":true,"compactThreshold":0.82}"#,session:first.sessionID)
        try expect(try String(contentsOf:prefsFile,encoding:.utf8)==migrated && !migrated.contains("steps") && !migrated.contains("peerSteps")
                   && migrated.contains("完整保留") && migrated.contains("left") && migrated.contains("autoSyncBoundHTML") && migrated.contains("autoCompact"),
                   "首次保存后旧上限不会恢复，且允许保存新偏好键")
        _=try await library.preferences(session:secondShelf.sessionID)
        let large=String(repeating:"a",count:147456)
        _=try await library.preferences(#"{"harness":{"prompt":"\#(large)"}}"#,session:first.sessionID)
        let merged=try await library.preferences(#"{"permission":"read"}"#,session:secondShelf.sessionID)
        try expect(merged.contains(large) && merged.contains("permission"),"超过旧上限的设置和不同窗口偏好补丁可合并")
        try await reject("设置并发冲突不能静默覆盖"){_=try await library.preferences(#"{"permission":"full"}"#,session:first.sessionID)}
        try await reject("禁止存入未知顶级键"){_=try await library.preferences(#"{"key":"test"}"#)}
        try library.removeProjects(for:notebook)
        _=try await first.projects()
        try await reject("更新草稿列表后后台任务不能把已删除的笔记复活成独立草稿"){
            _=try await first.save(id,name:"遗留草稿",payload:"未保存内容")
        }
        try first.leave()
        _=try await secondShelf.projects()
        try expect(try await !secondShelf.select(scratch),"关闭窗口后释放草稿")
        try await reject("关闭后不能再后台写入"){_=try await first.save(scratch,name:"错误",payload:"错误")}
        try secondShelf.leave()
        try second.leave()
    }

    static func minimizedWindows() async throws {
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:tmp)}
        let library=LabLibrary(root:tmp)
        let a=UUID().uuidString.lowercased(), b=UUID().uuidString.lowercased()
        let chatA=UUID().uuidString.lowercased(), chatB=UUID().uuidString.lowercased()
        func link() -> NotebookLink {
            NotebookLink(library:library,source:nil,start:.drafts,connection:WorkshopConnection(),
                         submit:{ _ in throw LabError("不得自动写回") },previous:{nil},finish:{})
        }
        let current=link()
        var events=[InkAuthoringActivity]()
        current.onMinimize={events.append($0)}
        current.onActivity={events.append($0)}
        try expect(try await current.initial()["canMinimize"] as? Bool == true,"返回能力随笔记宿主启用")
        for draft in [a,b] {
            _=try await current.select(draft)
            _=try await current.save(draft,name:"新课件.html",payload:"临时课件")
        }
        func args(_ id:String,_ chat:String,_ count:Int) -> [String:Any] {
            ["title":"相同标题","name":"新课件.html","count":count,"draftID":id,"chatID":chat,"resumable":true]
        }
        try await reject("没有选中过的草稿不能成为返回目标") {
            try current.updateActivity(args(UUID().uuidString.lowercased(),chatB,1),minimize:true,running:1)
        }
        try current.updateActivity(args(a,chatA,2),minimize:true,running:2)
        try expect(!current.finished && events.last?.resumable==false,"收起仍保留任务且运行中不允许释放")
        let other=link()
        _=try await other.initial()
        try await reject("收起后另一个窗口不能接管草稿"){_=try await other.read(a)}
        current.interrupted()
        let restored=try await current.initial()
        try expect(restored["restoreID"] as? String==a && restored["restoreChatID"] as? String==chatA &&
                   events.last?.conversation.needsReview==true,"重载以任务草稿与对话编号为准，不跳到最后浏览的同名课件")
        current.resume()
        try current.updateActivity(args(a,chatA,2),minimize:true,running:2)
        try current.updateActivity(args(b,chatB,1),minimize:false,running:1)
        try current.updateActivity(args(b,chatB,0),minimize:false,running:0)
        let target=events.last!.conversation
        try expect(target.id==b && target.chatID==chatB && events.last!.resumable,"多任务卡片跟随剩余任务，保存后可以释放")
        current.invalidate()
        other.restoreOnStart=target
        let reopened=try await other.initial()
        let reopenedBody=try await other.read(b)
        try expect(reopened["restoreID"] as? String==b && reopened["restoreChatID"] as? String==chatB &&
                   reopenedBody=="临时课件","窗口释放后按卡片重开同一草稿")
        other.invalidate()

        let notebook=UUID()
        let source=InkAuthoringDocument(id:notebook,name:"原课件",html:"<h1>原稿</h1>",revision:"v1",
            page:1,hasInk:true,entry:tmp.appendingPathComponent("source.html"),directory:tmp)
        func sourceLink() -> NotebookLink {
            let link=NotebookLink(library:library,source:source,start:.lesson,connection:WorkshopConnection(),
                         submit:{ _ in throw LabError("不得自动写回") },previous:{ "原稿备份" },finish:{})
            link.onMinimize={events.append($0)}
            link.onActivity={events.append($0)}
            return link
        }
        let bound=sourceLink()
        let initial=try await bound.initial()
        let main=(initial["note"] as! [String:Any])["id"] as! String
        _=try await bound.select(main)
        _=try await bound.save(main,name:"同名",payload:"主稿")
        var copies=[InkRecentConversation]()
        for rev in ["v1","v0"] {
            let copy=UUID().uuidString.lowercased()
            _=try await library.save(id:copy,name:"同名",payload:"副本",linkedTo:notebook.uuidString.lowercased(),revision:rev)
            _=try await bound.projects()
            _=try await bound.select(copy)
            try bound.updateActivity(args(copy,chatB,1),minimize:true,running:1)
            try bound.updateActivity(args(copy,chatB,0),minimize:false,running:0)
            try expect(events.last?.resumable==false,"同名副本 \(rev) 收起结束后必须保留原窗口")
            copies.append(events.last!.conversation)
            bound.resume()
            try await reject("同名副本 \(rev) 仍然没有主稿权限"){_=try await bound.prior(copy)}
        }
        _=try await bound.select(main)
        try bound.updateActivity(args(main,chatA,1),minimize:true,running:1)
        try bound.updateActivity(args(main,chatA,0),minimize:false,running:0)
        let original=events.last!.conversation
        try expect(events.last!.resumable && original.boundSource==notebook,"只有绑定的主稿完成保存后可以释放")
        bound.invalidate()
        for copy in copies {
            let reopened=sourceLink()
            reopened.restoreOnStart=copy
            try await reject("副本不能通过重新打开变成主稿"){_=try await reopened.initial()}
            reopened.invalidate()
        }
        let restoredMain=sourceLink()
        restoredMain.restoreOnStart=original
        let result=try await restoredMain.initial()
        _=try await restoredMain.select(main)
        let prior=try await restoredMain.prior(main)
        try expect(result["restoreID"] as? String==main && prior=="原稿备份","主稿释放后仍恢复到原来的草稿与原稿权限")
        restoredMain.invalidate()
    }

    static func main() async throws {
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:tmp)}
        let library=LabLibrary(root:tmp)
        let a=UUID(), b=UUID(), owner=a.uuidString.lowercased()
        let old=UUID().uuidString.lowercased(), other=UUID().uuidString.lowercased(), scratch=UUID().uuidString.lowercased()
        _=try await library.save(id:old,name:"同名",payload:"历史模板",linkedTo:owner,revision:"older")
        _=try await library.save(id:other,name:"同名",payload:"第二份笔记",linkedTo:b.uuidString.lowercased(),revision:"version")
        _=try await library.save(id:scratch,name:"同名",payload:"独立草稿")
        let source=InkAuthoringDocument(id:a,name:"同名",html:"<h1>原稿</h1>",revision:"version",
                  page:4,hasInk:true,entry:tmp.appendingPathComponent("index.html"),directory:tmp)
        var sent=[InkAuthoringOutput]()
        var finish=0
        let connection=WorkshopConnection()
        func link(_ book:InkAuthoringDocument?)->NotebookLink {
            NotebookLink(library:library,source:book,start:book==nil ? .drafts:.lesson,connection:connection,
              submit:{output in sent.append(output);return output.replace ? a:UUID()},
              previous:{"上一版"},finish:{finish+=1})
        }
        try await concurrentWindows()
        try await recentConversations()
        try await minimizedWindows()
        let editor=link(source)
        let opened=try await editor.initial()
        let note=opened["note"] as! [String:Any], id=note["id"] as! String
        try expect(id==old && note["resume"] as? Bool==true && note["externalChange"] as? Bool==true,
                   "原 HTML 版本变化时严格 1:1 复用原 .inklab 并标记 externalChange，绝不分裂新副本")
        try expect(try await editor.select(id),"关联原稿可读本地素材")
        _=try await editor.save(id,name:"第一版",payload:"新改稿")
        try expect(try await editor.prior(id)=="上一版","原稿可预览备份")
        try await reject("不可删除当前稿"){try await editor.delete(id)}
        try await reject("无 libraryProvider 隔离模式下不可读取其他笔记"){_=try await editor.read(other)}
        try await reject("无 libraryProvider 隔离模式下不可切入其他笔记"){_=try await editor.select(other)}
        try expect(try await !editor.select(scratch),"独立草稿不共享资源目录")
        try await reject("切换项目后不能覆盖原稿"){_=try await editor.publish(id:scratch,name:"测试",html:"不同课件",replace:true)}
        _=try await editor.save(id,name:"后台保存",payload:"后台内容")
        let updated=try await library.list().first{$0.id==id}
        try expect(updated?.notebook==owner && updated?.revision=="version","后台草稿保存不改变笔记归属")
        try expect(try await library.read(id:scratch)=="独立草稿","后台保存不影响当前工作副本")
        try await reject("后台保存不改变当前发布目标"){_=try await editor.publish(id:id,name:"后台",html:"改稿",replace:true)}
        try expect(try await editor.select(id),"切回规范原稿可读原包")
        _=try await editor.publish(id:id,name:"新建",html:"历史模板",replace:false)
        try expect(sent.count==1 && sent.last?.source?.id==a && sent.last?.replace==false,"规范原稿可显式携素材另存副本")
        try await reject("重复提交被拒绝"){_=try await editor.publish(id:id,name:"重复",html:"历史模板",replace:false)}
        try editor.leave()
        try expect(finish==1,"编辑结束只返回一次")
        let next=link(source)
        let reopened=try await next.initial()["note"] as! [String:Any]
        try expect(reopened["id"] as? String==id && reopened["resume"] as? Bool==true,"恢复同一原稿及版本")
        _=try await next.select(id)
        try await reject("无变化不覆盖"){_=try await next.publish(id:id,name:"同名",html:source.html,replace:true)}
        _=try await next.publish(id:id,name:"同名",html:"<h1>新内容</h1>",replace:true)
        try expect(sent.count==2 && sent.last?.source?.id==a && sent.last?.replace==true,"仅当前原稿允许确认应用")
        try next.leave()
        let shelf=link(nil)
        _=try await shelf.initial()
        let shelfIDs=Set(try await shelf.projects().map(\.id))
        try expect(shelfIDs == [old,other,scratch],"原窗口释放后从书架打开可访问全部未占用项目（含已放入笔记与独立草稿）")
        try expect(try await !shelf.select(other),"无 libraryProvider 时从书架打开已关联笔记的草稿不共享原笔记本地素材")
        _=try await shelf.save(other,name:"同名续聊",payload:"续聊后内容")
        let preserved=try await library.list().first{$0.id==other}
        try expect(preserved?.notebook==b.uuidString.lowercased() && preserved?.revision=="version",
                   "从书架续聊保存后完整保留原笔记绑定元数据")
        try await reject("无 libraryProvider 时从书架不能直接覆盖原笔记"){
            _=try await shelf.publish(id:other,name:"同名续聊",html:"<h1>新</h1>",replace:true)
        }
        _=try await shelf.publish(id:other,name:"另存新笔记",html:"<h1>新</h1>",replace:false)
        try expect(sent.count==3 && sent.last?.source==nil && sent.last?.replace==false,"无 libraryProvider 时从书架只能另存为新笔记")
        let stillLinked=try await library.list().first{$0.id==other}
        try expect(stillLinked?.notebook==b.uuidString.lowercased() && stillLinked?.revision=="version",
                   "从书架另存新笔记后不劫持原草稿的笔记绑定")
        try shelf.leave()
        let shelfDelete=link(nil)
        _=try await shelfDelete.initial()
        try await reject("从书架不能直接删除已放入笔记的课件草稿"){try await shelfDelete.delete(other)}
        try shelfDelete.leave()
        try await resumeAndCrossProject()
        try await stagedCoursewareAPI()
        try await liveSyncKeepOpen()
        try await oneHTMLOneFolderArchitecture()
        try library.removeProjects(for:a)
        let remain=try await library.list()
        try expect(Set(remain.map(\.id))==[scratch,other],"彻底删除只清理指定笔记的全部编辑历史")
        try await reject("迟到的保存不能复活已删除的笔记"){_=try await library.save(id:id,name:"原稿",payload:"遗留",linkedTo:owner)}
    }

    static func resumeAndCrossProject() async throws {
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:tmp)}
        let library=LabLibrary(root:tmp)
        func uid()->String { UUID().uuidString.lowercased() }
        func makePayload(id:String,name:String,blank:Bool=false,chats:[String],activeChat:String,source:String="<html><head><title>演示</title></head><body><h1>课件</h1></body></html>")->String {
            """
            {"format":2,"id":"\(id)","name":"\(name)","example":false,"blank":\(blank),"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(activeChat)","chats":[\(chats.joined(separator: ","))]}}],"commits":[{"n":1,"parents":[],"label":"初始版本","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(source))],"urls":[],"messages":[]}
            """
        }
        func jsonString(_ s:String)->String {
            let data=try! JSONEncoder().encode(s)
            return String(decoding:data,as:UTF8.self)
        }
        func makeChat(id:String,name:String,updatedAt:Int,items:String,pinned:Bool=false,archived:Bool=false,folder:String="")->String {
            #"{"id":"\#(id)","name":"\#(name)","updatedAt":\#(updatedAt),"pinned":\#(pinned),"archived":\#(archived),"unread":false,"folder":"\#(folder)","customName":false,"items":[\#(items)]}"#
        }
        let msg = #"{"role":"user","text":"帮我做一个二次函数交互演示"},{"role":"assistant","text":"已完成","status":"ok"}"#

        // 1. 空磁盘下 .resume 不设置 restoreID（由前端打开空白画布且不自动落盘）
        let emptyLink = NotebookLink(library:library,source:nil,start:.resume,connection:WorkshopConnection(),
                                     submit:{_ in UUID()},previous:{nil},finish:{})
        let emptyInit = try await emptyLink.initial()
        try expect(emptyInit["mode"] as? String == "resume" && emptyInit["restoreID"] == nil,
                   "空磁盘以 .resume 打开时不指定 restoreID")
        try emptyLink.leave()

        // 2. 已放入笔记的项目 + 更新时间更晚的旧空白新课件.html -> .resume 应跳过空白垃圾续接真实对话
        let linkedID = uid(), linkedChat = uid(), archivedChat = uid(), linkedNotebook = UUID().uuidString.lowercased()
        let linkedPayload = makePayload(
            id: linkedID, name: "二次函数.html", blank: false,
            chats: [
                makeChat(id: archivedChat, name: "旧归档", updatedAt: 9000, items: msg, archived: true),
                makeChat(id: linkedChat, name: "讲解顶点式", updatedAt: 2000, items: msg, folder: "函数")
            ],
            activeChat: linkedChat
        )
        _ = try await library.save(id: linkedID, name: "二次函数.html", payload: linkedPayload, linkedTo: linkedNotebook, revision: "rev-1")

        let blankID = uid(), blankChat = uid()
        let blankSource = "<!doctype html><html><head><title>新课件</title></head><body><main><h1>新课件</h1><p>在源码里编辑，或告诉编程助手你想做的课件。</p></main></body></html>"
        let blankPayload = makePayload(
            id: blankID, name: "新课件.html", blank: true,
            chats: [makeChat(id: blankChat, name: "新对话", updatedAt: 5000, items: "")],
            activeChat: blankChat, source: blankSource
        )
        _ = try await library.save(id: blankID, name: "新课件.html", payload: blankPayload)

        let resumeLink = NotebookLink(library:library,source:nil,start:.resume,connection:WorkshopConnection(),
                                      submit:{_ in UUID()},previous:{nil},finish:{})
        let resumed = try await resumeLink.initial()
        try expect(resumed["restoreID"] as? String == linkedID &&
                   resumed["restoreChatID"] as? String == linkedChat &&
                   resumed["autoResume"] as? Bool == true,
                   ".resume 跳过遗留空白新课件并自动续接已放入笔记项目的最新未归档对话")
        try resumeLink.leave()

        // 3. 新增独立暂存项目后，.resume 自动切到更新的独立项目；若被另一窗口占用则回退到已关联项目
        let draftID = uid(), draftChat1 = uid(), draftChat2 = uid()
        let draftPayload = makePayload(
            id: draftID, name: "抛物线.html", blank: false,
            chats: [
                makeChat(id: draftChat1, name: "初稿构思", updatedAt: 3000, items: msg),
                makeChat(id: draftChat2, name: "焦点动画", updatedAt: 4000, items: msg, pinned: true)
            ],
            activeChat: draftChat2
        )
        _ = try await library.save(id: draftID, name: "抛物线.html", payload: draftPayload)

        let resumeLatest = NotebookLink(library:library,source:nil,start:.resume,connection:WorkshopConnection(),
                                        submit:{_ in UUID()},previous:{nil},finish:{})
        let latestInit = try await resumeLatest.initial()
        try expect(latestInit["restoreID"] as? String == draftID && latestInit["restoreChatID"] as? String == draftChat2,
                   ".resume 续接最近活跃项目的最新未归档对话")
        _ = try await resumeLatest.select(draftID)

        // 另一窗口打开 .resume 时，因 draftID 被占用应自动回退到 linkedID
        let secondWindow = NotebookLink(library:library,source:nil,start:.resume,connection:WorkshopConnection(),
                                        submit:{_ in UUID()},previous:{nil},finish:{})
        let fallbackInit = try await secondWindow.initial()
        try expect(fallbackInit["restoreID"] as? String == linkedID && fallbackInit["restoreChatID"] as? String == linkedChat,
                   ".resume 在最新草稿被其他窗口占用时自动回退到下一活跃项目")
        try secondWindow.leave()

        // 4. 跨项目对话列表 listConversations 汇总全部未占用项目（含已放入笔记与独立草稿）并排除空白占位对话
        let list = try await resumeLatest.conversations()
        let chatIDs = list.compactMap { $0["id"] as? String }
        try expect(chatIDs.contains(draftChat2) && chatIDs.contains(draftChat1) && chatIDs.contains(linkedChat) && chatIDs.contains(archivedChat),
                   "跨项目对话索引汇总独立草稿与已放入笔记项目的全部历史对话")
        try expect(!chatIDs.contains(blankChat),"跨项目对话索引不混入其他项目的空白默认新对话")
        let linkedRow = list.first { ($0["id"] as? String) == linkedChat }
        let draftRow = list.first { ($0["id"] as? String) == draftChat2 }
        try expect(linkedRow?["linked"] as? Bool == true && linkedRow?["canDeleteProject"] as? Bool == false &&
                   draftRow?["linked"] as? Bool == false && draftRow?["canDeleteProject"] as? Bool == true,
                   "跨项目对话正确标记「已放入笔记」与独立草稿可删状态")
        try expect(list.first?["id"] as? String == draftChat2,"跨项目对话按置顶优先、更新时间倒序排列")

        // 5. 跨项目原地修改与删除非当前项目对话（不破坏原笔记绑定元数据）
        try await resumeLatest.updateConversation(id: linkedID, chatID: linkedChat, action: "patch",
                                                  changes: ["name": "重命名后的顶点式", "customName": true, "pinned": true, "folder": "二次函数专题"])
        let afterPatch = try await resumeLatest.conversations()
        let patchedRow = afterPatch.first { ($0["id"] as? String) == linkedChat }
        try expect(patchedRow?["name"] as? String == "重命名后的顶点式" && patchedRow?["pinned"] as? Bool == true &&
                   patchedRow?["folder"] as? String == "二次函数专题","跨项目重命名、置顶、分组即时生效")
        let linkedMeta = try await library.list().first { $0.id == linkedID }
        try expect(linkedMeta?.notebook == linkedNotebook && linkedMeta?.revision == "rev-1",
                   "跨项目修改对话保留原笔记绑定元数据")

        try await resumeLatest.updateConversation(id: linkedID, chatID: archivedChat, action: "delete", changes: [:])
        let afterDelete = try await resumeLatest.conversations()
        try expect(!afterDelete.contains { ($0["id"] as? String) == archivedChat } &&
                   afterDelete.contains { ($0["id"] as? String) == linkedChat },
                   "跨项目删除对话仅移除目标对话并保留其余记录")

        // 6. 删除独立空白草稿（非当前打开项目）成功，删除已关联项目被拒绝
        try await resumeLatest.delete(blankID)
        try expect(try await !library.list().contains { $0.id == blankID },"可从对话侧栏删除非当前的独立课件草稿")
        try await reject("不能将已放入笔记的草稿作为独立草稿删除"){ try await resumeLatest.delete(linkedID) }
        try resumeLatest.leave()

        // 7. showProject (restoreProjectOnStart) 支持精确指定 projectID 及可选 chatID
        let openWithChat = NotebookLink(library:library,source:nil,start:.resume,connection:WorkshopConnection(),
                                        submit:{_ in UUID()},previous:{nil},finish:{})
        openWithChat.restoreProjectOnStart = (id: draftID, chatID: draftChat1)
        let withChatInit = try await openWithChat.initial()
        try expect(withChatInit["restoreID"] as? String == draftID &&
                   withChatInit["restoreChatID"] as? String == draftChat1 &&
                   withChatInit["autoResume"] == nil,
                   "showProject(id:chatID:) 精准定位目标项目与对话")
        try openWithChat.leave()

        let openProjectOnly = NotebookLink(library:library,source:nil,start:.resume,connection:WorkshopConnection(),
                                           submit:{_ in UUID()},previous:{nil},finish:{})
        openProjectOnly.restoreProjectOnStart = (id: draftID, chatID: nil)
        let projectOnlyInit = try await openProjectOnly.initial()
        try expect(projectOnlyInit["restoreID"] as? String == draftID && projectOnlyInit["restoreChatID"] == nil,
                   "showProject(id:chatID:nil) 精准打开目标项目")
        try openProjectOnly.leave()
    }

    static func stagedCoursewareAPI() async throws {
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:tmp)}
        let library=LabLibrary(root:tmp)
        func uid()->String { UUID().uuidString.lowercased() }
        func jsonString(_ s:String)->String { String(decoding:try! JSONEncoder().encode(s),as:UTF8.self) }
        let pngURL = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII="

        // 1. 含 <title> 与内联资源 token、缺少 UTF-8 meta 的暂存课件（pending 版本覆盖旧版）
        let stagedID = uid(), stagedChat = uid()
        let oldHTML = "<html><head><title>旧标题</title></head><body>旧内容</body></html>"
        let latestHTML = "<html><head><title>抛物线焦点演示 &amp; 练习</title></head><body><h1>抛物线</h1><img src=\"inkasset://a1\"></body></html>"
        let stagedPayload = """
        {"format":2,"id":"\(stagedID)","name":"新课件.html","example":false,"blank":true,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(stagedChat)","chats":[{"id":"\(stagedChat)","name":"做抛物线课件","updatedAt":2000,"archived":false,"items":[{"role":"user","text":"做抛物线课件"},{"role":"assistant","text":"已生成","status":"ok"}]}]}}],"commits":[{"n":1,"parents":[],"label":"初始版本","at":1,"source":0,"assets":[]}]},"pending":{"n":2,"label":"助手修改","at":2,"source":1,"assets":[{"id":"a1","name":"dot.png","mime":"image/png","data":0}]},"buffer":null,"sources":[\(jsonString(oldHTML)),\(jsonString(latestHTML))],"urls":[\(jsonString(pngURL))],"messages":[]}
        """
        _ = try await library.save(id: stagedID, name: "新课件.html", payload: stagedPayload)

        // 2. 文件名优先（HTML 无 <title>）且无对话但有真实 HTML 内容
        let namedID = uid(), namedChat = uid()
        let namedHTML = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body><h1>三角恒等变换</h1></body></html>"
        let namedPayload = """
        {"format":2,"id":"\(namedID)","name":"三角恒等变换.html","example":false,"blank":false,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(namedChat)","chats":[{"id":"\(namedChat)","name":"新对话","updatedAt":1000,"archived":false,"items":[]}]}}],"commits":[{"n":1,"parents":[],"label":"导入","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(namedHTML))],"urls":[],"messages":[]}
        """
        _ = try await library.save(id: namedID, name: "三角恒等变换.html", payload: namedPayload)

        // 3. 空白模板但有真实对话 -> title 回退到对话标题，hasContent = true
        let chatOnlyID = uid(), chatOnlyChat = uid()
        let blankTemplate = "<!doctype html><html><head><meta charset=\"UTF-8\"><title>新课件</title></head><body><main><h1>新课件</h1><p>在源码里编辑，或告诉编程助手你想做的课件。</p></main></body></html>"
        let chatOnlyPayload = """
        {"format":2,"id":"\(chatOnlyID)","name":"新课件.html","example":false,"blank":true,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(chatOnlyChat)","chats":[{"id":"\(chatOnlyChat)","name":"勾股定理备课讨论","updatedAt":3000,"archived":false,"items":[{"role":"user","text":"帮我设计勾股定理引入"}]}]}}],"commits":[{"n":1,"parents":[],"label":"空白课件","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(blankTemplate))],"urls":[],"messages":[]}
        """
        _ = try await library.save(id: chatOnlyID, name: "新课件.html", payload: chatOnlyPayload)

        // 4. 彻底空白的旧草稿 -> hasContent = false
        let emptyDraftID = uid(), emptyDraftChat = uid()
        let emptyDraftPayload = """
        {"format":2,"id":"\(emptyDraftID)","name":"新课件.html","example":false,"blank":true,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(emptyDraftChat)","chats":[{"id":"\(emptyDraftChat)","name":"新对话","updatedAt":100,"archived":false,"items":[]}]}}],"commits":[{"n":1,"parents":[],"label":"空白课件","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(blankTemplate))],"urls":[],"messages":[]}
        """
        _ = try await library.save(id: emptyDraftID, name: "新课件.html", payload: emptyDraftPayload)

        // 5. 已绑定笔记的项目 -> 不应出现在 stagedCoursewares()
        let alreadyLinkedID = uid()
        _ = try await library.save(id: alreadyLinkedID, name: "已入书架.html", payload: namedPayload.replacingOccurrences(of: namedID, with: alreadyLinkedID), linkedTo: UUID().uuidString.lowercased(), revision: "abc")

        let staged = try await library.stagedCoursewares()
        try expect(staged.count == 4 && !staged.contains(where: { $0.id == alreadyLinkedID }),
                   "stagedCoursewares 仅列出全部 notebook == nil 的独立暂存课件并按更新时间倒序")
        try expect(zip(staged, staged.dropFirst()).allSatisfy { $0.updated >= $1.updated },
                   "stagedCoursewares 按 updated 倒序排列")

        let item1 = staged.first { $0.id == stagedID }
        try expect(item1?.title == "抛物线焦点演示 & 练习" && item1?.chatID == stagedChat &&
                   item1?.chatTitle == "做抛物线课件" && item1?.hasContent == true,
                   "stagedCoursewares 优先提取 HTML <title>、对话 ID/标题与非空内容标记")
        let item2 = staged.first { $0.id == namedID }
        try expect(item2?.title == "三角恒等变换" && item2?.chatTitle == "" && item2?.hasContent == true,
                   "stagedCoursewares 在无 <title> 时使用去掉 .html 的非默认文件名")
        let item3 = staged.first { $0.id == chatOnlyID }
        try expect(item3?.title == "勾股定理备课讨论" && item3?.hasContent == true,
                   "stagedCoursewares 在默认文件名和空白模板下提取对话标题且 hasContent 为 true")
        let item4 = staged.first { $0.id == emptyDraftID }
        try expect(item4?.title == "新课件" && item4?.hasContent == false,
                   "stagedCoursewares 识别未编辑无对话的空白草稿 hasContent 为 false")

        // 6. extractStagedHTML 内联 inkasset:// 素材并自动补 UTF-8 BOM
        let extracted = try await library.extractStagedHTML(id: stagedID)
        try expect(extracted.title == "抛物线焦点演示 & 练习" &&
                   extracted.html.hasPrefix("\u{FEFF}") &&
                   extracted.html.contains(pngURL) &&
                   !extracted.html.contains("inkasset://"),
                   "extractStagedHTML 内联全部素材资源并规范化 UTF-8 编码")
        let extractedWithCharset = try await library.extractStagedHTML(id: namedID)
        try expect(extractedWithCharset.title == "三角恒等变换" && !extractedWithCharset.html.hasPrefix("\u{FEFF}"),
                   "extractStagedHTML 对已有 utf-8 meta 的源码不重复加 BOM")
        try await reject("extractStagedHTML 拒绝已放入笔记的项目"){ _ = try await library.extractStagedHTML(id: alreadyLinkedID) }

        // 7. markStagedAsLinked 更新 header（notebook + SHA256 revision），移出暂存但保留全部对话与版本
        let newNotebookID = UUID()
        let beforePayload = try await library.read(id: stagedID)
        try await library.markStagedAsLinked(id: stagedID, notebookID: newNotebookID, html: extracted.html)
        try expect(try await library.read(id: stagedID) == beforePayload,
                   "markStagedAsLinked 完整保留原对话、分支、素材与版本内容")
        let afterLinkStaged = try await library.stagedCoursewares()
        try expect(!afterLinkStaged.contains(where: { $0.id == stagedID }),
                   "markStagedAsLinked 后课件自然移出「AI 课件暂存」")
        let allAfterLink = try await library.allConversations()
        try expect(allAfterLink.contains(where: { ($0["projectID"] as? String) == stagedID && ($0["linked"] as? Bool) == true }),
                   "markStagedAsLinked 后原对话仍完整留在 DSHGo 全部历史对话中并带已放入笔记标记")

        // 验证用相同 notebookID + SHA256 revision 重新从笔记打开能无缝命中同一 .inklab
        let expectedDigest = try await library.list().first(where: { $0.id == stagedID })?.revision ?? ""
        let noteSession = library.newSession()
        defer { library.endSession(noteSession) }
        let reopened = try await library.openNotebook(newNotebookID.uuidString.lowercased(), revision: expectedDigest, session: noteSession)
        try expect(reopened.id == stagedID && reopened.resume == true && reopened.externalChange == false,
                   "放入笔记后再从笔记内「AI 改课件」能无缝续接同一 .inklab 与对话历史")
        library.endSession(noteSession)

        // 8. deleteStagedCourseware 安全删除未占用暂存草稿，拒绝占用中或已关联笔记的项目
        let holdSession = library.newSession()
        _ = try await library.reserve(emptyDraftID, session: holdSession, notebook: nil, existing: true)
        try await reject("deleteStagedCourseware 拒绝删除正在另一窗口编辑的草稿"){
            try await library.deleteStagedCourseware(id: emptyDraftID)
        }
        library.endSession(holdSession)
        try await reject("deleteStagedCourseware 拒绝删除已关联到笔记的课件"){
            try await library.deleteStagedCourseware(id: stagedID)
        }
        try await library.deleteStagedCourseware(id: emptyDraftID)
        try expect(try await !library.stagedCoursewares().contains(where: { $0.id == emptyDraftID }),
                   "deleteStagedCourseware 安全删除未占用的独立暂存草稿")

        // 9. canvasNoteID 与 notebook 严格分离：不干扰「AI 课件暂存」，按 canvasNoteID 精准聚合与恢复
        let canvasNoteA = UUID().uuidString.lowercased()
        let canvasNoteB = UUID().uuidString.lowercased()
        let sketchDraftA = uid(), sketchChatA = uid()
        let sketchDraftB = uid(), sketchChatB = uid()
        let sketchPayloadA = """
        {"format":2,"id":"\(sketchDraftA)","name":"草图建站A.html","example":false,"blank":false,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(sketchChatA)","chats":[{"id":"\(sketchChatA)","name":"画布线框转网页","updatedAt":9000,"archived":false,"items":[{"role":"user","text":"按手绘草图做主页"}]}]}}],"commits":[{"n":1,"parents":[],"label":"草图初稿","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(namedHTML))],"urls":[],"messages":[]}
        """
        let sketchPayloadB = """
        {"format":2,"id":"\(sketchDraftB)","name":"草图建站B.html","example":false,"blank":false,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(sketchChatB)","chats":[{"id":"\(sketchChatB)","name":"白板概念转演示","updatedAt":9500,"archived":false,"items":[{"role":"user","text":"按白板草图建站"}]}]}}],"commits":[{"n":1,"parents":[],"label":"白板初稿","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(namedHTML))],"urls":[],"messages":[]}
        """
        _ = try await library.save(id: sketchDraftA, name: "草图建站A.html", payload: sketchPayloadA, canvasNoteID: canvasNoteA)
        _ = try await library.save(id: sketchDraftB, name: "草图建站B.html", payload: sketchPayloadB, canvasNoteID: canvasNoteB)
        let stagedWithCanvas = try await library.stagedCoursewares()
        try expect(stagedWithCanvas.contains(where: { $0.id == sketchDraftA }) &&
                   stagedWithCanvas.contains(where: { $0.id == sketchDraftB }),
                   "带 canvasNoteID 且未放入笔记的草图建站草稿仍正常显示在「AI 课件暂存」中")
        let canvasSession = library.newSession()
        defer { library.endSession(canvasSession) }
        let resumedA = try await library.resumeTarget(for: canvasSession, canvasNoteID: canvasNoteA)
        let resumedB = try await library.resumeTarget(for: canvasSession, canvasNoteID: canvasNoteB)
        try expect(resumedA?.id == sketchDraftA && resumedA?.chatID == sketchChatA &&
                   resumedB?.id == sketchDraftB && resumedB?.chatID == sketchChatB,
                   "resumeTarget(canvasNoteID:) 按草图笔记精准恢复各自对话")
        let convsWithCanvas = try await library.allConversations()
        try expect(convsWithCanvas.contains(where: { ($0["projectID"] as? String) == sketchDraftA && ($0["canvasNoteID"] as? String) == canvasNoteA }),
                   "allConversations 暴露 canvasNoteID 供抽屉默认按「本笔记」归组")
    }

    static func liveSyncKeepOpen() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let library = LabLibrary(root: tmp)
        let notebookID = UUID()
        let initialHTML = "<!doctype html><html><body><h1>初版课件</h1></body></html>"
        let source = InkAuthoringDocument(id: notebookID, name: "二次函数", html: initialHTML, revision: "rev-0",
                                          page: 1, hasInk: false, entry: tmp.appendingPathComponent("index.html"), directory: tmp)
        var outputs = [InkAuthoringOutput]()
        var finishCount = 0
        let link = NotebookLink(library: library, source: source, start: .lesson, connection: WorkshopConnection(),
                                submit: { output in outputs.append(output); return notebookID },
                                previous: { nil }, finish: { finishCount += 1 })
        let opened = try await link.initial()
        let draftID = (opened["note"] as! [String: Any])["id"] as! String
        _ = try await link.select(draftID)

        // 1. 首次「同步到笔记并留在这里」(keepOpen: true)：先保存草稿再提交，提交成功但不关闭、不置 submitted，刷新内部 revision
        _ = try await link.save(draftID, name: "二次函数.html", payload: "草稿 V1")
        let htmlV2 = "<!doctype html><html><body><h1>第一次同步</h1></body></html>"
        let warning1 = try await link.publish(id: draftID, name: "二次函数", html: htmlV2, replace: true, keepOpen: true)
        try expect(warning1.isEmpty && outputs.count == 1 && outputs[0].replace == true && outputs[0].keepOpen == true && finishCount == 0,
                   "keepOpen=true 同步到笔记后保持编辑器打开且标记 keepOpen")
        // 相同 HTML 不允许重复同步
        try await reject("keepOpen 同步后相同 HTML 不应重复覆盖") {
            _ = try await link.publish(id: draftID, name: "二次函数", html: htmlV2, replace: true, keepOpen: true)
        }
        // 继续保存草稿，检查绑定元数据已同步更新到新 SHA256 revision
        _ = try await link.save(draftID, name: "二次函数.html", payload: "草稿 V2")
        let metaV2 = try await library.list().first(where: { $0.id == draftID })
        try expect(metaV2?.notebook == notebookID.uuidString.lowercased() && metaV2?.revision != "rev-0" && !(metaV2?.revision?.isEmpty ?? true),
                   "keepOpen 同步后内部 revision 已刷新为最新内容摘要且保持原笔记绑定")

        // 2. 第二次「同步到笔记并留在这里」仍可继续无缝同步
        let htmlV3 = "<!doctype html><html><body><h1>第二次同步</h1></body></html>"
        _ = try await link.publish(id: draftID, name: "二次函数", html: htmlV3, replace: true, keepOpen: true)
        try expect(outputs.count == 2 && outputs[1].keepOpen == true && outputs[1].html == htmlV3,
                   "支持连续多次 keepOpen 同步看效果")

        // 3. 最后一次「应用并返回笔记」(keepOpen: false) 锁定提交后拒绝重复提交
        _ = try await link.save(draftID, name: "二次函数.html", payload: "草稿 V4")
        let htmlV4 = "<!doctype html><html><body><h1>最终应用</h1></body></html>"
        _ = try await link.publish(id: draftID, name: "二次函数", html: htmlV4, replace: true, keepOpen: false)
        try expect(outputs.count == 3 && outputs[2].keepOpen == false, "最终应用 keepOpen=false 正常提交")
        try await reject("最终提交后拒绝再次发布") {
            _ = try await link.publish(id: draftID, name: "二次函数", html: "<h1>不应提交</h1>", replace: true, keepOpen: false)
        }
        try link.leave()
        try expect(finishCount == 1, "最终离开仅回调一次 finish")
    }

    @MainActor
    private final class MockLibraryProvider: InkAuthoringLibraryProvider {
        struct StoredNote {
            var id: UUID
            var title: String
            var entryFileName: String
            var html: String
            var previousHTML: String?
            var revision: String
            var hasInk: Bool
            var isMultiFile: Bool
            var modifiedAt: Double
            var directory: URL
            var entry: URL
        }

        var notes: [UUID: StoredNote] = [:]
        var trashed: Set<UUID> = []
        var overwriteCount = 0
        var createCount = 0
        var lastCopiedFrom: UUID?

        private func digest(_ html: String) -> String {
            // Simple deterministic revision token for unit testing
            String(html.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 16)
        }

        func addNote(id: UUID = UUID(), title: String, entryFileName: String, html: String,
                     hasInk: Bool = false, isMultiFile: Bool = false, root: URL) -> UUID {
            let dir = root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
            let entry = dir.appendingPathComponent(entryFileName)
            notes[id] = StoredNote(
                id: id, title: title, entryFileName: entryFileName, html: html, previousHTML: nil,
                revision: digest(html), hasInk: hasInk, isMultiFile: isMultiFile,
                modifiedAt: Date().timeIntervalSince1970 * 1000, directory: dir, entry: entry
            )
            return id
        }

        func listShelfHTMLCourses() -> [InkAuthoringShelfCourseSummary] {
            notes.values.filter { !trashed.contains($0.id) }.map { n in
                InkAuthoringShelfCourseSummary(
                    id: n.id, title: n.title, entryFileName: n.entryFileName,
                    subjectID: nil, subjectName: "数学", modifiedAt: n.modifiedAt,
                    hasInk: n.hasInk, isMultiFilePackage: n.isMultiFile
                )
            }
        }

        func trashedShelfHTMLCourseIDs() -> Set<UUID> { trashed }

        func loadShelfHTMLDocument(notebookID: UUID) async throws -> InkAuthoringDocument {
            guard let n = notes[notebookID], !trashed.contains(notebookID) else {
                throw LabError("找不到目标 HTML 笔记。")
            }
            return InkAuthoringDocument(
                id: n.id, name: n.title, html: n.html, revision: n.revision,
                page: nil, hasInk: n.hasInk, entry: n.entry, directory: n.directory
            )
        }

        func overwriteShelfHTML(notebookID: UUID, html: String, expectedRevision: String?) async throws -> InkAuthoringDocument {
            guard var n = notes[notebookID], !trashed.contains(notebookID) else {
                throw LabError("找不到目标 HTML 笔记。")
            }
            if let expectedRevision, !expectedRevision.isEmpty, expectedRevision != n.revision {
                throw LabError("HTML 版本已变化。")
            }
            n.previousHTML = n.html
            n.html = html
            n.revision = digest(html)
            n.modifiedAt = Date().timeIntervalSince1970 * 1000
            notes[notebookID] = n
            overwriteCount += 1
            return try await loadShelfHTMLDocument(notebookID: notebookID)
        }

        func createShelfHTML(title: String, html: String, copyingPackageFrom sourceNotebookID: UUID?, subjectID: UUID?) async throws -> InkAuthoringDocument {
            createCount += 1
            lastCopiedFrom = sourceNotebookID
            let id = UUID()
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
            let entryName = sourceNotebookID.flatMap { notes[$0]?.entryFileName } ?? "index.html"
            notes[id] = StoredNote(
                id: id, title: title, entryFileName: entryName, html: html, previousHTML: nil,
                revision: digest(html), hasInk: false,
                isMultiFile: sourceNotebookID.flatMap { notes[$0]?.isMultiFile } ?? false,
                modifiedAt: Date().timeIntervalSince1970 * 1000, directory: dir, entry: dir.appendingPathComponent(entryName)
            )
            return try await loadShelfHTMLDocument(notebookID: id)
        }

        func loadPreviousShelfHTML(notebookID: UUID) async throws -> String? {
            notes[notebookID]?.previousHTML
        }
    }

    static func oneHTMLOneFolderArchitecture() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let library = LabLibrary(root: tmp)
        let provider = MockLibraryProvider()
        func uid() -> String { UUID().uuidString.lowercased() }
        func jsonString(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
        func makePayload(id: String, name: String, chats: [String], activeChat: String, source: String) -> String {
            """
            {"format":2,"id":"\(id)","name":"\(name)","example":false,"blank":false,"truncated":false,"git":{"current":"main","branches":[{"name":"main","head":1,"workspace":{"activeChat":"\(activeChat)","chats":[\(chats.joined(separator: ","))]}}],"commits":[{"n":1,"parents":[],"label":"初始版本","at":1,"source":0,"assets":[]}]},"pending":null,"buffer":null,"sources":[\(jsonString(source))],"urls":[],"messages":[]}
            """
        }
        func makeChat(id: String, name: String, updatedAt: Int, text: String) -> String {
            #"{"id":"\#(id)","name":"\#(name)","updatedAt":\#(updatedAt),"pinned":false,"archived":false,"unread":false,"folder":"","customName":false,"items":[{"role":"user","text":"\#(text)"},{"role":"assistant","text":"已完成","status":"ok"}]}"#
        }

        // 模拟真机书架 3 篇 HTML：
        // - noteQuad（二次函数）：历史上曾分裂出 2 个同源 .inklab（需无损归拢全部对话与分支）
        // - noteCircle（圆）：已有 1 个兼容真机旧 UUID 的 .inklab（保留原 UUID）
        // - noteUnopened（实数教学）：刚导入书架，尚无 .inklab（左侧直接可见并在首次打开时懒创建 1:1 副本）
        let quadHTMLv1 = "<!doctype html><html><head><title>二次函数</title></head><body><h1>二次函数 v1</h1></body></html>"
        let quadHTMLv2 = "<!doctype html><html><head><title>二次函数</title></head><body><h1>二次函数 v2</h1></body></html>"
        let circleHTML = "<!doctype html><html><head><title>圆专题</title></head><body><h1>圆专题</h1></body></html>"
        let realNumHTML = "<!doctype html><html><head><title>实数教学</title></head><body><h1>实数教学</h1></body></html>"

        let noteQuad = provider.addNote(title: "专题01_二次函数", entryFileName: "专题01_二次函数.html", html: quadHTMLv1, hasInk: true, root: tmp)
        let noteCircle = provider.addNote(title: "初三数学_圆", entryFileName: "初三数学_圆.html", html: circleHTML, hasInk: false, root: tmp)
        let noteUnopened = provider.addNote(title: "实数教学", entryFileName: "实数教学.html", html: realNumHTML, hasInk: true, root: tmp)

        let quadRev = provider.notes[noteQuad]!.revision
        let circleRev = provider.notes[noteCircle]!.revision

        // 制造历史同源分裂的 2 个 .inklab（同指向 noteQuad，各有不同对话与不同源码版本）
        let dupA = uid(), chatA1 = uid(), chatA2 = uid()
        let dupB = uid(), chatB1 = uid()
        _ = try await library.save(
            id: dupA, name: "专题01_二次函数.html",
            payload: makePayload(
                id: dupA, name: "专题01_二次函数.html",
                chats: [makeChat(id: chatA1, name: "优化公式排版", updatedAt: 2000, text: "分数上下显示"),
                        makeChat(id: chatA2, name: "增加滑块", updatedAt: 2500, text: "加顶点滑块")],
                activeChat: chatA2, source: quadHTMLv1
            ),
            linkedTo: noteQuad.uuidString.lowercased(), revision: quadRev
        )
        _ = try await library.save(
            id: dupB, name: "专题01_二次函数.html",
            payload: makePayload(
                id: dupB, name: "专题01_二次函数.html",
                chats: [makeChat(id: chatB1, name: "历史旧对话", updatedAt: 1500, text: "旧版改动")],
                activeChat: chatB1, source: quadHTMLv2
            ),
            linkedTo: noteQuad.uuidString.lowercased(), revision: "legacy-old-rev"
        )

        // 兼容真机已存在的单绑定 .inklab（自定义 UUID != notebookID）
        let legacyCircleProj = uid(), circleChat = uid()
        _ = try await library.save(
            id: legacyCircleProj, name: "初三数学_圆.html",
            payload: makePayload(
                id: legacyCircleProj, name: "初三数学_圆.html",
                chats: [makeChat(id: circleChat, name: "补充例题", updatedAt: 3000, text: "题目都没有")],
                activeChat: circleChat, source: circleHTML
            ),
            linkedTo: noteCircle.uuidString.lowercased(), revision: circleRev
        )

        // 再建一个独立暂存草稿（notebook == nil）
        let stagingID = uid(), stagingChat = uid()
        let stagingHTML = "<!doctype html><html><head><title>新三角动画</title></head><body><h1>三角动画</h1></body></html>"
        _ = try await library.save(
            id: stagingID, name: "新三角动画.html",
            payload: makePayload(
                id: stagingID, name: "新三角动画.html",
                chats: [makeChat(id: stagingChat, name: "新建三角动画", updatedAt: 4000, text: "做三角函数交互")],
                activeChat: stagingChat, source: stagingHTML
            )
        )

        // 1. 从书架主入口（source == nil）打开，验证自动无损归拢重复 .inklab 且不删原字节（移至 .migrated-backup）
        let shelfLink = NotebookLink(
            library: library, source: nil, start: .resume,
            libraryProvider: provider,
            connection: WorkshopConnection(),
            submit: { _ in throw LabError("有 libraryProvider 时不应走旧 submit") },
            previous: { nil }, finish: {}
        )
        let initResult = try await shelfLink.initial()
        try expect(initResult["hasLibraryFolders"] as? Bool == true && initResult["openedFromNote"] as? Bool == false,
                   "书架入口暴露 hasLibraryFolders=true 且保留 openedFromNote=false")
        let remainingForQuad = try await library.list().filter { $0.notebook == noteQuad.uuidString.lowercased() }
        try expect(remainingForQuad.count == 1 && remainingForQuad[0].id == dupA,
                   "同源重复 .inklab 已自动无损归拢为唯一规范副本")
        let backupFiles = (try? FileManager.default.contentsOfDirectory(atPath: tmp.appendingPathComponent(".migrated-backup").path)) ?? []
        try expect(backupFiles.contains(where: { $0.hasPrefix(dupB) }),
                   "被吸收的历史次副本完整保留在 .migrated-backup 隐藏目录，零数据丢失")
        let mergedPayload = try await library.read(id: dupA)
        try expect(mergedPayload.contains("优化公式排版") && mergedPayload.contains("增加滑块") &&
                   mergedPayload.contains("历史旧对话") && mergedPayload.contains("legacy/"),
                   "归拢后主副本同时保留全部 3 条历史对话及次副本的 legacy/* Git 分支")

        // 2. 验证 workspaceFolders 列出主界面全部 3 篇 HTML 项目文件夹（含尚未打开过的实数教学）+ 1 个暂存项目
        let folders = try await shelfLink.workspaceFolders()
        let htmlFolders = folders["htmlFolders"] as! [[String: Any]]
        let stagingFolders = folders["stagingFolders"] as! [[String: Any]]
        try expect(htmlFolders.count == 3 && stagingFolders.count == 1,
                   "workspaceFolders 完整列出全部 3 个书架 HTML 文件夹与 1 个暂存项目")
        let quadFolder = htmlFolders.first { ($0["notebookID"] as? String) == noteQuad.uuidString.lowercased() }
        let unopenedFolder = htmlFolders.first { ($0["notebookID"] as? String) == noteUnopened.uuidString.lowercased() }
        try expect(quadFolder?["chatCount"] as? Int == 3 && quadFolder?["projectID"] as? String == dupA,
                   "二次函数项目文件夹聚合全部 3 条归拢后的专属对话")
        try expect(unopenedFolder?["materialized"] as? Bool == false && unopenedFolder?["chatCount"] as? Int == 0,
                   "未打开过的导入 HTML 也在左侧可见，标记 materialized=false")

        // 3. 从书架入口直接选中「二次函数」并原位覆盖更新（绝不新建重复 HTML！）
        let openedQuad = try await shelfLink.openShelfFolder(notebookID: noteQuad.uuidString)
        try expect(openedQuad["projectID"] as? String == dupA && openedQuad["exists"] as? Bool == true &&
                   (openedQuad["note"] as? [String: Any])?["hasInk"] as? Bool == true,
                   "书架入口点击 HTML 文件夹直接打开唯一规范副本并载入笔迹/资源元数据")
        let quadEdited = "<!doctype html><html><head><title>二次函数</title></head><body><h1>二次函数 · 原位更新版</h1></body></html>"
        let applied = try await shelfLink.applyToFolder(id: dupA, notebookID: noteQuad.uuidString, html: quadEdited, keepOpen: true)
        try expect(applied["notebookID"] as? String == noteQuad.uuidString.lowercased() &&
                   applied["unchanged"] as? Bool == false &&
                   provider.overwriteCount == 1 && provider.createCount == 0 &&
                   provider.notes[noteQuad]?.html == quadEdited && provider.notes.count == 3,
                   "书架入口修改已绑定 HTML 直接原位覆盖原 HTML，绝不生成重复 HTML")
        try expect(try await shelfLink.prior(dupA) == quadHTMLv1,
                   "原位覆盖后可通过 prior 读取回退备份")
        try await reject("不可伪造跨项目 notebookID 越权覆写其他 HTML") {
            _ = try await shelfLink.applyToFolder(id: dupA, notebookID: noteCircle.uuidString, html: quadEdited, keepOpen: true)
        }

        // 4. 显式「另存为新笔记副本」创建独立副本且不劫持原项目文件夹绑定
        let copied = try await shelfLink.saveAsCopy(id: dupA, name: "二次函数 公开课副本", html: quadEdited)
        let copyNB = copied["notebookID"] as! String
        try expect(copyNB != noteQuad.uuidString.lowercased() && provider.createCount == 1 && provider.lastCopiedFrom == noteQuad,
                   "显式另存新副本携原包素材创建新笔记")
        let quadMetaAfterCopy = try await library.list().first { $0.id == dupA }
        try expect(quadMetaAfterCopy?.notebook == noteQuad.uuidString.lowercased(),
                   "显式另存后原 .inklab 仍严格保持与原 HTML 的 1:1 绑定")

        // 5. 懒打开此前未建 .inklab 的「实数教学」，分配 1:1 副本并原位覆盖
        let openedReal = try await shelfLink.openShelfFolder(notebookID: noteUnopened.uuidString)
        let realProjID = openedReal["projectID"] as! String
        try expect(realProjID == noteUnopened.uuidString.lowercased() && openedReal["exists"] as? Bool == false,
                   "首次打开已导入 HTML 时自动分配 1:1 项目编号（优先对齐 notebookID）")
        let realPayload = makePayload(id: realProjID, name: "实数教学.html", chats: [], activeChat: uid(), source: realNumHTML)
        _ = try await shelfLink.save(realProjID, name: "实数教学.html", payload: realPayload)
        let realEdited = "<!doctype html><html><head><title>实数教学</title></head><body><h1>实数教学 · 更新</h1></body></html>"
        _ = try await shelfLink.applyToFolder(id: realProjID, notebookID: noteUnopened.uuidString, html: realEdited, keepOpen: true)
        try expect(provider.notes[noteUnopened]?.html == realEdited && provider.overwriteCount == 2,
                   "懒创建项目保存后同样支持直接原位更新原 HTML")

        // 6. 暂存项目「放入书架」(promoteStaging)：原地晋升为正式 1:1 HTML 项目文件夹，保留全部对话并支持后续原位更新
        try expect(try await !shelfLink.select(stagingID), "暂存项目初始无关联包资源")
        let promoted = try await shelfLink.promoteStaging(id: stagingID, name: "新三角动画", html: stagingHTML)
        let promotedNB = UUID(uuidString: promoted["notebookID"] as! String)!
        try expect(promoted["projectID"] as? String == stagingID && provider.createCount == 2,
                   "promoteStaging 创建 1 份书架 HTML 并将原暂存 .inklab 原地绑定")
        try expect(try await !library.stagedCoursewares().contains(where: { $0.id == stagingID }),
                   "晋升后原暂存草稿立即移出「AI 课件暂存」")
        let foldersAfterPromote = try await shelfLink.workspaceFolders()
        let htmlAfter = foldersAfterPromote["htmlFolders"] as! [[String: Any]]
        let stagingAfter = foldersAfterPromote["stagingFolders"] as! [[String: Any]]
        try expect(stagingAfter.isEmpty &&
                   htmlAfter.contains(where: { ($0["notebookID"] as? String) == promotedNB.uuidString.lowercased() && ($0["projectID"] as? String) == stagingID && ($0["chatCount"] as? Int) == 1 }),
                   "晋升后项目自动归入「我的 HTML 项目」且完整保留原有对话")
        let stagingEditedV2 = "<!doctype html><html><head><title>新三角动画</title></head><body><h1>三角动画 V2</h1></body></html>"
        _ = try await shelfLink.applyToFolder(id: stagingID, notebookID: promotedNB.uuidString, html: stagingEditedV2, keepOpen: true)
        try expect(provider.notes[promotedNB]?.html == stagingEditedV2 && provider.createCount == 2 && provider.overwriteCount == 3,
                   "晋升后的项目后续编辑全部原位更新，永不再生成重复 HTML")

        try shelfLink.leave()
    }
}
