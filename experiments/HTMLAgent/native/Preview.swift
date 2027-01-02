import Foundation
import WebKit
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 同一份课件的主预览保留交互状态。每次自动测试获得全新的临时网站数据和页面环境。
@MainActor
final class PreviewEngine: NSObject {
    var resources: PreviewResources?
    private var preview = PreviewPane()
    private var testing: PreviewPane?
    private final class TestRun {
        let resources: PreviewResources?
        var panes: [ObjectIdentifier: PreviewPane] = [:]
        init(resources: PreviewResources?) { self.resources = resources }
        @MainActor func closeAll() {
            let active = Array(panes.values)
            panes.removeAll()
            for pane in active { pane.close() }
        }
    }
    private var runs = [String: TestRun]()
    var view: WKWebView { preview.view }
    var onReplaced: (() -> Void)?
    var onTerminated: (() -> Void)? {
        didSet { preview.onTerminated = onTerminated }
    }

    /// 切换课件只替换前台主预览和手工检查，后台任务继续使用其注册时捕获的资源。
    func reset() {
        testing?.close()
        testing = nil
        resetMain()
    }

    func resetMain() {
        cancelPick()
        let frame = view.frame
        preview.close()
        view.removeFromSuperview()
        preview = PreviewPane(size: frame.size)
        view.frame = frame
        view.isHidden = true
        preview.onTerminated = onTerminated
        onReplaced?()
    }

    func display(html: String, startPage: Int? = nil) async throws -> [String: Any] {
        let plan = try PreviewPlan(html: html, options: startPage.map { ["page":$0] } ?? [:])
        cancelPick()
        let target = preview
        do { return try await target.run(plan, resources:resources) }
        catch {
            if error is PreviewTimeout, preview === target { resetMain() }
            throw error
        }
    }

    /// 只由可信外壳启动。等待用户操作期间不占用网页消息接口，也不向课件插入节点。
    private weak var picker: PreviewPicker?

    func cancelPick() { picker?.cancel() }

    func pick(mode: String) async throws -> [String: Any] {
        if mode == "cancel" { cancelPick(); return ["cancelled": true] }
        guard mode == "point" || mode == "lasso" else { throw PreviewFailure("请选择点选或圈选。") }
        cancelPick()
        guard !view.isHidden, view.window != nil, !view.bounds.isEmpty, preview.ready else {
            throw PreviewFailure("请等当前预览载入完成后再选择。")
        }
        let overlay = PreviewPicker(frame: view.bounds, lasso: mode == "lasso")
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { result in
                picker = overlay
                overlay.attach(to: view, result: result)
            }
        } onCancel: {
            Task { @MainActor [weak overlay] in overlay?.cancel() }
        }
    }

    @MainActor
    private final class PendingReference {
        private var continuation: CheckedContinuation<Any?, Error>?
        private var timer: Task<Void, Never>?
        private var cancelled = false

        func attach(_ continuation: CheckedContinuation<Any?, Error>, timeoutMS: Int, start: () -> Void) {
            if cancelled {
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            self.timer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(max(100, timeoutMS)) * 1_000_000) }
                catch { return }
                self?.finish(.failure(PreviewFailure("当前预览没有响应，请刷新后再引用。")))
            }
            start()
        }

        func cancel() {
            cancelled = true
            finish(.failure(CancellationError()))
        }

        func finish(_ result: Result<Any?, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            timer?.cancel()
            timer = nil
            continuation.resume(with: result)
        }
    }

    func reference(timeoutMS: Int = 3_500) async throws -> [String: Any] {
        let target = view
        let pending = PendingReference()
        let value: Any? = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending.attach(continuation, timeoutMS: timeoutMS) {
                    target.callAsyncJavaScript(PreviewScripts.reference, arguments: [:], in: nil, in: .defaultClient) { result in
                        switch result {
                        case .success(let val): pending.finish(.success(val))
                        case .failure(let err): pending.finish(.failure(err))
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak pending] in
                pending?.cancel()
            }
        }
        guard view === target, let result = value as? [String:Any], JSONSerialization.isValidJSONObject(result) else {
            throw PreviewFailure("当前页面已变更，请重新引用。")
        }
        return result
    }

    func register(runID: String) {
        if !runID.isEmpty && runs[runID] == nil { runs[runID] = TestRun(resources: resources) }
    }

    func unregister(runID: String) {
        runs.removeValue(forKey: runID)?.closeAll()
    }

    func stop(runID: String) {
        guard runID.isEmpty else { unregister(runID: runID); return }
        testing?.cancel()
        testing = nil
    }

    func test(html: String, options: [String: Any], runID: String? = nil) async throws -> [String: Any] {
        let run: TestRun?
        if let runID {
            guard let registered = runs[runID] else { throw CancellationError() }
            run = registered
        } else { run = nil }
        let plan = try PreviewPlan(html: html, options: options)
        try Task.checkCancellation()
        let pane = PreviewPane(size: plan.size, testing: true)
        let paneKey = ObjectIdentifier(pane)
        let assets: PreviewResources?
        if let run {
            // 同 runID 允许并行验收官同时持有独立离屏 PreviewPane，互不取消。
            run.panes[paneKey] = pane
            // 注册时没有素材的课件也不能回落到当前打开的笔记。
            assets = run.resources
        } else {
            testing?.cancel()
            testing = pane
            assets = resources
        }
        defer {
            pane.close()
            if let run { run.panes.removeValue(forKey: paneKey) }
            if testing === pane { testing = nil }
        }
        let result = try await pane.run(plan, resources: assets)
        if let runID, let run {
            guard runs[runID] === run, run.panes[paneKey] === pane else { throw CancellationError() }
        }
        return result
    }

    func stop() {
        cancelPick()
        for run in runs.values { run.closeAll() }
        runs.removeAll()
        stop(runID: "")
        preview.cancel()
    }
}

private struct PreviewTimeout: LocalizedError {
    let errorDescription: String? = "预览超时，请检查页面脚本或缩小文件。"
}

private struct PreviewFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct PreviewPlan {
    static let scriptActions: Set<String> = ["evaluate", "script", "assert", "waitFor"]
    private static let supportedActions = Set([
        "click", "exists", "visible", "text", "wait", "fill", "select", "check", "press", "scroll", "inspect",
        "read", "drag", "screenshot"
    ]).union(scriptActions)
    private static let supportedKeys: Set<String> = [
        "Enter", "Escape", "Tab", "Backspace", "Delete", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight",
        "Home", "End", "PageUp", "PageDown", "Space"
    ]
    let document: Data
    let size: CGSize
    let page: Int
    let actions: [[String: Any]]

    init(html: String, options: [String: Any]) throws {
        guard !html.isEmpty, html.utf8.count <= 20 * 1_024 * 1_024 else {
            throw PreviewFailure("请选择非空、大小不超过 20 MiB 的单文件 HTML。")
        }
        document = Data(html.utf8)
        func number(_ value: Any?, default fallback: Int, range: ClosedRange<Int>, name: String) throws -> Int {
            guard let value else { return fallback }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue.isFinite, n.doubleValue == Double(n.intValue), range.contains(n.intValue) else {
                throw PreviewFailure("\(name)应为 \(range.lowerBound) 至 \(range.upperBound) 之间的整数。")
            }
            return n.intValue
        }
        let width = try number(options["width"], default: 1024, range: 240...4096, name: "预览宽度")
        let height = try number(options["height"], default: 768, range: 240...4096, name: "预览高度")
        page = try number(options["page"], default:0, range: 1...5000, name:"起始页码")
        size = CGSize(width: width, height: height)
        guard let steps = (options["actions"] ?? []) as? [[String: Any]] else {
            throw PreviewFailure("自动测试需要一个动作列表。")
        }
        guard steps.count <= 40 else {
            throw PreviewFailure("单次自动测试最多执行 40 个动作。")
        }
        var clean = [[String: Any]]()
        for (index, step) in steps.enumerated() {
            let label = "第 \(index + 1) 步"
            guard let op = step["op"] as? String, Self.supportedActions.contains(op) else {
                throw PreviewFailure("\(label)的动作不受支持。")
            }
            var action: [String: Any] = ["op": op]
            if Self.scriptActions.contains(op) {
                guard let code = step["code"] as? String, !code.contains("\0"), code.utf8.count <= 16_000,
                      code.utf16.count <= 8000, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PreviewFailure("\(label)需要非空的 code，最长 8000 字符、16000 字节。")
                }
                let ms = try number(step["ms"], default: 1500, range: 50...2000, name: "\(label)脚本超时时间")
                action["code"] = code
                action["ms"] = ms
            } else if op == "read" {
                // DSH DOM 快照只读取测试页，不需要外部地址、登录态或导航参数。
            } else if op == "screenshot" {
                if let tag = step["label"] as? String {
                    let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { action["label"] = String(trimmed.prefix(80)) }
                }
            } else if op == "wait" {
                action["ms"] = try number(step["ms"], default: 100, range: 0...10_000, name: "\(label)等待的毫秒数")
            } else {
                if step["role"] != nil || step["name"] != nil {
                    guard ["click", "press", "fill", "select", "scroll"].contains(op), step["selector"] == nil,
                          let role = step["role"] as? String, role.utf16.count <= 40,
                          !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          let name = step["name"] as? String, name.utf16.count <= 200 else {
                        throw PreviewFailure("\(label)需要 role 与 name，请勿同时指定 selector。")
                    }
                    action["role"] = role
                    action["name"] = name
                    if op == "scroll" {
                        guard let direction = step["direction"] as? String,
                              ["up", "down", "left", "right"].contains(direction) else {
                            throw PreviewFailure("\(label)需要滚动方向 direction。")
                        }
                        action["direction"] = direction
                    }
                } else {
                    let selector = step["selector"] ?? (["text", "inspect", "press"].contains(op) ? "body" : "")
                    guard let selector = selector as? String, selector.utf8.count <= 512,
                          !selector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw PreviewFailure("\(label)需要有效的 CSS 选择器，最长 512 字节。")
                    }
                    action["selector"] = selector
                }
                switch op {
                case "drag":
                    for key in ["x", "y", "toX", "toY"] {
                        guard let coordinate = step[key] as? NSNumber, CFGetTypeID(coordinate) != CFBooleanGetTypeID(),
                              (0.0...1.0).contains(coordinate.doubleValue) else {
                            throw PreviewFailure("\(label)拖动坐标 \(key) 应在 0 到 1 之间。")
                        }
                        action[key] = coordinate.doubleValue
                    }
                case "text":
                    guard let text = step["text"] as? String, !text.isEmpty, text.utf8.count <= 2048 else {
                        throw PreviewFailure("\(label)需要指定要查找的文字，最长 2048 字节。")
                    }
                    action["text"] = text
                case "fill", "select":
                    guard let value = step["value"] as? String, value.utf8.count <= 2048 else {
                        throw PreviewFailure("\(label)需要字符串 value，最长 2048 字节。")
                    }
                    action["value"] = value
                case "check":
                    guard let checked = step["checked"] as? NSNumber, CFGetTypeID(checked) == CFBooleanGetTypeID() else {
                        throw PreviewFailure("\(label)需要布尔值 checked。")
                    }
                    action["checked"] = checked.boolValue
                case "press":
                    guard let key = step["key"] as? String, let first = key.utf8.first,
                          Self.supportedKeys.contains(key) || (key.utf8.count == 1 && (32...126).contains(first)) else {
                        throw PreviewFailure("\(label)需要常用导航键或单个可打印 ASCII 字符。")
                    }
                    action["key"] = key
                default: break
                }
            }
            clean.append(action)
        }
        actions = clean
    }
}

/// Assets are read only from the package that supplied the currently selected
/// notebook. They never share a data store, URL or bridge with the editor.
struct PreviewResources: Sendable {
    let directory: URL
    let entryPath: String
    private static let types = [
        "png":"image/png","gif":"image/gif","jpeg":"image/jpeg","jpg":"image/jpeg",
        "svg":"image/svg+xml","webp":"image/webp","avif":"image/avif","bmp":"image/bmp","ico":"image/x-icon",
        "woff":"font/woff","woff2":"font/woff2","ttf":"font/ttf","otf":"font/otf",
        "css":"text/css","js":"text/javascript","mjs":"text/javascript"
    ]
    init(directory:URL,entry:URL) throws {
        let root=directory.standardizedFileURL.resolvingSymlinksInPath()
        let prefix=root.path.hasSuffix("/") ? root.path : root.path+"/"
        let file=entry.standardizedFileURL.resolvingSymlinksInPath()
        guard directory.isFileURL, entry.isFileURL, file.path.hasPrefix(prefix),
              ["html","htm"].contains(file.pathExtension.lowercased()) else {
            throw PreviewFailure("这份课件的资源目录已变化，请重新打开笔记。")
        }
        self.directory=root
        self.entryPath=String(file.path.dropFirst(prefix.count))
    }

    func imagePaths() async -> [String] {
        await Task.detached(priority:.userInitiated) {
            let start=directory.appendingPathComponent(entryPath).deletingLastPathComponent()
            let keys:[URLResourceKey]=[.isRegularFileKey,.isSymbolicLinkKey]
            guard let walk=FileManager.default.enumerator(at:start,includingPropertiesForKeys:keys,options:[.skipsHiddenFiles]) else {return []}
            var names=[String]()
            for case let file as URL in walk.prefix(4096) {
                guard names.count<1024 else {break}
                guard let kind=Self.types[file.pathExtension.lowercased()],kind.hasPrefix("image/"),
                      let properties=try? file.resourceValues(forKeys:Set(keys)),
                      properties.isSymbolicLink==false,properties.isRegularFile==true,
                      file.path.hasPrefix(start.path+"/") else {continue}
                names.append(String(file.path.dropFirst(start.path.count+1)))
            }
            return names
        }.value
    }

    func asset(_ requested:URL) throws -> (Data,String) {
        let path=String(requested.path(percentEncoded:false).dropFirst())
        let parts=path.split(separator:"/",omittingEmptySubsequences:false)
        guard path.utf8.count<=2048, !path.contains("\\"), !path.contains("\0"),
              !parts.isEmpty, parts.count<=64,
              parts.allSatisfy({!$0.isEmpty && !$0.hasPrefix(".")}) else {throw URLError(.badURL)}
        let file=directory.appendingPathComponent(path).standardizedFileURL
        guard let mime=Self.types[file.pathExtension.lowercased()],
              file.path.hasPrefix(directory.path+"/"),
              file.resolvingSymlinksInPath().path==file.path else {throw URLError(.noPermissionsToReadFile)}
        let detail=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard detail.isRegularFile==true,detail.isSymbolicLink==false,
              let n=detail.fileSize, n>0, n<=12*1024*1024 else {throw URLError(.dataLengthExceedsMaximum)}
        let data=try Data(contentsOf:file,options:.mappedIfSafe)
        guard data.count==n else {throw URLError(.cannotDecodeRawData)}
        return (data,mime)
    }
}

