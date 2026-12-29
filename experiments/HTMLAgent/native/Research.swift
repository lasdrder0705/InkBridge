import Foundation
import WebKit
import Darwin

// Manual browsing has its own data store. Assistant lookups use a different,
// cookieless HTTPS reader with no JavaScript and no model authentication.
enum ResearchLocation {
    static func publicURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 3072, !raw.contains("\\"),
              let parts = URLComponents(string: raw), parts.scheme?.lowercased()=="https",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port==443,
              let url=parts.url, let host=url.host?.lowercased(), !host.hasSuffix("."),
              host.range(of: #"^([a-z0-9][a-z0-9-]{0,62}\.)+[a-z][a-z0-9-]{1,62}$"#, options:.regularExpression) != nil,
              ![".local",".localhost",".internal",".lan",".home",".arpa",".onion"].contains(where:host.hasSuffix)
        else { return nil }
        return url
    }
    static func search(_ query:String, feed:Bool) throws -> URL {
        let q=query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...(feed ? 160 : 512)).contains(q.count), q.unicodeScalars.allSatisfy({!CharacterSet.controlCharacters.contains($0)})
        else {throw LabError("请输入简短的搜索关键词。")}
        var parts=URLComponents(string:"https://www.bing.com/search")!
        parts.queryItems=(feed ? [URLQueryItem(name:"format",value:"rss")] : []) + [URLQueryItem(name:"q",value:q)]
        parts.percentEncodedQuery=parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let url=parts.url else {throw LabError("搜索内容格式不正确。")}
        return url
    }
    static func destination(_ raw:String) throws -> URL {
        var text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if text.range(of:#"^([a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}(?:[/?#:][^\s]*)?$"#,options:.regularExpression) != nil {
            text="https://"+text
        }
        if text.lowercased().hasPrefix("http://") {text="https://"+text.dropFirst(7)}
        if let url=publicURL(text) {return url}
        guard text.range(of:#"(^[a-zA-Z][a-zA-Z0-9.+-]*:|^(localhost|\d+\.\d+\.\d+\.\d+)([:/]|$))"#,options:.regularExpression)==nil else {
            throw LabError("仅能打开公开的 HTTPS 页面，请检查网址。")
        }
        return try search(text,feed:false)
    }

    // Reject private, link-local and loopback addresses, in addition to rejecting
    // all numeric hosts above. DNS proxies may map public HTTPS names to 198.18/15.
    // URLSession still authenticates the original host and follows no redirects.
    static func hasPublicAddresses(_ host:String) -> Bool {
        var records: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host,nil,nil,&records)==0, let first=records else {return false}
        defer {freeaddrinfo(first)}
        var found=false, current=records
        while let record=current {
            let entry=record.pointee
            current=entry.ai_next
            guard let address=entry.ai_addr else {return false}
            if entry.ai_family==AF_INET {
                let value=address.withMemoryRebound(to:sockaddr_in.self,capacity:1){$0.pointee.sin_addr.s_addr.bigEndian}
                let a=value>>24, b=(value>>16)&255
                if a==0 || a==10 || a==127 || a>=224 || (a==100 && (64...127).contains(b))
                    || (a==169 && b==254) || (a==172 && (16...31).contains(b))
                    || (a==192 && (b==168 || b==0)) {return false}
            } else if entry.ai_family==AF_INET6 {
                let value=address.withMemoryRebound(to:sockaddr_in6.self,capacity:1){$0.pointee.sin6_addr}
                let global=withUnsafeBytes(of:value) { ($0[0]&0xe0)==0x20 && !($0[0]==0x20 && $0[1]==0x02) }
                if !global {return false}
            } else {return false}
            found=true
        }
        return found
    }
}

