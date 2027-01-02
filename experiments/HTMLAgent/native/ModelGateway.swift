import Foundation

typealias ModelProgress = @MainActor @Sendable (_ outputBytes: Int, _ firstOutputMS: Int) -> Void

// 只有请求模型的桥接入口可以将超时交给当前步骤处置。不要依靠本地化文案匹配，
// 也不将网络异常、提示词或工具片段作为诊断透传给网页。
enum ModelTimeoutPhase: String {
    case first, stall, duration, transport

    var bridgeResponse: [String: String] {
        ["modelError": "timeout", "phase": rawValue]
    }
}

// 仅可信编辑器可配置服务。每次模型请求只从编辑器接收 JSON 正文，地址和认证头由原生端补齐。
@MainActor
final class ModelGateway: NSObject {
    private struct TransferKey: Hashable {
        let runID: String
        let requestID: String
    }

    private var configuration: ModelConfiguration?
    // 支持同一 runID 下按 requestID 并发隔离（供并行 Critic / send_parallel 使用）；未传或重复 requestID 仍拒绝并发。
    private var modelTransfers: [TransferKey: ModelTransfer] = [:]
    private var retrySleeps: [TransferKey: Task<Void, Error>] = [:]
    private var activeRunRequests: [String: Int] = [:]
    private var runGenerations: [String: UInt64] = [:]
    private var globalGeneration: UInt64 = 0
    var trackedRunGenerationCountForTest: Int { runGenerations.count }
    private let catalogTransfer = ModelTransfer()
    private var discoveryID:String?
    private let testProtocol: URLProtocol.Type?
    private let responseLimit: Int
    private let firstOutputTimeout: TimeInterval
    private let streamStallTimeout: TimeInterval
    private let maxRequestDuration: TimeInterval
    private let cancelGraceTimeout: TimeInterval
    private let testRetryDelays: [Duration]?

    override init() {
        testProtocol = nil
        responseLimit = 8 * 1024 * 1024
        firstOutputTimeout = 120
        streamStallTimeout = 60
        maxRequestDuration = 600
        cancelGraceTimeout = 2.0
        testRetryDelays = nil
        super.init()
    }

    // 仅原生测试可传入拦截全部请求的模拟协议与自定义停滞超时，不通过网页开放。
    init(testProtocol: URLProtocol.Type, responseLimit: Int = 8 * 1024 * 1024,
         firstOutputTimeout: TimeInterval = 120, streamStallTimeout: TimeInterval = 60,
         maxRequestDuration: TimeInterval = 600, cancelGraceTimeout: TimeInterval = 2.0,
         retryDelays: [Duration]? = nil) {
        self.testProtocol = testProtocol
        self.responseLimit = responseLimit
        self.firstOutputTimeout = firstOutputTimeout
        self.streamStallTimeout = streamStallTimeout
        self.maxRequestDuration = maxRequestDuration
        self.cancelGraceTimeout = cancelGraceTimeout
        self.testRetryDelays = retryDelays
        super.init()
    }

    // 仅复制已验证的值类型配置。新任务使用独立的请求与取消状态，不再读取全局连接。
    func snapshotForRun() -> ModelGateway? {
        guard let configuration else { return nil }
        let copy = makeSibling()
        copy.configuration = configuration
        return copy
    }

    func makeSibling() -> ModelGateway {
        testProtocol.map {
            ModelGateway(testProtocol: $0, responseLimit: responseLimit,
                         firstOutputTimeout: firstOutputTimeout, streamStallTimeout: streamStallTimeout,
                         maxRequestDuration: maxRequestDuration, cancelGraceTimeout: cancelGraceTimeout,
                         retryDelays: testRetryDelays)
        } ?? ModelGateway()
    }

    func configure(_ config:[String:Any], beforeCommit: (ModelConfiguration) throws -> Void = { _ in }) throws -> [String:Any] {
        let next=try ModelConfiguration(config,previous:configuration)
        // 保留现有连接，直到本机保存或移除成功。
        try beforeCommit(next)
        cancel()
        stopDiscovery()
        configuration=next
        return next.fields
    }