/// A single random origin for this load. External resource requests never fall back to the network.
@MainActor
private final class PreviewDocument: NSObject, WKURLSchemeHandler {
    static let scheme = "inkbridge-preview"
    private(set) var url: URL?
    private var data: Data?
    private var resources: PreviewResources?
    private var requests=[ObjectIdentifier:Task<Void,Never>]()
    private var served=0
    private var count=0
    private static let policy = [
        "default-src 'none'", "base-uri 'none'", "form-action 'none'", "object-src 'none'",
        "frame-src 'none'", "worker-src 'none'", "connect-src 'none'", "media-src 'none'",
        "script-src 'unsafe-inline'", "style-src 'unsafe-inline'", "img-src data:", "font-src data:",
        // 每次加载都有独立随机来源。保留来源使 WebKit 可报告内联脚本行号和未处理的 Promise 异常。
        "sandbox allow-scripts allow-same-origin"
    ].joined(separator: "; ")

    func prepare(_ bytes: Data, resources:PreviewResources?) throws -> URLRequest {
        clear()
        guard let origin = URL(string: "\(Self.scheme)://\(UUID().uuidString.lowercased())/") else {
            throw PreviewFailure("无法创建独立预览地址。")
        }
        self.resources=resources
        let address=origin.appendingPathComponent(resources?.entryPath ?? "index.html")
        url = address
        data = bytes
        return URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    func clear() {
        url=nil; data=nil; resources=nil; served=0; count=0
        requests.values.forEach{$0.cancel()}; requests.removeAll()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        if let url, let resources, let requested=urlSchemeTask.request.url, requested != url,
           requested.host==url.host,requested.scheme==Self.scheme,requested.user==nil,
           requested.password==nil, requested.port==nil,urlSchemeTask.request.httpMethod=="GET",
           count<1024,requests.count<96 {
            let key=ObjectIdentifier(urlSchemeTask)
            count+=1
            requests[key]=Task { @MainActor [weak self] in
                let asset=await Task.detached(priority:.userInitiated){try resources.asset(requested)}.result
                guard let self,!Task.isCancelled,self.url==url,self.requests.removeValue(forKey:key) != nil else{return}
                guard case let .success((bytes,mime))=asset, self.served+bytes.count<=80*1024*1024,
                      let answer=HTTPURLResponse(url:requested,statusCode:200,httpVersion:"HTTP/1.1",headerFields:[
                        "Content-Type":mime, "Content-Length":String(bytes.count), "Cache-Control":"no-store",
                        "Content-Security-Policy":"default-src 'none'; sandbox", "X-Content-Type-Options":"nosniff"
                      ]) else {urlSchemeTask.didFailWithError(URLError(.resourceUnavailable));return}
                self.served+=bytes.count
                urlSchemeTask.didReceive(answer);urlSchemeTask.didReceive(bytes);urlSchemeTask.didFinish()
            }
            return
        }
        let policy = resources == nil ? Self.policy : Self.policy
            .replacingOccurrences(of:"'unsafe-inline'",with:"'unsafe-inline' inkbridge-preview:")
            .replacingOccurrences(of:"data:",with:"data: inkbridge-preview:")
        let headers = [
            "Content-Type": "text/html; charset=utf-8",
            "Content-Security-Policy": policy,
            "Permissions-Policy": "camera=(), microphone=(), geolocation=(), display-capture=(), payment=(), usb=(), fullscreen=(), clipboard-read=(), clipboard-write=()",
            "Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-DNS-Prefetch-Control": "off",
            "X-Content-Type-Options": "nosniff"
        ]
        guard let url, let data, urlSchemeTask.request.url == url, urlSchemeTask.request.httpMethod == "GET",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        self.data = nil
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        requests.removeValue(forKey:ObjectIdentifier(urlSchemeTask))?.cancel()
    }
}

#if os(macOS)
@MainActor
private final class PreviewWebView: WKWebView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}
#else
private typealias PreviewWebView = WKWebView
#endif

@MainActor
private final class PreviewPane: NSObject, WKNavigationDelegate, WKUIDelegate {
    private final class Job {
        let id: UUID
        let plan: PreviewPlan
        let result: CheckedContinuation<[String: Any], Error>
        var timer: Task<Void, Never>?
        var checks = [[String: Any]]()
        var screenshots = [[String: Any]]()
        var navigation: WKNavigation?
        var warnings = [String]()
        var initialRequest = true

        init(_ id: UUID, plan: PreviewPlan, result: CheckedContinuation<[String: Any], Error>) {
            self.id = id
            self.plan = plan
            self.result = result
        }
    }

    let view: WKWebView
    var onTerminated: (() -> Void)?
    private let source = PreviewDocument()
    private let testing: Bool
    private var job: Job?
    private var rulesInstalled = false
    var ready: Bool { job == nil && source.url != nil && view.url != nil }

