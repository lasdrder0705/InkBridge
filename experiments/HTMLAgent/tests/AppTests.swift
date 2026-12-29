import AppKit
import WebKit

/// Only linked into the separate QA executable. The network always ends at this in-process stub.
final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let sample = "<!doctype html><html lang='zh-CN'><head><meta name='viewport' content='width=device-width'><title>新建测试</title></head><body><h1>课件已生成</h1><button id='test' onclick='this.textContent=\"第二步\"'>第一步</button></body></html>"
    private static let lock=NSLock()
    private static var requests=0
    private static var builderSteps=0
    private static var listings=0
    private static var gets=0
    static var allGETs:Int {lock.withLock{gets}}
    static var listCount:Int {lock.withLock{listings}}
    static var count:Int {lock.withLock{requests}}
    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        if request.httpMethod=="GET" {Self.lock.withLock{Self.gets+=1}}
        if request.httpMethod=="GET",let url=request.url,
           url.absoluteString=="https://fixture.invalid/v1/models" &&
           request.value(forHTTPHeaderField:"Authorization")=="Bearer local-fake-qa-only" {
            Self.lock.withLock{Self.listings+=1}
            let response=HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
            let models=(1...18).map{i->[String:Any] in
                ["id":String(format:"test-%02d",i),"name":"本地模拟 · \(i)","supported_parameters":i%2==1 ? ["tools","temperature"] : ["temperature"]]
            }
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:["data":models]))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            defer {stream.close()}
            var bytes=[UInt8](repeating:0,count:4096)
            var read=Data()
            while read.count<1_000_000 {
                let size=stream.read(&bytes,maxLength:bytes.count)
                if size<=0 {break}
                read.append(bytes,count:size)
            }
            data=read
        }
        guard let url=request.url, url.absoluteString=="https://fixture.invalid/v1/chat/completions",
              request.value(forHTTPHeaderField:"Authorization")=="Bearer local-fake-qa-only",
              let body=data, let json=try? JSONSerialization.jsonObject(with:body) as? [String:Any],
              json["model"] as? String == "test-01", let tools=json["tools"] as? [[String:Any]],
              !String(decoding:body,as:UTF8.self).contains("local-fake-qa-only") else {
            client?.urlProtocol(self,didFailWithError:LabError("模拟请求校验失败"));return
        }
        let bodyText=String(decoding:body,as:UTF8.self)
        let parallel=bodyText.contains("第二个并发任务")
        let queueFirst=bodyText.contains("队列首轮任务")
        let queueSecond=bodyText.contains("队列接力任务")
        let isVisualCritic=bodyText.contains("独立视觉验收")
        let isQAVerifier=bodyText.contains("独立交互验收")
        let hasPriorToolResult=bodyText.contains("\"role\":\"tool\"")
        let toolNames = Set(tools.compactMap{($0["function"] as? [String:Any])?["name"] as? String})
        let expectedCore = Set([
                  "inspect_project","list_scaffolds","find_text","read_source","replace_text","write_document","run_browser","suggest_next",
                  "list_files","read_file","edit_file","write_file","delete_file","rename_file","view_diff","create_scaffold",
                  "search_web","read_web","peers","send","send_parallel","load_skill","run_plugin"])
        guard parallel || queueFirst || queueSecond || isVisualCritic || isQAVerifier || expectedCore.isSubset(of: toolNames) else {
            print("模拟检查",request.url?.path ?? "nil",data?.count ?? -1,request.value(forHTTPHeaderField:"Authorization") != nil,expectedCore.subtracting(toolNames))
            client?.urlProtocol(self,didFailWithError:LabError("模拟请求校验失败"));return
        }
        let n=Self.lock.withLock{Self.requests+=1;return Self.requests}
        var answer:[String:Any]=["role":"assistant","reasoning_content":"测试服务返回的第\(n)段内容"]
        var finishReason="stop"
        var streamFirst=false
        if parallel {
            answer["content"]="第二个任务独立完成"
        }else if queueSecond {
            answer["content"]="队列接力自动执行完成"
        }else if queueFirst {
            Thread.sleep(forTimeInterval:0.75)
            answer["content"]="队列首轮完成"
        }else if isVisualCritic {
            answer["content"]="## 复核结论：可交付（综合 9.3 / 10）\n阻断交付的必须修问题：0 个\n```json\n{\"score\":9.3,\"passed\":true,\"blockingIssues\":[],\"fixes\":[]}\n```"
        }else if isQAVerifier {
            if !hasPriorToolResult {
                let raw=try! JSONSerialization.data(withJSONObject:["actions":[["op":"visible","selector":"#test"]]])
                answer["tool_calls"] = [["id":"qa\(n)","type":"function","function":["name":"run_browser","arguments":String(decoding:raw,as:UTF8.self)]]]
                answer["content"] = NSNull()
                finishReason="tool_calls"
            }else{
                answer["content"] = "交互检查全部通过，无失败项，passed: true。"
            }
        }else{
            let bStep=Self.lock.withLock{Self.builderSteps+=1;return Self.builderSteps}
            if bStep == 1 {
                streamFirst=true
                let raw=try! JSONSerialization.data(withJSONObject:["html":Self.sample])
                answer["tool_calls"] = [["id":"t1","type":"function","function":["name":"write_document","arguments":String(decoding:raw,as:UTF8.self)]]]
                answer["content"] = NSNull()
                finishReason="tool_calls"
            }else if bStep == 2 {
                let actions:[[String:Any]] = [
                    ["op":"wait","ms":1800],["op":"read"],["op":"click","selector":"#test"],
                    ["op":"assert","code":"document.querySelector('#test').textContent==='第二步'"],
                    ["op":"text","selector":"#test","text":"第二步"]
                ]
                let raw=try! JSONSerialization.data(withJSONObject:["actions":actions])
                answer["tool_calls"] = [["id":"t2","type":"function","function":["name":"run_browser","arguments":String(decoding:raw,as:UTF8.self)]]]
                answer["content"] = NSNull()
                finishReason="tool_calls"
            }else{
                answer["content"] = "新建验证已完成"
            }
        }
        let usage=["prompt_tokens":110,"completion_tokens":60,"total_tokens":170]
        if streamFirst, json["stream"] as? Bool == true {
            let response=HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"text/event-stream"])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            func chunk(_ delta:[String:Any],_ end:Bool=false) {
                var choice:[String:Any]=["index":0,"delta":delta]
                var frame:[String:Any]=["id":"fixture","created":1,"model":"test-01"]
                if end { choice["finish_reason"]="tool_calls";frame["usage"]=usage }
                frame["choices"]=[choice]
                let data=try! JSONSerialization.data(withJSONObject:frame)
                client?.urlProtocol(self,didLoad:Data("data: \(String(decoding:data,as:UTF8.self))\n\n".utf8))
            }
            chunk(["role":"assistant","reasoning_content":"测试服务返回的"])
            Thread.sleep(forTimeInterval:0.35)
            chunk(["reasoning_content":"第1段内容"])
            Thread.sleep(forTimeInterval:0.55)
            chunk(["tool_calls":answer["tool_calls"]!],true)
            client?.urlProtocol(self,didLoad:Data("data: [DONE]\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let result:[String:Any]=["id":"fixture","object":"chat.completion","created":1,"model":"test-01","usage":usage,
                                 "choices":[["index":0,"finish_reason":finishReason,"message":answer]]]
        let response=HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:result))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