    func request(_ params:[String:Any], display: ModelDisplay? = nil, showThoughts: Bool = true,
                 showAnswer: Bool = true, progress: ModelProgress? = nil) async throws -> [String:Any] {
        guard let configuration else {throw ModelGatewayError.notConfigured}
        guard params.keys.allSatisfy({ $0=="body" || $0=="runID" || $0=="requestID" }),
              let text=params["body"] as? String else {throw ModelGatewayError.body}
        let runID:String
        if let value=params["runID"] {
            guard let id=value as? String, id.count<=160,
                  !id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw ModelGatewayError.body}
            runID=id
        } else {runID=""}
        let requestID:String
        if let value=params["requestID"] {
            guard let id=value as? String, id.count<=160,
                  !id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw ModelGatewayError.body}
            requestID=id
        } else {requestID=""}
        let key = TransferKey(runID: runID, requestID: requestID)
        guard modelTransfers[key] == nil, retrySleeps[key] == nil else { throw ModelGatewayError.busy }
        let request=try configuration.makeRequest(text)
        let retryDelays: [Duration] = testRetryDelays ?? (testProtocol != nil ? [.milliseconds(10), .milliseconds(20)] : [.milliseconds(1200), .milliseconds(2800)])
        activeRunRequests[runID, default: 0] += 1
        defer {
            let remaining = (activeRunRequests[runID] ?? 1) - 1
            if remaining <= 0 {
                activeRunRequests.removeValue(forKey: runID)
                runGenerations.removeValue(forKey: runID)
            } else {
                activeRunRequests[runID] = remaining
            }
        }
        let startRunGen = runGenerations[runID] ?? 0
        let startGlobalGen = globalGeneration
        var attempt = 0
        while true {
            guard !Task.isCancelled, self.configuration != nil,
                  (runGenerations[runID] ?? 0) == startRunGen,
                  globalGeneration == startGlobalGen else { throw ModelGatewayError.cancelled }
            let transfer=ModelTransfer()
            modelTransfers[key]=transfer
            var emittedOutput = false
            let trackedProgress: ModelProgress = { bytes, first in
                if bytes > 0 { emittedOutput = true }
                progress?(bytes, first)
            }
            let result: ModelReply
            do {
                result = try await transfer.fetch(request, key: configuration.service.key,
                                                  testProtocol: testProtocol, limit: responseLimit,
                                                  provider: configuration.service.provider,
                                                  display: display, showThoughts: showThoughts,
                                                  showAnswer: showAnswer,
                                                  firstOutputTimeout: firstOutputTimeout,
                                                  streamStallTimeout: streamStallTimeout,
                                                  maxRequestDuration: maxRequestDuration,
                                                  cancelGraceTimeout: cancelGraceTimeout,
                                                  progress: trackedProgress)
            } catch {
                // 超时回调和用户停止/切换连接可能同时发生，已撤销的任务不能触发恢复。
                let stillActive = modelTransfers[key] === transfer
                if stillActive { modelTransfers[key] = nil }
                guard stillActive, !Task.isCancelled, (runGenerations[runID] ?? 0) == startRunGen,
                      globalGeneration == startGlobalGen else { throw ModelGatewayError.cancelled }
                throw error
            }
            let stillActive = modelTransfers[key] === transfer
            if stillActive { modelTransfers[key] = nil }
            guard stillActive,
                  (runGenerations[runID] ?? 0) == startRunGen,
                  globalGeneration == startGlobalGen else { throw ModelGatewayError.cancelled }
            let retryableStatus = result.status == 429 || (500...599).contains(result.status)
            if retryableStatus && !emittedOutput && attempt < retryDelays.count {
                var delay = retryDelays[attempt]
                if testProtocol == nil, let retryAfter = result.retryAfterSeconds, retryAfter > 0 {
                    delay = .milliseconds(Int(min(retryAfter, 10.0) * 1000))
                }
                attempt += 1
                let sleepDuration = delay
                let sleepTask = Task { try await Task.sleep(for: sleepDuration) }
                retrySleeps[key] = sleepTask
                defer { if retrySleeps[key] == sleepTask { retrySleeps[key] = nil } }
                do {
                    try await withTaskCancellationHandler {
                        try await sleepTask.value
                    } onCancel: {
                        sleepTask.cancel()
                    }
                } catch { throw ModelGatewayError.cancelled }
                guard !Task.isCancelled, self.configuration != nil,
                      (runGenerations[runID] ?? 0) == startRunGen,
                      globalGeneration == startGlobalGen else { throw ModelGatewayError.cancelled }
                continue
            }
            return ["status": result.status, "body": result.body]
        }
    }

    // Listing is a separate, cancellable GET. It never commits credentials or sends lesson data.
    func discover(_ params:[String:Any]) async throws -> [String:Any] {
        guard let id=params["id"] as? String,!id.isEmpty,id.count<=80 else {throw ModelGatewayError.configuration}
        let initial=try ModelConnection(params,previous:configuration?.service)
        stopDiscovery()
        discoveryID=id
        defer {if discoveryID==id {discoveryID=nil}}
        if let deployment=initial.explicitDeployment {
            return ["models":[["id":deployment,"label":"地址中已指定部署","tools":"unknown"]],
                    "service":initial.fields,"fixed":true,"skipped":0,"partial":false]
        }
        if initial.provider == .bedrock && initial.listOverride.isEmpty,
           let host=URL(string:initial.origin)?.host,
           host.hasPrefix("bedrock-runtime."),host.hasSuffix(".amazonaws.com") {
            throw CatalogError("此 Bedrock 运行地址没有同站模型目录。请填写推理配置或模型 ID，也可选择提供同站目录的 Bedrock Mantle。")
        }
        var catalog=ModelCatalog(initial)
        var mayFallback=initial.customPrefix
        let started=ContinuousClock.now
        while true {
            guard discoveryID==id,!Task.isCancelled else {throw ModelGatewayError.cancelled}
            guard started.duration(to:.now) < .seconds(35) else {throw ModelGatewayError.timeout(.duration)}
            let response=try await catalogTransfer.fetch(catalog.request(),key:initial.key,
                                                        testProtocol:testProtocol,limit:min(responseLimit,4*1024*1024))
            guard discoveryID==id,!Task.isCancelled else {throw ModelGatewayError.cancelled}
            if mayFallback && (response.status==404 || response.status==405) {
                mayFallback=false
                catalog=ModelCatalog(try ModelConnection(params,previous:configuration?.service,useRoot:true))
                continue
            }
            guard (200...299).contains(response.status) else {throw CatalogError(status:response.status)}
            mayFallback=false
            if try !catalog.consume(response.body) {return catalog.response}
        }
    }

    func cancel(runID:String) {
        if (activeRunRequests[runID] ?? 0) > 0 {
            runGenerations[runID, default: 0] &+= 1
        }
        let matched = modelTransfers.keys.filter { $0.runID == runID }
        for key in matched {
            modelTransfers.removeValue(forKey: key)?.cancel()
        }
        let matchedRetries = retrySleeps.keys.filter { $0.runID == runID }
        for key in matchedRetries {
            retrySleeps.removeValue(forKey: key)?.cancel()
        }
    }
    func cancel() {
        globalGeneration &+= 1
        runGenerations.removeAll()
        for transfer in modelTransfers.values {transfer.cancel()}
        modelTransfers.removeAll()
        for sleepTask in retrySleeps.values {sleepTask.cancel()}
        retrySleeps.removeAll()
    }
    func stopDiscovery(_ id:String?=nil) {
        guard id==nil || id==discoveryID else {return}
        discoveryID=nil
        catalogTransfer.cancel()
    }
    func clear() {cancel();stopDiscovery();configuration=nil}
}

