#if DEBUG
import SwiftUI
import WebKit
import PencilKit
import InkBridgeKit
import InkBridgeAuthoring

/// Only used by the host-backed test and a developer launch with an explicit
/// diagnostic flag. The notebook store, drafts and defaults are all temporary.
struct AuthoringProbeReport: Codable {
    var passed = [String]()
    var failure: String?
    var build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    var date = Date().timeIntervalSince1970

    func writeResult() {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("InkBridgeAuthoringCheck.json")
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

struct AuthoringProbeView: View {
    let completion: @MainActor (AuthoringProbeReport) -> Void
    @State private var run = AuthoringProbe()

    var body: some View {
        ProbeAnchor(probe: run, completion: completion)
            .courseAuthoring(run.presenter) { run.opened = $0 }
    }
}

private struct ProbeAnchor: UIViewControllerRepresentable {
    let probe: AuthoringProbe
    let completion: @MainActor (AuthoringProbeReport) -> Void
    func makeUIViewController(context: Context) -> UIViewController {
        let root = UIViewController()
        root.view.backgroundColor = .systemBackground
        let status = UILabel()
        status.text = "正在检查课件编辑与手写批注…"
        status.textColor = .secondaryLabel
        status.textAlignment = .center
        status.frame = root.view.bounds
        status.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.view.addSubview(status)
        Task { @MainActor in
            let report = await probe.check(root)
            completion(report)
        }
        return root
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

@MainActor
private final class AuthoringProbe {
    let directory: URL
    let presenter: CourseAuthoringPresenter
    lazy var chatStore = CoursewareStore(rootURL: directory.appendingPathComponent("shelf"))
    var opened: HTMLCoursewareItem?
    private var report = AuthoringProbeReport()
    private var stage = "启动"
    private weak var window: UIWindow?

    init() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("authoring-check-" + UUID().uuidString)
        directory = root
        presenter = CourseAuthoringPresenter(workspaceURL: root.appendingPathComponent("drafts"))
    }

    private func wait(attempts: Int = 160, _ ready: () async throws -> Bool) async throws {
        for _ in 0..<attempts {
            if let message = presenter.error { throw CoursewareAuthoringError(message) }
            if try await ready() { return }
            try await Task.sleep(for: .milliseconds(75))
        }
        throw CoursewareAuthoringError("超时")
    }

    private func ensure(_ condition: Bool) throws {
        guard condition else { throw CoursewareAuthoringError("检查未通过") }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private var webViews: [WKWebView] {
        guard let view = window?.rootViewController?.presentedViewController?.view else { return [] }
        return descendants(view).compactMap { $0 as? WKWebView }
    }

    private func shell(checkToolbar: Bool = true) async throws -> WKWebView {
        var result: WKWebView?
        try await wait {
            for web in self.webViews where web.url?.scheme == "about" {
                if (try? await web.evaluateJavaScript("!!document.querySelector('.notebook:not(.booting) #note-publish:not(:disabled)')") as? Bool) == true {
                    result = web
                    return true
                }
            }
            return false
        }
        guard let result else { throw CoursewareAuthoringError("找不到编辑器") }
        if !checkToolbar { return result }  // New conversations hide the editor toolbar.
        let fits = try await result.evaluateJavaScript("""
        (()=>{const top=document.querySelector('.topbar'),btn=document.querySelector('#note-publish');
          return top.scrollWidth<=innerWidth+2 && btn.getBoundingClientRect().right<=innerWidth+1 && btn.offsetWidth>0})()
        """)
        try ensure(fits as? Bool == true)
        return result
    }

    private func script(_ view: WKWebView, _ code: String) async throws {
        _ = try await view.evaluateJavaScript("(()=>{\(code);return true})()")
    }

    private func press(_ web: WKWebView, _ selector: String) async throws {
        do {
            try await wait {
                (try? await web.evaluateJavaScript("!!document.querySelector('\(selector):not(:disabled)')") as? Bool) == true
            }
        } catch {
            let details = try? await web.evaluateJavaScript("document.getElementById('modal')?.innerText?.slice(0,128)||document.getElementById('toast')?.innerText") as? String
            throw CoursewareAuthoringError("\(selector) 未就绪。\((details ?? ""))")
        }
        try await script(web, "document.querySelector('\(selector)').click()")
    }

    private func closeAndWait(_ web: WKWebView, _ selector: String) async throws {
        try await press(web, selector)
        try await wait {
            if self.presenter.request == nil && self.window?.rootViewController?.presentedViewController == nil { return true }
            if let failure = try? await web.evaluateJavaScript("document.querySelector('#form-error')?.textContent || ''") as? String,
               !failure.isEmpty { throw CoursewareAuthoringError(failure) }
            return false
        }
        try await Task.sleep(for: .milliseconds(150))
    }

    private func typeHTML(_ web: WKWebView, _ html: String) async throws {
        try await press(web, "[data-tab=source]")
        _ = try await web.callAsyncJavaScript("""
            const code=document.querySelector('#code');
            code.value=source;
            code.dispatchEvent(new Event('input'));
            return true;
            """, arguments: ["source":html], in: nil, contentWorld: .page)
    }

    private func stroke(_ overlay: NotabilityOverlayView) {
        let time = CACurrentMediaTime()
        for i in 0...12 {
            let p = PencilSamplePoint(location: CGPoint(x: 110 + i*4, y: 160), timestamp: time + 0.012*Double(i),
                                      normalizedForce: 0.5, rawForce: 1, maximumPossibleForce: 2, altitudeAngle: .pi/2,
                                      azimuthAngle: 0, azimuthUnitVector: .zero, rollAngle: 0, isPredicted: false)
            overlay.handlePencilEvent(PencilCaptureEvent(phase: i == 0 ? .began : (i == 12 ? .ended : .moved),
                coalescedSamples: [p], predictedSamples: [], primarySample: p))
        }
    }

    func check(_ root: UIViewController) async -> AuthoringProbeReport {
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try await wait { root.view.window != nil }
            window = root.view.window
            if ProcessInfo.processInfo.environment["INKBRIDGE_AUTHORING_LOCAL_CHECK"] == "1",
               ProcessInfo.processInfo.environment["INKBRIDGE_CHAT_CHECK"] == "1" {
                try await exerciseChat()
                return report
            }
            let toolsOnly = ProcessInfo.processInfo.environment["INKBRIDGE_TOOL_CHECK"] == "1"
            if toolsOnly || ProcessInfo.processInfo.environment["INKBRIDGE_KEYBOARD_CHECK"] == "1" {
                if !toolsOnly { try await exerciseKeyboard() }
                if toolsOnly {
                    let ai = AIInkCaptureCoordinator.shared
                    let missing = try ai.unlinkedProfiles().count
                    let active = ai.hasAPIKey(for: ai.activeConfiguration)
                    let profile = ai.activeConfiguration
                    let restored = profile.provider == .geminiNative && profile.baseURL == AIProviderKind.geminiNative.defaultBaseURL
                    let stored = UserDefaults.standard.data(forKey: AIRecognitionProfiles.defaultsKey)
                    let persisted = stored.flatMap { try? JSONDecoder().decode(AIConfigurationCatalog.self, from: $0) }
                    let same = persisted?.activeConfiguration == profile
                    report.passed.append("本机识别配置，原地址匹配 \(restored)，持久化一致 \(same)，未关联 \(missing)，当前方案有密钥 \(active)")
                }
                try exerciseLaser()
                try await exerciseToolbar(root)
                try await exercise(root, resizeOnly: true, toolsOnly: toolsOnly)
            } else {
                try await exercise(root)
            }
        } catch {
            report.failure = stage + " · " + String(error.localizedDescription.prefix(200))
            if let request = presenter.request { presenter.close(request) }
        }
        return report
    }

    // The only simulated part is the service. Use the normal composer, native
    // model bridge, isolated browser checks, preview and temporary bookshelf.
    private func exerciseChat() async throws {
        stage = "本机模拟 · 空白课件与临时模型"
        let store = chatStore
        presenter.create(in: store, subject: nil, start: .new)
        var web = try await shell(checkToolbar: false)
        func matches(_ expression: String) async throws -> Bool {
            try await web.evaluateJavaScript("!!(\(expression))") as? Bool == true
        }
        func source() async throws -> String {
            if try await matches("document.querySelector('#app.chat-only')") { try await press(web, "#work-key") }
            try await press(web, "[data-tab=source]")
            guard let html = try await web.evaluateJavaScript("document.querySelector('#code').value") as? String,
                  !html.isEmpty else { throw CoursewareAuthoringError("未载入课件源码") }
            try await press(web, "#show-chat")
            return html
        }
        func minimize() async throws -> CourseEditingSession {
            guard let session=presenter.request else {throw CoursewareAuthoringError("缺少原对话")}
            do { try await closeAndWait(web, "#note-back") }
            catch {
                let status=try? await web.evaluateJavaScript("String(document.querySelector('#toast')?.innerText||'').slice(-100)") as? String
                throw CoursewareAuthoringError("点返回后仍在前台。\(status ?? "")")
            }
            try ensure(presenter.tasks.parked.count==1 && presenter.tasks.parked.first === session)
            try ensure(session.running>0 && session.taskTitle.contains("抛物线") && session.projectName.contains("新课件"))
            try ensure(web.window == nil)
            return session
        }
        func returnToTask(_ session: CourseEditingSession) async throws {
            presenter.resume(session)
            try await wait { self.webViews.contains(where: { $0 === web }) && web.window != nil }
            try ensure(presenter.request === session && presenter.tasks.parked.isEmpty)
            try ensure(try await matches("!!window.chatCheck && !document.querySelector('#thread').textContent.includes('任务已停止。')"))
        }
        func send(_ count: Int) async throws {
            let previous = stage
            let thought = count == 1
            let stream = thought ? "思考" : "正文"
            let selector = thought ? ".answer .thinking-content .body-text" : ".answer > .body-text"
            let prefixes = thought ? ["核对模拟课件", "核对模拟课件，检查页面结构。"] : ["本机模拟课件", "本机模拟课件已完成。"]
            try await press(web, "#send")
            if !thought {
                stage = "本机模拟 · 写入中点返回书架"
                let writing="正在编写课件代码…"
                do {
                    try await wait { try await matches("document.querySelector('#app.working #thread')?.textContent.includes('\(writing)')") }
                } catch {
                    let status=try? await web.evaluateJavaScript("document.querySelector('#thread').innerText.slice(-145)") as? String
                    throw CoursewareAuthoringError("等待写入信号失败。\(status ?? "")")
                }
                stage = "本机模拟 · 写入已经开始，第二次收起助手"
                let task = try await minimize()
                NotificationCenter.default.post(name: Notification.Name("InkBridgeOfflineChatPrefixVisible"), object: writing)
                stage = "本机模拟 · 收起后完成多轮编辑及交互检查"
                try await wait(attempts:480) {
                    if task.running==0 {throw CoursewareAuthoringError("已在到达最终正文前结束")}
                    return try await matches("document.querySelector('#thread')?.textContent.includes('本机模拟课件')")
                }
                try ensure(web.window == nil && presenter.request == nil)
                try ensure(try await matches("document.querySelectorAll('#thread .answer')[1].querySelectorAll('.step.ok').length >= 28"))
                try await returnToTask(task)
                report.passed.append(stage + "，返回同一页面并继续接收正文")
            }
            // The service is still holding the next bytes at each checkpoint.
            // A terminal response followed by a slow UI animation cannot pass.
            for (index, prefix) in prefixes.enumerated() {
                stage = "本机模拟 · 等待\(stream)第 \(index + 1) 段显示"
                try await wait(attempts: thought || index > 0 ? 160 : 480) {
                    if try await matches("window.chatCheck.bad") { throw CoursewareAuthoringError("文字中途消失、重复或工具提前执行") }
                    if try await matches("!document.querySelector('#app.working') && document.querySelectorAll('#thread .answer').length===\(count)") {
                        throw CoursewareAuthoringError("显示增量前请求已结束")
                    }
                    return try await matches("""
                        (()=>{const t=document.querySelector('#app.working #thread');if(!t)return false;
                          const rows=[...t.querySelectorAll('\(selector)')].filter(n=>n.textContent.trim()==='\(prefix)');
                          if(rows.length!==1 || !rows[0].checkVisibility({visibilityProperty:true,opacityProperty:true}))return false;
                          const r=rows[0].getBoundingClientRect(),clip=t.getBoundingClientRect();
                          return r.width>0 && r.height>0 && r.bottom>clip.top && r.top<clip.bottom})()
                        """)
                }
                if thought && index == 0 {
                    stage = "本机模拟 · 思考中返回书架再打开"
                    let task=try await minimize()
                    NotificationCenter.default.post(name: Notification.Name("InkBridgeOfflineChatPrefixVisible"), object: prefix)
                    try await wait { try await matches("window.chatCheck.last['\(prefix)']==='\(prefixes[1])'") }
                    try await returnToTask(task)
                    report.passed.append(stage + "，同一任务收到第二段")
                    continue
                }
                if thought && index == 1 { try await script(web, "window.chatCheck.partial=false") }
                if !thought && index == 1 {
                    stage = "本机模拟 · 在书架等待原任务完成"
                    let task=try await minimize()
                    NotificationCenter.default.post(name: Notification.Name("InkBridgeOfflineChatPrefixVisible"), object: prefix)
                    try await wait(attempts:480) { task.running == 0 }
                    try ensure(task.running == 0 && presenter.request == nil)
                    try await returnToTask(task)
                    report.passed.append(stage + "，状态和最终版本可找回")
                    continue
                }
                NotificationCenter.default.post(name: Notification.Name("InkBridgeOfflineChatPrefixVisible"), object: prefix)
            }
            stage = previous
            try await wait(attempts: 480) {
                try await matches("""
                    !document.querySelector('#app.working') && document.querySelectorAll('#thread .answer').length===\(count)
                    """)
            }
            try ensure(try await matches("!window.chatCheck.bad && window.chatCheck.last['\(prefixes[0])']==='\(prefixes[1])'"))
            report.passed.append("本机模拟 · \(stream)两段均在结束标记前可见，完成后未重复或消失")
        }
        try ensure(try await matches("document.querySelector('#model-name').textContent==='k3.2-flash'"))
        let blank = try await source()
        try await press(web, "[data-do=thinking]")
        try await press(web, "[data-effort=high]")
        try await wait { try await matches("!document.querySelector('#modal').open && document.querySelector('#thinking-name').textContent==='高'") }
        try await press(web, "#access")
        try await press(web, "[data-access=full]")
        try await script(web, "document.querySelector('#permission-network').value='off'")
        try await press(web, "#modal-actions .primary")
        try await wait { try await matches("!document.querySelector('#modal').open && document.querySelector('#access').dataset.mode==='full'") }
        report.passed.append("本机模拟 k3.2-flash，高思考，完全权限，关闭搜索，初始源码 \(blank.utf16.count) 字符")

        stage = "本机模拟 · 三次读取后截断长工具参数"
        let task = "制作一个高二抛物线部分内容的教学html"
        func typePrompt(_ text: String) async throws {
            try await script(web, "const p=document.querySelector('#prompt');p.value='\(text)';p.dispatchEvent(new Event('input'))")
        }
        // Watch all redraws, including the gap between the last answer and
        // automatic browser checks. An end-of-run snapshot misses flicker.
        try await script(web, """
            const t=document.querySelector('#thread'),s=window.chatCheck={bad:false,partial:true,last:{}};
            new MutationObserver(()=>{
              if((s.partial && t.querySelector('.step')) || t.textContent.includes('截断样本'))s.bad=true;
              for(const [selector,first,full] of [
                ['.answer .thinking-content .body-text','核对模拟课件','核对模拟课件，检查页面结构。'],
                ['.answer > .body-text','本机模拟课件','本机模拟课件已完成。']]){
                const hits=[...t.querySelectorAll(selector)].map(n=>n.textContent.trim()).filter(x=>x.includes(first));
                const now=hits[0]||'';
                if(hits.length>1 || !full.startsWith(now) || !now.startsWith(s.last[first]||''))s.bad=true;
                s.last[first]=now;
              }
            }).observe(t,{subtree:true,childList:true,characterData:true});
            """)
        try await typePrompt(task)
        try await send(1)
        guard try await matches("""
            document.querySelectorAll('#thread .step.ok').length===3 &&
            document.querySelector('#thread .body-text.error')?.textContent.includes('输出上限') &&
            !document.querySelector('#thread').textContent.includes('截断样本') &&
            !document.querySelector('#thread .change-card')
            """) else { throw CoursewareAuthoringError("未正确识别截断的工具调用") }
        try ensure(try await source() == blank)
        report.passed.append(stage + "，单轮上限 8192，未显示截断参数，源码无改动")

        stage = "本机模拟 · 从错误旁调整单轮上限"
        try await press(web, ".adjust-output")
        try ensure(try await matches("document.querySelector('#service-output').value==='8192' && document.querySelector('#service-output').closest('details').open"))
        try await script(web, "document.querySelector('#service-output').value='0'")
        try await press(web, "#modal-actions .primary")
        try await wait { try await matches("!document.querySelector('#modal').open") }
        report.passed.append(stage + "，已切换到自动")

        stage = "本机模拟 · 恢复原要求并等待手动发送"
        try await typePrompt("")
        try await press(web, ".resume-generation")
        try ensure(try await matches("""
            document.querySelector('#prompt').value.includes('\(task)') &&
            document.querySelectorAll('#thread .user-message').length===1 && !document.querySelector('#app.working')
            """))
        report.passed.append(stage)
        stage = "本机模拟 · 分轮写 HTML、JS，点击并核对答案"
        try await send(2)
        try ensure(try await matches("""
            (()=>{const a=document.querySelectorAll('#thread .answer')[1];
              return a.querySelector('.change-card') && !a.querySelector('.error') &&
                a.querySelectorAll('.step.ok').length>=30 && a.textContent.includes('本机模拟课件已完成')})()
            """))
        let html = try await source()
        try ensure(html.contains("抛物线练习") && html.contains("focus.js") && !html.contains("截断样本"))
        try ensure(html.utf16.count > 26_000 && html.components(separatedBy: "data-practice=").count == 26)
        report.passed.append(stage + "，自动上限 32768，25 组练习，共 \(html.utf16.count) 字符，自动复查通过")

        stage = "本机模拟 · 正常退出后从 AI 课件暂存找回工作副本"
        try await closeAndWait(web, "#note-back")
        try ensure(presenter.tasks.parked.isEmpty)
        await presenter.refreshStaged()
        guard let staged = presenter.staged.first(where: { $0.chatTitle.contains("抛物线") || $0.title.contains("抛物线") }) else {
            throw CoursewareAuthoringError("AI 课件暂存缺少原课件")
        }
        presenter.openStaged(staged, in: store)
        web=try await shell(checkToolbar:false)
        try ensure(try await matches("!document.querySelector('#modal').open && document.querySelectorAll('#thread .user-message').length===2 && document.querySelector('#thread').textContent.includes('本机模拟课件已完成。')"))
        try ensure(try await source()==html)
        report.passed.append(stage + "，同一对话和全部源码")

        stage = "本机模拟 · 在真实预览中验证抛物线焦点"
        try await press(web, "#work-key")
        try await press(web, "[data-tab=preview]")
        try await wait {
            guard let page = self.webViews.first(where: { $0.url?.scheme == "inkbridge-preview" && !$0.isHidden }) else { return false }
            return (try? await page.evaluateJavaScript("""
                (()=>{const answer=document.querySelector('#answer');if(answer?.textContent!=='待揭晓')return false;
                  document.querySelector('#focus').click();return answer.textContent==='焦点 (1, 0)'})()
                """) as? Bool) == true
        }
        report.passed.append(stage)
        stage = "本机模拟 · 存入临时书架并逐字比对"
        try await press(web, "#note-publish")
        try await press(web, "#note-copy")
        try await wait {
            if let failure = try? await web.evaluateJavaScript("document.querySelector('#form-error')?.textContent || ''") as? String,
               !failure.isEmpty { throw CoursewareAuthoringError(failure) }
            return (try? await web.evaluateJavaScript("!document.querySelector('#modal').open") as? Bool) == true
                && !store.items.isEmpty
        }
        try await closeAndWait(web, "#note-back")
        guard let saved = opened ?? store.items.first else { throw CoursewareAuthoringError("未保存临时课件") }
        try ensure(try await store.authoringSource(for: saved.id).html == html)
        report.passed.append(stage)

        // The explicit stop button is independent from Back. A previously
        // stopped chat must be locatable without replaying a paid request.
        stage = "本机模拟 · 主动停止后从 AI 课件暂存手动恢复"
        presenter.create(in: store, subject: nil, start: .new)
        web = try await shell(checkToolbar:false)
        try await typePrompt(task)
        try await press(web, "#send")
        try await wait { try await matches("document.querySelector('#app.working #thread')?.textContent.includes('核对模拟课件')") }
        try await press(web, "#send.stop")
        try await wait { try await matches("!document.querySelector('#app.working') && document.querySelector('#thread').textContent.includes('任务已停止。')") }
        try await closeAndWait(web, "#note-back")
        await presenter.refreshStaged()
        guard let stopped = presenter.staged.first(where: { $0.chatTitle.contains("抛物线") || $0.title.contains("抛物线") }) else {
            throw CoursewareAuthoringError("未找到已停止的暂存课件")
        }
        presenter.openStaged(stopped, in: store)
        web = try await shell(checkToolbar:false)
        try await press(web, ".resume-generation")
        try ensure(try await matches("""
            document.querySelector('#prompt').value==='\(task)' && !document.querySelector('#app.working') &&
            document.querySelectorAll('#thread .user-message').length===1
            """))
        try await closeAndWait(web, "#note-back")
        report.passed.append(stage + "，未自动重发")
    }

    // Sample a thin strip above the controls in the temporary dark editor.
    // No screenshot or keyboard contents are saved.
    private func headerBrightness(_ web: WKWebView) -> Int? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 12, height: 4)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.translateBy(x: -floor(web.bounds.midX), y: -5)
            web.drawHierarchy(in: web.bounds, afterScreenUpdates: false)
        }
        guard let cg = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        return pixel.withUnsafeMutableBytes { storage -> Int? in
            guard let ctx = CGContext(data: storage.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return storage[3] > 200 ? (Int(storage[0])+Int(storage[1])+Int(storage[2]))/3 : nil
        }
    }

    // Opt-in device regression. Only the temporary, empty Harness is opened.
    private func exerciseKeyboard() async throws {
        stage = "打开空白对话"
        presenter.create(in: CoursewareStore(rootURL: directory.appendingPathComponent("shelf")), subject: nil, start: .new)
        try await wait {
            for web in self.webViews where web.url?.scheme == "about" {
                if try await web.evaluateJavaScript("!!document.querySelector('#app.chat-only:not(.booting) #prompt')") as? Bool == true { return true }
            }
            return false
        }
        guard let web = webViews.first(where: { $0.url?.scheme == "about" }), let host = web.superview else {
            throw CoursewareAuthoringError("找不到对话页")
        }
        try await wait { web.window?.isKeyWindow == true && web.window?.windowScene?.activationState == .foregroundActive }
        try await Task.sleep(for: .milliseconds(700))
        let full = web.bounds.height
        try await script(web, "document.documentElement.dataset.theme='dark'")
        try await Task.sleep(for: .milliseconds(250))
        let initial = headerBrightness(web)
        // JavaScript focus without a user gesture may not summon the system
        // keyboard. In that case also exercise the native layout guide with
        // a real first responder, and record which path the device allowed.
        let field = UITextField(frame: CGRect(x: 12, y: 12, width: 90, height: 36))
        field.accessibilityLabel = "键盘测试"
        host.insertSubview(field, belowSubview: web)
        defer { field.removeFromSuperview() }
        var nativeFocus = false
        for cycle in 1...3 {
            for show in [true, false] {
                stage = "第 \(cycle) 次" + (show ? "弹出键盘" : "收起键盘")
                if show {
                    if nativeFocus { field.becomeFirstResponder() }
                    else {
                        web.becomeFirstResponder()
                        try await script(web, "document.getElementById('prompt').focus()")
                    }
                } else {
                    try await script(web, "document.activeElement.blur()")
                    host.endEditing(true)
                }
                var drift: CGFloat = 0
                var peak = ""
                var samples = [Int]()
                for frame in 0..<100 {
                    let scroll = web.scrollView.layer.presentation() ?? web.scrollView.layer
                    let page = web.layer.presentation() ?? web.layer
                    let change = max(abs(scroll.bounds.minY), abs(page.frame.minY), abs(page.bounds.height - full))
                    if change > drift {
                        drift = change
                        peak = "滚动 \(scroll.bounds.minY)，外框 \(page.frame.minY)，高度 \(page.bounds.height)，动画 \(web.scrollView.layer.animationKeys() ?? [])"
                    }
                    if frame < 26 && frame % 2 == 0 { samples.append(headerBrightness(web) ?? -1) }
                    let covered = full - host.keyboardLayoutGuide.layoutFrame.minY
                    if show && !nativeFocus && frame == 54 && covered < 100 {
                        nativeFocus = true
                        field.becomeFirstResponder()
                    }
                    if frame >= 35 && (show ? covered > 100 : covered < 100) { break }
                    try await Task.sleep(for: .milliseconds(15))
                }
                try await Task.sleep(for: .milliseconds(100))
                let visible = host.keyboardLayoutGuide.layoutFrame.minY
                let overlap = full - visible
                let geometry = try await web.evaluateJavaScript("""
                    (() => {
                        const root = document.querySelector('#app').getBoundingClientRect();
                        const box = document.querySelector('#prompt').getBoundingClientRect();
                        return root.top === 0 && window.scrollY === 0 && Math.abs(root.bottom - \(visible)) <= 1
                          && box.bottom <= root.bottom && box.height > 0 &&
                          getComputedStyle(document.documentElement).backgroundColor === 'rgb(19, 22, 31)';
                    })()
                    """)
                guard drift < 1, geometry as? Bool == true, show ? overlap > 100 : overlap < 100,
                      initial != nil, samples.allSatisfy({ abs($0 - (initial ?? 0)) < 18 }) else {
                    let info = try? await web.evaluateJavaScript("[innerHeight,visualViewport.height,document.querySelector('#app').offsetHeight,document.activeElement.id].join(',')")
                    throw CoursewareAuthoringError("\(peak)，亮度 \(initial ?? -1)→\(samples)，键盘 \(overlap)，原生焦点 \(field.isFirstResponder)，视口 \(info as? String ?? "")")
                }
                report.passed.append("\(stage)，\(nativeFocus ? "原生" : "网页")，键盘高度 \(Int(overlap))，偏移 \(drift)，亮度 \(samples.min() ?? 0)–\(samples.max() ?? 0)")
            }
        }
        if let request = presenter.request { presenter.close(request) }
        try await wait { self.window?.rootViewController?.presentedViewController == nil }
    }

    private func exerciseToolbar(_ root: UIViewController) async throws {
        let red = IBPenSwatch(name: "批改红", hex: "#D93F3B")
        for (dock, fine) in [(IBFloatingToolboxDock.top, false), (.trailing, false), (.top, true), (.trailing, true)] {
            let sampleName = dock.rawValue + (fine ? "-fine" : "")
            stage = "工具栏 · " + sampleName
            let size = CGSize(width: dock == .top ? min(1200, root.view.bounds.width) : 375, height: min(800, root.view.bounds.height))
            let toolbar = NotabilityFloatingChromeView(
                activeTool: .pen, penColor: red.color, pencilColor: .blue, highlighterColor: .yellow,
                activeInkColor: red.inkColor, activeLineWidth: 2.6, eraserMode: .wholeStroke,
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
            final class Layout {
                var frames: [String: CGRect] = [:]
            }
            let layout = Layout()
            func sample(_ title: String?) -> some View {
                toolbar.initiallyExpanded(at: dock, withWidthScale: fine)
                    .environment(\.probeHoveredTool, title)
                    .environment(\.openCourseAuthoring, CourseAuthoringAction(owner: ObjectIdentifier(layout)) {})
                    .frame(width: size.width, height: size.height)
                    .ibToolNameOverlay()
                    // 临时宿主控制器不继承主窗口的 scenePhase，明确模拟前台悬停。
                    .environment(\.scenePhase, .active)
                    .overlayPreferenceValue(IBToolbarButtonAnchorsKey.self) { keys in
                        GeometryReader { geo in
                            Color.clear.onChange(of: keys.mapValues { geo[$0] }, initial: true) { _, value in
                                layout.frames = value
                            }
                        }
                    }
                    .background(alignment: .top) {
                        Text("第十章　平面解析几何　　　溯源启航　　　48　椭圆　　　49　双曲线　　　50　抛物线　　　51　直线　　　52　综合与总结")
                            .foregroundStyle(.black).font(.title2.bold()).padding(.top, 18)
                    }
                    .background(Color.white)
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
            }
            let host = UIHostingController(rootView: sample("钢笔"))
            host.safeAreaRegions = []
            root.addChild(host)
            host.view.frame = CGRect(origin: .zero, size: size)
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
            defer {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            try await Task.sleep(for: .milliseconds(500))
            let image = UIGraphicsImageRenderer(size: dock == .top ? CGSize(width: size.width, height: 156) : size).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("InkBridgeToolbar-" + sampleName + ".png")
            try image.pngData()?.write(to: file, options: .atomic)
            guard let main = layout.frames["quick-main"], let properties = layout.frames["quick-properties"],
                  abs((dock == .top ? main.width - properties.width : main.height - properties.height)) < 1,
                  abs((dock == .top ? main.union(properties).height : main.union(properties).width) - 92) < 1,
                  (layout.frames["quick-colors"] != nil) != fine,
                  (layout.frames["quick-width-back"] != nil) == fine,
                  (layout.frames["quick-steps"] != nil) == fine
            else { throw CoursewareAuthoringError("属性行位置异常 \(String(describing: layout.frames["quick-main"])) / \(String(describing: layout.frames["quick-properties"]))") }
            guard let hint = layout.frames["probe-hint"], host.view.bounds.contains(hint),
                  ["quick-main", "quick-properties", "quick-fine"].compactMap({ layout.frames[$0] }).allSatisfy({ !$0.intersects(hint) })
            else { throw CoursewareAuthoringError("提示定位异常 \(layout.frames["probe-hint"].debugDescription) / \(layout.frames["hover:钢笔"].debugDescription)") }
            host.rootView = sample(nil)
            try await Task.sleep(for: .milliseconds(180))
            try ensure(layout.frames["probe-hint"] == nil && layout.frames["hover:钢笔"] == nil)
            report.passed.append(stage + "，两排共 92 pt，悬停避让和隐藏")
        }
    }

    private func exerciseLaser() throws {
        stage = "激光笔白底测试"
        let colors = [InkColor.laserRed] + IBPalette.laserColors.prefix(4).map(\.inkColor)
        guard let ctx = CGContext(data: nil, width: 740, height: 160, bitsPerComponent: 8, bytesPerRow: 740 * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let storage = ctx.data else { throw CoursewareAuthoringError("无法创建激光画布") }
        let pixels = storage.assumingMemoryBound(to: UInt8.self)
        ctx.translateBy(x: 0, y: 160)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 740, height: 160))
        for (index, color) in colors.enumerated() {
            let x = 74 + index * 148
            let samples = [LaserBeamRenderer.BeamSample(point: CGPoint(x: x - 40, y: 48), time: 0, isStart: true),
                           .init(point: CGPoint(x: x + 40, y: 48), time: 0, isStart: false)]
            for mode in LaserPointerMode.allCases {
                let y = mode == .dot ? 110 : 48
                LaserBeamRenderer.draw(samples: samples, head: mode == .dot ? CGPoint(x: x, y: y) : nil,
                                       mode: mode, color: color.uiColor, dotDiameter: 14, showGlowHalo: true,
                                       trailFadeDuration: 1.5, weight: 1.6, now: 0, uniformStrength: 1, in: ctx)
                let i = 4 * (x + 740 * y)
                if index < 2 {
                    try ensure(min(pixels[i], pixels[i + 1], pixels[i + 2]) > 230)
                    // 水平拖尾取上下两侧，光点取左右两侧。以相邻像素的边界为对称轴。
                    let offset = mode == .dot ? 7 : 4
                    let stride = mode == .dot ? 4 : 4 * 740
                    for edge in [i - (offset + 1) * stride, i + offset * stride] {
                        try ensure(pixels[edge] > 235 && max(pixels[edge + 1], pixels[edge + 2]) < 65)
                    }
                }
            }
        }
        if let result = ctx.makeImage() {
            let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("InkBridgeLaser.png")
            try UIImage(cgImage: result).pngData()?.write(to: file, options: .atomic)
        }
        report.passed.append(stage + "，默认红和预设红的白芯与两侧红色")
    }

    private func exerciseBarrel(_ workspace: HTMLCoursewareWorkspaceController, _ overlay: NotabilityOverlayView) async throws {
        stage = "长捏与短捏互斥"
        let gesture = PencilBarrelGesture()
        var events = [PencilBarrelGesture.Event]()
        let preferences = PencilGesturePreferences()
        let send: (UIPencilInteraction.Phase) -> Void = { phase in
            gesture.handle(phase, preferences: preferences, location: nil) { event, _ in events.append(event) }
        }
        send(.began)
        try ensure(gesture.isErasing)
        send(.ended)
        try ensure(events == [.beginErasing, .endErasing, .shortSqueeze])
        events.removeAll()
        send(.began)
        gesture.noteContact()
        send(.ended)
        try ensure(events == [.beginErasing, .endErasing])
        events.removeAll()
        send(.began)
        gesture.cancel()
        send(.ended)
        try ensure(events == [.beginErasing, .endErasing])
        report.passed.append(stage + "，立即起擦、轻捏、捏合中断后松开")
        let hardware = workspace.pencilController
        guard hardware.preferences.holdToEraseEnabled else { return }
        stage = "HTML 长捏擦除和松开恢复"
        let tool = workspace.activeTool, style = workspace.writingStyle
        hardware.handleBarrelPhase(.began, location: nil)
        defer { hardware.handleBarrelPhase(.cancelled, location: nil) }
        hardware.noteBarrelContact()
        try ensure(workspace.isTemporaryEraserActive && overlay.activeTool == .eraser)
        stroke(overlay)
        hardware.handleBarrelPhase(.ended, location: nil)
        try ensure(!workspace.isTemporaryEraserActive && workspace.activeTool == tool && workspace.writingStyle == style)
        try ensure(overlay.contentDrawing.strokes.isEmpty)
        stroke(overlay)
        try ensure(overlay.contentDrawing.strokes.count == 1)
        report.passed.append(stage + "，临时笔记擦除并重新书写")
    }

    private func exerciseContinuousZoom(_ notebook: HTMLCoursewareViewController, page: WKWebView, overlay: NotabilityOverlayView) async throws {
        stage = "连续缩放时跟踪笔迹"
        let scroll = page.scrollView
        let point = CGPoint(x: 126, y: 160)
        guard let ink = descendants(notebook.view).compactMap({ $0 as? UnifiedInkCanvasView }).first,
              let clip = ink.superview else { throw CoursewareAuthoringError("没有墨迹层") }
        // 在墨迹层采样笔画中段，检查实际瓦片，不能只检查坐标矩阵。
        func hasInk(_ center: CGPoint) -> Bool {
            var bytes = [UInt8](repeating: 0, count: 9*9*4)
            return bytes.withUnsafeMutableBytes { data -> Bool in
                guard let context = CGContext(data: data.baseAddress, width: 9, height: 9, bitsPerComponent: 8,
                    bytesPerRow: 36, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                context.translateBy(x: 4.5 - center.x, y: 4.5 - center.y)
                clip.layer.render(in: context)
                return stride(from: 3, to: data.count, by: 4).contains { data[$0] > 32 }
            }
        }
        var drift: CGFloat = 0
        var peak: CGFloat = 1
        for step in 0...72 {
            let amount = 1 + 3 * CGFloat(18 - abs(18 - step % 36)) / 18
            scroll.setZoomScale(amount, animated: false)
            scroll.setContentOffset(CGPoint(x: (amount-1)*100, y: (amount-1)*125), animated: false)
            try await Task.sleep(for: .milliseconds(17))
            peak = max(peak, scroll.zoomScale)
            let expected = CGPoint(x: point.x * scroll.zoomScale - scroll.contentOffset.x,
                                   y: point.y * scroll.zoomScale - scroll.contentOffset.y).applying(page.transform)
            for t in [notebook.probeInkTransform, overlay.anchorTransform.contentToScreen] {
                let actual = point.applying(t)
                drift = max(drift, hypot(expected.x - actual.x, expected.y - actual.y))
            }
            if !hasInk(expected) { throw CoursewareAuthoringError("第 \(step) 帧笔画缺失，坐标 \(expected)") }
        }
        try await Task.sleep(for: .milliseconds(250))
        guard drift < 1, peak >= 3.99, abs(notebook.probeInkTransform.a - 1) < 0.01, overlay.contentDrawing.strokes.count == 1
        else { throw CoursewareAuthoringError("最大偏移 \(drift)，倍率 \(peak)→\(notebook.probeInkTransform.a)") }
        report.passed.append("1–4 倍连续往返两轮，73 个采样点，笔迹最大偏移 \(drift) pt")
        stage = "缩小中重新露出视口外的笔迹"
        scroll.setZoomScale(4, animated: false)
        scroll.setContentOffset(CGPoint(x: 1100, y: 950), animated: false)
        try await Task.sleep(for: .milliseconds(300))
        try ensure(!hasInk(point))
        scroll.setZoomScale(2, animated: false)
        scroll.setContentOffset(CGPoint(x: 100, y: 120), animated: false)
        try await Task.sleep(for: .milliseconds(17))
        try ensure(hasInk(CGPoint(x: point.x * 2 - 100, y: point.y * 2 - 120)))
        report.passed.append(stage)
    }

    private func exercisePencilRouting(_ page: WKWebView, _ workspace: HTMLCoursewareWorkspaceController) async throws {
        stage = "分离笔尖和手指的网页拖动"
        try await script(page, """
            const frame = document.createElement('iframe');
            frame.style.cssText = 'position:absolute;top:0;width:1px;height:1px;border:0';
            frame.srcdoc = '<canvas></canvas>';
            document.body.appendChild(frame);
            window.testDrag = (type) => [window, frame.contentWindow].map(w => {
                const target = w.document.body;
                let moved = false, down = false;
                const begin = () => down = true, move = () => moved = down;
                target.addEventListener('pointerdown', begin);
                target.addEventListener('pointermove', move);
                for (const name of ['pointerdown','pointermove','pointerup']) {
                    target.dispatchEvent(new w.PointerEvent(name, {pointerType:type, bubbles:true, cancelable:true}));
                }
                target.removeEventListener('pointerdown', begin);
                target.removeEventListener('pointermove', move);
                return down && moved ? 'drag' : down ? 'down' : 'blocked';
            }).join(',');
            """)
        try await wait { try await page.evaluateJavaScript("!!document.querySelector('iframe')?.contentDocument?.querySelector('canvas')") as? Bool == true }
        for tool in [CanvasToolKind.pen, .hand, .eraser, .pen] {
            workspace.selectTool(tool)
            let expected = tool == .hand ? "drag,drag" : "blocked,blocked"
            try await wait {
                try await page.evaluateJavaScript("testDrag('pen')") as? String == expected
            }
            try ensure(try await page.evaluateJavaScript("testDrag('touch')==='drag,drag' && testDrag('mouse')==='drag,drag'") as? Bool == true)
        }
        try await script(page, "document.querySelector('iframe').remove(); delete window.testDrag")
        report.passed.append(stage + "，主页面与子框架，钢笔、浏览、橡皮和切回钢笔")
    }

    // Sample an opaque green reference mark from the real composed frame without saving the image.
    private func projectionMark(in image: UIImage, at point: CGPoint) -> Bool {
        guard let cg = image.cgImage?.cropping(to: CGRect(x: point.x * image.scale, y: point.y * image.scale, width: 1, height: 1))
        else { return false }
        var pixel = [UInt8](repeating: 0, count: 4)
        return pixel.withUnsafeMutableBytes { storage -> Bool in
            guard let ctx = CGContext(data: storage.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return storage[1] > 180 && storage[0] < 100 && storage[2] < 100
        }
    }

    private func exerciseWindowResize(_ notebook: HTMLCoursewareViewController, _ workspace: HTMLCoursewareWorkspaceController,
                                      _ page: WKWebView, _ overlay: NotabilityOverlayView) async throws {
        let scroll = page.scrollView
        let width = page.bounds.width
        let ink = overlay.contentDrawing.bounds
        let display = ExternalDisplay.shared
        let oldSize = display.simulatedExternalSize
        defer { display.simulatedExternalSize = oldSize }
        if !display.isConnected { display.simulatedExternalSize = CGSize(width: 1920, height: 1080) }
        notebook.refreshProjectionLayout()
        try await script(page, """
            const button = document.createElement("button");
            button.onclick = () => ++window.probeMarker;
            document.querySelector("#shape").appendChild(button);
            for (let i=0; i<8; ++i) button.click();
            const mark = document.createElement("div");
            mark.style.cssText = "position:absolute;left:208px;top:138px;width:24px;height:24px;background:#00ed00";
            document.body.appendChild(mark);
            """)
        for zoom in [CGFloat(1), 1.6] {
            if zoom > 1 {
                stage = "捏合放大并移动"
                scroll.setZoomScale(zoom, animated: false)
                let immediate = scroll.zoomScale
                try await Task.sleep(for: .milliseconds(250))
                scroll.setContentOffset(CGPoint(x: 55, y: 70), animated: false)
                report.passed.append("捏合请求 \(immediate)→\(scroll.zoomScale)，范围 \(scroll.minimumZoomScale)–\(scroll.maximumZoomScale)")
            }
            for size in [CGSize(width: 375, height: 211), CGSize(width: 1000, height: 562),
                         CGSize(width: 650, height: 810), CGSize(width: 1366, height: 768)] {
                stage = "窗口 \(Int(size.width))×\(Int(size.height))，缩放 \(zoom)"
                notebook.view.frame = CGRect(origin: .zero, size: size)
                notebook.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(360))
                let matrix = overlay.anchorTransform.contentToScreen
                let offset = scroll.contentOffset
                let rect = page.frame
                let fit = size.width / width
                guard let layout = workspace.projectionLayout, layout.ipadViewportSize == size else {
                    throw CoursewareAuthoringError("投屏视口没有跟随变窗")
                }
                let crop = page.convert(layout.projectionGuideRect, from: page.superview)
                try ensure(abs(crop.width * fit - layout.projectionGuideRect.width) < 1 &&
                           abs(crop.height * fit - layout.projectionGuideRect.height) < 1 &&
                           page.bounds.insetBy(dx: -1, dy: -1).contains(crop))
                let valid = try await page.evaluateJavaScript("""
                    window.probeMarker===50 && document.querySelector('.is-active')?.id==='shape'
                    && getComputedStyle(document.querySelector('button')).touchAction==='manipulation'
                    && Math.abs(document.documentElement.clientWidth-\(width))<=1
                    """)
                let metrics = try await page.evaluateJavaScript("""
                    [window.probeMarker,innerWidth,document.documentElement.clientWidth,
                     visualViewport.width.toFixed(1), visualViewport.scale.toFixed(2)].join('/')
                    """) as? String ?? ""
                guard valid as? Bool == true, workspace.lastWebSceneKey == "slide:two",
                      !workspace.isWebLoading, workspace.canUndo, overlay.contentDrawing.strokes.count == 1,
                      scroll.pinchGestureRecognizer?.isEnabled == true, abs(scroll.zoomScale - zoom) < 0.01,
                      abs(rect.minX) < 1, abs(rect.minY) < 1, abs(rect.width-size.width) < 1, abs(rect.height-size.height) < 1,
                      abs(matrix.a-zoom*fit) < 0.005, ink.applying(matrix).intersects(overlay.bounds),
                      offset.x >= -1, offset.y >= -1, offset.x <= max(0, scroll.contentSize.width-scroll.bounds.width)+1,
                      offset.y <= max(0, scroll.contentSize.height-scroll.bounds.height)+1 else {
                    throw CoursewareAuthoringError("网页 \(valid ?? "?") \(metrics)，尺寸 \(rect)，捏合 \(scroll.zoomScale)，偏移 \(offset)，笔迹 \(ink.applying(matrix))，比例 \(matrix.a)")
                }
                if size.width > size.height {
                    let target = CGPoint(x: 220, y: 150).applying(matrix)
                    let point = CGPoint(x: target.x - crop.minX * fit, y: target.y - crop.minY * fit)
                    guard let image = await notebook.projectionProbeImage() else { throw CoursewareAuthoringError("投影取帧失败") }
                    guard projectionMark(in: image, at: point) else {
                        throw CoursewareAuthoringError("投影标记未对齐 \(point)，画幅 \(image.size)，偏移 \(offset)，网页 \(metrics)")
                    }
                }
                report.passed.append(stage + "，偏移 \(offset)，投屏裁切正常，网页 \(metrics)")
            }
        }
    }

    private func exercise(_ root: UIViewController, resizeOnly: Bool = false, toolsOnly: Bool = false) async throws {
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>课件原稿</title><style>.slide{display:none}.is-active{display:block}</style>
        </head><body><main>
        <section data-slide="one" class="slide is-active">第一页</section>
        <section data-slide="two" id="shape" class="slide"><h1>第二页</h1><img src="图形.svg"></section>
        </main><script>
        window.__DECK__={go(i){document.querySelectorAll('.slide').forEach((el,j)=>el.classList.toggle('is-active',i===j))}}
        </script></body></html>
        """
        let storedHTML = "\u{feff}" + html
        let updated = storedHTML.replacingOccurrences(of: "课件原稿", with: "课件改稿")
        let store = CoursewareStore(rootURL: directory.appendingPathComponent("shelf"))
        let item: HTMLCoursewareItem
        if resizeOnly {
            stage = "准备窗口缩放课件"
            item = try await store.addAuthoredHTML(storedHTML, title: "临时课件")
        } else {
            stage = "从书架创建课件"
            presenter.create(in: store, subject: nil, start: .new)
            let blank = try await shell(checkToolbar: false)
            if (try? await blank.evaluateJavaScript("!!document.querySelector('#app.chat-only')") as? Bool) == true {
                try await press(blank, "#work-key")
            }
            try await wait {
                (try? await blank.evaluateJavaScript("""
                (()=>{const top=document.querySelector('.topbar'),btn=document.querySelector('#note-publish');
                  return !!top && !!btn && top.scrollWidth<=innerWidth+2 && btn.getBoundingClientRect().right<=innerWidth+1 && btn.offsetWidth>0})()
                """) as? Bool) == true
            }
            try await typeHTML(blank, html)
            try await press(blank, "#note-publish")
            try await script(blank, "document.querySelector('#note-title').value='临时课件'")
            try await press(blank, "#note-copy")
            try await wait {
                if let failure = try? await blank.evaluateJavaScript("document.querySelector('#form-error')?.textContent || ''") as? String,
                   !failure.isEmpty { throw CoursewareAuthoringError(failure) }
                return (try? await blank.evaluateJavaScript("!document.querySelector('#modal').open") as? Bool) == true
                    && store.items.contains(where: { $0.title == "临时课件" })
            }
            try await closeAndWait(blank, "#note-back")
            guard let copy = store.items.first(where: { $0.title == "临时课件" }) else {
                throw CoursewareAuthoringError("未创建课件")
            }
            item = copy
            opened = nil
        }
        let original = try await store.authoringSource(for: item.id)
        try ensure(original.html == storedHTML)
        let image = original.entryURL.deletingLastPathComponent().appendingPathComponent("图形.svg")
        let picture = Data("<svg xmlns='http://www.w3.org/2000/svg' width='72' height='72'><circle cx='36' cy='36' r='20'/></svg>".utf8)
        try picture.write(to: image)
        report.passed.append(stage)
        stage = "原笔记第二页书写"
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        guard let settings = UserDefaults(suiteName: suite) else { throw CoursewareAuthoringError("设置不可用") }
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store,
            prefs: InkBridgePreferencesStore(defaults: settings), toolbox: Toolbox(defaults: nil))
        let notebook = HTMLCoursewareViewController(controller: workspace)
        root.addChild(notebook)
        notebook.view.frame = resizeOnly ? CGRect(x: 0, y: 0, width: 1366, height: 768) : root.view.bounds
        notebook.view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        root.view.addSubview(notebook.view)
        notebook.didMove(toParent: root)
        notebook.view.layoutIfNeeded()
        defer {
            notebook.handleDocumentClosed()
            notebook.willMove(toParent: nil)
            notebook.view.removeFromSuperview()
            notebook.removeFromParent()
        }
        let views = descendants(notebook.view)
        guard let page = views.compactMap({ $0 as? WKWebView }).first,
              let overlay = views.compactMap({ $0 as? NotabilityOverlayView }).first else {
            throw CoursewareAuthoringError("未能创建笔记画布")
        }
        try await wait { !workspace.isWebLoading && workspace.lastWebSceneKey == "slide:one" && page.title == "课件原稿" }
        try await script(page, "window.__DECK__.go(1);window.__inkBridgeForceSync('ready');window.probeMarker=42")
        try await wait { workspace.lastWebSceneKey == "slide:two" }
        stroke(overlay)
        try ensure(overlay.contentDrawing.strokes.count == 1 && workspace.canUndo)
        report.passed.append(stage)

        if resizeOnly {
            try await exerciseBarrel(workspace, overlay)
            if toolsOnly { return }
            try await exercisePencilRouting(page, workspace)
            try await exerciseWindowResize(notebook, workspace, page, overlay)
            try await exerciseContinuousZoom(notebook, page: page, overlay: overlay)
            return
        }
        stage = "从笔记打开并定位到第二页"
        presenter.edit(workspace, in: store)
        let edit = try await shell()
        try ensure(presenter.request?.source?.page == 2 && presenter.request?.source?.hasInk == true)
        try await wait {
            guard let preview = self.webViews.first(where: { $0.url?.scheme == "inkbridge-preview" }) else { return false }
            return (try? await preview.evaluateJavaScript("document.querySelector('.slide.is-active')?.id==='shape'") as? Bool) == true
        }
        report.passed.append(stage)
        stage = "离线预览包内中文路径图片"
        try await wait {
            guard let preview = self.webViews.first(where: { $0.url?.scheme == "inkbridge-preview" }) else { return false }
            return (try? await preview.evaluateJavaScript("document.images[0]?.naturalWidth===72") as? Bool) == true
        }
        report.passed.append(stage)
        stage = "阻止改掉有笔迹的页标识"
        try await typeHTML(edit, html.replacingOccurrences(of: "data-slide=\"two\"", with: "data-slide=\"new\""))
        try await press(edit, "#note-publish")
        try await wait {
            (try? await edit.evaluateJavaScript("!!document.querySelector('#modal')?.open && !!document.querySelector('#note-copy') && !!document.querySelector('#note-apply') && (document.querySelector('#modal-body')?.textContent || '').includes('已批注')") as? Bool) == true
        }
        try await press(edit, "#close-modal")
        report.passed.append(stage)

        stage = "关闭仅存草稿"
        try await typeHTML(edit, updated)
        try await closeAndWait(edit, "#note-back")
        try ensure(try await store.authoringSource(for: item.id).html == storedHTML)
        try ensure(try await page.evaluateJavaScript("window.probeMarker") as? Int == 42)
        report.passed.append(stage)
        stage = "重开恢复未提交源码"
        presenter.edit(workspace, in: store)
        let resumed = try await shell()
        try await press(resumed, "[data-tab=source]")
        try ensure(try await resumed.evaluateJavaScript("document.querySelector('#code').value") as? String == updated)
        report.passed.append(stage)
        stage = "确认写回原笔记"
        try await press(resumed, "#note-publish")
        try await Task.sleep(for: .milliseconds(150))
        if (try? await resumed.evaluateJavaScript("!!document.querySelector('#modal')?.open && !!document.querySelector('#note-apply')") as? Bool) == true {
            try await press(resumed, "#note-apply")
        }
        try await wait {
            if let failure = try? await resumed.evaluateJavaScript("document.querySelector('#form-error')?.textContent || ''") as? String,
               !failure.isEmpty { throw CoursewareAuthoringError(failure) }
            let modalClosed = (try? await resumed.evaluateJavaScript("!document.querySelector('#modal')?.open") as? Bool) == true
            let synced = (try? await store.authoringSource(for: item.id).html) == updated
            return modalClosed && synced
        }
        try await closeAndWait(resumed, "#note-back")
        stage = "恢复原笔记页码"
        do {
            try await wait { !workspace.isWebLoading && page.title == "课件改稿" && workspace.lastWebSceneKey == "slide:two" }
        } catch {
            let disk = try await store.authoringSource(for: item.id)
            throw CoursewareAuthoringError("原文更新 \(disk.html == updated)，页面 \(page.title ?? "无")，图层 \(workspace.lastWebSceneKey)，编辑中 \(workspace.isEditingCoursewareSource)，加载中 \(workspace.isWebLoading)")
        }
        try ensure(opened == nil && workspace.item.id == item.id)
        try ensure(try await store.authoringSource(for: item.id).html == updated)
        try ensure(try await store.previousAuthoredHTML(for: item.id) == storedHTML)
        report.passed.append(stage)
        stage = "验证手写笔迹与撤销栈"
        let saved = store.loadSceneLayer(itemID: item.id, sceneKey: "slide:two")
        try ensure(try PKDrawing(data: saved.drawingData).strokes.count == 1)
        try ensure(overlay.contentDrawing.strokes.count == 1 && workspace.canUndo)
        report.passed.append(stage)
        stage = "无打开控制器签名原位覆写仍保留笔迹与书架摘要"
        let shelfSummaries = store.authoringShelfSummaries()
        try ensure(shelfSummaries.contains(where: { $0.id == item.id && $0.hasInk }))
        let bgUpdated = updated.replacingOccurrences(of: "课件改稿", with: "课件原位二改")
        let countBeforeBG = store.items.count
        _ = try await store.applyAuthoredHTML(bgUpdated, to: item.id, expectedRevision: nil, editorSessionID: nil, allowBackgroundAnnotationChanges: true)
        let bgHTML = try await store.authoringSource(for: item.id).html
        try ensure(store.items.count == countBeforeBG && bgHTML == bgUpdated)
        try await wait { !workspace.isWebLoading && page.title == "课件原位二改" }
        let savedAfterBG = store.loadSceneLayer(itemID: item.id, sceneKey: "slide:two")
        try ensure(try PKDrawing(data: savedAfterBG.drawingData).strokes.count == 1)
        // 恢复回 storedHTML → updated，保持 previousAuthoredHTML == storedHTML 以供下一步「预览上一版」校验
        _ = try await store.applyAuthoredHTML(storedHTML, to: item.id, expectedRevision: nil, editorSessionID: nil, allowBackgroundAnnotationChanges: true)
        _ = try await store.applyAuthoredHTML(updated, to: item.id, expectedRevision: nil, editorSessionID: nil, allowBackgroundAnnotationChanges: true)
        report.passed.append(stage)
        stage = "预览上一版并另存完整素材包"
        // applyAuthoredHTML 通过 queue: .main 异步投递 .inkBridgeCoursewareHTMLDidUpdate 并触发 reloadAuthoredCourse；
        // 先等待通知触发并由 "课件原位二改" 完成重载回 "课件改稿"，避免 presenter.edit 命中重载瞬态
        try await Task.sleep(for: .milliseconds(250))
        try await wait { !workspace.isWebLoading && page.title == "课件改稿" }
        presenter.edit(workspace, in: store)
        let history = try await shell()
        try await typeHTML(history, updated.replacingOccurrences(of: "data-slide=\"two\"", with: "data-slide=\"tmp\""))
        try await press(history, "#note-publish")
        try await press(history, "#note-previous")
        try await Task.sleep(for: .milliseconds(180))
        if (try? await history.evaluateJavaScript("!!document.querySelector('#modal')?.open && (document.querySelector('#modal-actions .primary')?.textContent || '').includes('切换预览')") as? Bool) == true {
            try await press(history, "#modal-actions .primary")
        }
        try await wait { (try? await history.evaluateJavaScript("!document.querySelector('#modal').open && !document.querySelector('#review').hidden") as? Bool) == true }
        try await script(history, "window.labCommand?.('saveAsCopy')")
        try await press(history, "#note-copy")
        try await wait {
            if let failure = try? await history.evaluateJavaScript("document.querySelector('#form-error')?.textContent || ''") as? String,
               !failure.isEmpty { throw CoursewareAuthoringError(failure) }
            return (try? await history.evaluateJavaScript("!document.querySelector('#modal').open") as? Bool) == true
                && store.items.contains(where: { $0.id != item.id })
        }
        try await closeAndWait(history, "#note-back")
        guard let copy = store.items.first(where: { $0.id != item.id }) else {
            throw CoursewareAuthoringError("未创建副本")
        }
        let other = try await store.authoringSource(for: copy.id)
        try ensure(other.html == storedHTML && !store.hasAnnotations(for: copy.id))
        try ensure(try Data(contentsOf: other.entryURL.deletingLastPathComponent().appendingPathComponent("图形.svg")) == picture)
        try ensure(try await store.authoringSource(for: item.id).html == updated)
        report.passed.append(stage)
        stage = "回到原笔记继续撤销"
        workspace.undo()
        try ensure(overlay.contentDrawing.strokes.isEmpty)
        report.passed.append(stage)
    }
}
#endif