func exerciseLab(window:NSWindow,host:LabHost,root:URL) async {
    let folder=Bundle.main.bundleURL.deletingLastPathComponent()
    let shell=host.shell
    func log(_ message:String) {
        print(message)
        fflush(stdout)
    }
    func eval(_ expr:String) async throws -> Any? {
        try await shell.evaluateJavaScript(expr)
    }
    func assertJS(_ expr:String,_ description:String) async throws {
        let result=try await eval("!!(\(expr))")
        guard result as? Bool == true else {throw LabError("未通过　"+description)}
        log("通过　"+description)
    }
    func wait(_ expr:String, seconds:Int=8) async throws {
        for _ in 0..<(seconds*20) {
            if let result=try? await eval("!!(\(expr))") as? Bool,result {return}
            try await Task.sleep(for:.milliseconds(50))
        }
        throw LabError("超时　"+expr)
    }
    func click(_ selector:String) async throws {
        try await wait("document.querySelector(\"\(selector)\") && !document.querySelector(\"\(selector)\").disabled")
        _ = try await eval("document.querySelector(\"\(selector)\").click()")
        try await Task.sleep(for:.milliseconds(100))
    }
    var web:WKWebView { host.previewForTest }
    func exerciseKeyboard() async throws {
        let original=shell.frame.size
        defer {shell.setFrameSize(original)}
        // Match the same touch rules WebKit applies on iPad. Keep the rest of the real CSS and app.
        let overridden=try await eval("""
        (()=>{
          const media=Array.from(document.styleSheets).flatMap(s=>Array.from(s.cssRules))
            .filter(rule=>rule instanceof CSSMediaRule&&rule.conditionText.replace(/\\s/g,'')==='(pointer:coarse)');
          if(!media.length)return false;
          window.__labMedia=media.map(rule=>[rule,rule.media.mediaText]);
          for(const rule of media)rule.media.mediaText='all';
          return true;
        })()
        """)
        guard overridden as? Bool==true else{throw LabError("未找到触屏样式")}
        for (w,h) in [(1194,834),(1024,768),(1024,405),(1024,337),(1024,308),(768,1024),(768,470),(507,345),(375,320)] {
            shell.setFrameSize(CGSize(width:w,height:h))
            try await wait("innerWidth===\(w) && innerHeight===\(h)")
            if w<=900,try await eval("document.querySelector('#app').classList.contains('chat-only')") as? Bool != true {
                try await click(".view-switch")
            }
            try await wait("document.querySelector('#send').offsetWidth>0")
            let result=try await eval("""
            (()=>{
              const hits={};
              for(const id of ['#send','#prompt','[data-do=addContext]']){
                const button=document.querySelector(id),r=button.getBoundingClientRect();
                const point=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2);
                if(r.width<30||r.height<30||!button.contains(point)||r.bottom>innerHeight+1)
                  hits[id]=[r.x,r.y,r.width,r.height,point?.id,point?.className?.toString()];
              }
              return JSON.stringify(hits);
            })()
            """) as? String
            guard result=="{}" else{throw LabError("触屏控件被遮挡 \(w)×\(h)　\(result ?? "未知")")}
            log("通过　带附件和目标的输入框、添加键与发送键可触达 \(w)×\(h)")
        }
        _=try await eval("for(const [m,old] of window.__labMedia)m.media.mediaText=old;delete window.__labMedia")
        shell.setFrameSize(original)
        try await wait("innerWidth>900")
        if try await eval("document.querySelector('#app').classList.contains('chat-only')") as? Bool==true{
            try await click("#work-key")
        }
        try await wait("!document.querySelector('#app').classList.contains('chat-only')")
    }
    func named(_ label:String,within css:String="#modal button") async throws {
        let expr="Array.from(document.querySelectorAll(\"\(css)\")).find(b=>b.textContent.trim()==='\(label)')"
        try await wait(expr)
        _=try await eval(expr+".click()")
        try await Task.sleep(for:.milliseconds(110))
    }
    func gesture(_ selector:String,lasso:Bool) async throws {
        let box=try await web.evaluateJavaScript("(()=>{let b=document.querySelector('\(selector)').getBoundingClientRect();return [b.x+b.width/2,b.y+b.height/2]})()") as! [Double]
        let x=box[0],y=box[1]
        try await click(lasso ? "[data-do='circleElement']" : "[data-do='pickElement']")
        for _ in 0..<80 where (window.firstResponder as? NSView)?.superview !== web {
            try await Task.sleep(for:.milliseconds(20))
        }
        guard (window.firstResponder as? NSView)?.superview === web else {throw LabError("原生选取层未进入手势状态")}
        let points=lasso ? [CGPoint(x:x-27,y:y-17),CGPoint(x:x+24,y:y-18),CGPoint(x:x+25,y:y+16),
                             CGPoint(x:x-25,y:y+18),CGPoint(x:x-27,y:y-17)] : [CGPoint(x:x,y:y)]
        for (i,p) in (points+[points.last!]).enumerated(){
            let type:NSEvent.EventType=i==0 ? .leftMouseDown : i==points.count ? .leftMouseUp : .leftMouseDragged
            let event=NSEvent.mouseEvent(with:type,location:web.convert(p,to:nil),modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                    eventNumber:i+1,clickCount:1,pressure:1)!
            window.sendEvent(event)
        }
    }
    func capture(_ name:String) async throws {
        try await Task.sleep(for:.milliseconds(250))
        let page=try await shell.takeSnapshot(configuration:nil)
        let content=web.isHidden ? nil : try await web.takeSnapshot(configuration:nil)
        let composed=NSImage(size:host.bounds.size)
        composed.lockFocusFlipped(false)
        page.draw(in:host.bounds)
        if let content {
            let dest=CGRect(x:web.frame.minX,y:host.bounds.height-web.frame.maxY,width:web.frame.width,height:web.frame.height)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect:dest,xRadius:11,yRadius:11).addClip()
            content.draw(in:dest)
            NSGraphicsContext.restoreGraphicsState()
        }
        composed.unlockFocus()
        let bitmap=NSBitmapImageRep(data:composed.tiffRepresentation!)!
        try bitmap.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name+".png"))
    }
    do {
        window.setContentSize(CGSize(width:1290,height:830))
        try await wait("document.querySelector('#app:not(.booting)')")
        try await assertJS("document.querySelector('#sidebar').offsetWidth===320 && document.querySelector('.work').offsetWidth===0 && document.querySelector('#chat').offsetWidth>=940 && !document.querySelector('#preview-notice').textContent","启动只显示对话，尚未加载课件")
        try await capture("chat-start")
        try await click("#work-key")
        try await wait("document.querySelector('#preview-notice').textContent")
        try await assertJS("document.querySelector('#saved').innerText === '已保存'","首个课件已自动建立本机副本")
        guard !web.isHidden, web.frame.width>720,
              try await web.evaluateJavaScript("document.querySelector('h1')?.textContent") as? String == "寻找相等的角"
        else {throw LabError("主预览加载失败")}
        try await capture("welcome")
        try await gesture("#reveal",lasso:false)
        try await wait("document.querySelectorAll('#attachments .item-chip').length===1")
        try await gesture("h1",lasso:true)
        try await wait("document.querySelectorAll('#attachments .item-chip').length===2")
        try await assertJS("document.querySelector('#attachments').textContent.includes('点选') && document.querySelector('#attachments').textContent.includes('圈选')","点选、手绘圈选同时进入输入框")
        guard try await web.evaluateJavaScript("document.querySelector('#answer').hidden") as? Bool==true else {throw LabError("选取误触页面按钮")}
        try await click("#chat-suggestions button")
        try await assertJS("document.querySelector('#prompt').value.length>5 && !document.querySelector('.answer')","点下一步建议可编辑，对话未自行发送")
        _=try await eval("document.querySelector('#prompt').value=''")
        try await click("[data-do='addContext']")
        try await capture("tools")
        try await click("[data-command='attachLink']")
        _=try await eval("document.querySelector('#link-input').value='https://example.org/lesson'")
        try await click("#modal-actions .primary")
        let photo=root.appendingPathComponent("diagram.png")
        let file=Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII=")!
        try file.write(to:photo)
        host.testFile=photo
        try await click("[data-do='addContext']")
        try await click("[data-command='attachImage']")
        try await wait("document.querySelectorAll('#attachments .item-chip').length===4")
        try await click("[data-tab='source']")
        _=try await eval("document.querySelector('#code').setSelectionRange(15,90)")
        try await click("[data-do='quoteCode']")
        try await assertJS("document.querySelectorAll('#attachments .item-chip').length===5 && document.querySelector('#attachments').textContent.includes('源码')","源码、链接、图片、命中位置能混合引用")
        try await click("[data-tab='preview']")
        try await capture("references")
        for _ in 0..<5 {try await click(".chip-remove")}
        try await assertJS("document.querySelector('#attachments').hidden && document.querySelector('#review').hidden","移除输入图片不会修改课件")
        try await click("[data-do='plan']")
        try await assertJS("document.querySelector('[data-do=plan]').getAttribute('aria-pressed')==='true'","计划模式切换可见")
        try await click("[data-do='plan']")
        try await click("[data-do='webToggle']")
        try await assertJS("document.querySelector('[data-do=webToggle]').getAttribute('aria-pressed')==='true'","助手联网独立选择")
        try await click("[data-do='webToggle']")
        try await click("[data-do='context']")
        _=try await eval("document.querySelector('#context-turns').value='8'")
        try await click("#modal-actions .primary")
        try await click("[data-do='context']")
        try await assertJS("document.querySelector('#context-turns').value==='8'","上下文选择正确回读")
        try await capture("context")
        try await click("#close-modal")
        guard !web.isHidden else {throw LabError("关闭上下文设置后预览空白")}
        log("通过　关闭设置立即恢复原生预览")
        try await click("[data-do='goal']")
        _=try await eval("document.querySelector('#goal-title').value='调整对顶角页面';document.querySelector('#goal-items').value='修改标题\\n验证交互'")
        try await named("保存目标")
        try await assertJS("document.querySelector('#goal-strip').innerText.includes('0/2')","分支目标及两项清单已就绪")
        try await gesture("h1",lasso:false)
        try await wait("document.querySelector('.chip-remove')")
        try await exerciseKeyboard()
        try await click(".chip-remove")
        if ProcessInfo.processInfo.environment["LAB_TEST_PUBLIC_BROWSER"]=="1" {
            try await click("[data-tab='browser']")
            _=try await eval("document.querySelector('#web-address').value='https://example.org/'")
            try await click("[data-do='webGo']")
            try await wait("document.querySelector('#web-status').textContent.includes('Example')",seconds:25)
            guard let browser=host.browserForTest,!browser.isHidden,web.isHidden,
                  try await browser.evaluateJavaScript("!window.webkit?.messageHandlers?.lab") as? Bool==true else {throw LabError("浏览器与编辑器未隔离")}
            try await click("[data-do='attachPage']")
            try await wait("document.querySelector('.quote-edit')?.value.length>20 && document.querySelector('#modal-body').textContent.includes('example.org')")
            try await click("#modal-actions .primary")
            try await assertJS("document.querySelector('#attachments').textContent.includes('Example')","隔离浏览器打开公开网页并引用节选")
            try await click(".chip-remove")
            try await click("#web-clear")
            try await click("[data-tab='preview']")
        }
        try await wait("document.querySelector('#toast').hidden")
        try await click(".demo-card")
        try await wait("!document.querySelector('.working') && document.querySelector('.answer')")
        try await assertJS("document.querySelectorAll('.step.ok').length === 4 && !document.querySelector('.answer .error')","真实 Agent 的编辑和 WebKit 检查")
        try await assertJS("document.querySelector('#review').hidden && !!document.querySelector('#thread .change-card') && document.querySelector('#thread').textContent.includes('确认答案可见')","四个交互断言都成功，工作区自动保存并可撤回")
        guard try await web.evaluateJavaScript("document.querySelector('h1').textContent") as? String=="对顶角为什么相等？",
              try await web.evaluateJavaScript("document.querySelector('#answer').hidden") as? Bool==true else{
            throw LabError("候选预览与离屏检查未隔离")
        }
        try await assertJS("(()=>{const t=document.querySelector('#thread');return t.lastElementChild.getBoundingClientRect().bottom<=t.getBoundingClientRect().bottom+1})()","新建议出现后，自动保存的改动完整显示")
        try await capture("demonstration")
        try await click("[data-tab='changes']")
        try await assertJS("document.querySelectorAll('.diff.add').length >= 1 && document.querySelectorAll('.diff.delete').length >= 1","改动同时展示新旧代码")
        try await capture("changes")
        try await click("[data-tab='checks']")
        try await assertJS("document.querySelectorAll('.report .line-item.ok').length===4","页面动作逐项展示")
        try await assertJS("!document.querySelector('#thread').innerText.includes('查看候选版本')","工作区无需接受改动")
        try await click("[data-do='branches']")
        try await capture("branches")
        try await named("导出仓库")
        try await named("导出 ZIP")
        try await wait("!document.querySelector('.working')")
        guard let gitData=host.archiveForTest,gitData.starts(with:[80,75,3,4]) else {throw LabError("原生 Git 仓库导出失败")}
        try gitData.write(to:folder.appendingPathComponent("fixture-git.zip"))
        log("通过　原生桥实际导出 Git ZIP")
        try await click("[data-do='branches']")
        try await named("新建分支")
        _=try await eval("document.querySelector('#branch-input').value='课堂试讲'")
        try await named("创建并切换")
        try await wait("document.querySelector('#branch-name').textContent==='课堂试讲' && !document.querySelector('.working')")
        try await click(".message-actions button")
        try await assertJS("document.querySelectorAll('.user-message').length===1 && !document.querySelector('.answer')","从第一条消息另起对话分支")
        try await click("[data-do='goal']")
        try await named("暂停目标")
        try await click("[data-do='branches']")
        try await named("main")
        try await named("切换到此分支")
        try await wait("document.querySelector('#branch-name').textContent==='main' && !document.querySelector('.working')")
        try await assertJS("document.querySelector('.answer') && !document.querySelector('#goal-strip').textContent.includes('已暂停')","Git 分支切回主线，对话和目标分别恢复")
        try await click("[data-do='goal']")
        try await click(".goal-step")
        try await named("保存目标")
        try await assertJS("document.querySelector('#goal-strip').innerText.includes('1/2')","主线已确认一项目标")
        try await gesture("h1",lasso:false)
        try await wait("document.querySelector('.chip-remove')")
        try await click("[data-do='history']")
        try await assertJS("document.querySelectorAll('#modal .record').length===2","保存原版和编辑版两个版本")
        try await click("#modal .record:last-child button")
        try await wait("!document.querySelector('#review').hidden && !document.querySelector('#modal').open")
        try await assertJS("document.querySelector('#goal-strip').innerText.includes('0/2') && document.querySelector('#attachments').hidden","恢复旧版重置目标进度并移除旧位置的引用")
        try await click("[data-do='reject']")
        try await click("#modal-actions .danger")
        try await assertJS("document.querySelector('#review').hidden","历史预览可以取消")
        try await click("[data-tab='source']")
        _ = try await eval("(()=>{const t=document.querySelector('#code'); t.value=t.value.replace('对顶角为什么相等？','临时标题');t.dispatchEvent(new Event('input'));})()")
        try await click("[data-do='previewCode']")
        try await wait("document.querySelector('#saved').innerText==='已保存'")
        try await assertJS("!document.querySelector('#review').hidden","手工改稿已进入预览")
        try await click("[data-do='new']")
        try await click("#modal-actions .primary")
        try await wait("document.querySelector('#project-name').textContent==='新课件.html'")
        try await click("[data-do='settings']")
        try await capture("settings")
        _ = try await eval("""
        window.qaSetField=(name,value,inputType='insertFromPaste')=>{
          const input=document.querySelector('#service-'+name);input.value=value;
          input.dispatchEvent(new InputEvent('input',{inputType}));
        };
        qaSetField('key','deliberately-unused');
        qaSetField('address','https://partial.invalid','insertText');
        qaSetField('address','https://partial.invali','deleteContentBackward');
        """)
        try await Task.sleep(for:.milliseconds(820))
        guard FixtureProtocol.allGETs==0 else {throw LabError("在输入或退格过程中发送了密钥")}
        _ = try await eval("qaSetField('address','https://partial.invalid','insertCompositionText');qaSetField('auth','bearer')")
        try await Task.sleep(for:.milliseconds(820))
        guard FixtureProtocol.allGETs==0 else {throw LabError("在输入法编辑地址过程中发送了密钥")}
        log("通过　先填密钥再手输服务地址，退格、输入法和中途调整认证均不触发查询")
        try await click("#close-modal")
        try await click("[data-do='settings']")
        _ = try await eval("(()=>{for(const [k,v] of Object.entries({address:'https://fixture.invalid/v1/chat/completions',key:'local-fake-qa-only'})){let t=document.querySelector('#service-'+k);t.value=v;t.dispatchEvent(new Event('input'))}})()")
        try await wait("document.querySelectorAll('.model-entry').length===18")
        try await assertJS("document.querySelector('#catalog-status').textContent.includes('18') && !document.querySelector('#service-model').value","输入地址和密钥后自动列出 18 个模型，不擅自选用")
        guard FixtureProtocol.listCount==1 && FixtureProtocol.count==0 else {throw LabError("查询未合并或触发付费模型请求")}
        try await capture("directory")
        _ = try await eval("(()=>{let t=document.querySelector('#service-search');t.value='test-01';t.dispatchEvent(new Event('input'))})()")
        try await assertJS("document.querySelectorAll('.model-entry').length===1","按模型 ID 过滤")
        try await click(".model-entry")
        try await assertJS("document.querySelector('#service-model').value==='test-01'","点选模型")
        try await click("#refresh-models")
        try await wait("document.querySelectorAll('.model-entry').length===18")
        guard FixtureProtocol.listCount==2 else {throw LabError("手动刷新失败")}
        try await click("#modal-actions .primary")
        try await wait("document.querySelector('#model-name').textContent==='test-01'")
        try await click("[data-do='thinking']")
        try await click("[data-effort='high']")
        try await assertJS("document.querySelector('#thinking-name').textContent.includes('高')","独立思考档位生效")
        try await click("[data-do='thinking']")
        try await click("[data-effort='auto']")
        try await click("[data-do='settings']")
        try await assertJS("document.querySelector('#service-key').value==='' && document.querySelectorAll('.model-entry').length===18","已配置密钥不回显，仍可复用模型列表")
        _ = try await eval("qaSetField('key','new-key-intended-for-a-different-host')")
        try await Task.sleep(for:.milliseconds(820))
        try await click("#modal-actions .primary")
        try await assertJS("document.querySelector('#modal').open && document.querySelector('#form-error').textContent.includes('刷新')","替换密钥时不默认沿用历史地址，未确认前拒绝保存")
        guard FixtureProtocol.allGETs==2 else {throw LabError("向历史地址误发新密钥")}
        try await click("#close-modal")
        try await click("[data-do='settings']")
        _ = try await eval("(()=>{let t=document.querySelector('#service-address');t.value='https://other.invalid/v1';t.dispatchEvent(new Event('input'))})()")
        try await assertJS("!document.querySelector('#service-model').value && !document.querySelector('#service-key').value && !document.querySelectorAll('.model-entry').length","切换服务清空旧列表、密钥与模型名")
        try await click("#close-modal")
        try await click("#show-chat")
        try await click("#access")
        try await click("[data-access='full']")
        _ = try await eval("document.querySelector('#permission-scope').value='chat'")
        try await capture("permission")
        try await named("保存权限")
        try await wait("document.querySelector('#access').dataset.mode==='full' && document.querySelector('[data-do=webToggle]').getAttribute('aria-pressed')==='true'")
        _ = try await eval("document.querySelector('#prompt').value='新建一个点击示例并验证'")
        try await click("#send")
        try await wait("document.querySelector('#usage-rate').innerText.includes('≈') && document.querySelector('#usage-io').innerText.includes('↓')",seconds:4)
        try await assertJS("document.querySelector('#usage-window').innerText.includes('%') && document.querySelector('#usage-strip').offsetHeight>0","首个流式请求未结束时能看到上下文、估算速度和输出")
        try await assertJS("""
            (()=>{
              const chatBtns = [...document.querySelectorAll('#chat [data-do]')].filter(b => !b.hidden && b.id !== 'stop-run');
              return chatBtns.length > 0 && chatBtns.every(b => !b.disabled) && !document.querySelector('#prompt').disabled;
            })()
            ""","任务运行期间对话区所有下一轮配置与查看按钮均未置灰锁定")
        _ = try await eval("""
            (()=>{
              const p = document.querySelector('#prompt');
              p.value = '下一条测试输入';
              p.dispatchEvent(new Event('input'));
            })()
            """)
        try await assertJS("!document.querySelector('#stop-run').hidden && !document.querySelector('#send').classList.contains('stop')","运行中输入内容后显示独立停止钮且发送键切回发送态")
        _ = try await eval("""
            (()=>{
              const p = document.querySelector('#prompt');
              p.value = '';
              p.dispatchEvent(new Event('input'));
            })()
            """)
        try await assertJS("document.querySelector('#stop-run').hidden && document.querySelector('#send').classList.contains('stop')","清空输入框后发送键恢复为停止钮")
        try await capture("streaming")
        try await wait("document.querySelector('.step.busy')?.textContent.includes('浏览器检查与截图')")
        try await click("#chat-new")
        try await assertJS("!document.querySelector('.working') && document.querySelector('.chat-tag.running') && !document.querySelector('#prompt').disabled && document.querySelector('#access').dataset.mode==='workspace'","上一个对话正在运行时可以新建对话，独立授权")
        _ = try await eval("document.querySelector('#prompt').value='第二个并发任务'")
        try await click("#send")
        try await wait("!document.querySelector('.working') && document.querySelector('#thread').textContent.includes('第二个任务独立完成')")
        try await assertJS("document.querySelector('#usage-io').innerText.includes('110') && document.querySelector('#usage-io').innerText.includes('60')","并行会话独立显示服务报告的用量")
        try await assertJS("document.querySelector('.chat-tag.running') && !document.querySelector('#thread').textContent.includes('新建一个点击')","原任务未结束时第二个对话可以独立完成")
        try await capture("parallel")
        try await click("#chat-title")
        try await wait("document.querySelectorAll('#recent-chats .sidebar-item').length>=2")
        _ = try await eval("document.querySelector('#chat-filter').value='新建一个点击';document.querySelector('#chat-filter').dispatchEvent(new Event('input'))")
        try await assertJS("document.querySelectorAll('#recent-chats .sidebar-item:not([hidden])').length===1","侧栏可以搜索并定位原对话")
        try await click("#recent-chats .sidebar-item:not([hidden])")
        try await wait("!document.querySelector('.working') && document.querySelector('.answer')")
        try await assertJS("document.querySelector('#thread').textContent.includes('新建验证已完成') && document.querySelectorAll('.step.ok').length>=3 && document.querySelectorAll('.peer-card').length===2 && document.querySelector('#review').hidden && document.querySelector('#thread .change-card')?.textContent.includes('版本 2')","完全权限下自动新建、点击断言、默认 iPad 比例自动验收、提交")
        try await assertJS("[...document.querySelectorAll('#thread .steps > .thinking-content:not(.peer-card)')].some(n=>n.textContent.includes('第4段内容') && !n.open)","模型返回的各轮思考内容默认收起胶囊且可展开")
        try await capture("full-access")
        try await click("#detail-key")
        try await assertJS("document.querySelector('#chat-detail').offsetWidth>=320 && document.querySelectorAll('.sd-tab').length===5","点开对话详情后显示轨迹、改动、文件、进度和上下文")
        try await capture("detail")
        try await click("#chat-detail [data-do=detail]")
        try await click("#harness")
        try await capture("harness")
        try await click("#harness-tab-skills")
        try await capture("skills")
        try await click("#harness-back")
        try await click("#harness-tab-plugins")
        try await capture("plugins")
        try await click("#harness-back")
        try await click("#harness-tab-agent")
        try await capture("agents")
        try await click("#harness-back")
        try await click("#harness-tab-interface")
        _ = try await eval("(()=>{const s=document.querySelector('#harness-busy-send-mode');s.value='queue';s.dispatchEvent(new Event('change'))})()")
        try await click("#harness-save")
        try await wait("!!document.querySelector('#harness-tab-interface')")
        try await click("#close-modal")
        try await click("#work-key")
        try await named("撤回修改",within:"#thread button")
        try await wait("!document.querySelector('.working')")
        // 真实 WebKit 端到端验证 queue 模式：运行中排队 + 首轮正常结束后自动 shift 队首发起下一轮 submit()
        try await click("#chat-new")
        _ = try await eval("document.querySelector('#prompt').value='队列首轮任务'")
        try await click("#send")
        try await wait("!!document.querySelector('.working')")
        _ = try await eval("(()=>{const p=document.querySelector('#prompt');p.value='队列接力任务';p.dispatchEvent(new Event('input'))})()")
        try await assertJS("!document.querySelector('#stop-run').hidden && !document.querySelector('#send').classList.contains('stop')","queue 模式下运行中输入内容显示停止钮且发送键可用")
        try await click("#send")
        try await wait("document.querySelector('#prompt').value==='' && document.querySelector('#thread .queued-list .queued-item')?.textContent.includes('队列接力任务')")
        try await wait("!document.querySelector('.working') && document.querySelector('#thread').textContent.includes('队列接力自动执行完成')",seconds:12)
        try await assertJS("!document.querySelector('#thread .queued-list') && document.querySelector('#thread').textContent.includes('队列首轮完成') && document.querySelector('#thread').textContent.includes('队列接力自动执行完成')","queue 模式在当前任务正常结束后自动弹出队首并发起下一轮对话")
        try await click("[data-tab='source']")
        try await assertJS("!document.querySelector('#code').value.includes('课件已生成') && document.querySelector('#review').hidden","撤回自动提交保留历史")
        try await click("[data-do='codeIndex']")
        try await click("#modal-body .option-item:last-child")
        try await assertJS("document.querySelector('#code').selectionEnd>document.querySelector('#code').selectionStart","内联文件定位到正文")
        guard FixtureProtocol.count>=4 else {throw LabError("预期至少 4 次模型请求，实测 \(FixtureProtocol.count) 次")}
        try await click("[data-do='projects']")
        try await click("#modal-body .record:last-child button.name-link")
        try await wait("document.querySelector('#project-name').textContent.includes('对顶角')")
        try await assertJS("document.querySelector('#access').dataset.mode==='workspace'","当前对话的完全权限不外溢")
        try await click("[data-tab='source']")
        try await assertJS("document.querySelector('#code').value.includes('临时标题')","切换工作副本后恢复未接受修改")
        try await click("[data-do='test']")
        try await wait("!document.querySelector('.working')")
        try await assertJS("document.querySelectorAll('.report .badge.green').length===2","横屏及竖屏真实检查")
        try await capture("checks")
        try await click("[data-tab='preview']")
        window.setContentSize(CGSize(width:770,height:704))
        try await Task.sleep(for:.milliseconds(350))
        try await assertJS("document.querySelector('#app').scrollWidth<=window.innerWidth && getComputedStyle(document.querySelector('#chat')).display==='none'","窄屏收起编程助手")
        _ = try await eval("window.oldFrame=window.requestAnimationFrame;window.requestAnimationFrame=()=>0;true")
        try await click("#show-chat")
        guard web.isHidden else {throw LabError("窄屏下预览遮住编程助手")}
        try await click("#chat [data-do='toggleChat']")
        guard !web.isHidden else {throw LabError("收起助手后预览未恢复")}
        _ = try await eval("window.requestAnimationFrame=window.oldFrame;delete window.oldFrame")
        log("通过　动画帧暂停时窄屏对话仍能即时切换预览")
        try await click("[data-tab='source']")
        _ = try await eval("(()=>{const t=document.querySelector('#code');t.value+='<!--instant-close-->';t.dispatchEvent(new Event('input'))})()")
        try await host.flushBeforeLeaving(stop:true)
        let testLibrary=LabLibrary(root:root)
        let files=try await testLibrary.list()
        guard let latest=files.first,
              try await testLibrary.read(id:latest.id).contains("<!--instant-close-->") else{
            throw LabError("退出时未能立即保存")
        }
        for file in files {
            let content=try await testLibrary.read(id:file.id)
            guard !content.contains("local-fake-qa-only") else {throw LabError("密钥意外进入本地副本")}
        }
        log("通过　最后一次输入立即退出，副本完整且无密钥")
        _ = try await eval("(()=>{const t=document.querySelector('#code');t.value='';t.dispatchEvent(new Event('input'))})()")
        try await click("[data-do='previewCode']")
        try await assertJS("!document.querySelector('[data-panel=source]').hidden && document.querySelector('#toast').textContent.includes('为空')","空白代码不能显示旧预览")
        try await click("[data-do='reject']")
        try await click("#modal-actions .danger")
        if let path=ProcessInfo.processInfo.environment["LAB_QA_DECK"] {
            let url=URL(fileURLWithPath:path)
            let original=try Data(contentsOf:url)
            host.testFile=url
            window.setContentSize(CGSize(width:1290,height:830))
            try await click("[data-do='open']")
            try await wait("document.querySelector('#project-name').innerText.includes('INKBRIDGE_LOCAL_PARALLEL') && !document.querySelector('.working')",seconds:18)
            try await click("[data-do='export']")
            if (try await eval("document.querySelector('#modal').open") as? Bool)==true {
                try await click("#modal-actions .primary")
            }
            for _ in 0..<50 {
                if host.exportedForTest != nil {break}
                try await Task.sleep(for:.milliseconds(100))
            }
            guard let exported=host.exportedForTest, Data(exported.utf8)==original else{
                throw LabError("原生课件副本导入导出不一致")
            }
            try await click("[data-tab='assets']")
            try await assertJS("document.querySelectorAll('.asset img').length===1","课件图片进入独立素材库")
            try await click("[data-tab='source']")
            try await assertJS("document.querySelector('#code').value.includes('inkasset://a1') && document.querySelector('#code').value.length < 700000","大图脱水后进入源码")
            try await click("[data-do='test']")
            try await wait("!document.querySelector('.working')",seconds:28)
            try await assertJS("document.querySelectorAll('.report').length===2 && !document.querySelector('.report .badge.red')","原生课件往返导出逐字节一致，横竖屏检查可用")
            try await click("[data-tab='preview']")
            try await wait("document.querySelector('#preview-notice').textContent")
            _ = try await web.evaluateJavaScript("window.DeckAPI.goTo(1)")
            try await Task.sleep(for:.milliseconds(260))
            try await click("#pin")
            try await assertJS("document.querySelector('#reference-text').innerText.includes('第 2 页')","引用原课件正在查看的第二页")
            try await click("[data-tab='source']")
            _ = try await eval("(()=>{const t=document.querySelector('#code');t.value+='<!--new revision-->';t.dispatchEvent(new Event('input'))})()")
            try await click("[data-do='previewCode']")
            try await wait("document.querySelector('#preview-notice').textContent")
            guard try await web.evaluateJavaScript("window.DeckAPI.getState().currentIdx") as? Int==1 else {
                throw LabError("改稿后没有返回引用页")
            }
            try await click("[data-do='test']")
            try await wait("!document.querySelector('.working')",seconds:28)
            try await assertJS("document.querySelectorAll('.report .line-item.ok').length>=2 && document.querySelector('#checks').innerText.includes('已定位至第 2 页')","课件预览及横竖检查均定位至所引页面")
        }
        try await click("[data-tab='source']")
        let marker = "<!--last-typing-\(UUID().uuidString)-->"
        _ = try await eval("(()=>{const t=document.querySelector('#code');t.value+='\(marker)';t.dispatchEvent(new Event('input'))})()")
        _ = NotificationCenter.default.addObserver(forName:NSApplication.willTerminateNotification, object:nil, queue:nil) { _ in
            let list = (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
            let saved = list.contains { (try? String(contentsOf:$0,encoding:.utf8).contains(marker)) == true }
            try? FileManager.default.removeItem(at:root)
            guard saved else {
                print("失败　关闭窗口时丢失最后一次输入")
                fflush(stdout)
                Darwin.exit(1)
            }
            print("通过　直接关闭窗口时最后一次输入已落盘")
            print("真实桌面版交互测试通过")
            fflush(stdout)
        }
        DispatchQueue.global().asyncAfter(deadline:.now()+15) {
            print("失败　关闭窗口超时")
            fflush(stdout)
            Darwin.exit(1)
        }
        window.performClose(nil)
    }catch {
        log("失败　"+error.localizedDescription)
        if let state=try? await eval("JSON.stringify({url:location.href,state:document.readyState,text:document.body.innerText.slice(-900),blank:document.querySelector('#app')?.className,err:document.querySelector('#boot-error')?.textContent})") {log(String(describing:state))}
        try? await capture("failed")
        try? FileManager.default.removeItem(at:root)
        Darwin.exit(1)
    }
}