@MainActor
final class ModelTransfer {
    private var current:(id:UUID,task:URLSessionDataTask,receiver:ModelReplyReceiver,reported:Int,relay:ModelDisplayRelay?)?
    func cancel() {
        current?.relay?.close()
        current?.receiver.beginCancelFallback(error: .cancelled)
        current?.task.cancel()
        current=nil
    }

    static func sessionConfiguration(for request: URLRequest) -> URLSessionConfiguration {
        let options=URLSessionConfiguration.ephemeral
        options.urlCache=nil
        options.urlCredentialStorage=nil
        options.httpShouldSetCookies=false
        options.httpCookieAcceptPolicy = .never
        options.httpCookieStorage=nil
        options.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        options.timeoutIntervalForRequest=request.timeoutInterval
        // 只有目录和网页读取沿用短超时。生成请求保留 URLSession 默认的资源时长。
        if request.httpMethod == "GET" { options.timeoutIntervalForResource=18 }
        options.waitsForConnectivity=false
        return options
    }

    func fetch(_ request:URLRequest,key:String,testProtocol:URLProtocol.Type?,limit:Int,
               provider: ModelProvider = .openai,
               display: ModelDisplay? = nil, showThoughts: Bool = true, showAnswer: Bool = true,
               captureRedirects: Bool = false, allowBinary: Bool = false,
               firstOutputTimeout: TimeInterval = 120, streamStallTimeout: TimeInterval = 60,
               maxRequestDuration: TimeInterval = 600, cancelGraceTimeout: TimeInterval = 2.0,
               progress: ModelProgress? = nil) async throws -> ModelReply {
        guard current==nil else {throw ModelGatewayError.busy}
        let id=UUID()
        let relay=display.map(ModelDisplayRelay.init)
        defer {relay?.close();if current?.id==id {current=nil}}
        guard !Task.isCancelled else {throw ModelGatewayError.cancelled}
        let report: ModelProgress = { [weak self] count, first in
            guard let self, let active=self.current, active.id==id, count>active.reported else {return}
            self.current?.reported=count
            progress?(count,first)
        }
        let result:ModelReply = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let options=Self.sessionConfiguration(for:request)
                if let testProtocol {options.protocolClasses=[testProtocol]}
                // 兼容服务未按 Accept / Content-Type 声明而仍返回 SSE 的情况。
                let stream = request.httpMethod == "POST"
                let receiver=ModelReplyReceiver(continuation,limit:limit,key:key,provider:provider,stream:stream,relay:relay,
                                                showThoughts:showThoughts,showAnswer:showAnswer,
                                                captureRedirects:captureRedirects,allowBinary:allowBinary,
                                                firstOutputTimeout:firstOutputTimeout,streamStallTimeout:streamStallTimeout,
                                                maxRequestDuration:maxRequestDuration,cancelGraceTimeout:cancelGraceTimeout,
                                                progress:report)
                let delegateQueue = OperationQueue()
                delegateQueue.maxConcurrentOperationCount = 1
                delegateQueue.name = "com.inkbridge.model-gateway.receiver"
                let session=URLSession(configuration:options,delegate:receiver,delegateQueue:delegateQueue)
                let task=session.dataTask(with:request)
                receiver.attach(task: task, session: session, queue: delegateQueue)
                current=(id,task,receiver,0,relay)
                task.resume()
            }
        } onCancel: { [weak self] in
            Task { @MainActor in if self?.current?.id==id {self?.cancel()} }
        }
        guard current?.id==id,!Task.isCancelled else {throw ModelGatewayError.cancelled}
        if let (count,first)=result.progress {report(count,first)}
        return result
    }
}

