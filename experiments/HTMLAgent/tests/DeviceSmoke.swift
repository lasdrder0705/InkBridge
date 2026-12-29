#if LAB_DEVICE_CHECK && os(iOS)
import UIKit
import WebKit

// Debug builds only. An explicit developer launch can exercise the shipped UI
// against a fresh temporary library and an in-process URLProtocol. No access to
// existing documents, credentials or arbitrary script input is provided.
private final class LocalDirectory: URLProtocol, @unchecked Sendable {
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url=request.url,url.absoluteString=="https://workshop-check.invalid/v1/models",
              request.httpMethod=="GET",request.value(forHTTPHeaderField:"Authorization")=="Bearer offline-check-only"
        else {client?.urlProtocol(self,didFailWithError:URLError(.unsupportedURL));return}
        let reply=HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:reply,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(#"{"data":[{"id":"offline-alpha"},{"id":"offline-beta","context_length":8192,"supports_vision":true}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading(){}
}

@MainActor
enum DeviceSmoke {
    static func startIfRequested(frame:CGRect,completion:@escaping @MainActor () -> Void) -> LabHost? {
        let files=FileManager.default
        let result=files.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("WorkshopDeviceCheck.json")
        try? files.removeItem(at:result)
        guard ProcessInfo.processInfo.environment["WORKSHOP_LOCAL_CHECK"]=="1" else {return nil}
        let root=files.temporaryDirectory.appendingPathComponent("check-"+UUID().uuidString)
        let host=LabHost(frame:frame,library:LabLibrary(root:root),gateway:ModelGateway(testProtocol:LocalDirectory.self))
        host.isUserInteractionEnabled=false
        Task { @MainActor in
            var checks=[String]()
            var stage="start"
            var outcome=[String:Any]()
            func wait(_ condition:String,seconds:Int=14) async throws {
                for _ in 0..<(seconds*10) {
                    if (try? await host.shell.evaluateJavaScript("!!("+condition+")") as? Bool)==true {return}
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                throw LabError("等待过久")
            }
            func perform(_ body:String) async throws {
                _=try await host.shell.evaluateJavaScript("(()=>{"+body+";return true})()")
            }
            func click(_ selector:String) async throws {
                let item="document.querySelector(\"\(selector)\")"
                try await wait("\(item) && !\(item).disabled")
                try await perform(item+".click()")
            }
            func chat(_ show:Bool) async throws {
                try await perform("""
                const root=document.querySelector('#app');
                if(root.classList.contains('chat-only')!==\(show ? "true" : "false"))
                  document.querySelector('.view-switch').click()
                """)
            }
            func named(_ text:String) async throws {
                let button="Array.from(document.querySelectorAll('#modal button')).find(n=>n.textContent.trim()==='\(text)')"
                try await wait(button)
                try await perform(button+".click()")
            }
            do {
                stage="editor"
                try await wait("document.querySelector('#app:not(.booting).chat-only') && document.querySelector('#chat').offsetWidth>0")
                try await chat(false)
                try await wait("document.querySelector('#preview-notice').innerText")
                checks.append(stage)
                outcome["viewport"]=[Int(host.bounds.width),Int(host.bounds.height)]
                stage="preview"
                guard let view=host.subviews.compactMap({$0 as? WKWebView}).first(where:{$0 !== host.shell}),
                      !view.isHidden, view.bounds.width>150,
                      try await view.evaluateJavaScript("document.querySelector('h1')?.textContent") as? String=="寻找相等的角"
                else {throw LabError("预览未准备好")}
                checks.append(stage)
                for key in ["pickElement","circleElement"] {
                    stage="overlay-"+key
                    let selector="[data-do="+key+"]"
                    let selected="document.querySelector('\(selector)').getAttribute('aria-pressed')"
                    try await click(selector)
                    try await wait(selected+"==='true'")
                    for _ in 0..<40 {
                        if view.subviews.contains(where:{String(describing:type(of:$0))=="PreviewPicker"}){break}
                        try await Task.sleep(nanoseconds:50_000_000)
                    }
                    guard view.subviews.contains(where:{String(describing:type(of:$0))=="PreviewPicker" && $0.frame.width>100}) else {
                        throw LabError("原生选取层没有启用")
                    }
                    try await click(selector)
                    try await wait(selected+"==='false'")
                    checks.append(stage)
                }
                stage="composer"
                try await chat(true)
                try await wait("""
                ['#send','#prompt','[data-do=addContext]'].every(s=>{
                  const el=document.querySelector(s),r=el.getBoundingClientRect();
                  return r.width>=30&&r.height>=30&&el.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2))
                })
                """)
                try await click("#chat-suggestions button")
                try await wait("document.querySelector('#prompt').value.length>4&&!document.querySelector('.answer')")
                try await perform("document.querySelector('#prompt').value='';document.querySelector('#prompt').blur()")
                checks.append(stage)
                stage="goal"
                try await click("[data-do=goal]")
                try await perform("document.querySelector('#goal-title').value='测试交互';document.querySelector('#goal-items').value='调整标题\\n确认按钮'")
                try await named("保存目标")
                try await wait("document.querySelector('#goal-strip').textContent.includes('0/2')")
                checks.append(stage)
                stage="tool-loop"
                try await perform("document.querySelector('.demo-card').click()")
                try await wait("!document.querySelector('.working') && document.querySelectorAll('.step.ok').length===4 && !document.querySelector('#review').hidden",seconds:30)
                checks.append(stage)
                stage="actions"
                try await chat(false)
                try await perform("document.querySelector('[data-tab=checks]').click()")
                try await wait("document.querySelectorAll('.report .line-item.ok').length===4")
                checks.append(stage)
                stage="viewports"
                try await perform("document.querySelector('#test-btn').click()")
                try await wait("!document.querySelector('.working') && !document.querySelector('.report .badge.red') && ['1194 × 834','768 × 1024'].every(size=>Array.from(document.querySelectorAll('.report-title strong')).some(n=>n.textContent===size))",seconds:32)
                checks.append(stage)
                stage="model-list"
                try await perform("document.querySelector('[data-do=settings]').click()")
                try await wait("document.querySelector('#service-key')")
                try await perform("""
                for (const [name,value] of [['address','https://workshop-check.invalid/v1/chat/completions'],['key','offline-check-only']]) {
                    const el=document.querySelector('#service-'+name);el.value=value;el.dispatchEvent(new Event('input'));
                }
                """)
                try await wait("document.querySelectorAll('.model-entry').length===2")
                checks.append(stage)
                stage="model-choice"
                try await perform("document.querySelectorAll('.model-entry')[1].click()")
                try await wait("document.querySelector('#service-model').value==='offline-beta'")
                try await perform("document.querySelector('#modal-actions .primary').click()")
                try await wait("document.querySelector('#model-name').textContent==='offline-beta' && !document.querySelector('#modal').open")
                checks.append(stage)
                stage="context-and-vision"
                try await click("[data-do=context]")
                try await perform("document.querySelector('#send-images').value='off';document.querySelector('#context-turns').value='8'")
                try await click("#modal-actions .primary")
                try await wait("!document.querySelector('#modal').open")
                try await click("[data-do=context]")
                try await wait("document.querySelector('#send-images').value==='off'&&document.querySelector('#context-turns').value==='8'")
                try await click("#close-modal")
                checks.append(stage)
                stage="git"
                try await click("[data-do=accept]")
                try await wait("!document.querySelector('.working')&&document.querySelector('#review').hidden")
                try await click("[data-do=branches]")
                try await named("新建分支")
                try await perform("document.querySelector('#branch-input').value='课堂试讲'")
                try await named("创建并切换")
                try await wait("document.querySelector('#branch-name').textContent==='课堂试讲'&&!document.querySelector('.working')")
                try await click("[data-do=branches]")
                try await named("main")
                try await named("切换到此分支")
                try await wait("document.querySelector('#branch-name').textContent==='main'&&document.querySelector('#goal-strip').textContent.includes('0/2')&&!document.querySelector('.working')")
                checks.append(stage)
                stage="browser-panel"
                try await click("[data-tab=browser]")
                try await wait("document.querySelector('#web-address').offsetWidth>45")
                try await click("[data-tab=preview]")
                try await wait("document.querySelector('#preview-notice').textContent.length>0")
                checks.append(stage)
                stage="local-save"
                try await host.flushBeforeLeaving(stop:true)
                let records=try files.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).filter{$0.pathExtension=="inklab"}
                guard records.count==1, let first=records.first,
                      let payload=try? String(contentsOf:first,encoding:.utf8),
                      payload.contains("对顶角为什么相等"),payload.contains("课堂试讲"), !payload.contains("offline-check-only")
                else {throw LabError("临时副本检查未通过")}
                checks.append(stage)
                outcome["passed"]=true
            } catch {
                outcome["passed"]=false
                outcome["failedStage"]=stage
            }
            outcome["checks"]=checks
            outcome["version"]=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String
            outcome["at"]=Date().timeIntervalSince1970
            if let json=try? JSONSerialization.data(withJSONObject:outcome) {
                try? json.write(to:result,options:.atomic)
            }
            try? files.removeItem(at:root)
            completion()
        }
        return host
    }
}
#endif