private final class ResultFeed: NSObject, XMLParserDelegate {
    private var item: [String:String]?
    private var field=""
    private var rows=[[String:String]]()
    func read(_ text:String) throws -> [[String:String]] {
        guard !text.localizedCaseInsensitiveContains("<!DOCTYPE") && !text.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw LabError("搜索服务未返回可读结果。请在浏览器里直接搜索并引用。")
        }
        let parser=XMLParser(data:Data(text.utf8))
        parser.delegate=self
        parser.shouldResolveExternalEntities=false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(),!rows.isEmpty else {throw LabError("此关键词暂时没有可用结果。可以改用浏览器手动搜索。")}
        return rows
    }
    func parser(_ parser:XMLParser, didStartElement name:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]=[:]) {
        if name=="item" {item=[:]}
        field=name
    }
    func parser(_ parser:XMLParser, foundCharacters string:String) {
        if item != nil && ["link","title","description"].contains(field) && (item?[field]?.utf8.count ?? 0)<4096 {
            item?[field,default:""]+=string
        }
    }
    func parser(_ parser:XMLParser, foundCDATA data:Data) {
        if let text=String(data:data,encoding:.utf8) {self.parser(parser,foundCharacters:text)}
    }
    func parser(_ parser:XMLParser, didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        field=""
        guard name=="item", let entry=item else {return}
        item=nil
        let link=(entry["link"] ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let expanded=link.hasPrefix("http://") ? "https://"+link.dropFirst(7) : link
        guard rows.count<6, let url=ResearchLocation.publicURL(expanded),
              let title=entry["title"], !title.isEmpty, !rows.contains(where:{$0["url"]==url.absoluteString}) else {return}
        rows.append(["title":String(title.prefix(160)),"url":url.absoluteString,"excerpt":String((entry["description"] ?? "").prefix(460))])
    }
}

@MainActor
final class ResearchReader {
    private static let maxRedirectHops = 5
    private static let allowedPackageHosts: Set<String> = [
        "esm.sh", "cdn.jsdelivr.net", "unpkg.com", "cdnjs.cloudflare.com", "ga.jspm.io", "cdn.skypack.dev"
    ]
    private let transfer=ModelTransfer()
    private let testProtocol:URLProtocol.Type?
    private var serial=0
    init(testProtocol:URLProtocol.Type?=nil){self.testProtocol=testProtocol}
    func stop(){serial+=1;transfer.cancel()}

    private func verifyPublicHost(_ url: URL, skipDNS: Bool = false) async throws {
        guard ResearchLocation.publicURL(url.absoluteString) != nil, let host = url.host else {
            throw LabError("无法确认这是公开 HTTPS 网址。请在浏览器核对地址。")
        }
        if !skipDNS && testProtocol == nil {
            let check = await Task.detached(priority: .userInitiated) { ResearchLocation.hasPublicAddresses(host) }.value
            guard check else { throw LabError("无法确认这是公开网页。请在浏览器核对地址。") }
        }
    }

    private func fetchControlled(initial: URL, accept: String, limit: Int, timeout: TimeInterval = 14,
                                 skipInitialDNS: Bool = false, allowBinary: Bool = false) async throws -> (reply: ModelReply, finalURL: URL) {
        let number = serial
        var currentURL = initial
        var visited = Set<String>()
        for hop in 0...Self.maxRedirectHops {
            guard number == serial else { throw CancellationError() }
            try await verifyPublicHost(currentURL, skipDNS: hop == 0 && skipInitialDNS)
            guard number == serial else { throw CancellationError() }
            visited.insert(currentURL.absoluteString)
            var request = URLRequest(url: currentURL, timeoutInterval: timeout)
            request.httpMethod = "GET"
            request.httpShouldHandleCookies = false
            request.setValue(accept, forHTTPHeaderField: "Accept")
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            let reply: ModelReply
            do {
                reply = try await transfer.fetch(
                    request, key: "", testProtocol: testProtocol, limit: limit,
                    captureRedirects: true, allowBinary: allowBinary
                )
            } catch {
                guard number == serial else { throw CancellationError() }
                throw LabError("网页读取失败。已限制重定向、超时和过大内容，可在浏览器中手动访问。")
            }
            guard number == serial else { throw CancellationError() }
            if let redirect = reply.redirectLocation, (300..<400).contains(reply.status) {
                guard hop < Self.maxRedirectHops else {
                    throw LabError("重定向次数过多（超过 5 次），已停止读取。")
                }
                guard let safeNext = ResearchLocation.publicURL(redirect.absoluteString),
                      !visited.contains(safeNext.absoluteString) else {
                    throw LabError("已阻止重定向到非公开或循环网址。")
                }
                currentURL = safeNext
                continue
            }
            return (reply, currentURL)
        }
        throw LabError("重定向次数过多，已停止读取。")
    }