struct ModelReply {
    let status: Int
    let body: String
    let rawData: Data
    let mime: String
    let redirectLocation: URL?
    let retryAfterSeconds: Double?
    let progress: (Int,Int)?
}

// URLSession 默认使用串行委托队列。只在回调中累积数据，超出上限时立即取消。
private final class ModelReplyReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let resumeLock = NSLock()
    private var continuation: CheckedContinuation<ModelReply, Error>?
    private let limit: Int
    private let credential: ModelCredentialCheck
    private var bytes = Data()
    private var status = 0
    private var mime = ""
    private var redirectLocation: URL?
    private var retryAfterSeconds: Double?
    private var failure: ModelGatewayError?
    private var stream: ModelEventStream?
    private let relay: ModelDisplayRelay?
    private let captureRedirects: Bool
    private let allowBinary: Bool
    private let progress: ModelProgress
    private let started=ContinuousClock.now
    private var firstMS: Int?
    private var lastReport: ContinuousClock.Instant?
    private let firstOutputTimeout: TimeInterval
    private let streamStallTimeout: TimeInterval
    private let maxRequestDuration: TimeInterval
    private let cancelGraceTimeout: TimeInterval
    private weak var activeTask: URLSessionDataTask?
    private weak var activeSession: URLSession?
    private var watchdogQueue: OperationQueue?
    private var watchdogTimer: DispatchSourceTimer?
    private var watchdogDeadline = DispatchTime.distantFuture
    private var watchdogPhase: ModelTimeoutPhase = .first
    private var totalDurationTimer: DispatchSourceTimer?
    private var fallbackTimer: DispatchSourceTimer?
    private var completed = false

    // 逐个 token 的事件重复携带 JSON 结构。只放宽事件流传输开销，不放宽正文或普通请求。
    private var wireLimit: Int {
        guard stream != nil, limit==8*1024*1024, (200...299).contains(status),
              mime=="text/event-stream" || stream?.isEventStream==true else {return limit}
        return 48*1024*1024
    }

    init(_ continuation: CheckedContinuation<ModelReply, Error>, limit: Int, key: String, provider:ModelProvider,
         stream: Bool, relay: ModelDisplayRelay?, showThoughts: Bool, showAnswer: Bool,
         captureRedirects: Bool = false, allowBinary: Bool = false,
         firstOutputTimeout: TimeInterval = 120, streamStallTimeout: TimeInterval = 60,
         maxRequestDuration: TimeInterval = 600, cancelGraceTimeout: TimeInterval = 2.0,
         progress: @escaping ModelProgress) {
        self.continuation = continuation
        self.limit = limit
        self.credential=ModelCredentialCheck(key:key)
        self.relay=relay
        self.captureRedirects = captureRedirects
        self.allowBinary = allowBinary
        let display=relay == nil ? nil : ModelStreamDisplay(key:key,showThoughts:showThoughts,showAnswer:showAnswer)
        self.stream=stream ? ModelEventStream(provider:provider,credential:credential,display:display) : nil
        self.firstOutputTimeout = firstOutputTimeout
        self.streamStallTimeout = streamStallTimeout
        self.maxRequestDuration = maxRequestDuration
        self.cancelGraceTimeout = cancelGraceTimeout
        self.progress=progress
    }

    // Darwin libdispatch 释放处于 suspended 态的已取消 DispatchSourceTimer 会触发 SIGTRAP；
    // 未曾 resume 的 timer 必须先清空回调、cancel 再 resume 后方可释放。
    private static func discardSuspendedTimer(_ timer: DispatchSourceTimer) {
        timer.setEventHandler {}
        timer.cancel()
        timer.resume()
    }

    // 线程安全一次性结算 continuation，防止看门狗兜底与 URLSession 回调竞态导致双重 resume 或永久挂起。
    private func finishContinuation(_ result: Result<ModelReply, Error>, invalidateSession: Bool = false) {
        let (pending, wd, total, fb, session): (
            CheckedContinuation<ModelReply, Error>?,
            DispatchSourceTimer?,
            DispatchSourceTimer?,
            DispatchSourceTimer?,
            URLSession?
        ) = resumeLock.withLock {
            guard let current = continuation else { return (nil, nil, nil, nil, nil) }
            continuation = nil
            completed = true
            let timers = (watchdogTimer, totalDurationTimer, fallbackTimer)
            watchdogTimer = nil
            totalDurationTimer = nil
            fallbackTimer = nil
            watchdogQueue = nil
            activeTask = nil
            let sess = activeSession
            activeSession = nil
            return (current, timers.0, timers.1, timers.2, sess)
        }
        guard let pending else { return }
        wd?.cancel()
        total?.cancel()
        fb?.cancel()
        if invalidateSession {
            session?.invalidateAndCancel()
        }
        pending.resume(with: result)
    }

    // 在看门狗超时或外部取消后挂接短兜底定时器：若底层半开 TCP/挂起连接未回调 didCompleteWithError，超时即强行释放 continuation。
    func beginCancelFallback(error: ModelGatewayError) {
        let shouldArm: Bool = resumeLock.withLock {
            guard continuation != nil, !completed, fallbackTimer == nil else { return false }
            if failure == nil { failure = error }
            return true
        }
        guard shouldArm else { return }
        guard cancelGraceTimeout > 0 else {
            finishContinuation(.failure(error), invalidateSession: true)
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        let nanoseconds = Int(max(0.01, cancelGraceTimeout) * 1_000_000_000)
        timer.schedule(deadline: .now() + .nanoseconds(nanoseconds), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let err = self.resumeLock.withLock { self.failure } ?? error
            self.finishContinuation(.failure(err), invalidateSession: true)
        }
        let installed: Bool = resumeLock.withLock {
            guard continuation != nil, !completed, fallbackTimer == nil else { return false }
            fallbackTimer = timer
            timer.resume()
            return true
        }
        if !installed { Self.discardSuspendedTimer(timer) }
    }

    // 必须在 task.resume() 前调用；此后所有看门狗重置/取消均严格线程安全受控。
    func attach(task: URLSessionDataTask, session: URLSession, queue: OperationQueue) {
        resumeLock.withLock {
            activeTask = task
            activeSession = session
            watchdogQueue = queue
        }
        guard stream != nil else { return }
        armWatchdog(after: firstOutputTimeout, phase: .first)
        if maxRequestDuration > 0 {
            armTotalDurationTimer(after: maxRequestDuration)
        }
    }

    private func triggerTimeout(totalDuration: Bool = false) {
        let timeout: (URLSessionDataTask, ModelGatewayError)? = resumeLock.withLock {
            guard continuation != nil, !completed, failure == nil, let activeTask else { return nil }
            // 到期回调可能已排到串行委托队列，但前一个分片刚刚续期。
            if !totalDuration && DispatchTime.now() < watchdogDeadline {
                watchdogTimer?.schedule(deadline: watchdogDeadline, leeway: .milliseconds(25))
                return nil
            }
            let error = ModelGatewayError.timeout(totalDuration ? .duration : watchdogPhase)
            failure = error
            return (activeTask, error)
        }
        guard let (task, error) = timeout else { return }
        beginCancelFallback(error: error)
        task.cancel()
    }

    private func armTotalDurationTimer(after seconds: TimeInterval) {
        guard seconds > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        let nanoseconds = Int(max(0.01, seconds) * 1_000_000_000)
        timer.schedule(deadline: .now() + .nanoseconds(nanoseconds), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.triggerTimeout(totalDuration: true)
        }
        let (installed, old): (Bool, DispatchSourceTimer?) = resumeLock.withLock {
            guard continuation != nil, !completed else { return (false, nil) }
            let prev = totalDurationTimer
            totalDurationTimer = timer
            timer.resume()
            return (true, prev)
        }
        if installed {
            old?.cancel()
        } else {
            Self.discardSuspendedTimer(timer)
        }
    }

    private func armWatchdog(after seconds: TimeInterval, phase: ModelTimeoutPhase) {
        resumeLock.withLock {
            guard continuation != nil, !completed, failure == nil, let queue = watchdogQueue else { return }
            let deadline: DispatchTime = seconds > 0 ? .now() + max(0.01, seconds) : .distantFuture
            let mustReschedule = deadline < watchdogDeadline
            watchdogDeadline = deadline
            watchdogPhase = phase
            // 长工具调用可达数万分片。同一请求复用一个定时器，续期仅更新截止时间，
            // 只有首次启动或截止时间提前才重新调度。
            if let timer = watchdogTimer {
                if mustReschedule { timer.schedule(deadline: deadline, leeway: .milliseconds(25)) }
            } else if seconds > 0 {
                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: deadline, leeway: .milliseconds(25))
                timer.setEventHandler { [weak self, weak queue] in
                    queue?.addOperation { [weak self] in self?.triggerTimeout() }
                }
                watchdogTimer = timer
                timer.resume()
            }
        }
    }

    private func setFailure(_ error: ModelGatewayError) {
        resumeLock.withLock {
            if failure == nil { failure = error }
        }
    }

    private var hasFailure: Bool {
        resumeLock.withLock { failure != nil }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if captureRedirects, [301, 302, 303, 307, 308].contains(response.statusCode),
           let target = request.url ?? response.value(forHTTPHeaderField: "Location").flatMap({ URL(string: $0, relativeTo: response.url)?.absoluteURL }) {
            status = response.statusCode
            redirectLocation = target
            completionHandler(nil)
            return
        }
        setFailure(.redirect)
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            setFailure(.invalidResponse)
            completionHandler(.cancel)
            return
        }
        status = http.statusCode
        mime = response.mimeType?.lowercased() ?? ""
        if let retryHeader = http.value(forHTTPHeaderField: "Retry-After"),
           let seconds = Double(retryHeader.trimmingCharacters(in: .whitespacesAndNewlines)), seconds.isFinite {
            retryAfterSeconds = seconds
        }
        if (300..<400).contains(status) {
            if captureRedirects, [301, 302, 303, 307, 308].contains(status),
               let loc = http.value(forHTTPHeaderField: "Location"),
               let target = URL(string: loc, relativeTo: http.url)?.absoluteURL {
                redirectLocation = target
                completionHandler(.cancel)
                return
            }
            setFailure(.redirect)
        }
        if response.expectedContentLength > Int64(wireLimit) { setFailure(.responseSize) }
        completionHandler(hasFailure ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !hasFailure else { return }
        guard data.count <= wireLimit - bytes.count else {
            setFailure(.responseSize)
            dataTask.cancel()
            return
        }
        bytes.append(data)
        guard let before=stream?.outputBytes else {return}
        stream?.consume(bytes)
        if stream?.rejected==true {
            setFailure(.secretEcho)
            dataTask.cancel()
            return
        }
        guard let count=stream?.outputBytes else {return}
        guard count<=limit else {
            setFailure(.responseSize)
            dataTask.cancel()
            return
        }
        if (200...299).contains(status), let delta=stream?.display?.drain() {relay?.enqueue(delta)}
        if count > before || (stream?.receivingOutputFragment == true && !data.isEmpty) ||
            (stream?.isJSONDocument == true && data.contains(where: { $0 > 32 })) {
            armWatchdog(after: streamStallTimeout, phase: .stall)
        }
        guard count>before else {return}
        let now=ContinuousClock.now
        if let lastReport, lastReport.duration(to:now) < .milliseconds(100) {return}
        lastReport=now
        if firstMS==nil {firstMS=Int(started.duration(to:now) / .milliseconds(1))}
        if let firstMS,(200...299).contains(status) {
            Task { @MainActor [progress] in progress(count,firstMS) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        if captureRedirects, let redirectLocation, (300..<400).contains(status) {
            finishContinuation(.success(ModelReply(status: status, body: "", rawData: Data(), mime: mime,
                                                   redirectLocation: redirectLocation, retryAfterSeconds: nil, progress: nil)))
            return
        }
        let recordedFailure = resumeLock.withLock { failure }
        if let recordedFailure { finishContinuation(.failure(recordedFailure)); return }
        if let error {
            let safe: ModelGatewayError
            switch (error as? URLError)?.code {
            case .cancelled: safe = .cancelled
            case .timedOut: safe = .timeout(.transport)
            default: safe = .network
            }
            finishContinuation(.failure(safe))
            return
        }
        stream?.consume(bytes,final:true)
        let count=stream?.outputBytes ?? 0
        guard count<=limit, bytes.count<=limit || stream?.isEventStream==true else {
            finishContinuation(.failure(ModelGatewayError.responseSize))
            return
        }
        guard status > 0 else {
            finishContinuation(.failure(ModelGatewayError.invalidResponse))
            return
        }
        if allowBinary {
            finishContinuation(.success(ModelReply(status: status, body: "", rawData: bytes, mime: mime,
                                                   redirectLocation: nil, retryAfterSeconds: retryAfterSeconds, progress: nil)))
            return
        }
        guard let text = String(data: bytes, encoding: .utf8) else {
            finishContinuation(.failure(ModelGatewayError.invalidResponse))
            return
        }
        guard stream?.rejected != true, !containsSecret(text) else {
            finishContinuation(.failure(ModelGatewayError.secretEcho))
            return
        }
        let timing=(200...299).contains(status) && count>0
            ? (count, firstMS ?? Int(started.duration(to:.now) / .milliseconds(1))) : nil
        finishContinuation(.success(ModelReply(status: status, body: text, rawData: bytes, mime: mime,
                                               redirectLocation: nil, retryAfterSeconds: retryAfterSeconds, progress: timing)))
    }

    private func containsSecret(_ text: String) -> Bool {
        guard !credential.key.isEmpty else {return false}
        if credential.matches(text) {return true}
        if let stream, stream.isEventStream {
            return stream.fields.contains { name,value in
                credential.matches(value) || (name.hasSuffix(".arguments") && credential.scanArguments(value))
            }
        }
        guard text.contains("\\"), let json = try? JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed]) else {
            return false
        }
        return credential.scan(json,inspectArguments:true)
    }
}