    // 默认拦截所有请求，仅本次 HTML 及 data 图片、字体可以继续。编译失败时不载入任何 HTML。
    private static let rules = Task<WKContentRuleList, Error> {
        let json = #"""
        [
          {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^inkbridge-preview://","resource-type":["document","image","script","style-sheet","font"]},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^data:","resource-type":["image","font"]},"action":{"type":"ignore-previous-rules"}}
        ]
        """#
        let store = WKContentRuleListStore.default()
        guard let rules = try await store?.compileContentRuleList(forIdentifier: "InkBridge.OfflinePreview.v2",
                                                                  encodedContentRuleList: json) else {
            throw PreviewFailure("无法启用离线预览规则。")
        }
        return rules
    }

    init(size: CGSize = CGSize(width: 1024, height: 768), testing: Bool = false) {
        self.testing = testing
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        // 离屏测试和主预览首帧都在不可见时执行，不能等视图显示后才允许脚本完成。
        config.preferences.inactiveSchedulingPolicy = .none
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsAirPlayForMediaPlayback = false
        #if !os(macOS)
        config.allowsPictureInPictureMediaPlayback = false
        config.dataDetectorTypes = []
        #endif
        config.setURLSchemeHandler(source, forURLScheme: PreviewDocument.scheme)
        let scripts = config.userContentController
        if testing {
            scripts.addUserScript(WKUserScript(source: PreviewScripts.dshBrowser, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: true, in: .defaultClient))
        }
        scripts.addUserScript(WKUserScript(source: PreviewScripts.observe, injectionTime: .atDocumentStart,
                                           forMainFrameOnly: true, in: .defaultClient))
        scripts.addUserScript(WKUserScript(source: PreviewScripts.restrict, injectionTime: .atDocumentStart,
                                           forMainFrameOnly: false, in: .page))
        view = PreviewWebView(frame: CGRect(origin: .zero, size: size), configuration: config)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = false
        view.allowsLinkPreview = false
    }

    func run(_ plan: PreviewPlan, resources: PreviewResources? = nil) async throws -> [String: Any] {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { result in
                cancel()
                let current = Job(id, plan: plan, result: result)
                job = current
                watch(current)
                Task { [weak self] in
                    do {
                        let rules = try await Self.rules.value
                        try self?.load(id, rules: rules, resources:resources)
                    } catch {
                        self?.finish(id, .failure(PreviewFailure("无法准备离线预览，已停止加载。")))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .failure(CancellationError())) }
        }
    }

    private func load(_ id: UUID, rules: WKContentRuleList, resources:PreviewResources?) throws {
        guard let job, job.id == id else { return }
        if !rulesInstalled {
            view.configuration.userContentController.add(rules)
            rulesInstalled = true
        }
        let request = try source.prepare(job.plan.document, resources:resources)
        job.navigation = view.load(request)
        if job.navigation == nil { finish(id, .failure(PreviewFailure("无法开始加载预览。"))) }
    }

    func cancel() {
        if let job { finish(job.id, .failure(CancellationError())) }
    }

    // A stalled load or individual action may fail. A healthy sequence of
    // actions on the same page has no aggregate deadline.
    private func watch(_ job: Job, ms: Int = 12_000, failure: Error = PreviewTimeout()) {
        let id = job.id
        job.timer?.cancel()
        job.timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) } catch { return }
            self?.finish(id, .failure(failure))
        }
    }

    func close() {
        onTerminated = nil
        cancel()
        source.clear()
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }

    private func finish(_ id: UUID, _ result: Result<[String: Any], Error>) {
        guard let current = job, current.id == id else { return }
        job = nil
        current.timer?.cancel()
        if case .failure = result {
            source.clear()
            view.stopLoading()
        }
        current.result.resume(with: result)
    }

    private func warn(_ warning: String) {
        guard let job, job.warnings.count < 12, !job.warnings.contains(warning) else { return }
        job.warnings.append(warning)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = source.url, let target = action.request.url, action.targetFrame?.isMainFrame == true,
           action.request.httpMethod == "GET", !action.shouldPerformDownload {
            if let job, job.initialRequest, target == url {
                job.initialRequest = false
                decisionHandler(.allow)
                return
            }
            // 仅保留当前文档的片段导航，例如课件目录中的 #slide-2。
            if target.fragment != nil, target.absoluteString.hasPrefix(url.absoluteString + "#") {
                decisionHandler(.allow)
                return
            }
        }
        warn("已拦截页面跳转、下载或新窗口。")
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let allowed = response.isForMainFrame && response.response.url == source.url &&
                      response.response.mimeType == "text/html" && response.canShowMIMEType
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let job, navigation === job.navigation else { return }
        let id = job.id
        if job.plan.page > 0 {
            // 跳页只使用课件提供的翻页方法。脚本操作另行限制在离屏测试页内。
            webView.callAsyncJavaScript(PreviewScripts.jump, arguments:["page":job.plan.page],
                                        in:nil, in:.page) { [weak self] _ in self?.inspectPage(id) }
        } else {
            inspectPage(id)
        }
    }

    // 切换脚本环境时保持同一个临时文档。检查器与 DSH 位于隔离世界，
    // 自定义脚本只在课件自身的世界运行，无法获得 DOM 适配器或编辑器桥。
    private func inspectPage(_ id: UUID, from start: Int = 0) {
        guard let job, job.id == id else {return}
        let actions = job.plan.actions
        let action = start < actions.count ? actions[start] : nil
        let opName = action?["op"] as? String ?? ""
        let script = PreviewPlan.scriptActions.contains(opName)
        let isScreenshot = opName == "screenshot"
        if start > 0 && script {
            runScript(id, index: start)
            return
        }
        if start > 0 && isScreenshot {
            captureOffscreenScreenshot(id, index: start)
            return
        }
        // If a script or screenshot comes first, run the page bootstrap before it.
        // An empty final pass also collects page diagnostics after the last action.
        let end = action != nil && !script && !isScreenshot ? start + 1 : start
        watch(job, ms: 12_000 + (action?["ms"] as? Int ?? 0))
        let arguments: [String: Any] = ["actions": Array(actions[start..<end]), "startPage": job.plan.page,
                                        "firstGroup": start == 0, "lastGroup": end == actions.count]
        view.callAsyncJavaScript(PreviewScripts.run, arguments: arguments,
                                    in: nil, in: .defaultClient) { [weak self] result in
            guard let self, let job = self.job, job.id == id else { return }
            guard case .success(let value) = result, var report = value as? [String: Any],
                  let checks = report["checks"] as? [[String: Any]],
                  JSONSerialization.isValidJSONObject(report) else {
                self.finish(id, .failure(PreviewFailure("未能读取预览结果，请检查页面脚本。")))
                return
            }
            job.checks += checks
            if end < actions.count {
                if script { self.runScript(id, index: end) }
                else if isScreenshot { self.captureOffscreenScreenshot(id, index: end) }
                else { self.inspectPage(id, from: end) }
                return
            }
            report["checks"] = job.checks
            if !job.screenshots.isEmpty {
                report["screenshots"] = job.screenshots
                if let lastDataURL = job.screenshots.last?["dataURL"] as? String {
                    report["screenshot"] = lastDataURL
                }
            }
            report["ok"] = report["ok"] as? Bool == true && job.checks.allSatisfy { $0["ok"] as? Bool == true }
            report["warnings"] = Array(((report["warnings"] as? [String] ?? []) + job.warnings).prefix(24))
            self.finish(id, .success(report))
        }
    }

    private func encodeSnapshotJPEG(_ cgImage: CGImage, maxSide: Int = 1024, maxBytes: Int = 220 * 1024) -> (dataURL: String, width: Int, height: Int, bytes: Int)? {
        let origW = CGFloat(cgImage.width), origH = CGFloat(cgImage.height)
        guard origW > 0, origH > 0 else { return nil }
        var side = CGFloat(maxSide)
        var quality: CGFloat = 0.8
        for attempt in 0..<5 {
            let scale = min(1.0, side / max(origW, origH))
            let w = max(1, Int((origW * scale).rounded()))
            let h = max(1, Int((origH * scale).rounded()))
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(rect)
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: rect)
            let data = NSMutableData()
            guard let bitmap = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, bitmap, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(dest), data.length <= maxBytes {
                return ("data:image/jpeg;base64," + (data as Data).base64EncodedString(), w, h, data.length)
            }
            if attempt % 2 == 0 { quality = max(0.52, quality - 0.14) }
            else { side = max(480, side * 0.78) }
        }
        return nil
    }

    private func captureOffscreenScreenshot(_ id: UUID, index: Int) {
        guard let job, job.id == id else { return }
        guard testing else {
            job.checks.append(["op": "screenshot", "ok": false, "detail": "截图仅可在独立测试页执行。"])
            inspectPage(id, from: index + 1)
            return
        }
        let action = job.plan.actions[index]
        let label = (action["label"] as? String) ?? "第 \(job.screenshots.count + 1) 张截图"
        watch(job, ms: 8_000, failure: PreviewFailure("第 \(index + 1) 步截图超时。"))
        let config = WKSnapshotConfiguration()
        config.rect = view.bounds
        config.afterScreenUpdates = true
        let targetWidth = min(Double(view.bounds.width), 1024.0)
        if targetWidth > 0 { config.snapshotWidth = NSNumber(value: targetWidth) }
        Task { @MainActor [weak self] in
            // 等一帧绘制完成，避免空白帧
            try? await Task.sleep(for: .milliseconds(80))
            guard let self, let current = self.job, current.id == id else { return }
            self.view.takeSnapshot(with: config) { [weak self] image, error in
                guard let self, let current = self.job, current.id == id else { return }
                #if os(macOS)
                let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                #else
                let cg = image?.cgImage
                #endif
                if let cg, let encoded = self.encodeSnapshotJPEG(cg, maxSide: 1024, maxBytes: 220 * 1024) {
                    if current.screenshots.count < 3 {
                        current.screenshots.append([
                            "label": label,
                            "width": encoded.width,
                            "height": encoded.height,
                            "bytes": encoded.bytes,
                            "dataURL": encoded.dataURL
                        ])
                    } else {
                        current.screenshots[current.screenshots.count - 1] = [
                            "label": label,
                            "width": encoded.width,
                            "height": encoded.height,
                            "bytes": encoded.bytes,
                            "dataURL": encoded.dataURL
                        ]
                    }
                    let kb = max(1, (encoded.bytes + 512) / 1024)
                    current.checks.append([
                        "op": "screenshot",
                        "ok": true,
                        "detail": "已截取 \(encoded.width)×\(encoded.height) 渲染图（\(kb) KB · \(label)）"
                    ])
                } else {
                    let reason = error?.localizedDescription.prefix(120) ?? "渲染帧为空"
                    current.checks.append([
                        "op": "screenshot",
                        "ok": false,
                        "detail": "截图失败：\(reason)"
                    ])
                }
                self.inspectPage(id, from: index + 1)
            }
        }
    }

    private func runScript(_ id: UUID, index: Int) {
        guard let job, job.id == id else { return }
        let action = job.plan.actions[index]
        guard testing, let op = action["op"] as? String, let code = action["code"] as? String, let ms = action["ms"] as? Int else {
            finish(id, .failure(PreviewFailure("脚本只可在独立测试页运行。")))
            return
        }
        // 网页即使阻塞事件循环或重写定时器，仍可由宿主中止本次测试。
        watch(job, ms: ms + 750, failure: PreviewFailure("第 \(index + 1) 步脚本超时，仅结束本次页面检查。"))
        let script = PreviewScripts.probe(code, isBody: op == "script")
        view.callAsyncJavaScript(script, arguments: ["operation": op, "timeout": ms], in: nil, in: .page) { [weak self] result in
            guard let self, let job = self.job, job.id == id else { return }
            var check: [String: Any] = ["op": op, "ok": false, "detail": "脚本没有返回有效结果。"]
            switch result {
            case .success(let response):
                if let fields = response as? [String: Any], let output = fields["output"] as? String,
                   let passed = fields["ok"] as? Bool, let detail = fields["detail"] as? String {
                    check["ok"] = passed
                    check["detail"] = String(detail.prefix(220))
                    check["output"] = String(output.prefix(4000))
                }
            case .failure(let error):
                let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                check["detail"] = "脚本执行失败，\(message.prefix(180))"
            }
            job.checks.append(check)
            self.inspectPage(id, from: index + 1)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let job, navigation === job.navigation else { return }
        finish(job.id, .failure(PreviewFailure("加载预览失败，请检查单文件 HTML。")))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === view else { return }
        source.clear()
        view.subviews.compactMap { $0 as? PreviewPicker }.forEach { $0.cancel() }
        if let job { finish(job.id, .failure(PreviewFailure("预览进程已停止，请减少页面资源或脚本计算。"))) }
        onTerminated?()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        warn("已拦截新窗口。")
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        warn("已关闭页面提示框。")
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        warn("已拒绝页面确认框。")
        completionHandler(false)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        warn("已拒绝页面输入框。")
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        completionHandler(nil)
    }

    @available(macOS 27, iOS 27, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    #if !os(macOS)
    func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        completionHandler(nil)
    }
    #endif
}

#if os(macOS)
private typealias PickerView = NSView
#else
private typealias PickerView = UIView
#endif

/// 透明原生视图在 WKWebView 的网页内容之上，笔、手指、鼠标都只操作这一层。
@MainActor
private final class PreviewPicker: PickerView {
    private let lasso: Bool
    private var path: [CGPoint] = []
    private var startSize: CGSize = .zero
    private var pointSize: CGSize {
        CGSize(width: min(300, startSize.width * 0.6), height: min(220, startSize.height * 0.6))
    }
    private var highlight: CGRect?
    private var inspecting = false
    private var reply: CheckedContinuation<[String: Any], Error>?
    private var timer: Task<Void, Never>?

    init(frame: CGRect, lasso: Bool) {
        self.lasso = lasso
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        #else
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #endif
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach(to view: WKWebView, result: CheckedContinuation<[String: Any], Error>) {
        reply = result
        view.addSubview(self)
        #if os(macOS)
        window?.makeFirstResponder(self)
        #else
        becomeFirstResponder()
        #endif
    }

    func cancel() { complete(.success(["cancelled": true])) }

    private func complete(_ result: Result<[String: Any], Error>) {
        guard let reply else { return }
        self.reply = nil
        timer?.cancel()
        removeFromSuperview()
        reply.resume(with: result)
    }

    private func begin(_ point: CGPoint) {
        guard !inspecting else { return }
        startSize = bounds.size
        path = [point]
        redraw()
    }

    private func move(_ point: CGPoint) {
        guard !inspecting, let last = path.last else { return }
        let p = CGPoint(x: min(bounds.width, max(0, point.x)), y: min(bounds.height, max(0, point.y)))
        if !lasso { path = [p] }
        else if hypot(p.x - last.x, p.y - last.y) >= 1.5 {
            // 对很慢、很密的笔迹限制内存，同时保留起点。
            if path.count >= 1024 { path = stride(from: 0, to: path.count, by: 2).map { path[$0] } }
            path.append(p)
        }
        redraw()
    }

    private func end(_ point: CGPoint) {
        guard !inspecting, !path.isEmpty, let web = superview as? WKWebView else { return }
        guard bounds.size == startSize, lasso || bounds.contains(point) else { cancel(); return }
        move(point)
        if lasso {
            path = Self.simplify(path)
            let box = outline.boundingBoxOfPath
            guard path.count >= 3, box.width >= 6, box.height >= 6 else {
                complete(.failure(PreviewFailure("圈选范围太小，请沿目标外缘画一个圈。")))
                return
            }
        }
        inspecting = true
        redraw()
        let points = path.map { [$0.x / startSize.width, $0.y / startSize.height] }
        // 只有抬笔后才开始限时，用户可以从容地选择。页面脚本卡住也能取消。
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 3_500_000_000) } catch { return }
            self?.complete(.failure(PreviewFailure("预览没有响应，请刷新后再选择。")))
        }
        let limit = [pointSize.width / startSize.width, pointSize.height / startSize.height]
        web.callAsyncJavaScript(PreviewScripts.pick, arguments: ["points": points, "lasso": lasso, "limit": limit],
                                 in: nil, in: .defaultClient) { [weak self] response in
            self?.receive(response)
        }
    }

    private func receive(_ response: Result<Any, Error>) {
        guard reply != nil, let web = superview as? WKWebView, !web.isHidden, bounds.size == startSize else {
            cancel()
            return
        }
        guard case .success(let value) = response, var data = value as? [String: Any],
              let viewport = data["viewport"] as? [String: CGFloat],
              let width = viewport["width"], let height = viewport["height"], width > 0, height > 0,
              let rect = data["rect"] as? [String: CGFloat], let x = rect["x"], let y = rect["y"],
              let w = rect["width"], let h = rect["height"], JSONSerialization.isValidJSONObject(data) else {
            complete(.failure(PreviewFailure("没有选中可见内容，请换个位置再试。")))
            return
        }
        let allowImage = data.removeValue(forKey: "privateContent") as? Bool == false
        let info = data
        let sx = bounds.width / width, sy = bounds.height / height
        var crop = CGRect(x: x * sx, y: y * sy, width: w * sx, height: h * sy).intersection(bounds)
        if !lasso, let p = path.first {
            // 大画布只取点击处附近，不把一张整页画面当作局部引用。
            if crop.width > pointSize.width || crop.height > pointSize.height {
                crop = crop.intersection(CGRect(x: p.x - pointSize.width / 2, y: p.y - pointSize.height / 2,
                                                width: pointSize.width, height: pointSize.height))
            }
            highlight = crop
        }
        redraw()
        guard allowImage, crop.width >= 2, crop.height >= 2, crop.width * crop.height < bounds.width * bounds.height * 0.9 else {
            submit(info)
            return
        }
        // 快照耗时过长时仍提交定位信息，成功后用带图结果替换此定时回调。
        submit(info, delay: 800_000_000)
        let config = WKSnapshotConfiguration()
        config.rect = convert(crop, to: web)
        config.afterScreenUpdates = false
        config.snapshotWidth = NSNumber(value: Double(min(crop.width, 480 * crop.width / max(crop.width, crop.height))))
        web.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self, self.reply != nil else { return }
            #if os(macOS)
            let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            let cg = image?.cgImage
            #endif
            var result = info
            if let cg, let thumbnail = self.thumbnail(cg, crop: crop) { result["thumbnail"] = thumbnail }
            self.submit(result)
        }
    }

    private func submit(_ info: [String: Any], delay: UInt64 = 160_000_000) {
        timer?.cancel()
        timer = Task { [weak self] in
            // 留出可辨认的高亮反馈，再撤去拦截层。
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self else { return }
            if self.bounds.size != self.startSize || self.superview?.isHidden != false { self.cancel() }
            else { self.complete(.success(info)) }
        }
    }

    /// 使用新位图重新编码，无原图、地址及元数据。奇偶剪裁与圈内取样的判定一致。
    private func thumbnail(_ image: CGImage, crop: CGRect) -> String? {
        let scale = min(1, 480 / CGFloat(max(image.width, image.height)))
        let width = Int(CGFloat(image.width) * scale), height = Int(CGFloat(image.height) * scale)
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(frame)
        if lasso {
            let sx = frame.width / crop.width, sy = frame.height / crop.height
            ctx.beginPath()
            ctx.addLines(between: path.map { CGPoint(x: ($0.x - crop.minX) * sx, y: (crop.maxY - $0.y) * sy) })
            ctx.closePath()
            ctx.clip(using: .evenOdd)
        }
        ctx.draw(image, in: frame)
        let data = NSMutableData()
        guard let bitmap = ctx.makeImage(), let encoder = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, bitmap, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(encoder), data.length < 128 * 1024 else { return nil }
        return "data:image/jpeg;base64," + (data as Data).base64EncodedString()
    }

    /// 逐段保留偏离直线最大的转折点。细长和凹形范围不会退化为外接矩形。
    private static func simplify(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 3 else { return points }
        var keep = Set([0, points.count - 1])
        var segments = [(0, points.count - 1)]
        // 按层处理，先覆盖全圈，再添加局部细节。
        var next = 0
        while next < segments.count, keep.count < 96 {
            let (i, j) = segments[next]
            next += 1
            let a = points[i], b = points[j], dx = b.x - a.x, dy = b.y - a.y
            let length = max(0.001, dx * dx + dy * dy)
            var best: CGFloat = 1.5, index = i
            for k in i + 1 ..< j {
                let x = points[k].x - a.x, y = points[k].y - a.y
                let t = min(1, max(0, (x * dx + y * dy) / length))
                let distance = hypot(x - t * dx, y - t * dy)
                if distance > best { best = distance; index = k }
            }
            if index != i {
                keep.insert(index)
                segments += [(i, index), (index, j)]
            }
        }
        return keep.sorted().map { points[$0] }
    }

    private var outline: CGPath {
        let shape = CGMutablePath()
        shape.addLines(between: path)
        shape.closeSubpath()
        return shape
    }

    private func redraw() {
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }

    override func draw(_ rect: CGRect) {
        #if os(macOS)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        #else
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        #endif
        let accent = CGColor(red: 0.03, green: 0.48, blue: 0.48, alpha: 1)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(2)
        ctx.stroke(bounds.insetBy(dx: 1, dy: 1))
        guard let p = path.first else { return }
        let mark = CGMutablePath()
        if lasso {
            mark.addLines(between: path)
            if inspecting { mark.closeSubpath() }
            else if let last = path.last {
                ctx.saveGState()
                ctx.setLineDash(phase: 0, lengths: [4, 4])
                ctx.strokeLineSegments(between: [last, p])
                ctx.restoreGState()
            }
        } else if let highlight {
            mark.addRoundedRect(in: highlight, cornerWidth: 5, cornerHeight: 5)
        } else {
            mark.addEllipse(in: CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
        }
        ctx.setFillColor(accent.copy(alpha: 0.14) ?? accent)
        ctx.addPath(mark)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
        ctx.setLineWidth(5)
        ctx.addPath(mark)
        ctx.strokePath()
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(2.5)
        ctx.addPath(mark)
        ctx.strokePath()
    }

    #if os(macOS)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancel() }
    }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) { begin(convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { move(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) { end(convert(event.locationInWindow, from: nil)) }
    override func rightMouseDown(with event: NSEvent) { cancel() }
    override func scrollWheel(with event: NSEvent) {}
    override func cancelOperation(_ sender: Any?) { cancel() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancel() }
    }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancel() }
    }
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(dismissPick))]
    }
    @objc private func dismissPick() { cancel() }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first { begin(touch.location(in: self)) }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        for sample in event?.coalescedTouches(for: touch) ?? [touch] { move(sample.location(in: self)) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first { end(touch.location(in: self)) }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancel() }
    #endif
}

private enum PreviewScripts {
    // DSH Go, AGPL-3.0. Upstream runtime/ios/browser/agent.js, unmodified.
    // https://github.com/ccch1mneyyy/dsh-go/blob/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/runtime/ios/browser/agent.js
    static let dshBrowser = #"""
    /* Self-authored DOM adapter. Install in a Host-owned isolated WKContentWorld.
     * No navigation, network, approval, account/session access, or persistence here.
     * Host authorization and navigation-generation checks are required separately.
     */
    (() => {
      'use strict';
      const VERSION = 2;
      const LIMIT_VISITS = 12000;
      const encoder = new TextEncoder();
      const nonce = () => Array.from(crypto.getRandomValues(new Uint32Array(4)), n => n.toString(16).padStart(8, '0')).join('');
      const pageId = nonce();
      const publicEpoch = () => {
        const n = crypto.getRandomValues(new Uint32Array(2));
        return (n[0] & 0x1fffff) * 0x100000000 + n[1] || 1;
      };
      let revision = 0;
      let current = null;
      let records = new Map();
      let removeListeners = [];
      const invalidate = () => { revision++; };
      const bytes = value => encoder.encode(JSON.stringify(value)).byteLength;
      const error = code => ({ error: code, ok: false, version: VERSION, code, requiresSnapshot: true });
      const bounded = (s, max = 200) => Array.from(String(s ?? '').replace(/\s+/gu, ' ').trim()).slice(0, max).join('');
      const attr = (el, key) => el.getAttribute(key) ?? '';
      const parent = el => el.parentElement || el.getRootNode()?.host || null;
      const tag = el => el.localName?.toLowerCase() ?? '';
      function clearListeners() {
        for (const remove of removeListeners) remove();
        removeListeners = [];
      }
      function listen(target, type) {
        target.addEventListener(type, invalidate, true);
        removeListeners.push(() => target.removeEventListener(type, invalidate, true));
      }
      function hidden(el, child = null) {
        for (let at = el; at; child = at, at = at.assignedSlot || parent(at) || at.ownerDocument.defaultView?.frameElement) {
          // Closed details content can retain layout boxes while its anonymous content is hidden.
          if (child && tag(at) === 'details' && !at.open && child !== at.querySelector(':scope > summary') &&
              at.ownerDocument.defaultView.getComputedStyle(at, '::details-content').contentVisibility === 'hidden') return true;
          if (at.hidden || at.inert || attr(at, 'aria-hidden') === 'true') return true;
          const style = at.ownerDocument.defaultView.getComputedStyle(at);
          if (style.display === 'none' || (style.display !== 'contents' && style.contentVisibility === 'hidden') || ((at === el || tag(at) === 'iframe') && (style.visibility === 'hidden' || style.visibility === 'collapse'))) return true;
          // A native control laid invisibly over something the page draws is still what a person taps.
          if (style.display !== 'contents' && Number(style.opacity) === 0 && !(at === el && ['input', 'select'].includes(tag(el)))) return true;
        }
        return false;
      }
      function rendered(el) {
        if (!el.isConnected || hidden(el)) return false;
        return Array.from(el.getClientRects()).some(r => r.width > 0 && r.height > 0);
      }
      // DOM click() bypasses pointer hit testing. Check one visible point immediately before
      // dispatch; do not scroll the page or invalidate unrelated dynamic page content.
      function hitAt(root, x, y) {
        let hit = root.elementFromPoint(x, y);
        while (hit?.shadowRoot?.elementFromPoint) {
          const inner = hit.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === hit) break;
          hit = inner;
        }
        return hit;
      }
      function hitsControl(hit, el) {
        for (let at = hit; at; at = at.assignedSlot || parent(at)) if (at === el) return true;
        // A transparent native checkbox may be activated through its associated label.
        const label = hit?.closest?.('label');
        if (!label || label.control !== el) return false;
        for (let at = hit; at && at !== label; at = parent(at)) {
          if (role(at) || at.tabIndex >= 0) return false;
        }
        return true;
      }
      function axisAlignedFrame(frame) {
        // A bounding rectangle cannot map a rotated, mirrored or perspective frame's point.
        // Refuse those layouts instead of guessing; ordinary translation/positive scale works.
        for (let at = frame; at; at = parent(at)) {
          const style = at.ownerDocument.defaultView.getComputedStyle(at);
          if (style.perspective !== 'none' || (style.rotate && style.rotate !== 'none')) return false;
          if (style.scale && style.scale !== 'none') {
            const scale = style.scale.split(/\s+/u).map(Number);
            if (scale.length > 2 || scale.some(n => !Number.isFinite(n) || n <= 0)) return false;
          }
          if (style.transform !== 'none') {
            const match = /^matrix\(([^)]+)\)$/u.exec(style.transform);
            if (!match) return false;
            const m = match[1].split(',').map(Number);
            if (m.length !== 6 || m.some(n => !Number.isFinite(n)) || m[1] !== 0 || m[2] !== 0 || m[0] <= 0 || m[3] <= 0) return false;
          }
        }
        return true;
      }
      function clickReachable(el) {
        let doc = el.ownerDocument;
        const win = doc.defaultView;
        const rect = Array.from(el.getClientRects()).find(r => r.width > 0 && r.height > 0);
        if (!win || !rect) return false;
        const left = Math.max(0, rect.left), right = Math.min(win.innerWidth, rect.right);
        const top = Math.max(0, rect.top), bottom = Math.min(win.innerHeight, rect.bottom);
        if (right <= left || bottom <= top) return false;
        let x = (left + right) / 2, y = (top + bottom) / 2;
        if (!hitsControl(hitAt(doc, x, y), el)) return false;
        while (doc !== document) {
          const frame = doc.defaultView?.frameElement;
          if (!frame || !frame.isConnected || frame.contentDocument !== doc || !axisAlignedFrame(frame)) return false;
          const box = frame.getBoundingClientRect();
          const style = frame.ownerDocument.defaultView.getComputedStyle(frame);
          const px = key => Number.parseFloat(style[key]) || 0;
          const insetX = px('borderLeftWidth') + px('paddingLeft');
          const insetY = px('borderTopWidth') + px('paddingTop');
          const width = px('width') + (style.boxSizing === 'border-box' ? 0 : insetX + px('borderRightWidth') + px('paddingRight'));
          const height = px('height') + (style.boxSizing === 'border-box' ? 0 : insetY + px('borderBottomWidth') + px('paddingBottom'));
          if (width <= 0 || height <= 0 || box.width <= 0 || box.height <= 0) return false;
          x = box.left + (insetX + x) * box.width / width;
          y = box.top + (insetY + y) * box.height / height;
          doc = frame.ownerDocument;
          if (hitAt(doc, x, y) !== frame) return false;
        }
        return true;
      }
      function textSnippet(el, max = 200) {
        const parts = []; let count = 0; let visits = 0;
        const stack = [el];
        while (stack.length && count < max && visits++ < 512) {
          const node = stack.pop();
          if (node.nodeType === Node.TEXT_NODE) {
            const piece = bounded(node.nodeValue, max - count);
            parts.push(piece); count += piece.length;
          } else if (node.nodeType === Node.ELEMENT_NODE && !['script', 'style', 'input', 'textarea'].includes(tag(node))) {
            for (let i = Math.min(node.childNodes.length, 512) - 1; i >= 0; i--) stack.push(node.childNodes[i]);
          }
        }
        return bounded(parts.join(' '), max);
      }
      function name(el) {
        const ids = attr(el, 'aria-labelledby').split(/\s+/u).filter(Boolean).slice(0, 8);
        const root = el.getRootNode();
        const labels = ids.map(id => root.getElementById?.(id));
        const labelled = labels.some(Boolean) ? labels.map(label => textSnippet(label || document.createTextNode(''))).join(' ') : '';
        return bounded(labelled || attr(el, 'aria-label') ||
          (el.labels ? Array.from(el.labels).map(label => textSnippet(label)).join(' ') : '') ||
          (tag(el) === 'input' && ['button', 'submit', 'reset'].includes(el.type) ? el.value : '') ||
          (['input', 'textarea'].includes(tag(el)) ? attr(el, 'placeholder') : textSnippet(el)) ||
          attr(el, 'alt') || attr(el, 'title'));
      }
      function role(el) {
        const explicit = attr(el, 'role').split(/\s/u)[0];
        if (explicit) return bounded(explicit, 40);
        switch (tag(el)) {
          case 'button': return 'button';
          case 'a': return el.hasAttribute('href') ? 'link' : '';
          case 'input':
            if (['button', 'submit', 'reset', 'image'].includes(el.type)) return 'button';
            if (['checkbox', 'radio', 'range'].includes(el.type)) return ({ range: 'slider' })[el.type] || el.type;
            return el.type === 'hidden' ? '' : 'textbox';
          case 'textarea': return 'textbox';
          case 'select': return el.multiple ? 'listbox' : 'combobox';
          case 'summary': return 'button';
          default: return el.isContentEditable ? 'textbox' : '';
        }
      }
      const paymentWords = /(?:credit.?card|card.?number|card.?holder|card.?security|\bcvv\b|\bcvc\b|checkout|payment|\bpay\b|purchase|付款|支付|银行卡|信用卡|结账)/iu;
      function ownSensitive(el) {
        if (tag(el) === 'input' && el.type === 'password') return 'password';
        const autocomplete = attr(el, 'autocomplete').toLowerCase().split(/\s+/u);
        if (autocomplete.some(v => v.startsWith('cc-') || v.startsWith('transaction-'))) return 'payment';
        if (paymentWords.test([attr(el, 'name'), attr(el, 'id'), attr(el, 'aria-label'), attr(el, 'placeholder')].join(' '))) return 'payment';
        return null;
      }
      function sensitive(el) {
        const own = ownSensitive(el);
        if (own) return own;
        const form = el.form || el.closest('form');
        if (form) {
          // Form-wide refusal prevents submitting a previously filled sensitive field.
          if (form.elements.length > 512) return 'uninspected-form';
          const controls = Array.from(form.elements || []);
          for (const control of controls) {
            const reason = ownSensitive(control);
            if (reason) return reason;
          }
          if (paymentWords.test(textSnippet(form, 2000))) return 'payment';
        }
        return paymentWords.test(name(el)) ? 'payment' : null;
      }
      function state(el) {
        const rect = el.getBoundingClientRect();
        const win = el.ownerDocument.defaultView;
        const value = {
          disabled: el.matches(':disabled') || attr(el, 'aria-disabled') === 'true',
          readOnly: el.readOnly === true || attr(el, 'aria-readonly') === 'true',
          inViewport: rect.bottom > 0 && rect.right > 0 && rect.top < win.innerHeight && rect.left < win.innerWidth,
        };
        if (['checkbox', 'radio'].includes(el.type)) value.checked = el.checked;
        if (el.type === 'checkbox') value.indeterminate = el.indeterminate;
        for (const key of ['expanded', 'pressed', 'selected']) if (el.hasAttribute('aria-' + key)) value[key] = bounded(attr(el, 'aria-' + key), 16);
        if (tag(el) === 'select') value.multiple = el.multiple;
        return value;
      }
      // What the model was told about an element, and so what has to still be true to act on it. The
      // rest of a live page changes all the time, and that's no reason to refuse. Scrolling a region
      // doesn't depend on what's in it, and neither scrolling nor a shifting layout changes a target.
      function submissionAction(el) {
        const submitter = (tag(el) === 'button' && el.type === 'submit') ||
          (tag(el) === 'input' && ['submit', 'image'].includes(el.type));
        if (!submitter || !el.form) return null;
        // Compare the effective destination, including a submitter override. Kept internal.
        return el.hasAttribute('formaction') ? el.formAction : el.form.action;
      }
      function fingerprint(el, region = false) {
        if (region) return JSON.stringify({ tag: tag(el), document: el.ownerDocument.location.href });
        const { inViewport, ...steady } = state(el);
        // A list can reuse a row's nodes for another item: the same Remove button, a different thing to remove.
        const row = el.closest?.('li, tr, dialog, [role=row], [role=listitem], [role=dialog], [role=alertdialog]');
        const article = el.closest?.('article, [role=article]');
        return JSON.stringify({ submissionAction: submissionAction(el), tag: tag(el), role: role(el), name: name(el), type: el.type || '',
          state: steady, sensitive: sensitive(el), row: row ? textSnippet(row, 400) : null,
          article: article ? textSnippet(article, 400) : null,
          // Values remain internal and are never returned/logged. Sensitive values aren't read.
          value: sensitive(el) ? null : (['input', 'textarea', 'select'].includes(tag(el)) ? el.value.slice(0, 16385) : null),
          href: tag(el) === 'a' ? el.href : null,
          options: tag(el) === 'select' && !sensitive(el) ? Array.from(el.options).slice(0, 256).map(o => ({
            name: bounded(attr(o, 'label') || o.textContent), value: o.value,
            disabled: o.disabled || o.parentElement?.disabled === true, selected: o.selected,
          })) : null,
          document: el.ownerDocument.location.href,
        });
      }
      const isRegion = role => role === 'document' || role === 'scroll-region';
      function scrollable(el) {
        const style = el.ownerDocument.defaultView.getComputedStyle(el);
        return ((el.scrollHeight > el.clientHeight && /auto|scroll/u.test(style.overflowY)) ||
          (el.scrollWidth > el.clientWidth && /auto|scroll/u.test(style.overflowX))) && rendered(el);
      }
      function capture(options = {}) {
        if (!options || typeof options !== 'object' || Array.isArray(options)) return error('INVALID_ARGUMENT');
        const maxBytes = options.maxBytes ?? 49152;
        const maxElements = options.maxElements ?? 128;
        if (!Number.isSafeInteger(maxBytes) || maxBytes < 2048 || maxBytes > 262144 ||
            !Number.isSafeInteger(maxElements) || maxElements < 1 || maxElements > 256) return error('INVALID_ARGUMENT');
        clearListeners();
        revision++;
        records = new Map();
        let nextEpoch; do { nextEpoch = publicEpoch(); } while (nextEpoch === current?.epoch);
        current = { snapshotId: nonce(), revision, href: location.href, epoch: nextEpoch };
        const result = { ok: true, version: VERSION, pageId, snapshotId: current.snapshotId, revision,
          untrusted: true, text: '', elements: [], truncated: false,
          limitations: ['mounted-dom-only', 'cross-origin-frames-unavailable', 'closed-shadow-and-canvas-unavailable', 'synthetic-events-only'] };
        let visits = 0;
        const seen = new Set();
        function add(el, context, specialRole = '') {
          if (records.size >= maxElements) { result.truncated = true; return; }
          const id = 'e' + (records.size + 1).toString(36);
          const item = { id, role: specialRole || role(el), name: specialRole === 'document' ? 'Page' : name(el), state: state(el), sensitive: sensitive(el), context };
          const options = new Map();
          if (tag(el) === 'select' && !item.sensitive) {
            item.options = [];
            for (let index = 0; index < Math.min(el.options.length, 64); index++) {
              const option = el.options[index];
              const optionId = 'o' + index.toString(36);
              options.set(optionId, option);
              item.options.push({ id: optionId, name: bounded(attr(option, 'label') || option.textContent), disabled: option.disabled || option.parentElement?.disabled === true, selected: option.selected });
            }
            if (el.options.length > 64) result.truncated = true;
          }
          result.elements.push(item);
          if (bytes(result) > maxBytes) { result.elements.pop(); result.truncated = true; return; }
          records.set(id, { el, fingerprint: fingerprint(el, isRegion(specialRole)), document: el.ownerDocument, specialRole, options });
        }
        function text(value) {
          const chars = Array.from(String(value ?? '').replace(/\s+/gu, ' ').trim());
          const piece = chars.slice(0, 2000).join('');
          if (chars.length > 2000) result.truncated = true;
          if (!piece) return;
          const before = result.text;
          result.text += (before ? '\n' : '') + piece;
          if (result.text.length > maxBytes / 2 || bytes(result) > maxBytes || encoder.encode(result.text).byteLength > maxBytes / 2) { result.text = before; result.truncated = true; }
        }
        function walk(node, context) {
          if (++visits > LIMIT_VISITS) { result.truncated = true; return; }
          if (node.nodeType === Node.TEXT_NODE) {
            if (node.parentElement && !hidden(node.assignedSlot || node.parentElement, node)) {
              const range = node.ownerDocument.createRange();
              range.selectNodeContents(node);
              if (Array.from(range.getClientRects()).some(r => r.width > 0 && r.height > 0)) text(node.nodeValue);
              range.detach();
            }
            return;
          }
          if (node.nodeType !== Node.ELEMENT_NODE) return;
          const el = node;
          if (['script', 'style', 'noscript', 'template'].includes(tag(el))) return;
          if (hidden(el)) return;
          const interactive = role(el) || el.tabIndex >= 0;
          if (interactive && rendered(el)) add(el, context, role(el) || 'focusable');
          else if (scrollable(el)) add(el, context, 'scroll-region');
          if (tag(el) === 'iframe') {
            try {
              // contentDocument is exposed only when SOP permits access; unlike
              // location.origin strings this also handles inherited srcdoc origins.
              const child = el.contentDocument;
              if (child && child.documentElement) {
                walkRoot(child, context + '/frame');
              }
            } catch { /* Cross-origin frames intentionally unavailable. */ }
            return;
          }
          if (['input', 'textarea', 'select'].includes(tag(el))) return;
          if (el.shadowRoot) walkRoot(el.shadowRoot, context + '/shadow');
          for (const child of el.childNodes) {
            if (visits >= LIMIT_VISITS) { result.truncated = true; break; }
            walk(child, context);
          }
        }
        function walkRoot(root, context) {
          if (seen.has(root)) return;
          seen.add(root);
          if (root.nodeType === Node.DOCUMENT_NODE) {
            // A frame reloading only matters to what's in it, and those targets check for themselves.
            if (root === document) { listen(window, 'pagehide'); listen(window, 'popstate'); }
            if (root.scrollingElement) add(root.scrollingElement, context, 'document');
          }
          for (const child of root.childNodes) walk(child, context);
        }
        walkRoot(document, 'main');
        // Reserve room was checked after each addition; true is shorter than false.
        return result;
      }
      function perform(request) {
        if (!request || request.version !== VERSION || !['click', 'fill', 'select', 'scroll', 'key'].includes(request.kind)) return error('INVALID_ARGUMENT');
        const allowed = ['version', 'pageId', 'snapshotId', 'revision', 'target', 'kind', ...({ click: [], fill: ['value'], select: ['values'], scroll: ['dx', 'dy'], key: ['key'] })[request.kind]];
        if (Object.keys(request).some(key => !allowed.includes(key))) return error('INVALID_ARGUMENT');
        if (!current || request.pageId !== pageId || request.snapshotId !== current.snapshotId ||
            request.revision !== current.revision || revision !== current.revision || location.href !== current.href) return error('STALE_SNAPSHOT');
        const record = records.get(request.target);
        if (!record) return error('TARGET_UNAVAILABLE');
        const el = record.el;
        if (!el.isConnected || el.ownerDocument !== record.document) return error('TARGET_UNAVAILABLE');
        // The top-level viewport can scroll even when an all-absolute page's root box is empty.
        const visible = record.specialRole === 'document' && record.document === document
          ? el === document.scrollingElement && !hidden(el) : rendered(el);
        if (!visible) return error('TARGET_UNAVAILABLE');
        if (fingerprint(el, isRegion(record.specialRole)) !== record.fingerprint) return error('TARGET_CHANGED');
        if (sensitive(el)) return error('SENSITIVE_TARGET');
        if (state(el).disabled) return error('TARGET_DISABLED');
        const finish = result => { current = null; records.clear(); invalidate(); return result; };
        try {
          switch (request.kind) {
            case 'click':
              if (record.specialRole === 'document' || !['button', 'link', 'checkbox', 'radio', 'tab', 'menuitem', 'option', 'switch', 'focusable'].includes(role(el) || record.specialRole)) return error('UNSUPPORTED_TARGET');
              if (typeof el.click !== 'function') return error('UNSUPPORTED_TARGET');
              if (!clickReachable(el)) return error('TARGET_OBSCURED_OR_NOT_IN_VIEW');
              HTMLElement.prototype.click.call(el);
              break;
            case 'fill': {
              if (typeof request.value !== 'string' || encoder.encode(request.value).byteLength > 16384) return error('INVALID_ARGUMENT');
              if (state(el).readOnly) return error('TARGET_READONLY');
              if (typeof el.value === 'string' && el.value.length > 16384) return error('TARGET_TOO_LARGE');
              if (!(tag(el) === 'textarea' || (tag(el) === 'input' && ['text', 'search', 'email', 'tel', 'url'].includes(el.type)))) return error('UNSUPPORTED_TARGET');
              const prototype = tag(el) === 'textarea' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
              Object.getOwnPropertyDescriptor(prototype, 'value').set.call(el, request.value);
              el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
              if (!el.isConnected || sensitive(el)) return finish(error('TARGET_CHANGED_AFTER_INPUT'));
              el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
              break;
            }
            case 'select': {
              if (tag(el) !== 'select' || el.options.length > 256 || state(el).readOnly) return error('UNSUPPORTED_TARGET');
              if (!Array.isArray(request.values) || request.values.length > 64 || request.values.some(x => typeof x !== 'string' || x.length > 2000) || (!el.multiple && request.values.length !== 1)) return error('INVALID_ARGUMENT');
              const selected = request.values.map(id => record.options.get(id));
              if (selected.some(o => !o || !o.isConnected || o.closest('select') !== el || o.disabled || o.parentElement?.disabled)) return error('INVALID_OPTION');
              for (const option of el.options) option.selected = selected.includes(option);
              el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
              if (!el.isConnected || sensitive(el)) return finish(error('TARGET_CHANGED_AFTER_INPUT'));
              el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
              break;
            }
            case 'scroll':
              if (![request.dx, request.dy].every(x => Number.isFinite(x) && Math.abs(x) <= 10000)) return error('INVALID_ARGUMENT');
              if (record.specialRole !== 'document' && !scrollable(el)) return error('UNSUPPORTED_TARGET');
              el.scrollBy({ left: request.dx, top: request.dy, behavior: 'instant' });
              break;
            case 'key':
              if (!['Enter', 'Escape', 'Tab', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Home', 'End', 'Backspace', 'Delete'].includes(request.key)) return error('INVALID_ARGUMENT');
              el.dispatchEvent(new KeyboardEvent('keydown', { key: request.key, bubbles: true, composed: true }));
              if (!el.isConnected || sensitive(el)) return finish(error('TARGET_CHANGED_AFTER_INPUT'));
              el.dispatchEvent(new KeyboardEvent('keyup', { key: request.key, bubbles: true, composed: true }));
              break;
          }
          return finish({ ok: true, version: VERSION, kind: request.kind, requiresSnapshot: true,
            effect: request.kind === 'key' ? 'synthetic-key-events-no-default-action' : 'dom-api-dispatched-not-business-confirmation' });
        } catch {
          return finish(error('ACTION_ERROR_RESULT_UNKNOWN'));
        }
      }
      function snapshot(options) {
        try { return capture(options); }
        catch { current = null; records.clear(); clearListeners(); return error('SNAPSHOT_UNAVAILABLE'); }
      }
      function action(request) {
        try { return perform(request); }
        catch { current = null; records.clear(); invalidate(); return error('PAGE_CHANGED_OR_UNAVAILABLE'); }
      }
      // Codable's Int wire accepts positive JS-safe integers. Random per read/page; not an authorization secret.
      const epochFor = () => current?.epoch ?? null;
      function read(options = {}) {
        if (!options || typeof options !== 'object' || Array.isArray(options) || Object.keys(options).some(k => k !== 'maxBytes')) return error('INVALID_ARGUMENT');
        const observed = snapshot(options);
        if (!observed.ok) return observed;
        const maxBytes = options.maxBytes ?? 49152;
        // Host has the authoritative navigation URL. Avoid echoing query/fragment
        // tokens in this untrusted page observation; no URL is used for authorization.
        const visibleUrl = ['http:', 'https:'].includes(location.protocol) ? location.origin + location.pathname : location.protocol;
        const result = { url: bounded(visibleUrl, 256), title: bounded(document.title, 200),
          text: observed.text,
          elements: observed.elements.map(item => ({ ref: item.id, role: item.role, name: item.name,
            state: { ...item.state, context: item.context,
              ...(item.options ? { options: item.options.map(option => ({ ref: option.id, name: option.name, disabled: option.disabled, selected: option.selected })) } : {}),
              ...(item.sensitive ? { sensitiveReason: item.sensitive } : {}) },
            sensitive: Boolean(item.sensitive) })),
          truncated: observed.truncated, epoch: epochFor(), untrusted: true, limitations: observed.limitations };
        while (bytes(result) > maxBytes && result.elements.length) {
          const removed = result.elements.pop(); records.delete(removed.ref); result.truncated = true;
        }
        if (bytes(result) > maxBytes) {
          const chars = Array.from(result.text); let low = 0; let high = chars.length;
          result.truncated = true;
          while (low < high) {
            const middle = Math.ceil((low + high) / 2); result.text = chars.slice(0, middle).join('');
            if (bytes(result) <= maxBytes) low = middle; else high = middle - 1;
          }
          result.text = chars.slice(0, low).join('');
        }
        if (bytes(result) > maxBytes) { result.url = ''; result.title = ''; result.truncated = true; }
        return result;
      }
      function act(request) {
        if (!request || typeof request !== 'object' || Array.isArray(request) ||
            !['click', 'fill', 'select', 'scroll', 'press'].includes(request.kind)) return error('INVALID_ARGUMENT');
        const field = { fill: 'value', select: 'value', scroll: 'direction', press: 'key' }[request.kind];
        const allowed = ['ref', 'epoch', 'kind', ...(field ? [field] : [])];
        if (Object.keys(request).some(k => !allowed.includes(k)) ||
            (field && !Object.hasOwn(request, field))) return error('INVALID_ARGUMENT');
        if (!Number.isSafeInteger(request.epoch) || request.epoch < 1) return error('INVALID_ARGUMENT');
        if (!current || request.epoch !== epochFor()) return error('STALE_SNAPSHOT');
        const internal = { version: VERSION, pageId, snapshotId: current.snapshotId,
          revision: current.revision, target: request.ref, kind: request.kind === 'press' ? 'key' : request.kind };
        if (request.kind === 'fill') internal.value = request.value;
        if (request.kind === 'select') {
          if (typeof request.value !== 'string') return error('INVALID_ARGUMENT');
          internal.values = [request.value];
        }
        if (request.kind === 'press') internal.key = request.key;
        if (request.kind === 'scroll') {
          if (!['up', 'down', 'left', 'right'].includes(request.direction)) return error('INVALID_ARGUMENT');
          const el = records.get(request.ref)?.el;
          if (!el) return error('TARGET_UNAVAILABLE');
          // One bounded page step within the selected document/scroll region.
          const width = Math.max(1, Math.min(10000, el.clientWidth * 0.8));
          const height = Math.max(1, Math.min(10000, el.clientHeight * 0.8));
          internal.dx = request.direction === 'left' ? -width : request.direction === 'right' ? width : 0;
          internal.dy = request.direction === 'up' ? -height : request.direction === 'down' ? height : 0;
        }
        const result = action(internal);
        if (result.ok && request.kind === 'press') result.kind = 'press';
        return result;
      }
      Object.defineProperty(globalThis, '__dshBrowser', { value: Object.freeze({ read, act }), configurable: false, writable: false });
    })();
    """#

    // 记录器和动作执行器只存在于 WebKit 的隔离脚本环境。页面只能提供不可信的文字诊断。
    static let observe = #"""
    (() => {
      const errors = [], warnings = [];
      function log(list, message) {
        if (list.length >= 16) return;
        const line = String(message || '').slice(0, 240)
          .replace(/(?:data|blob|javascript|file):\S*|[a-z0-9+/_-]{56,}={0,2}/gi, '…')
          .replace(/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g,' ').replace(/\s+/g, ' ').trim();
        if (line && !list.includes(line)) list.push(line);
      }
      globalThis.__previewNotes = {errors, warnings, log};
      document.addEventListener('DOMContentLoaded', () => {
        if (!document.head || document.querySelector('meta[name="viewport" i]')) return;
        const viewport = document.createElement('meta');
        viewport.name = 'viewport';
        viewport.content = 'width=device-width, initial-scale=1';
        document.head.appendChild(viewport);
      }, {once:true});
      window.addEventListener('error', e => {
        if (e instanceof ErrorEvent) {
          log(errors, '脚本错误' + (e.lineno ? '（第 ' + e.lineno + ' 行）' : '') + '：' + (e.message || '未知错误'));
        } else if (e.target?.tagName === 'SCRIPT') {
          log(errors, '脚本未加载，请把脚本直接写入 HTML。');
        } else if (e.target?.tagName === 'LINK') {
          log(warnings, '外部样式或其他链接资源未加载。');
        }
      }, true);
      window.addEventListener('ink-preview-note', e => {
        if (typeof e.detail !== 'string') return;
        log(e.detail.startsWith('E') ? errors : warnings, e.detail.slice(1, 241));
      }, true);
      document.addEventListener('securitypolicyviolation', e => {
        const directive = String(e.effectiveDirective || '').slice(0, 50);
        log(directive.startsWith('script-src') ? errors : warnings, '已按离线策略拦截资源（' + directive + '）。');
      }, true);
      const deny = e => { e.preventDefault(); e.stopImmediatePropagation(); };
      for (const name of ['dragover','drop','contextmenu']) window.addEventListener(name, deny, true);
      window.addEventListener('click', e => {
        const path = e.composedPath();
        if (path.some(el => el?.tagName === 'INPUT' && el.type === 'file')) {
          deny(e);
          log(warnings, '已拒绝打开文件。');
        }
      }, true);
    })();
    """#

    // CSP 与导航代理是资源及跳转限制的主体。这里关闭额外的浏览器交互入口，例如 WebRTC 与文件选择器。
    static let restrict = #"""
    (() => {
      const send = window.dispatchEvent.bind(window);
      const Note = CustomEvent;
      const counts = {E:0, W:0};
      const note = (level, text) => {
        if (counts[level]++ < 24) send(new Note('ink-preview-note', {detail: level + String(text).slice(0, 240)}));
      };
      const describe = value => {
        try {
          // 避免展开 DOM、表单、整份对象或调用页面定义的 getter / toString。
          if (value !== null && (typeof value === 'object' || typeof value === 'function')) {
            const message = Object.getOwnPropertyDescriptor(value, 'message')?.value;
            return typeof message === 'string' ? message.slice(0, 200) : '[对象]';
          }
          return String(value).slice(0, 200);
        }
        catch { return '无法读取异常内容'; }
      };
      window.addEventListener('unhandledrejection', e => note('E', '未处理的异步异常：' + describe(e.reason)), true);
      for (const level of ['error','warn']) {
        const original = console[level].bind(console);
        console[level] = (...args) => {
          const summary = args.slice(0, 6).map(describe).join(' ');
          note(level === 'error' ? 'E' : 'W', (level === 'error' ? '页面错误：' : '页面警告：') + summary);
          original(...args);
        };
      }
      const lock = (target, key, value) => {
        try { Object.defineProperty(target, key, {value, configurable: false, writable: false}); } catch {}
      };
      for (const name of ['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','WebTransport',
                          'Notification','PaymentRequest','SpeechRecognition','webkitSpeechRecognition',
                          'DeviceMotionEvent','DeviceOrientationEvent','showOpenFilePicker','showSaveFilePicker',
                          'showDirectoryPicker']) lock(window, name, undefined);
      for (const name of ['geolocation','mediaDevices','getUserMedia','webkitGetUserMedia','share','canShare',
                          'clipboard','bluetooth','usb','serial','serviceWorker','credentials','xr']) {
        lock(Navigator.prototype, name, undefined);
      }
      lock(window, 'open', () => { note('W','已拦截新窗口。'); return null; });
      lock(window, 'print', () => note('W','已拒绝打印。'));
      const picker = HTMLInputElement.prototype.showPicker;
      if (picker) lock(HTMLInputElement.prototype, 'showPicker', function() {
        if (this.type === 'file') { note('W','已拒绝打开文件。'); return; }
        return picker.call(this);
      });
    })();
    """#

    // 只返回有界的展示文字和页面标识。隔离环境不信任网页原型、事件或页面提供的坐标。
    private static let pageInfo = #"""
    const compact = (s,n) => String(s||'').slice(0,n*4)
      .replace(/(?:data|blob|javascript|file):\S*|[a-z0-9+/_-]{56,}={0,2}/gi, '…')
      .replace(/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g,' ').replace(/\s+/g,' ').trim().slice(0,n);
    const slideSelector = '.slide,section[data-slide],[data-slide-index]';
    const sensitive='input,textarea,select,[contenteditable]:not([contenteditable="false"])';
    const slides = Array.from(document.querySelectorAll(slideSelector));
    const active = slides.find(s=>s.matches('.is-active,.active,[aria-current="page"]'));
    const pageInfo = target => {
      const slide = target?.closest(slideSelector) || active;
      const root = slide || document.body;
      const heading = root?.querySelector('.sec-title,h1,h2,.slide-title,.title');
      const visibleTitle = heading?.getClientRects().length && !heading.closest(sensitive) && !heading.querySelector(sensitive) &&
                           !heading.closest('[hidden],[aria-hidden="true"]') && getComputedStyle(heading).visibility==='visible';
      const key = slide?.hasAttribute('data-slide-index') ? 'data-slide-index' : 'data-slide';
      const value = slide?.getAttribute(key);
      return {page:slide?slides.indexOf(slide)+1:0, total:slides.length,
              title:compact((visibleTitle && heading.innerText)||slide?.getAttribute('data-section')||document.title,120),
              anchor:value!=null?compact(key+'="'+value+'"',120):''};
    };
    """#

    static let reference = pageInfo + #"""
    const s=window.getSelection();
    let selected='';
    if(s?.rangeCount&&!s.isCollapsed&&!document.activeElement?.closest(sensitive)){
      const range=s.getRangeAt(0);
      const controls=document.querySelectorAll(sensitive);
      let safe=controls.length<2048&&range.startContainer.getRootNode()===document&&range.endContainer.getRootNode()===document
        &&!s.anchorNode?.parentElement?.closest(sensitive)&&!s.focusNode?.parentElement?.closest(sensitive);
      for(let i=0;safe&&i<controls.length;i++)safe=!range.intersectsNode(controls[i]);
      if(safe)selected=compact(range.toString(),400);
    }
    return {...pageInfo(),selected};
    """#

    static let pick = pageInfo + #"""
    // 原生坐标按可见视口传入，适配 WebKit 页面缩放、滚动和 iPad 双指放大。
    const v = window.visualViewport, width = v?.width || innerWidth, height = v?.height || innerHeight;
    const ox = v?.offsetLeft || 0, oy = v?.offsetTop || 0;
    const round = x => Math.round(x*10)/10;
    const poly = points.map(([x,y]) => [x*width,y*height]);
    const xs = poly.map(p=>p[0]), ys = poly.map(p=>p[1]);
    const left = Math.min(...xs), top = Math.min(...ys), right = Math.max(...xs), bottom = Math.max(...ys);
    const box = (l,t,r,b) => ({x:round(l), y:round(t), width:round(Math.max(0,r-l)), height:round(Math.max(0,b-t))});
    const inside = (x,y) => {
      if (x<left || x>right || y<top || y>bottom) return false;
      let odd = false;
      for (let i=0,j=poly.length-1; i<poly.length; j=i++) {
        const [a,b]=poly[i], [c,d]=poly[j];
        if ((b>y)!==(d>y) && x < (c-a)*(y-b)/(d-b)+a) odd=!odd;
      }
      return odd;
    };
    const at = (x,y) => x>=0 && y>=0 && x<width && y<height && document.elementFromPoint(x+ox,y+oy);
    const hits = new Map();
    const sample = (x,y) => {
      if (hits.size>=72 || lasso && !inside(x,y)) return;
      const el = at(x,y);
      if (!el || hits.has(el) || el.closest('[hidden],[aria-hidden="true"],script,style,template,noscript')) return;
      let {left:l,top:t,right:r,bottom:b} = el.getBoundingClientRect();
      for (let n=el; n; n=n.parentElement) {
        const css = getComputedStyle(n);
        if (css.visibility!=='visible' || !Number(css.opacity)) return;
        if (n===el || n===document.documentElement || (css.overflowX==='visible' && css.overflowY==='visible')) continue;
        const clip=n.getBoundingClientRect();
        if (css.overflowX!=='visible') {l=Math.max(l,clip.left); r=Math.min(r,clip.right);}
        if (css.overflowY!=='visible') {t=Math.max(t,clip.top); b=Math.min(b,clip.bottom);}
      }
      const rect = box(Math.max(0,l-ox),Math.max(0,t-oy),Math.min(width,r-ox),Math.min(height,b-oy));
      hits.set(el,{el,x,y,rect});
    };
    if (!lasso) sample(left,top);
    else {
      // 先在真实多边形内取样，再检查细小图元的中心，始终要求最上层元素实际命中。
      const step = Math.max(4, Math.sqrt((right-left)*(bottom-top)/1200));
      const nx = Math.max(3,Math.min(80,Math.ceil((right-left)/step)));
      const ny = Math.max(3,Math.min(80,Math.ceil((bottom-top)/step)));
      for (let j=0; j<ny; j++) for (let i=0; i<nx; i++)
        sample(left+(i+.5)*(right-left)/nx,top+(j+.5)*(bottom-top)/ny);
      const walker = document.createTreeWalker(active||document.body,NodeFilter.SHOW_ELEMENT);
      let el, count=0;
      while ((el=walker.nextNode()) && ++count<=1200 && hits.size<72) {
        const r=el.getBoundingClientRect();
        if (r.width && r.height) sample((r.left+r.right)/2-ox,(r.top+r.bottom)/2-oy);
      }
    }
    if (!hits.size) return null;
    const selector = el => {
      const path = [];
      for (let node=el; node && path.length<12; node=node.parentElement) {
        const id=node.getAttribute('id');
        if (id && id.length<=52 && id===compact(id,52) && !/[<>"'\\]/.test(id)) {
          const key = '#'+CSS.escape(id);
          if (document.querySelectorAll(key).length===1) { path.unshift(key); break; }
        }
        const tag = node.localName;
        let index=1, prev=node;
        while ((prev=prev.previousElementSibling) && ++index<=4096) {}
        if (index>4096) return '';
        const name = /^[a-z][a-z0-9-]{0,30}$/i.test(tag) ? tag : '*';
        path.unshift(node===document.documentElement?'html':name+':nth-child('+index+')');
      }
      const result=path.join(' > ');
      if (result.length>256) return '';
      const matches=document.querySelectorAll(result);
      return matches.length===1 && matches[0]===el ? result : '';
    };
    // 视口只覆盖大图的一部分时，另给出相对整张图形外框的坐标，不读取位图、路径或资源地址。
    const media = el => {
      const target=el.closest('canvas,img,svg');
      if (!target) return {};
      const r=target.getBoundingClientRect();
      if (!r.width || !r.height) return {};
      const unit=x=>Math.round(Math.max(0,Math.min(1,x))*10000)/10000;
      const x=unit((left+ox-r.left)/r.width), y=unit((top+oy-r.top)/r.height);
      const w=unit((right+ox-r.left)/r.width), h=unit((bottom+oy-r.top)/r.height);
      return {media:{tag:target.localName,selector:selector(target),
              ...(lasso ? {rect:{x,y,width:unit(w-x),height:unit(h-y)}} : {point:{x,y}})}};
    };
    const snippets = item => {
      const {el,x,y} = item;
      if (el.closest(sensitive) || el.matches('img,canvas,video,svg')) return '';
      const w=limit[0]*width, h=limit[1]*height;
      const large=item.rect.width>w || item.rect.height>h;
      const chosen=(cx,cy)=>lasso ? inside(cx,cy) : !large || (Math.abs(cx-x)<=w/2 && Math.abs(cy-y)<=h/2);
      // 只读实际命中的直接文本，排除容器内的隐藏页、代码和表单值。
      const caret = document.caretRangeFromPoint(x+ox,y+oy);
      let out='', budget=360;
      for (let node=el.firstChild, i=0; node && i++<64 && budget>0; node=node.nextSibling) {
        if (node.nodeType!==Node.TEXT_NODE || !node.length) continue;
        const offset=caret?.startContainer===node ? caret.startOffset : 0;
        const start=Math.max(0,offset-64), n=Math.min(budget,node.length-start);
        const text=node.substringData(start,n);
        if (!text.trim()) continue;
        budget-=n;
        const range=new Range();
        // 截取长段落时逐字核对可见范围，圈外的同段文字不随摘要带出。
        for (let k=0; k<n && out.length<140; ) {
          const next=k+(text.codePointAt(k)>0xffff?2:1);
          range.setStart(node,start+k);
          range.setEnd(node,Math.min(node.length,start+next));
          const r=range.getBoundingClientRect(), cx=(r.left+r.right)/2-ox, cy=(r.top+r.bottom)/2-oy;
          if (r.width && r.height && chosen(cx,cy) && at(cx,cy)===el)
            out+=text.slice(k,next);
          k=next;
        }
      }
      return compact(out,140);
    };
    const candidates = Array.from(hits.values());
    const items = [];
    for (const item of candidates) {
      item.text=snippets(item);
      if (!item.text && candidates.some(other=>other.el!==item.el && item.el.contains(other.el))) continue;
      items.push(item);
      if (items.length===12) break;
    }
    const elements = items.map(item => ({
      tag:/^[a-z][a-z0-9-]{0,30}$/i.test(item.el.localName)?item.el.localName:'element',
      selector:selector(item.el),text:item.text,rect:item.rect,...media(item.el)
    }));
    const rect = lasso ? box(left,top,right,bottom) : elements[0].rect;
    // 仅对密码框及明确凭据输入遮蔽截图，不再剥离普通滑块(range)、下拉框(select)等课件控件的截图。
    const secretControls = document.querySelectorAll('input[type="password"],input[autocomplete*="password" i],input[autocomplete^="cc-" i],input[id*="secret" i],input[name*="secret" i]');
    let privateContent = secretControls.length>128;
    for (let i=0; !privateContent && i<secretControls.length; i++) {
      const r=secretControls[i].getBoundingClientRect();
      privateContent = r.width>0 && r.height>0 && r.right-ox>rect.x && r.left-ox<rect.x+rect.width &&
                       r.bottom-oy>rect.y && r.top-oy<rect.y+rect.height;
    }
    return {...pageInfo(items[0]?.el), mode:lasso?'lasso':'point', viewport:{width,height}, rect, elements,
            selected:compact(elements.map(e=>e.text).filter(Boolean).join(' · '),400), privateContent,
            ...(lasso ? {polygon:poly.map(([x,y])=>[round(x),round(y)])} : {point:{x:round(left),y:round(top)}})};
    """#

    static let jump = #"""
    const api = window.DeckAPI || window.__DECK__;
    const slides=document.querySelectorAll('.slide,section[data-slide],[data-slide-index]');
    if (!api || page > slides.length) return false;
    if (typeof api.goTo==='function') api.goTo(page-1);
    else if (typeof api.go==='function') api.go(page-1);
    else return false;
    return true;
    """#

    /// 仅在独立离屏页的 .page 世界中执行。保留 CSP，不给 HTML 开放 eval/Function 或原生消息桥。
    static func probe(_ code: String, isBody: Bool) -> String {
        let body = isBody ? code : "return (\n\(code)\n);"
        return #"""
        return await (async run => {
          const format = value => {
            let text;
            if (typeof value === 'string') text = value;
            else {
              const seen = new WeakSet();
              let entries = 0;
              text = JSON.stringify(value, (_, v) => {
                if (++entries > 1000) throw Error('脚本结果项目过多，请只返回需要的字段。');
                if (typeof v === 'bigint') return String(v);
                if (typeof v === 'string') return v.length > 4000 ? v.slice(0,3999)+'…' : v;
                if (v && typeof v === 'object') {
                  if (seen.has(v)) return '[重复引用]';
                  seen.add(v);
                  if (v instanceof Node) return v.nodeName;
                }
                return v;
              }) ?? 'undefined';
            }
            return text.length > 4000 ? text.slice(0,3999)+'…' : text;
          };
          let timer, expired = false;
          const deadline = new Promise(resolve => {
            timer = setTimeout(() => {
              expired = true;
              resolve({ok:false, detail:(operation==='waitFor'?'等待条件':'脚本执行')+'超时', output:''});
            },timeout);
          });
          const execute = async () => {
            do {
              const value = await run();
              if (operation === 'waitFor' && !value) {
                await new Promise(resolve => setTimeout(resolve,35));
                continue;
              }
              const ok = operation !== 'assert' || value === true;
              const detail = operation === 'assert' ? (ok ? '断言通过' : '断言未返回 true') :
                             operation === 'waitFor' ? '条件已满足' : '已执行脚本';
              return {ok,detail,output:format(value)};
            } while (!expired);
          };
          try { return await Promise.race([deadline, execute()]); }
          catch (e) {
            return {ok:false,detail:'脚本执行失败',output:String(e?.message ?? e).slice(0,4000)};
          } finally { clearTimeout(timer); }
        })(async () => {
        \#(body)
        });
        """#
    }

    // 常规 DOM 测试通过 callAsyncJavaScript(arguments:) 传递参数，始终在 .defaultClient 世界中执行。
    static let run = #"""
    const {errors, warnings, log} = globalThis.__previewNotes;
    const checks = [];
    const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
    const compact = (s, n) => String(s || '').slice(0, 2*n).replace(/\s+/g, ' ').trim().slice(0, n);
    const displayed = el => {
      for (let node = el; node; node = node.parentElement) {
        const css = getComputedStyle(node);
        if (css.display === 'none' || css.visibility !== 'visible' || Number(css.opacity) === 0) return false;
      }
      return true;
    };
    // Inspect the portion left after viewport and ancestor clipping. A DOM click can
    // bypass an overlay entirely, so first require a real hit inside the target.
    const hit = (el, rect, click=false) => {
      if (!displayed(el)) return false;
      let l=Math.max(0,rect.left), r=Math.min(innerWidth,rect.right);
      let t=Math.max(0,rect.top), b=Math.min(innerHeight,rect.bottom);
      for (let a=el.parentElement; a && a!==document.documentElement; a=a.parentElement) {
        const css=getComputedStyle(a);
        if (css.overflowX==='visible' && css.overflowY==='visible') continue;
        const bounds=a.getBoundingClientRect();
        if (css.overflowX!=='visible') {l=Math.max(l,bounds.left);r=Math.min(r,bounds.right);}
        if (css.overflowY!=='visible') {t=Math.max(t,bounds.top);b=Math.min(b,bounds.bottom);}
      }
      if (l>=r || t>=b) return false;
      const passive=!click && getComputedStyle(el).pointerEvents==='none';
      for (const dx of [.5,.12,.88]) for (const dy of [.5,.12,.88]) {
        const top=document.elementFromPoint(l+(r-l)*dx,t+(b-t)*dy);
        if (top && (el.contains(top) || (passive && top.contains(el)))) return true;
      }
      return false;
    };
    const visible = (el,click=false) => Array.from(el.getClientRects()).slice(0,40).some(r=>hit(el,r,click));
    const disabled = el => el.matches(':disabled') || !!el.closest('[aria-disabled="true"],[inert]');
    const interactive = el => !disabled(el) && !el.matches('input[type="file"]') &&
      getComputedStyle(el).pointerEvents !== 'none' && visible(el,true);
    // 仅检查固定的布局、绘制属性和少量子节点标识。避免返回源码、资源地址、表单值或自定义属性。
    const identity = el => {
      const label = value => value && /^[\p{L}\p{N}_-]{1,48}$/u.test(value) ? value : '';
      const classes = (el.getAttribute('class') || '').slice(0,180).split(/\s+/).map(label).filter(Boolean).slice(0,4);
      return {tag:label(el.localName), id:label(el.getAttribute('id')), classes};
    };
    const inspect = (el, matches) => {
      const bounds=el.getBoundingClientRect(), rect={}, style={}, children=[];
      for (const key of ['x','y','width','height']) rect[key]=Math.round(bounds[key]*10)/10;
      const css=getComputedStyle(el);
      for (const key of ['display','visibility','opacity','pointerEvents','position','zIndex','overflowX','overflowY',
                         'boxSizing','margin','padding','gap','fontSize','fontWeight','lineHeight','color','backgroundColor'])
        style[key]=compact(css[key],64);
      for (let child=el.firstElementChild, n=0; child && n++<128 && children.length<6; child=child.nextElementSibling)
        if (!child.matches('script,style,template,noscript,link,meta')) children.push(identity(child));
      const result = {...identity(el), matches, visible:visible(el), rect, style, children,
                      childCount:el.childElementCount, clientWidth:el.clientWidth, clientHeight:el.clientHeight,
                      scrollWidth:el.scrollWidth, scrollHeight:el.scrollHeight, disabled:disabled(el)};
      if (el.matches('input[type="checkbox"],input[type="radio"]')) result.checked=el.checked;
      const left=Math.max(0,bounds.left), right=Math.min(innerWidth,bounds.right);
      const top=Math.max(0,bounds.top), bottom=Math.min(innerHeight,bounds.bottom);
      if (left<right && top<bottom && displayed(el) && css.pointerEvents!=='none') {
        const center=document.elementFromPoint((left+right)/2,(top+bottom)/2);
        if (center && !el.contains(center) && !center.contains(el)) result.centerCoveredBy=identity(center);
      }
      return result;
    };
    // 合成的 DOM 按键只供页面事件处理器使用，不触发系统快捷键或模拟浏览器默认行为。
    const press = (el, name) => {
      const key = name === 'Space' ? ' ' : name;
      const code = key === ' ' ? 'Space' : /^[a-z]$/i.test(key) ? 'Key'+key.toUpperCase()
        : /^\d$/.test(key) ? 'Digit'+key : key.length>1 ? key : '';
      const init={key,code,shiftKey:/^[A-Z]$/.test(key),bubbles:true,cancelable:true,composed:true};
      for (const kind of ['keydown','keyup']) el.dispatchEvent(new KeyboardEvent(kind, init));
    };
    const hasVisibleText = (el, needle) => {
      if (!displayed(el)) return false;
      const needleNorm = String(needle || '').replace(/\s+/g, ' ').trim();
      const keepLen = Math.max(needle.length * 3, needleNorm.length * 3, 256);
      const walker=document.createTreeWalker(el,NodeFilter.SHOW_TEXT), range=new Range();
      let joined='', joinedSpaced='', count=0, node;
      while ((node=walker.nextNode()) && ++count<=8000) {
        const text=node.nodeValue;
        if (!text.trim() || !node.parentElement || node.parentElement.closest('script,style,template,noscript')) continue;
        // A text assertion on <body> must not succeed on text from an inactive slide.
        range.selectNodeContents(node);
        if (!Array.from(range.getClientRects()).slice(0,60).some(rect=>hit(node.parentElement,rect))) continue;
        joined += text;
        joinedSpaced += (joinedSpaced ? ' ' : '') + text;
        if (joined.includes(needle) || joined.replace(/\s+/g,' ').includes(needleNorm) ||
            joinedSpaced.replace(/\s+/g,' ').includes(needleNorm)) return true;
        if (joined.length > keepLen * 2) joined = joined.slice(-keepLen);
        if (joinedSpaced.length > keepLen * 2) joinedSpaced = joinedSpaced.slice(-keepLen);
      }
      return false;
    };
    // DSH 的引用随测试文档和每次操作失效。每次按名称操作前在同一时刻重新取快照，
    // 不把旧文档的 epoch 或 ref 当作下一次独立 run_browser 的输入。
    const dshAction = action => {
      const browser=globalThis.__dshBrowser;
      if (!browser) return {ok:false,detail:'无法加载 DSH DOM 适配器'};
      const snap=browser.read({maxBytes:65536});
      if (snap.error) return {ok:false,detail:snap.error};
      if (action.op==='read') {
        const list=[];
        for (const {role,name,state,sensitive} of snap.elements) {
          const {options,context, ...status}=state;
          const row={role,name,...status,...(sensitive ? {sensitive:true} : {}),
                     ...(options ? {options:options.map(o=>o.name)} : {})};
          list.push(row);
          if (JSON.stringify(list).length>3990) { list.pop(); break; }
        }
        return {ok:true,output:JSON.stringify(list),detail:'DSH 已读取 '+list.length+' 个控件'+
                (snap.truncated || list.length<snap.elements.length ? '（已截断）' : '')};
      }
      const matches=snap.elements.filter(el=>el.role===action.role && el.name===action.name);
      if(matches.length!==1)return {ok:false,detail:'DSH 匹配到 '+matches.length+' 个控件，请用 read 核对或改用 CSS 选择器'};
      const el=matches[0], request={kind:action.op,ref:el.ref,epoch:snap.epoch};
      if(action.op==='fill') request.value=action.value;
      if(action.op==='select') {
        const options=(el.state.options||[]).filter(o=>o.name===action.value);
        if(options.length!==1)return {ok:false,detail:'下拉选项名称未匹配或重名'};
        request.value=options[0].ref;
      }
      if(action.op==='press') request.key=action.key;
      if(action.op==='scroll') request.direction=action.direction;
      const response=browser.act(request);
      return {ok:!!response.ok,detail:response.ok ? 'DSH 已派发 '+action.op+' · '+el.name : 'DSH '+response.error};
    };
    // 截图只覆盖当前视口。独立核对已排版的整页（含滚动区外），不把题库
    // 源码里能解析的公式、隐藏的答案或 KaTeX 的 MathML 注解当成页面输出。
    const mathProblems = () => {
      const root = document.body || document.documentElement;
      const found = [];
      const ignore = 'script,style,template,noscript,code,pre,kbd,samp,textarea,input,select,[contenteditable]:not([contenteditable="false"]),[data-no-math],[hidden],[aria-hidden="true"]';
      const add = (node, reason, sample) => {
        if (found.length >= 6 || node.closest(ignore) || !displayed(node) || !node.getClientRects().length) return;
        const id = node.id && /^[\p{L}\p{N}_-]{1,48}$/u.test(node.id) ? '#' + node.id : '';
        const cls = Array.from(node.classList).filter(c => /^[\p{L}\p{N}_-]{1,30}$/u.test(c)).slice(0,2);
        const selector = id || [node.localName, ...cls].join('.');
        found.push({selector, reason, sample: compact(sample, 72)});
      };
      for (const node of root.querySelectorAll('.katex-error,.MathJax_Error,mjx-merror,merror,[data-mjx-error]')) {
        add(node, '公式排版报错', node.getAttribute('title') || node.textContent);
        if (found.length >= 6) return found;
      }
      // 识别有明确边界的 TeX。孤立货币、模板变量、路径和普通斜线不是公式。
      const delimiters = /(?<!\\)(?:\$\$[^$]{1,2000}\$\$|\\\(.{1,1000}?\\\)|\\\[[\s\S]{1,2000}?\\\])/;
      const inline = /(?<![\\$])\$(?![\s{$])(?=[^$\n]{0,600}[a-zA-Z\\^_+=])[^$\n]{1,600}(?<![\s\\])\$(?![$\d])/;
      const command = /\\(?:[dt]?frac|sqrt|overline|underline|hspace|binom|begin|mathbb|mathbf)\s*[{[]|\\(?:complement|emptyset|varnothing|therefore|because)(?![A-Za-z])/;
      const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
      for (let n; (n = walk.nextNode()) && found.length < 6;) {
        const v = n.nodeValue || '', p = n.parentElement;
        if (!p || !/[$\\]/.test(v) || p.closest(ignore + ',.katex,.MathJax,mjx-container,math,svg')) continue;
        const hit = v.match(delimiters) || v.match(inline) || v.match(command);
        if (!hit) continue;
        // 不误报正文中专门用于说明输入格式的裸命令示例。
        if (hit[0][0] === '\\' && /^(?:输入示例|输入格式|示例|例如|格式示例)[：:\s]*$/.test(v.slice(0,hit.index).trim())) continue;
        add(p, '公式源码未排版', v.slice(Math.max(0,hit.index-16),hit.index+68));
      }
      return found;
    };
    const settledMathProblems = async () => {
      let found = mathProblems();
      // 给异步题库和离屏 WebKit 的 MutationObserver 留出排版时间，正常页无额外等待。
      for (const ms of [60, 140, 260]) {
        if (!found.length) break;
        await delay(ms);
        found = mathProblems();
      }
      return found;
    };
    if (firstGroup) {
      await delay(80);
      if (!lastGroup || actions.length) globalThis.__previewNotes.initialMathProblems = await settledMathProblems();
    }
    if (firstGroup && startPage>0) {
      const slides=document.querySelectorAll('.slide,section[data-slide],[data-slide-index]');
      const ok=!!slides[startPage-1]?.matches('.is-active,.active,[aria-current="page"]');
      checks.push({ok,detail:(ok?'已定位至第 ':'无法自动定位至第 ')+startPage+' 页'});
    }
    for (const action of actions) {
      if (action.op==='read'||action.role) {
        const item=dshAction(action);
        checks.push({op:action.op, ...item});
        if (item.ok && action.op!=='read') await delay(60);
        continue;
      }
      const name = compact(action.selector, 96);
      const check = (ok, detail, element) => checks.push({
        op:action.op, ok:!!ok, detail:compact(detail,220), ...(element ? {element} : {})
      });
      if (action.op === 'wait') {
        await delay(action.ms);
        check(true, '已等待 ' + action.ms + ' 毫秒');
        continue;
      }
      let el, matches;
      try {
        if (action.op === 'inspect') {
          const list = document.querySelectorAll(action.selector);
          el = list[0]; matches = list.length;
        } else el = document.querySelector(action.selector);
      }
      catch { check(false, '选择器无效：' + name); continue; }
      if (!el) { check(false, '没有找到 ' + name); continue; }
      if (['click','fill','select','check','drag'].includes(action.op) && !interactive(el)) {
        check(false, name + (action.op==='click' ? ' 不可点击' : ' 已禁用、不可见或被遮挡'));
        continue;
      }
      switch (action.op) {
        case 'drag': {
          const rect=el.getBoundingClientRect();
          const point=(x,y)=>[rect.left+x*Math.max(0,rect.width-.01),rect.top+y*Math.max(0,rect.height-.01)];
          const [x,y]=point(action.x,action.y),[endX,endY]=point(action.toX,action.toY);
          const start=document.elementFromPoint(x,y);
          if (!start || !el.contains(start) || endX<0 || endY<0 || endX>=innerWidth || endY>=innerHeight) {
            check(false,name+' 拖动起点被遮挡或目标坐标超出视口');break;
          }
          // 为监听元素自身及冒泡到 document 的课件同时派发事件。按压被取消时不再兼发鼠标事件。
          let mouse=true;
          for (let i=0; i<=13; i++) {
            const t=Math.min(i,12)/12, kind=i===0?'down':i===13?'up':'move';
            const params={view:window,bubbles:true,cancelable:true,composed:true,
              clientX:x+(endX-x)*t,clientY:y+(endY-y)*t,buttons:i===13?0:1,button:0};
            const accepted=start.dispatchEvent(new PointerEvent('pointer'+kind,
              {...params,button:kind==='move'?-1:0,pointerId:1,pointerType:'mouse',isPrimary:true,pressure:i===13?0:.5}));
            if (i===0&&!accepted) mouse=false;
            if (mouse) start.dispatchEvent(new MouseEvent('mouse'+kind,params));
            if (!start.isConnected) break;
            await delay(12);
          }
          check(start.isConnected,name+(start.isConnected?' 已派发拖动事件':' 拖动时目标被替换'));
          break;
        }
        case 'exists': check(true, '已找到 ' + name); break;
        case 'inspect': {
          const info=inspect(el, matches), {x,y,width,height}=info.rect;
          const cover=info.centerCoveredBy;
          check(true, name+' 匹配 '+matches+' 个，首个 '+info.tag+' '+width+'×'+height+' @ '+x+','+y+
            (info.visible ? ' 可见' : ' 不可见')+'，display='+info.style.display+
            (cover ? '，中心命中 '+cover.tag+(cover.id ? '#'+cover.id : '') : ''), info);
          break;
        }
        case 'visible': {
          const ok = visible(el);
          check(ok, name + (ok ? ' 在视口内可见' : ' 当前不可见'));
          break;
        }
        case 'text': {
          const ok = hasVisibleText(el,action.text);
          check(ok, name + (ok ? ' 包含文字：' : ' 未找到文字：') + compact(action.text, 88));
          break;
        }
        case 'click': {
          if (typeof el.click === 'function') el.click();
          else el.dispatchEvent(new MouseEvent('click', {bubbles:true, cancelable:true}));
          check(true, '已点击 ' + name);
          await delay(60);
          break;
        }
        case 'scroll': {
          el.scrollIntoView({behavior:'instant',block:'center',inline:'nearest'});
          await delay(60);
          const ok=visible(el);
          check(ok, name+(ok ? ' 已滚入视口' : ' 滚动后仍不可见'));
          break;
        }
        case 'press': {
          if (disabled(el) || el.matches('input[type="file"],input[type="password"]') ||
              (el!==document.body && !visible(el))) {
            check(false,name+' 不能接收按键');
            break;
          }
          el.focus?.({preventScroll:true});
          press(el,action.key);
          check(true,'已向 '+name+' 派发按键 '+action.key);
          await delay(60);
          break;
        }
        case 'check': {
          if (!el.matches('input[type="checkbox"],input[type="radio"]') || (el.type==='radio' && !action.checked)) {
            check(false,name+' 需要复选框，单选框仅能选中');
            break;
          }
          if (el.checked !== action.checked) el.click();
          const ok=el.checked===action.checked && !el.indeterminate;
          check(ok,name+(ok ? (action.checked ? ' 已选中' : ' 已取消勾选') : ' 未达到指定勾选状态'));
          await delay(60);
          break;
        }
        case 'fill':
        case 'select': {
          const select=action.op==='select', textarea=el instanceof HTMLTextAreaElement;
          const allowed=textarea || (el instanceof HTMLInputElement &&
            ['text','search','url','tel','email','number','range'].includes(el.type));
          if (select ? !(el instanceof HTMLSelectElement) : !allowed || el.readOnly || el.matches('[aria-readonly="true"]')) {
            check(false,name+(select ? ' 不是下拉列表' : ' 需要可编辑的文本、数字或范围输入框'));
            break;
          }
          const value=textarea ? action.value.replace(/\r\n?/g,'\n') : action.value;
          let option;
          if (select) {
            option=Array.prototype.find.call(el.options, o=>o.value===value && !o.matches(':disabled,[hidden]') &&
                                                !o.closest('optgroup[disabled],optgroup[hidden]'));
            if (!option) { check(false,name+' 找不到可用的选项'); break; }
          } else if (el.maxLength>=0 && value.length>el.maxLength) {
            check(false,name+' 超过输入框长度上限'); break;
          }
          el.focus({preventScroll:true});
          const previous=el.value, changed=select ? el.selectedIndex!==option.index || el.selectedOptions.length>1 : previous!==value;
          const textInput=!select && !['number','range'].includes(el.type);
          const init={bubbles:true,composed:true,inputType:'insertReplacementText',data:value};
          if (changed && textInput && !el.dispatchEvent(new InputEvent('beforeinput',{...init,cancelable:true}))) {
            check(false,name+' 的输入被页面取消'); break;
          }
          if (select) el.selectedIndex=option.index;
          else {
            el.value=value;
            if (el.value!==value) {
              el.value=previous;
              check(false,name+' 不接受该输入值'); break;
            }
          }
          if (changed) {
            const event=textInput ? new InputEvent('input',init) : new Event('input',init);
            el.dispatchEvent(event);
            el.dispatchEvent(new Event('change',{bubbles:true}));
          }
          const ok=el.value===value;
          check(ok,name+(ok ? (select ? ' 已选择选项' : ' 已填写') : ' 页面未保留指定值'));
          await delay(60);
          break;
        }
      }
    }
    if (!lastGroup) return {checks};
    await delay(40);
    const mathIssues = await settledMathProblems();
    for (const issue of globalThis.__previewNotes.initialMathProblems || []) {
      if (!mathIssues.some(i => i.selector === issue.selector && i.sample === issue.sample)) mathIssues.push(issue);
    }
    const doc = document.documentElement;
    const width = Math.round(innerWidth), height = Math.round(innerHeight);
    const contentWidth = Math.max(doc.scrollWidth, document.body?.scrollWidth || 0);
    if (contentWidth > width + 2) log(warnings, '页面横向溢出 ' + (contentWidth - width) + ' 像素。');
    // 固定工具栏可越过视口，文档的 scrollWidth 仍然与视口等宽。
    const buttons = document.querySelectorAll('button,[role="button"]');
    let offscreenButtons = 0;
    for (let i = 0; i < Math.min(buttons.length, 256); i++) {
      const button = buttons[i], rect = button.getBoundingClientRect();
      if (!rect.width || !rect.height || rect.bottom <= 0 || rect.top >= height ||
          (rect.left < width && rect.right > 0) || button.closest('[aria-hidden="true"], [inert]') || !displayed(button)) continue;
      for (let node = button; node; node = node.parentElement) {
        if (getComputedStyle(node).position !== 'fixed') continue;
        const panel = node.getBoundingClientRect();
        // 整个抽屉都移出窗口时是收起状态；只报告仍在屏幕上的工具栏中越界的按钮。
        if (node === button || (panel.right > 0 && panel.left < width && panel.bottom > 0 && panel.top < height)) {
          offscreenButtons++;
        }
        break;
      }
    }
    if (offscreenButtons) log(warnings, offscreenButtons + ' 个固定按钮超出横向视口，无法直接点击。');
    const images = document.images;
    let failedImages = 0;
    for (let i = 0; i < Math.min(512, images.length); i++) {
      const image = images[i];
      if (image.complete && !image.naturalWidth && (image.hasAttribute('src') || image.hasAttribute('srcset'))) failedImages++;
    }
    if (failedImages) log(warnings, failedImages + ' 张图片未加载，请在单文件中嵌入图片数据。');
    if (images.length > 512) log(warnings, '已检查前 512 张图片。');
    const count = selector => document.querySelectorAll(selector).length;
    const structure = {
      elements:count('*'), headings:count('h1,h2,h3,h4,h5,h6'), buttons:buttons.length, offscreenButtons,
      images:images.length, failedImages, canvases:count('canvas'), svg:count('svg'), scripts:count('script'),
      slides:count('.slide,[data-slide-index],section[data-slide]'), contentWidth,
      contentHeight:Math.max(doc.scrollHeight, document.body?.scrollHeight || 0)
    };
    if (structure.elements > 20000) log(warnings, '页面节点较多，可能影响交互速度。');
    const text = compact(document.body?.innerText, 2400);
    const title = compact(document.title, 180);
    const isBlank = !text && !structure.images && !structure.canvases && !structure.svg;
    if (isBlank) log(warnings, '页面中没有可见正文或图形。');

    // 量化视觉探针：重叠碰撞、过小字号、Emoji 图标泄漏、原始 ASCII 数学符号泄漏
    const overlaps = [], tinyFonts = [], emojiLeaks = [], asciiMathLeaks = [];
    const selectorOf = node => {
      if (!node || node.nodeType !== 1) return '';
      const id = node.getAttribute?.('id');
      if (id && /^[\p{L}\p{N}_-]{1,48}$/u.test(id)) return '#' + id;
      const cls = (node.getAttribute?.('class') || '').trim().split(/\s+/).filter(c => /^[\p{L}\p{N}_-]{1,32}$/u.test(c)).slice(0, 2).join('.');
      return node.localName + (cls ? '.' + cls : '');
    };
    const isVisibleInViewport = node => {
      if (!node || !displayed(node) || node.closest('[hidden],[aria-hidden="true"],script,style,noscript,template')) return false;
      const r = node.getBoundingClientRect();
      return r.width > 1 && r.height > 1 && r.bottom > 0 && r.top < height && r.right > 0 && r.left < width;
    };
    // 1. 元素重叠碰撞扫描（仅检查彼此无包含关系的可见文字/控件/公式块）
    const boxNodes = [];
    for (const node of Array.from(document.querySelectorAll('h1,h2,h3,h4,p,button,a[href],[role="button"],.m-frac,.katex,svg,canvas,img,label')).slice(0, 320)) {
      if (!isVisibleInViewport(node)) continue;
      const css = getComputedStyle(node);
      if (css.pointerEvents === 'none' && /^(svg|div|span)$/.test(node.localName)) continue;
      if (node.closest('svg') && node.localName !== 'svg') continue;
      const r = node.getBoundingClientRect();
      if (r.width >= width * 0.96 && r.height >= height * 0.85) continue;
      if (node.matches('p,h1,h2,h3,h4,label') && !(node.textContent || '').trim()) continue;
      boxNodes.push({node, r, area: r.width * r.height, sel: selectorOf(node)});
    }
    for (let i = 0; i < boxNodes.length && overlaps.length < 8; i++) {
      const a = boxNodes[i];
      for (let j = i + 1; j < boxNodes.length && overlaps.length < 8; j++) {
        const b = boxNodes[j];
        if (a.node.contains(b.node) || b.node.contains(a.node)) continue;
        const ix = Math.min(a.r.right, b.r.right) - Math.max(a.r.left, b.r.left);
        const iy = Math.min(a.r.bottom, b.r.bottom) - Math.max(a.r.top, b.r.top);
        if (ix <= 6 || iy <= 6) continue;
        const ratio = (ix * iy) / Math.max(1, Math.min(a.area, b.area));
        if (ratio > 0.2) {
          overlaps.push({a: a.sel, b: b.sel, overlapPx: Math.round(ix) + '×' + Math.round(iy)});
        }
      }
    }
    // 2. 过小字号扫描（< 11px，跳过上下标与数学公式内部小字）
    for (const node of Array.from(document.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,span,a,button,td,th,label,figcaption')).slice(0, 500)) {
      if (tinyFonts.length >= 8) break;
      if (!isVisibleInViewport(node)) continue;
      if (node.matches('sub,sup,.m-sup,.m-sub') || node.closest('sub,sup,.m-sup,.m-sub,.katex,.MathJax,math,svg')) continue;
      let directText = '';
      for (let c = node.firstChild; c; c = c.nextSibling) if (c.nodeType === 3) directText += c.nodeValue;
      if (!directText.trim()) continue;
      const fs = parseFloat(getComputedStyle(node).fontSize);
      if (Number.isFinite(fs) && fs > 0 && fs < 11) {
        tinyFonts.push({selector: selectorOf(node), fontSize: Math.round(fs * 10) / 10, sample: compact(directText, 30)});
      }
    }
    // 3. Emoji 图标泄漏与原始 ASCII 数学符号扫描
    const emojiRe = /[\u{1F300}-\u{1FAFF}\u{2600}-\u{26FF}\u{2700}-\u{27BF}\u{1F1E6}-\u{1F1FF}]/u;
    const safePictographs = /^[\u2600-\u2604\u260E\u2713\u2714\u2715\u2716\u2717\u2718\u2726\u2727\u2736\u2744]$/;
    const asciiPowerRe = /(?<![A-Za-z0-9_])(?:[0-9]+|[a-zA-Z])\^(?:\{[^}]+\}|\([^)]+\)|-?[0-9a-zA-Z]+)/;
    const asciiOpRe = /(?:<=|>=|!=|<==>)/;
    const asciiLogRe = /\blog_?2\s*[a-zA-Z0-9(]/;
    const asciiFracRe = /(?<![0-9A-Za-z_:/.-])(?:\d+\/\d+[a-zA-Z]?|[A-Z]{2}\/[A-Z]{2})(?![0-9A-Za-z_/.])/;
    const nonMathSlash = /^(?:I\/O|A\/B|OS\/2|24\/7|7\/24|\d{4}\/\d{1,2}|\d{1,2}\/\d{2,4})$/i;
    const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT);
    let tnode, scanned = 0;
    while ((tnode = walker.nextNode()) && ++scanned <= 4000 && (emojiLeaks.length < 8 || asciiMathLeaks.length < 8)) {
      const val = tnode.nodeValue || '';
      if (!val.trim()) continue;
      const parent = tnode.parentElement;
      if (!parent || !isVisibleInViewport(parent) || parent.closest('script,style,noscript,template,code,pre,kbd,samp')) continue;
      if (emojiLeaks.length < 8) {
        const em = val.match(emojiRe);
        if (em && !safePictographs.test(em[0])) {
          emojiLeaks.push({selector: selectorOf(parent), emoji: em[0], sample: compact(val, 40)});
        }
      }
      if (asciiMathLeaks.length < 8 && !parent.closest('.katex,.MathJax,math')) {
        const cleaned = val.replace(/https?:\/\/\S+/gi, '').replace(/\b\d{4}\/\d{1,2}\/\d{1,2}\b/g, '');
        let hit = cleaned.match(asciiPowerRe) || cleaned.match(asciiOpRe) || cleaned.match(asciiLogRe);
        if (!hit) {
          const fm = cleaned.match(asciiFracRe);
          if (fm && !nonMathSlash.test(fm[0]) && !parent.closest('.page-num,.pagination,.counter,[data-page-counter]')) {
            hit = fm;
          }
        }
        if (hit) {
          asciiMathLeaks.push({selector: selectorOf(parent), match: hit[0], sample: compact(val, 48)});
        }
      }
    }
    const visualIssues = [];
    const visualWarnings = [];
    const overflowPx = Math.max(0, contentWidth - width);
    // 明确的公式错误阻断验收，普通 ASCII 写法仍只提醒。
    if (mathIssues.length) {
      const m = mathIssues[0];
      visualIssues.push(m.reason + '（' + m.selector + '）「' + m.sample + '」。请检查本地数学运行时、转义与动态内容的排版，再复查实际页面。');
    }
    if (isBlank) visualIssues.push('页面白屏，无可见内容或图形');
    if (failedImages > 0) visualIssues.push(failedImages + ' 张图片未加载');
    if (overflowPx > 24) visualIssues.push('页面严重横向溢出 ' + overflowPx + 'px');
    else if (overflowPx > 4) visualWarnings.push('页面轻微横向溢出 ' + overflowPx + 'px');
    if (offscreenButtons > 0) visualWarnings.push(offscreenButtons + ' 个固定按钮超出横向视口');
    if (overlaps.length > 0) visualWarnings.push('检测到 ' + overlaps.length + ' 处元素可能重叠（' + overlaps[0].a + ' 与 ' + overlaps[0].b + '）');
    if (tinyFonts.some(f => f.fontSize < 10) || tinyFonts.length >= 2) visualWarnings.push('检测到 ' + tinyFonts.length + ' 处较小字号（<11px）');
    if (emojiLeaks.length > 0) visualWarnings.push('检测到 ' + emojiLeaks.length + ' 处 Emoji 图标（建议改用线性 SVG）');
    if (asciiMathLeaks.length > 0) visualWarnings.push('检测到 ' + asciiMathLeaks.length + ' 处原始 ASCII 数学符号（如 ' + asciiMathLeaks[0].match + '）');
    for (const issue of visualIssues) log(warnings, issue);
    for (const hint of visualWarnings) log(warnings, hint);
    const visualOk = visualIssues.length === 0;
    const visualAudit = {overflowPx, offscreenButtons, failedImages, blank: isBlank, overlaps, tinyFonts, emojiLeaks, asciiMathLeaks, mathIssues};
    return {ok: !errors.length && checks.every(c => c.ok), visualOk, visualIssues, visualWarnings, visualAudit,
            title, errors, warnings, checks, text, width, height, structure};
    """#
}