    func read(action:String,value:String) async throws -> [String:Any] {
        let page:URL
        let search=action=="search"
        if search {page=try ResearchLocation.search(value,feed:true)}
        else if action=="read",let url=ResearchLocation.publicURL(value) {page=url}
        else {throw LabError("请从搜索结果或已添加的公开链接选择网页。")}
        let (reply, finalURL) = try await fetchControlled(
            initial: page,
            accept: search ? "application/rss+xml, application/xml, text/xml" : "text/html, text/plain, application/xhtml+xml",
            limit: search ? 512*1024 : 1536*1024,
            timeout: 14,
            skipInitialDNS: search
        )
        guard (200...299).contains(reply.status) else {throw LabError("网站返回了 HTTP \(reply.status)，请在浏览器中手动核对。")}
        if search {return ["results":try ResultFeed().read(reply.body)]}
        guard ["text/plain","text/html","application/xhtml+xml"].contains(reply.mime) else {
            throw LabError("只能摘录文字和 HTML 网页。")
        }
        return ["url":finalURL.absoluteString,"body":reply.body,"plain":reply.mime=="text/plain"]
    }

    func fetchPackage(urlString: String) async throws -> [String: Any] {
        guard let url = ResearchLocation.publicURL(urlString), let host = url.host?.lowercased() else {
            throw LabError("依赖包地址必须是公开 HTTPS 网址。")
        }
        guard Self.allowedPackageHosts.contains(host) || testProtocol != nil else {
            throw LabError("仅支持从受信任的公开前端 CDN（esm.sh、cdn.jsdelivr.net、unpkg.com、cdnjs.cloudflare.com）下载依赖包。")
        }
        let (reply, finalURL) = try await fetchControlled(
            initial: url,
            accept: "application/javascript, text/javascript, text/css, application/json, text/plain, */*",
            limit: 4 * 1024 * 1024,
            timeout: 18
        )
        guard (200...299).contains(reply.status) else {
            throw LabError("依赖包下载失败（HTTP \(reply.status)），请检查包名或版本号。")
        }
        let body = reply.body
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LabError("下载的依赖包内容为空。")
        }
        return [
            "url": finalURL.absoluteString,
            "mime": reply.mime,
            "body": body,
            "bytes": body.utf8.count
        ]
    }

    func fetchArchive(urlString: String) async throws -> [String: Any] {
        guard let url = ResearchLocation.publicURL(urlString) else {
            throw LabError("开源项目归档地址必须是公开 HTTPS 网址。")
        }
        let (reply, finalURL) = try await fetchControlled(
            initial: url,
            accept: "application/zip, application/octet-stream, */*",
            limit: 16 * 1024 * 1024,
            timeout: 24,
            allowBinary: true
        )
        guard (200...299).contains(reply.status) else {
            throw LabError("开源项目压缩包下载失败（HTTP \(reply.status)），请核对仓库或分支名。")
        }
        guard reply.rawData.count >= 22, reply.rawData.starts(with: [0x50, 0x4b, 0x03, 0x04]) else {
            throw LabError("下载的文件不是有效的公开 ZIP 压缩包。")
        }
        return [
            "url": finalURL.absoluteString,
            "data": reply.rawData.base64EncodedString(),
            "bytes": reply.rawData.count
        ]
    }
}

