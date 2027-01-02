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
    let view: WKWebView
    var onChange: (([String: Any]) -> Void)?
    private var notice = ""
    private var generation = 0
    private var isLocalContent = false
    private var expectingLocalLoad = false
    private var localTitle = ""
    private var localSource = ""
    private var localMime = ""
    private var localPDFExcerpt = ""
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    override init() {
        let options = WKWebViewConfiguration()
        options.websiteDataStore = .nonPersistent()
        options.preferences.javaScriptCanOpenWindowsAutomatically = false
        options.mediaTypesRequiringUserActionForPlayback = .all
        options.preferences.isFraudulentWebsiteWarningEnabled = true
        view = WKWebView(frame: .zero, configuration: options)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.isHidden = true
        view.allowsBackForwardNavigationGestures = true
        #if os(macOS)
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.cornerRadius = 8
        #else
        view.layer.cornerRadius = 8
        view.clipsToBounds = true
        view.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
    }

    private var state: [String: Any] {
        let rawURL = view.url?.absoluteString ?? ""
        let effectiveURL: String
        if isLocalContent {
            effectiveURL = localSource.isEmpty ? "local://document" : "local://\(localSource)"
        } else {
            effectiveURL = rawURL
        }
        let pageTitle = (view.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle: String
        if isLocalContent {
            effectiveTitle = localTitle.isEmpty ? (pageTitle.isEmpty ? localSource : pageTitle) : localTitle
        } else {
            effectiveTitle = pageTitle
        }
        var result: [String: Any] = [
            "url": effectiveURL,
            "title": String(effectiveTitle.prefix(180)),
            "loading": view.isLoading,
            "back": view.canGoBack,
            "forward": view.canGoForward,
            "notice": notice,
            "isLocal": isLocalContent
        ]
        if !localSource.isEmpty { result["localName"] = localSource }
        if !localMime.isEmpty { result["mime"] = localMime }
        return result
    }

    private func publish(_ text: String = "") {
        notice = text
        onChange?(state)
    }

    private func resumeLoadWaiters() {
        let waiters = loadWaiters
        loadWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForLoadToSettle(timeoutSeconds: Double = 4.5) async {
        guard view.isLoading || expectingLocalLoad else { return }
        let limit = Date().addingTimeInterval(timeoutSeconds)
        while (view.isLoading || expectingLocalLoad) && Date() < limit {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        if !self.view.isLoading && !self.expectingLocalLoad {
                            cont.resume()
                        } else {
                            self.loadWaiters.append(cont)
                        }
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(350))
                }
                _ = await group.next()
                group.cancelAll()
                self.resumeLoadWaiters()
            }
        }
    }

    func end() {
        generation += 1
        expectingLocalLoad = false
        resumeLoadWaiters()
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.removeFromSuperview()
        onChange = nil
    }

    func act(_ action: String, value: String) async throws -> [String: Any] {
        try await act(action, args: ["value": value])
    }

    func act(_ action: String, args: [String: Any]) async throws -> [String: Any] {
        let value = (args["value"] as? String) ?? (args["url"] as? String) ?? ""
        switch action {
        case "open":
            let url = try ResearchLocation.destination(value)
            isLocalContent = false
            expectingLocalLoad = false
            localTitle = ""
            localSource = ""
            localMime = ""
            localPDFExcerpt = ""
            view.load(URLRequest(url: url, timeoutInterval: 20))
            if args["wait"] as? Bool == true {
                await waitForLoadToSettle(timeoutSeconds: 6.0)
            }
            publish()
            return state
        case "openContent":
            let html = (args["html"] as? String) ?? (args["content"] as? String) ?? value
            let title = (args["title"] as? String) ?? ""
            let mime = (args["mime"] as? String) ?? "text/html"
            let sourceName = (args["sourceName"] as? String) ?? (args["name"] as? String) ?? title
            return try await openContent(html: html, title: title, mime: mime, sourceName: sourceName)
        case "back":
            if view.canGoBack { _ = view.goBack() }
            publish()
            return state
        case "forward":
            if view.canGoForward { _ = view.goForward() }
            publish()
            return state
        case "reload":
            if view.isLoading { view.stopLoading() }
            else if view.url != nil { _ = view.reload() }
            publish()
            return state
        case "status":
            return state
        case "quote":
            return try await quoteCurrentPage()
        case "snapshot":
            let includeScreenshot = args["includeScreenshot"] as? Bool == true
            let maxElements = min(200, max(20, (args["maxElements"] as? Int) ?? 120))
            return try await captureSnapshot(includeScreenshot: includeScreenshot, maxElements: maxElements)
        case "interact":
            let steps = args["steps"] as? [[String: Any]] ?? []
            let includeScreenshot = args["includeScreenshot"] as? Bool == true
            return try await executeInteractions(steps: steps, includeScreenshot: includeScreenshot)
        default:
            throw LabError("未知的浏览器操作。")
        }
    }

    func openContent(html: String, title: String, mime: String, sourceName: String) async throws -> [String: Any] {
        guard html.utf8.count <= 20 * 1024 * 1024 else {
            throw LabError("文件内容超过 20 MB，无法在浏览器中打开。")
        }
        let normalizedMime = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanSource = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = cleanTitle.isEmpty ? (cleanSource.isEmpty ? "本地文档" : cleanSource) : cleanTitle
        let renderedHTML = Self.wrapLocalContent(html, title: displayTitle, mime: normalizedMime)

        generation += 1
        isLocalContent = true
        expectingLocalLoad = true
        localTitle = displayTitle
        localSource = cleanSource.isEmpty ? displayTitle : cleanSource
        localMime = normalizedMime.isEmpty ? "text/html" : normalizedMime
        localPDFExcerpt = ""
        notice = ""

        view.loadHTMLString(renderedHTML, baseURL: nil)
        await waitForLoadToSettle(timeoutSeconds: 4.0)
        expectingLocalLoad = false
        publish()

        var response = state
        response["loading"] = false
        response["excerpt"] = await extractReadableExcerpt(maxChars: 4000)
        return response
    }

    func openLocalPDF(data: Data, title: String, sourceName: String, excerpt: String) async throws -> [String: Any] {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024 else {
            throw LabError("PDF 文件为空或超过 32 MB，无法在浏览器中打开。")
        }
        let cleanSource = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = cleanTitle.isEmpty ? (cleanSource.isEmpty ? "本地 PDF" : cleanSource) : cleanTitle

        generation += 1
        isLocalContent = true
        expectingLocalLoad = true
        localTitle = displayTitle
        localSource = cleanSource.isEmpty ? displayTitle : cleanSource
        localMime = "application/pdf"
        localPDFExcerpt = String(excerpt.prefix(5000))
        notice = ""

        view.load(data, mimeType: "application/pdf", characterEncodingName: "utf-8", baseURL: URL(string: "about:blank")!)
        await waitForLoadToSettle(timeoutSeconds: 4.5)
        expectingLocalLoad = false
        publish()

        var response = state
        response["loading"] = false
        response["excerpt"] = localPDFExcerpt
        return response
    }

    private func ensureInteractivePageReady() throws {
        if isLocalContent { return }
        guard let location = view.url, ResearchLocation.publicURL(location.absoluteString) != nil else {
            throw LabError("请先在浏览器中打开公开网页或本地文件。")
        }
    }

    private func quoteCurrentPage() async throws -> [String: Any] {
        guard !view.isLoading, notice.isEmpty else {
            throw LabError("请先打开网页，等它载入完成。")
        }
        try ensureInteractivePageReady()
        if isLocalContent && localMime == "application/pdf" {
            return [
                "url": state["url"] as? String ?? "local://document.pdf",
                "title": state["title"] as? String ?? localTitle,
                "selected": false,
                "excerpt": localPDFExcerpt
            ]
        }
        let location = view.url
        let token = generation
        let script = """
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
        guard let data = try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient) as? [String: Any],
              !view.isLoading, location == view.url, token == generation else {
            throw LabError("网页已变化，请重新选取。")
        }
        if data["restricted"] as? Bool == true {
            throw LabError("选区包含表单内容，请改选页面正文。")
        }
        var result = data
        result["url"] = state["url"] as? String ?? (location?.absoluteString ?? "")
        if let title = result["title"] as? String, title.isEmpty, let fallbackTitle = state["title"] as? String {
            result["title"] = fallbackTitle
        }
        return result
    }

    private func extractReadableExcerpt(maxChars: Int = 4000) async -> String {
        if isLocalContent && localMime == "application/pdf" {
            return String(localPDFExcerpt.prefix(maxChars))
        }
        let script = """
        const root = document.querySelector('article,main,[role=main]') || document.body;
        if (!root) return '';
        const skip = 'script,noscript,style,template,[hidden],[aria-hidden="true"],input[type="password"]';
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        let text = '';
        for (let i = 0; i < 6000 && text.length < limit * 2; i++) {
          const n = walker.nextNode();
          if (!n) break;
          const p = n.parentElement;
          if (!p || p.closest(skip)) continue;
          const st = getComputedStyle(p);
          if (st.display === 'none' || st.visibility === 'hidden') continue;
          const s = n.data.trim();
          if (s) text += (text ? ' ' : '') + s;
        }
        return text.replace(/\\s+/g, ' ').trim().slice(0, limit);
        """
        let raw = try? await view.callAsyncJavaScript(script, arguments: ["limit": maxChars], in: nil, contentWorld: .defaultClient)
        return (raw as? String) ?? ""
    }

    private func captureSnapshot(includeScreenshot: Bool, maxElements: Int) async throws -> [String: Any] {
        if view.isLoading {
            await waitForLoadToSettle(timeoutSeconds: 3.0)
        }
        try ensureInteractivePageReady()

        if isLocalContent && localMime == "application/pdf" {
            var out: [String: Any] = [
                "ok": true,
                "url": state["url"] as? String ?? "local://document.pdf",
                "title": state["title"] as? String ?? localTitle,
                "isLocal": true,
                "localName": localSource,
                "mime": localMime,
                "viewport": [
                    "width": Int(view.bounds.width.rounded()),
                    "height": Int(view.bounds.height.rounded()),
                    "scrollX": 0, "scrollY": 0,
                    "scrollWidth": Int(view.bounds.width.rounded()),
                    "scrollHeight": Int(view.bounds.height.rounded())
                ],
                "elements": [] as [[String: Any]],
                "excerpt": localPDFExcerpt
            ]
            if includeScreenshot, let shot = await captureScreenshotDataURL(maxSide: 800) {
                out["screenshot"] = shot
            }
            return out
        }

        let distillJS = """
        const oldTagged = document.querySelectorAll('[data-ink-bidx]');
        for (const el of oldTagged) el.removeAttribute('data-ink-bidx');

        const vw = Math.max(window.innerWidth || document.documentElement.clientWidth || 1, 1);
        const vh = Math.max(window.innerHeight || document.documentElement.clientHeight || 1, 1);
        const selector = [
          'a[href]', 'button', 'input:not([type="hidden"])', 'textarea', 'select', 'summary',
          '[role="button"]', '[role="link"]', '[role="tab"]', '[role="menuitem"]',
          '[role="checkbox"]', '[role="radio"]', '[role="switch"]', '[role="combobox"]',
          '[role="textbox"]', '[onclick]', '[contenteditable]:not([contenteditable="false"])',
          '[tabindex]:not([tabindex="-1"])'
        ].join(',');

        const candidates = [];
        const seen = new Set();
        const nodes = document.querySelectorAll(selector);
        for (let i = 0; i < nodes.length && candidates.length < maxElements * 3; i++) {
          const el = nodes[i];
          if (seen.has(el)) continue;
          seen.add(el);
          if (el.closest('[hidden],[aria-hidden="true"],template,noscript')) continue;
          const st = getComputedStyle(el);
          if (st.display === 'none' || st.visibility === 'hidden' || Number(st.opacity) === 0) continue;
          const r = el.getBoundingClientRect();
          if (r.width < 4 || r.height < 4) continue;
          const inViewport = r.bottom >= -40 && r.top <= vh + 40 && r.right >= -40 && r.left <= vw + 40;
          candidates.push({ el, r, inViewport });
        }

        candidates.sort((a, b) => {
          if (a.inViewport !== b.inViewport) return a.inViewport ? -1 : 1;
          if (Math.abs(a.r.top - b.r.top) > 12) return a.r.top - b.r.top;
          return a.r.left - b.r.left;
        });

        const elements = [];
        for (let i = 0; i < Math.min(candidates.length, maxElements); i++) {
          const { el, r, inViewport } = candidates[i];
          const idx = i + 1;
          el.setAttribute('data-ink-bidx', String(idx));
          const tag = (el.tagName || '').toLowerCase();
          const typeAttr = (el.getAttribute('type') || '').toLowerCase();
          const role = (el.getAttribute('role') || (tag === 'input' ? (typeAttr || 'textbox') : tag)).slice(0, 32);
          const ariaLabel = (el.getAttribute('aria-label') || el.getAttribute('title') || '').trim();
          const rawText = (el.innerText || el.textContent || el.getAttribute('alt') || '').replace(/\\s+/g, ' ').trim();
          const label = (ariaLabel && rawText && !rawText.includes(ariaLabel)) ? (ariaLabel + ' ' + rawText) : (ariaLabel || rawText);
          const isPassword = tag === 'input' && typeAttr === 'password';
          let valueStr = '';
          if (!isPassword) {
            if (tag === 'select') {
              valueStr = String(el.options?.[el.selectedIndex]?.text || el.value || '');
            } else if ('value' in el && typeof el.value === 'string') {
              valueStr = el.value;
            } else if (el.isContentEditable) {
              valueStr = (el.innerText || '').trim();
            }
          }
          const item = {
            index: idx,
            tag,
            role,
            text: label.slice(0, 120),
            placeholder: String(el.getAttribute('placeholder') || '').slice(0, 80),
            href: tag === 'a' ? String(el.getAttribute('href') || '').slice(0, 240) : '',
            value: valueStr.replace(/\\s+/g, ' ').trim().slice(0, 120),
            disabled: Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true'),
            inViewport,
            rect: {
              x: Math.round(r.left),
              y: Math.round(r.top),
              width: Math.round(r.width),
              height: Math.round(r.height)
            }
          };
          if (tag === 'input' && (typeAttr === 'checkbox' || typeAttr === 'radio')) {
            item.checked = Boolean(el.checked);
          }
          elements.push(item);
        }

        const root = document.querySelector('article,main,[role="main"]') || document.body;
        let excerpt = '';
        if (root) {
          const skip = 'script,noscript,style,template,[hidden],[aria-hidden="true"],input[type="password"]';
          const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          for (let i = 0; i < 6000 && excerpt.length < 7000; i++) {
            const n = walker.nextNode();
            if (!n) break;
            const p = n.parentElement;
            if (!p || p.closest(skip)) continue;
            const st = getComputedStyle(p);
            if (st.display === 'none' || st.visibility === 'hidden') continue;
            const s = n.data.trim();
            if (s) excerpt += (excerpt ? ' ' : '') + s;
          }
        }

        return {
          title: String(document.title || '').trim().slice(0, 180),
          viewport: {
            width: Math.round(vw),
            height: Math.round(vh),
            scrollX: Math.round(window.scrollX || 0),
            scrollY: Math.round(window.scrollY || 0),
            scrollWidth: Math.round(document.documentElement.scrollWidth || vw),
            scrollHeight: Math.round(document.documentElement.scrollHeight || vh)
          },
          elements,
          excerpt: excerpt.replace(/\\s+/g, ' ').trim().slice(0, 4000)
        };
        """

        guard let data = try await view.callAsyncJavaScript(
            distillJS,
            arguments: ["maxElements": maxElements],
            in: nil,
            contentWorld: .defaultClient
        ) as? [String: Any] else {
            throw LabError("无法提取当前页面结构。")
        }

        var result = data
        result["ok"] = true
        result["url"] = state["url"] as? String ?? (view.url?.absoluteString ?? "")
        result["isLocal"] = isLocalContent
        if !localSource.isEmpty { result["localName"] = localSource }
        if !localMime.isEmpty { result["mime"] = localMime }
        if (result["title"] as? String)?.isEmpty == true, let fallbackTitle = state["title"] as? String {
            result["title"] = fallbackTitle
        }
        if includeScreenshot, let shot = await captureScreenshotDataURL(maxSide: 800) {
            result["screenshot"] = shot
        }
        return result
    }

    private func executeInteractions(steps: [[String: Any]], includeScreenshot: Bool) async throws -> [String: Any] {
        try ensureInteractivePageReady()
        guard !steps.isEmpty, steps.count <= 20 else {
            throw LabError("交互步骤数量必须在 1 到 20 之间。")
        }

        var results: [[String: Any]] = []
        results.reserveCapacity(steps.count)

        for step in steps {
            let op = ((step["op"] as? String) ?? (step["action"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if op == "wait" {
                let rawMS = (step["ms"] as? Int) ?? (step["durationMs"] as? Int) ?? 300
                let clampedMS = min(5_000, max(0, rawMS))
                try await Task.sleep(for: .milliseconds(clampedMS))
                results.append(["op": "wait", "ok": true, "detail": "已等待 \(clampedMS)ms"])
                continue
            }

            let stepResult = try await executeSingleInteractionStep(op: op, step: step)
            results.append(stepResult)

            if op == "click" || op == "press" || op == "select" {
                try? await Task.sleep(for: .milliseconds(160))
                if view.isLoading {
                    await waitForLoadToSettle(timeoutSeconds: 4.5)
                }
            }
        }

        publish()
        let freshSnapshot = try await captureSnapshot(includeScreenshot: includeScreenshot, maxElements: 120)
        var out: [String: Any] = [
            "ok": results.allSatisfy { ($0["ok"] as? Bool) == true },
            "url": freshSnapshot["url"] as? String ?? (state["url"] as? String ?? ""),
            "title": freshSnapshot["title"] as? String ?? (state["title"] as? String ?? ""),
            "results": results,
            "snapshot": freshSnapshot
        ]
        if let shot = freshSnapshot["screenshot"] as? String {
            out["screenshot"] = shot
        }
        return out
    }

    private func executeSingleInteractionStep(op: String, step: [String: Any]) async throws -> [String: Any] {
        guard ["click", "fill", "select", "press", "scroll", "hover", "extract"].contains(op) else {
            return ["op": op, "ok": false, "detail": "不支持的交互操作：\(op)"]
        }
        let stepJS = """
        const findTarget = () => {
          if (idx > 0) {
            const byIdx = document.querySelector(`[data-ink-bidx="${idx}"]`);
            if (byIdx) return byIdx;
          }
          if (sel) {
            try {
              const bySel = document.querySelector(sel);
              if (bySel) return bySel;
            } catch {}
          }
          if (needle) {
            const lower = needle.toLowerCase();
            const pool = document.querySelectorAll('a,button,input,textarea,select,summary,[role="button"],[role="link"],[role="tab"],[onclick]');
            for (const el of pool) {
              const r = el.getBoundingClientRect();
              if (r.width < 4 || r.height < 4) continue;
              const label = ((el.getAttribute('aria-label') || '') + ' ' + (el.innerText || el.textContent || '') + ' ' + (el.getAttribute('placeholder') || '')).replace(/\\s+/g, ' ').trim().toLowerCase();
              if (label && (label === lower || label.includes(lower))) return el;
            }
          }
          if (hasXY) {
            const vw = Math.max(window.innerWidth || 1, 1);
            const vh = Math.max(window.innerHeight || 1, 1);
            const px = xVal <= 1 && yVal <= 1 && xVal >= 0 && yVal >= 0 ? xVal * vw : xVal;
            const py = xVal <= 1 && yVal <= 1 && xVal >= 0 && yVal >= 0 ? yVal * vh : yVal;
            return document.elementFromPoint(Math.max(1, Math.min(vw - 2, px)), Math.max(1, Math.min(vh - 2, py)));
          }
          return null;
        };

        if (op === 'click') {
          const el = findTarget();
          if (!el) return { op, ok: false, detail: '未找到待点击元素' };
          el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
          const r = el.getBoundingClientRect();
          const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
          const opts = { bubbles: true, cancelable: true, view: window, clientX: cx, clientY: cy };
          el.dispatchEvent(new PointerEvent('pointerdown', opts));
          el.dispatchEvent(new MouseEvent('mousedown', opts));
          if (typeof el.focus === 'function') el.focus();
          el.dispatchEvent(new PointerEvent('pointerup', opts));
          el.dispatchEvent(new MouseEvent('mouseup', opts));
          el.click();
          return { op, ok: true, detail: '已点击 ' + (el.tagName || '').toLowerCase() };
        }

        if (op === 'hover') {
          const el = findTarget();
          if (!el) return { op, ok: false, detail: '未找到待悬停元素' };
          el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
          const r = el.getBoundingClientRect();
          const opts = { bubbles: true, cancelable: true, view: window, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
          el.dispatchEvent(new PointerEvent('pointerover', opts));
          el.dispatchEvent(new MouseEvent('mouseover', opts));
          el.dispatchEvent(new MouseEvent('mouseenter', opts));
          el.dispatchEvent(new PointerEvent('pointermove', opts));
          return { op, ok: true, detail: '已悬停 ' + (el.tagName || '').toLowerCase() };
        }

        if (op === 'fill') {
          const el = findTarget();
          if (!el) return { op, ok: false, detail: '未找到输入控件' };
          const tag = (el.tagName || '').toLowerCase();
          if (tag === 'input' && (el.type || '').toLowerCase() === 'file') {
            return { op, ok: false, detail: '不支持自动填写文件上传框' };
          }
          if (el.disabled || el.readOnly) {
            return { op, ok: false, detail: '目标输入框不可编辑' };
          }
          el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
          if (typeof el.focus === 'function') el.focus();
          if (el.isContentEditable) {
            el.textContent = val;
          } else {
            const proto = tag === 'textarea' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
            const desc = Object.getOwnPropertyDescriptor(proto, 'value');
            if (desc && typeof desc.set === 'function') desc.set.call(el, val);
            else el.value = val;
          }
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return { op, ok: true, detail: '已填写内容' };
        }

        if (op === 'select') {
          const el = findTarget();
          if (!el || (el.tagName || '').toLowerCase() !== 'select') {
            return { op, ok: false, detail: '未找到下拉选择框' };
          }
          const options = Array.from(el.options || []);
          const targetOpt = options.find(o => !o.disabled && (o.value === val || o.text.trim() === val || o.text.trim().includes(val)));
          if (!targetOpt) return { op, ok: false, detail: '未找到匹配选项：' + val };
          el.value = targetOpt.value;
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return { op, ok: true, detail: '已选择 ' + targetOpt.text.trim() };
        }

        if (op === 'press') {
          const el = findTarget() || document.activeElement || document.body;
          if (!el) return { op, ok: false, detail: '无可用按键目标' };
          const k = keyStr || 'Enter';
          const codeMap = { Enter: 'Enter', Escape: 'Escape', Tab: 'Tab', ArrowDown: 'ArrowDown', ArrowUp: 'ArrowUp', ArrowLeft: 'ArrowLeft', ArrowRight: 'ArrowRight', ' ': 'Space', Space: 'Space' };
          const keyCodeMap = { Enter: 13, Escape: 27, Tab: 9, ArrowDown: 40, ArrowUp: 38, ArrowLeft: 37, ArrowRight: 39, ' ': 32, Space: 32 };
          const evInit = { key: k === 'Space' ? ' ' : k, code: codeMap[k] || k, keyCode: keyCodeMap[k] || 0, which: keyCodeMap[k] || 0, bubbles: true, cancelable: true };
          const notCancelled = el.dispatchEvent(new KeyboardEvent('keydown', evInit));
          el.dispatchEvent(new KeyboardEvent('keypress', evInit));
          el.dispatchEvent(new KeyboardEvent('keyup', evInit));
          if (k === 'Enter' && notCancelled && el.form) {
            if (typeof el.form.requestSubmit === 'function') el.form.requestSubmit();
            else el.form.submit();
          }
          return { op, ok: true, detail: '已按下 ' + k };
        }

        if (op === 'scroll') {
          const target = findTarget();
          const vh = Math.max(window.innerHeight || 600, 1);
          const vw = Math.max(window.innerWidth || 800, 1);
          const dist = amt > 10 ? amt : Math.round((dir === 'left' || dir === 'right' ? vw : vh) * (amt > 0 ? Math.min(2.5, amt) : 0.75));
          const scroller = target && target !== document.body ? target : window;
          if (dir === 'top') {
            scroller === window ? window.scrollTo(0, 0) : (target.scrollTop = 0);
          } else if (dir === 'bottom') {
            scroller === window ? window.scrollTo(0, document.documentElement.scrollHeight) : (target.scrollTop = target.scrollHeight);
          } else {
            const dx = dir === 'right' ? dist : (dir === 'left' ? -dist : 0);
            const dy = dir === 'down' ? dist : (dir === 'up' ? -dist : 0);
            scroller.scrollBy({ left: dx, top: dy, behavior: 'instant' });
          }
          return { op, ok: true, detail: '已滚动 ' + dir, scrollY: Math.round(window.scrollY || 0) };
        }

        if (op === 'extract') {
          const kind = (extractKind || '').toLowerCase();
          if (kind === 'links') {
            const links = Array.from(document.querySelectorAll('a[href]')).slice(0, 60).map(a => ({
              text: (a.innerText || a.textContent || '').replace(/\\s+/g, ' ').trim().slice(0, 120),
              href: String(a.href || a.getAttribute('href') || '').slice(0, 240)
            })).filter(l => l.text || l.href);
            return { op, ok: true, kind: 'links', data: links };
          }
          if (kind === 'tables') {
            const tables = Array.from(document.querySelectorAll('table')).slice(0, 6).map(t =>
              Array.from(t.querySelectorAll('tr')).slice(0, 40).map(tr =>
                Array.from(tr.querySelectorAll('th,td')).slice(0, 16).map(c => (c.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 120))
              )
            );
            return { op, ok: true, kind: 'tables', data: tables };
          }
          if (sel) {
            try {
              const items = Array.from(document.querySelectorAll(sel)).slice(0, 40).map(el =>
                (el.innerText || el.textContent || '').replace(/\\s+/g, ' ').trim().slice(0, 400)
              ).filter(Boolean);
              return { op, ok: true, selector: sel, data: items };
            } catch {
              return { op, ok: false, detail: '选择器格式无效：' + sel };
            }
          }
          const root = document.querySelector('article,main,[role="main"]') || document.body;
          const text = (root?.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 6000);
          return { op, ok: true, kind: 'text', data: text };
        }
        return { op, ok: false, detail: '未处理操作' };
        """

        let xVal = (step["x"] as? Double) ?? (step["x"] as? Int).map(Double.init)
        let yVal = (step["y"] as? Double) ?? (step["y"] as? Int).map(Double.init)
        let amt = (step["amount"] as? Double) ?? (step["amount"] as? Int).map(Double.init) ?? 0.75
        let args: [String: Any] = [
            "op": op,
            "idx": (step["index"] as? Int) ?? 0,
            "sel": (step["selector"] as? String) ?? "",
            "needle": (step["text"] as? String) ?? (step["label"] as? String) ?? "",
            "hasXY": xVal != nil && yVal != nil,
            "xVal": xVal ?? 0.0,
            "yVal": yVal ?? 0.0,
            "val": (step["value"] as? String) ?? "",
            "keyStr": (step["key"] as? String) ?? "Enter",
            "dir": ((step["direction"] as? String) ?? "down").lowercased(),
            "amt": amt,
            "extractKind": (step["kind"] as? String) ?? ""
        ]
        let raw = try await view.callAsyncJavaScript(stepJS, arguments: args, in: nil, contentWorld: .defaultClient)
        return (raw as? [String: Any]) ?? ["op": op, "ok": false, "detail": "交互返回结果无效"]
    }

    private func captureScreenshotDataURL(maxSide: Int = 800) async -> String? {
        guard view.bounds.width >= 20, view.bounds.height >= 20 else { return nil }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        config.snapshotWidth = NSNumber(value: min(Double(maxSide), max(320.0, Double(view.bounds.width))))
        guard let image = try? await view.takeSnapshot(configuration: config) else { return nil }
        #if os(macOS)
        guard let tiff = image.tiffRepresentation,
              let jpeg = try? WorkshopImage.jpeg(tiff, maxSide: maxSide, maxBytes: 180 * 1024) else { return nil }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
        #else
        guard let png = image.pngData(),
              let jpeg = try? WorkshopImage.jpeg(png, maxSide: maxSide, maxBytes: 180 * 1024) else { return nil }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
        #endif
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func wrapLocalContent(_ content: String, title: String, mime: String) -> String {
        let escapedTitle = escapeHTML(title)
        if mime == "text/html" || mime == "application/xhtml+xml" || mime.isEmpty {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.localizedCaseInsensitiveContains("<html") || trimmed.localizedCaseInsensitiveContains("<!doctype") {
                return content
            }
            return """
            <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <title>\(escapedTitle)</title></head><body>\(content)</body></html>
            """
        }
        if mime == "image/svg+xml" {
            return """
            <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <title>\(escapedTitle)</title>
            <style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#faf8f4;padding:24px;box-sizing:border-box}svg{max-width:100%;height:auto}</style>
            </head><body>\(content)</body></html>
            """
        }
        if mime == "text/markdown" {
            let body = renderLightweightMarkdown(content)
            return """
            <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <title>\(escapedTitle)</title>
            <style>
            body{margin:0;padding:28px 32px;background:#fbfaf7;color:#1d2128;font:15px/1.75 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;max-width:860px;margin-inline:auto}
            h1,h2,h3{margin:1.2em 0 0.5em;line-height:1.35;color:#11161f}
            pre{background:#f2efe8;padding:14px 16px;border-radius:10px;overflow-x:auto;font:13px/1.55 ui-monospace,SFMono-Regular,Menlo,monospace}
            code{background:#f0ece3;padding:2px 5px;border-radius:4px;font:0.9em ui-monospace,SFMono-Regular,Menlo,monospace}
            pre code{background:none;padding:0}
            blockquote{margin:12px 0;padding:8px 14px;border-left:3px solid #2b6cb0;background:#f3f5f8;border-radius:0 8px 8px 0}
            ul{padding-left:22px}
            </style></head><body><article>\(body)</article></body></html>
            """
        }
        let escapedBody = escapeHTML(content)
        return """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(escapedTitle)</title>
        <style>body{margin:0;padding:20px 24px;background:#fbfaf7;color:#1f2329;font:13.5px/1.6 ui-monospace,SFMono-Regular,Menlo,monospace}pre{margin:0;white-space:pre-wrap;word-break:break-word}</style>
        </head><body><pre>\(escapedBody)</pre></body></html>
        """
    }

    private static func renderLightweightMarkdown(_ source: String) -> String {
        var out: [String] = []
        var inCode = false
        var codeLines: [String] = []
        var inList = false

        func closeListIfNeeded() {
            if inList {
                out.append("</ul>")
                inList = false
            }
        }

        for rawLine in source.components(separatedBy: .newlines) {
            if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                closeListIfNeeded()
                if inCode {
                    out.append("<pre><code>\(escapeHTML(codeLines.joined(separator: "\n")))</code></pre>")
                    codeLines.removeAll()
                    inCode = false
                } else {
                    inCode = true
                }
                continue
            }
            if inCode {
                codeLines.append(rawLine)
                continue
            }
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                closeListIfNeeded()
                continue
            }
            if trimmed.hasPrefix("### ") {
                closeListIfNeeded()
                out.append("<h3>\(escapeHTML(String(trimmed.dropFirst(4))))</h3>")
            } else if trimmed.hasPrefix("## ") {
                closeListIfNeeded()
                out.append("<h2>\(escapeHTML(String(trimmed.dropFirst(3))))</h2>")
            } else if trimmed.hasPrefix("# ") {
                closeListIfNeeded()
                out.append("<h1>\(escapeHTML(String(trimmed.dropFirst(2))))</h1>")
            } else if trimmed.hasPrefix("> ") {
                closeListIfNeeded()
                out.append("<blockquote>\(escapeHTML(String(trimmed.dropFirst(2))))</blockquote>")
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if !inList { out.append("<ul>"); inList = true }
                out.append("<li>\(escapeHTML(String(trimmed.dropFirst(2))))</li>")
            } else {
                closeListIfNeeded()
                out.append("<p>\(escapeHTML(trimmed))</p>")
            }
        }
        if inCode {
            out.append("<pre><code>\(escapeHTML(codeLines.joined(separator: "\n")))</code></pre>")
        }
        closeListIfNeeded()
        return out.joined(separator: "\n")
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let action = navigationAction
        guard let url = action.request.url, !action.shouldPerformDownload else {
            if action.targetFrame?.isMainFrame == true { publish("已拦截文件下载。") }
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if action.targetFrame?.isMainFrame == true && expectingLocalLoad && (scheme == "about" || scheme == "data") {
            decisionHandler(.allow)
            return
        }
        if action.targetFrame?.isMainFrame == false && (scheme == "about" || scheme == "blob") {
            decisionHandler(.allow)
            return
        }
        if isLocalContent && action.targetFrame?.isMainFrame == true && scheme == "about" && url.fragment != nil {
            decisionHandler(.allow)
            return
        }
        guard ResearchLocation.publicURL(url.absoluteString) != nil else {
            if action.targetFrame?.isMainFrame == true { publish("已拦截非公开网址或文件下载。") }
            decisionHandler(.cancel)
            return
        }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated {
                isLocalContent = false
                expectingLocalLoad = false
                localTitle = ""
                localSource = ""
                localMime = ""
                localPDFExcerpt = ""
                view.load(URLRequest(url: url))
            }
            return
        }
        if action.targetFrame?.isMainFrame == true {
            isLocalContent = false
            expectingLocalLoad = false
            localTitle = ""
            localSource = ""
            localMime = ""
            localPDFExcerpt = ""
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !response.canShowMIMEType || response.response.expectedContentLength > 32 * 1024 * 1024 {
            if response.isForMainFrame { publish("该文件过大或无法显示。") }
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        generation += 1
        publish()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        publish()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        expectingLocalLoad = false
        resumeLoadWaiters()
        publish()
    }

    private func failed(_ error: Error) {
        expectingLocalLoad = false
        resumeLoadWaiters()
        if (error as? URLError)?.code != .cancelled {
            publish("页面未能载入。请检查网络或重新搜索。")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        generation += 1
        expectingLocalLoad = false
        resumeLoadWaiters()
        publish("网页进程已退出，请刷新。")
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    #if os(macOS)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) { completionHandler(nil) }
    #else
    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) { completionHandler(nil) }
    #endif
}