enum ModelGatewayError: LocalizedError {
    case lan, deployment
    case configuration, address, invalidKey, notConfigured, missingKey, reusedKey, body, requestSize
    case busy, cancelled, timeout(ModelTimeoutPhase), network, redirect, responseSize, invalidResponse, secretEcho

    var errorDescription: String? {
        switch self {
        case .configuration: return "请检查模型服务和模型名称。"
        case .address: return "服务地址或路径无效。请填写 HTTPS 地址，不含账号、密钥或片段，仅支持 api-version 查询参数。"
        case .lan: return "局域网 HTTP 仅支持免密模式。请选「无认证」或改用 HTTPS。"
        case .deployment: return "请使用地址里指定的 Azure 部署名，或改用资源根地址。"
        case .invalidKey: return "密钥格式不正确，请检查是否含有空白或换行。"
        case .notConfigured: return "请先配置模型服务。"
        case .missingKey: return "请为当前服务填写 API 密钥。"
        case .reusedKey: return "更换服务时密钥不会自动沿用。确认需要使用相同密钥时，请先清除原连接再填写。"
        case .body: return "请求正文无效，或模型名称与已配置的模型不一致。"
        case .requestSize: return "模型请求过大，请缩短上下文后重试。"
        case .busy: return "上一次模型请求尚未完成。"
        case .cancelled: return "模型请求已取消。"
        case .timeout(.first): return "等待模型首次输出超时。"
        case .timeout(.stall): return "模型生成中途长时间没有新输出，等待超时。"
        case .timeout(.duration): return "请求总时长超时。"
        case .timeout(.transport): return "模型服务连接超时。"
        case .network: return "无法连接模型服务，请检查服务地址和网络。"
        case .redirect: return "已阻止模型服务重定向，请直接填写最终服务地址。"
        case .responseSize: return "模型返回内容过大，请缩小任务范围。"
        case .invalidResponse: return "模型服务没有返回有效的文本响应。"
        case .secretEcho: return "响应含有认证信息，已阻止显示。"
        }
    }
}