@MainActor
final class ResearchBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    let view:WKWebView
    var onChange:(([String:Any])->Void)?
    private var notice=""
    private var generation=0
    override init(){
        let options=WKWebViewConfiguration()
        options.websiteDataStore = .nonPersistent()
        options.preferences.javaScriptCanOpenWindowsAutomatically=false
        options.mediaTypesRequiringUserActionForPlayback = .all
        options.preferences.isFraudulentWebsiteWarningEnabled=true
        view=WKWebView(frame:.zero,configuration:options)
        super.init()
        view.navigationDelegate=self
        view.uiDelegate=self
        view.isHidden=true
        view.allowsBackForwardNavigationGestures=true
        #if os(macOS)
        view.wantsLayer=true
        view.layer?.masksToBounds=true
        view.layer?.cornerRadius=8
        #else
        view.layer.cornerRadius=8
        view.clipsToBounds=true
        view.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
    }
    private var state:[String:Any] {
        let url=view.url?.absoluteString ?? ""
        return ["url":url,"title":String((view.title ?? "").prefix(180)),"loading":view.isLoading,
                "back":view.canGoBack,"forward":view.canGoForward,"notice":notice]
    }
    private func publish(_ text:String=""){
        notice=text
        onChange?(state)
    }
    func end(){
        generation+=1
        view.stopLoading()
        view.navigationDelegate=nil
        view.uiDelegate=nil
        view.removeFromSuperview()
        onChange=nil
    }
    func act(_ action:String,value:String) async throws -> [String:Any] {
        switch action {
        case "open":
            let url=try ResearchLocation.destination(value)
            view.load(URLRequest(url:url,timeoutInterval:20))
        case "back": if view.canGoBack {_=view.goBack()}
        case "forward": if view.canGoForward {_=view.goForward()}
        case "reload":
            if view.isLoading {view.stopLoading()} else if view.url != nil {_=view.reload()}
        case "status": return state
        case "quote":
            guard !view.isLoading, let location=view.url, notice.isEmpty,
                  ResearchLocation.publicURL(location.absoluteString) != nil else {throw LabError("请先打开网页，等它载入完成。")}
            let token=generation
            let script="""
            const controls='input,textarea,select,[contenteditable]:not([contenteditable="false"])';
            const s=getSelection();
            const range=s?.rangeCount&&!s.isCollapsed?s.getRangeAt(0):null;
            if(range){
              const fields=document.querySelectorAll(controls);
              if(document.activeElement?.closest(controls)||range.startContainer.getRootNode()!==document||
                 range.endContainer.getRootNode()!==document||fields.length>2048||
                 Array.from(fields).some(f=>range.intersectsNode(f)))return {restricted:true};
            }
            const selection = (range?.toString()||'').trim().slice(0,5000);
            const block = document.querySelector('article,main,[role=main]') || document.body;
            let text=selection;
            if(!selection && block){
              const nodes=document.createTreeWalker(block,NodeFilter.SHOW_TEXT);
              for(let i=0;i<9000&&text.length<14000;i++){
                 const node=nodes.nextNode();
                 if(!node)break;
                 const p=node.parentElement;
                 if(!p||!p.getClientRects().length||p.closest(controls+',script,noscript,style,[hidden],[aria-hidden=true],template')||
                   getComputedStyle(p).visibility!=='visible')continue;
                 text+=' '+node.data.slice(0,5000);
              }
            }
            return {title: String(document.title || '').trim().slice(0,160), selected: !!selection,
                    excerpt: text.replace(/\\s+/g,' ').trim().slice(0, 5000)};
            """
            guard let data=try await view.callAsyncJavaScript(script,arguments:[:],in:nil,contentWorld:.defaultClient) as? [String:Any],
                  !view.isLoading, location==view.url, token==generation else {throw LabError("网页已变化，请重新选取。")}
            if data["restricted"] as? Bool==true {throw LabError("选区包含表单内容，请改选页面正文。")}
            var result=data
            result["url"]=location.absoluteString
            return result
        default: throw LabError("未知的浏览器操作。")
        }
        publish()
        return state
    }
    func webView(_ webView:WKWebView,decidePolicyFor navigationAction:WKNavigationAction,
                 decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        let action=navigationAction
        guard let url=action.request.url,ResearchLocation.publicURL(url.absoluteString) != nil,
              !action.shouldPerformDownload else {
            if action.targetFrame?.isMainFrame==true {publish("已拦截非公开网址或文件下载。")}
            decisionHandler(.cancel);return
        }
        if action.targetFrame==nil {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated {view.load(URLRequest(url:url))}
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse,
                 decisionHandler:@escaping(WKNavigationResponsePolicy)->Void) {
        if !response.canShowMIMEType || response.response.expectedContentLength>32*1024*1024 {
            if response.isForMainFrame {publish("该文件过大或无法显示。")}
            decisionHandler(.cancel)
        } else {decisionHandler(.allow)}
    }
    func webView(_ webView:WKWebView,didStartProvisionalNavigation navigation:WKNavigation!) {generation+=1;publish()}
    func webView(_ webView:WKWebView,didCommit navigation:WKNavigation!) {publish()}
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {publish()}
    private func failed(_ error:Error){
        if (error as? URLError)?.code != .cancelled {publish("页面未能载入。请检查网络或重新搜索。")}
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error){failed(error)}
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){failed(error)}
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){generation+=1;publish("网页进程已退出，请刷新。")}
    func webView(_ webView:WKWebView, requestMediaCapturePermissionFor origin:WKSecurityOrigin,
                 initiatedByFrame frame:WKFrameInfo, type:WKMediaCaptureType,decisionHandler:@escaping(WKPermissionDecision)->Void){
        decisionHandler(.deny)
    }
    #if os(macOS)
    func webView(_ webView:WKWebView,runOpenPanelWith parameters:WKOpenPanelParameters,initiatedByFrame frame:WKFrameInfo,
                 completionHandler:@escaping([URL]?)->Void){completionHandler(nil)}
    #else
    @available(iOS 18.4, *)
    func webView(_ webView:WKWebView,runOpenPanelWith parameters:WKOpenPanelParameters,initiatedByFrame frame:WKFrameInfo,
                 completionHandler:@escaping([URL]?)->Void){completionHandler(nil)}
    #endif
}
