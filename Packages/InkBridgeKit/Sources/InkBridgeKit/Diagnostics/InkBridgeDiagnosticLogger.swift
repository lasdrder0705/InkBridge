import Darwin
import Foundation
#if canImport(Metal)
import Metal
#endif

// MARK: - 诊断日志模型

/// 诊断事件业务分类。
public enum IBDiagnosticCategory: String, Codable, Hashable, Sendable, CaseIterable {
    case shelf
    case canvas
    case teaching
    case authoring
    case lan
    case export
    case settings
    case performance
    case system
    case error

    public var displayTitle: String {
        switch self {
        case .shelf: return "书架"
        case .canvas: return "画布"
        case .teaching: return "AI 答疑"
        case .authoring: return "课件制作"
        case .lan: return "局域网互传"
        case .export: return "导出"
        case .settings: return "设置"
        case .performance: return "性能"
        case .system: return "系统"
        case .error: return "异常"
        }
    }
}

/// 本机硬件与渲染性能实时快照（CPU / 内存 / GPU / 热状态 / 帧卡顿）。
public struct IBHardwareMetricsSnapshot: Codable, Hashable, Sendable {
    public var timestamp: Date
    public var cpuUsagePercent: Double
    public var memoryUsedMB: Double
    public var memoryTotalMB: Double
    public var gpuAllocatedMB: Double
    public var thermalState: String
    public var thermalLevel: Int
    public var hitchCount: Int

    public init(
        timestamp: Date = Date(),
        cpuUsagePercent: Double,
        memoryUsedMB: Double,
        memoryTotalMB: Double,
        gpuAllocatedMB: Double,
        thermalState: String,
        thermalLevel: Int,
        hitchCount: Int
    ) {
        self.timestamp = timestamp
        self.cpuUsagePercent = cpuUsagePercent
        self.memoryUsedMB = memoryUsedMB
        self.memoryTotalMB = memoryTotalMB
        self.gpuAllocatedMB = gpuAllocatedMB
        self.thermalState = thermalState
        self.thermalLevel = thermalLevel
        self.hitchCount = hitchCount
    }
}

/// 单条结构化诊断事件记录。
public struct IBDiagnosticEvent: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var category: IBDiagnosticCategory
    public var action: String
    public var detail: String
    public var hardware: IBHardwareMetricsSnapshot?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: IBDiagnosticCategory,
        action: String,
        detail: String = "",
        hardware: IBHardwareMetricsSnapshot? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.action = action
        self.detail = detail
        self.hardware = hardware
    }
}

// MARK: - 有界环形诊断日志引擎（4 × 1.5 MB = 6 MB 硬上限）

/// 全局有界环形诊断日志引擎：
/// - 采集 CPU（Darwin `task_threads` / `TH_USAGE_SCALE`）、内存（`MACH_TASK_BASIC_INFO`）、
///   GPU（`MTLCreateSystemDefaultDevice()?.currentAllocatedSize`）、热状态与帧卡顿计数；
/// - 本地分段轮转严格锁死 `maxSegmentCount × maxSegmentBytes <= 6 MB`（默认 4 × 1.5 MB），
///   超出即自动覆盖/删除最旧分段，绝不撑爆磁盘空间。
public final class InkBridgeDiagnosticLogger: @unchecked Sendable {
    public static let shared = InkBridgeDiagnosticLogger()
    public static let maxSegmentBytes: Int = 1_500_000
    public static let maxSegmentCount: Int = 4
    public static let maxTotalDiskBytes: Int = 6_000_000

    private static let segmentPrefix = "inkbridge-diag-"
    private static let segmentSuffix = ".jsonl"
    private static let memoryRingCapacity = 500

    private let lock = NSLock()
    private let directoryURL: URL
    private let segmentByteLimit: Int
    private let segmentLimit: Int
    private let totalByteLimit: Int

    private var memoryRing: [IBDiagnosticEvent] = []
    private var hitchCounter: Int = 0
    private var activeSegmentIndex: Int = 0

    #if canImport(Metal)
    private let metalDevice: MTLDevice? = MTLCreateSystemDefaultDevice()
    #endif

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    public init(
        directoryURL: URL? = nil,
        maxSegmentBytes: Int = InkBridgeDiagnosticLogger.maxSegmentBytes,
        maxSegmentCount: Int = InkBridgeDiagnosticLogger.maxSegmentCount
    ) {
        let resolvedDir: URL
        if let directoryURL {
            resolvedDir = directoryURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            resolvedDir = base.appendingPathComponent("InkBridge/Diagnostics", isDirectory: true)
        }
        self.directoryURL = resolvedDir
        let safeSegBytes = max(16_384, min(maxSegmentBytes, Self.maxTotalDiskBytes))
        let safeSegCount = max(1, min(maxSegmentCount, 16))
        self.segmentByteLimit = safeSegBytes
        self.segmentLimit = safeSegCount
        self.totalByteLimit = min(Self.maxTotalDiskBytes, safeSegBytes * safeSegCount)

        try? FileManager.default.createDirectory(at: resolvedDir, withIntermediateDirectories: true)
        loadExistingSegmentsLocked()
    }

    /// 当前诊断日志在磁盘占用的精确总字节数（严格不超过 `maxTotalDiskBytes`）。
    public var totalDiskBytesUsed: Int {
        lock.withLock {
            segmentFilesLocked().reduce(0) { $0 + fileSize($1) }
        }
    }

    /// 写入一条结构化诊断事件，可选附带硬件实时指标快照。
    public func log(
        _ category: IBDiagnosticCategory,
        action: String,
        detail: String = "",
        includeHardwareMetrics: Bool = false
    ) {
        let cleanAction = String(action.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
        guard !cleanAction.isEmpty else { return }
        let cleanDetail = String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2048))

        lock.withLock {
            let snapshot = includeHardwareMetrics ? collectHardwareMetricsLocked() : nil
            let event = IBDiagnosticEvent(
                category: category,
                action: cleanAction,
                detail: cleanDetail,
                hardware: snapshot
            )
            appendEventLocked(event)
        }
    }

    /// 记录一次主线程或渲染帧卡顿，累加卡顿计数并在超过阈值时落盘一条性能诊断记录。
    public func recordFrameHitch(durationMs: Double? = nil) {
        lock.withLock {
            hitchCounter += 1
            if let durationMs, durationMs >= 32 {
                let detail = String(format: "帧耗时 %.1f ms（累计卡顿 %d 次）", durationMs, hitchCounter)
                let event = IBDiagnosticEvent(
                    category: .performance,
                    action: "frame_hitch",
                    detail: detail,
                    hardware: collectHardwareMetricsLocked()
                )
                appendEventLocked(event)
            }
        }
    }

    /// 实时采集 CPU / 内存 / GPU / 热状态与帧卡顿计数。
    public func currentHardwareMetrics() -> IBHardwareMetricsSnapshot {
        lock.withLock {
            collectHardwareMetricsLocked()
        }
    }

    /// 返回最近 `limit` 条诊断事件（按时间从新到旧排序）。
    public func recentEvents(limit: Int = 200) -> [IBDiagnosticEvent] {
        guard limit > 0 else { return [] }
        return lock.withLock {
            Array(memoryRing.suffix(limit).reversed())
        }
    }

    /// 导出全部已保留的诊断日志与当前硬件快照为 UTF-8 JSON 归档数据，便于分享与排查。
    public func exportLogsArchiveData() -> Data {
        struct ArchivePayload: Codable {
            var app: String
            var version: String
            var exportedAt: Date
            var maxTotalDiskBytes: Int
            var totalDiskBytesUsed: Int
            var currentHardware: IBHardwareMetricsSnapshot
            var events: [IBDiagnosticEvent]
        }

        let payload: ArchivePayload = lock.withLock {
            var allEvents: [IBDiagnosticEvent] = []
            for fileURL in segmentFilesLocked() {
                allEvents.append(contentsOf: readEvents(from: fileURL))
            }
            if allEvents.isEmpty {
                allEvents = memoryRing
            }
            return ArchivePayload(
                app: "墨页 InkBridge",
                version: InkBridgeKitInfo.version,
                exportedAt: Date(),
                maxTotalDiskBytes: totalByteLimit,
                totalDiskBytesUsed: segmentFilesLocked().reduce(0) { $0 + fileSize($1) },
                currentHardware: collectHardwareMetricsLocked(),
                events: allEvents
            )
        }

        let prettyEncoder = JSONEncoder()
        prettyEncoder.dateEncodingStrategy = .iso8601
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? prettyEncoder.encode(payload)) ?? Data("{}".utf8)
    }

    /// 立即清空所有本地日志分段、内存缓冲与卡顿计数。
    public func clearAllLogs() {
        lock.withLock {
            for fileURL in segmentFilesLocked() {
                try? FileManager.default.removeItem(at: fileURL)
            }
            memoryRing.removeAll(keepingCapacity: false)
            hitchCounter = 0
            activeSegmentIndex = 0
        }
    }

    // MARK: - 内部轮转与硬件采样（调用方持有 lock）

    private func appendEventLocked(_ event: IBDiagnosticEvent) {
        memoryRing.append(event)
        if memoryRing.count > Self.memoryRingCapacity {
            memoryRing.removeFirst(memoryRing.count - Self.memoryRingCapacity)
        }

        guard var lineData = try? encoder.encode(event) else { return }
        lineData.append(0x0A) // '\n'

        // 单条记录若异常超大，裁切后绝不越过单段上限
        if lineData.count > segmentByteLimit {
            var trimmed = event
            trimmed.detail = String(event.detail.prefix(256))
            guard var safeData = try? encoder.encode(trimmed) else { return }
            safeData.append(0x0A)
            lineData = safeData
        }

        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var targetURL = segmentURL(for: activeSegmentIndex)
        let currentSize = fileSize(targetURL)
        if currentSize > 0 && currentSize + lineData.count > segmentByteLimit {
            activeSegmentIndex += 1
            targetURL = segmentURL(for: activeSegmentIndex)
            try? FileManager.default.removeItem(at: targetURL)
        }

        if FileManager.default.fileExists(atPath: targetURL.path),
           let handle = try? FileHandle(forWritingTo: targetURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: lineData)
        } else {
            try? lineData.write(to: targetURL, options: .atomic)
        }

        enforceDiskBudgetLocked()
    }

    private func enforceDiskBudgetLocked() {
        var files = segmentFilesLocked()
        // 1. 严格限制分段文件总数 <= segmentLimit
        while files.count > segmentLimit {
            let oldest = files.removeFirst()
            try? FileManager.default.removeItem(at: oldest)
        }
        // 2. 严格限制磁盘总字节数 <= totalByteLimit (6 MB)
        var total = files.reduce(0) { $0 + fileSize($1) }
        while total > totalByteLimit && files.count > 1 {
            let oldest = files.removeFirst()
            total -= fileSize(oldest)
            try? FileManager.default.removeItem(at: oldest)
        }
        // 若仅剩单个分段仍超总限，安全截断尾部保留最新日志
        if total > totalByteLimit, let only = files.first, let data = try? Data(contentsOf: only) {
            let keepStart = max(0, data.count - totalByteLimit)
            var slice = data.subdata(in: keepStart..<data.count)
            if let firstNewline = slice.firstIndex(of: 0x0A), firstNewline + 1 < slice.count {
                slice = slice.subdata(in: (firstNewline + 1)..<slice.count)
            }
            try? slice.write(to: only, options: .atomic)
        }
    }

    private func loadExistingSegmentsLocked() {
        let files = segmentFilesLocked()
        if let last = files.last, let idx = segmentIndex(from: last) {
            activeSegmentIndex = idx
        }
        var loaded: [IBDiagnosticEvent] = []
        for fileURL in files.suffix(2) {
            loaded.append(contentsOf: readEvents(from: fileURL))
        }
        if loaded.count > Self.memoryRingCapacity {
            loaded = Array(loaded.suffix(Self.memoryRingCapacity))
        }
        memoryRing = loaded
        enforceDiskBudgetLocked()
    }

    private func segmentURL(for index: Int) -> URL {
        directoryURL.appendingPathComponent("\(Self.segmentPrefix)\(String(format: "%06d", index))\(Self.segmentSuffix)")
    }

    private func segmentIndex(from url: URL) -> Int? {
        let name = url.lastPathComponent
        guard name.hasPrefix(Self.segmentPrefix), name.hasSuffix(Self.segmentSuffix) else { return nil }
        let start = name.index(name.startIndex, offsetBy: Self.segmentPrefix.count)
        let end = name.index(name.endIndex, offsetBy: -Self.segmentSuffix.count)
        return Int(name[start..<end])
    }

    private func segmentFilesLocked() -> [URL] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls
            .compactMap { url -> (Int, URL)? in
                guard let idx = segmentIndex(from: url) else { return nil }
                return (idx, url)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    private func readEvents(from url: URL) -> [IBDiagnosticEvent] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        var events: [IBDiagnosticEvent] = []
        for rawLine in data.split(separator: 0x0A) where !rawLine.isEmpty {
            if let event = try? decoder.decode(IBDiagnosticEvent.self, from: Data(rawLine)) {
                events.append(event)
            }
        }
        return events
    }

    private func fileSize(_ url: URL) -> Int {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return 0 }
        return max(0, size)
    }

    private func collectHardwareMetricsLocked() -> IBHardwareMetricsSnapshot {
        let cpu = Self.sampleProcessCPUUsagePercent()
        let memUsed = Self.sampleResidentMemoryMB()
        let memTotal = Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576.0
        #if canImport(Metal)
        let gpuMB = Double(metalDevice?.currentAllocatedSize ?? 0) / 1_048_576.0
        #else
        let gpuMB = 0.0
        #endif
        let (thermalText, thermalLevel) = Self.currentThermalDescriptor()
        return IBHardwareMetricsSnapshot(
            timestamp: Date(),
            cpuUsagePercent: (cpu * 10).rounded() / 10,
            memoryUsedMB: (memUsed * 10).rounded() / 10,
            memoryTotalMB: (memTotal * 10).rounded() / 10,
            gpuAllocatedMB: (gpuMB * 10).rounded() / 10,
            thermalState: thermalText,
            thermalLevel: thermalLevel,
            hitchCount: hitchCounter
        )
    }

    private static func sampleProcessCPUUsagePercent() -> Double {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let kr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kr == KERN_SUCCESS, let threads = threadList else { return 0 }
        defer {
            let size = vm_size_t(threadCount) * vm_size_t(MemoryLayout<thread_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), size)
        }

        var totalUsage: Double = 0
        for i in 0..<Int(threadCount) {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), intPtr, &count)
                }
            }
            if status == KERN_SUCCESS && (info.flags & TH_FLAGS_IDLE) == 0 {
                totalUsage += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100.0
            }
        }
        return max(0, totalUsage)
    }

    private static func sampleResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1_048_576.0
    }

    private static func currentThermalDescriptor() -> (String, Int) {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return ("正常", 0)
        case .fair: return ("温热", 1)
        case .serious: return ("偏热", 2)
        case .critical: return ("过热", 3)
        @unknown default: return ("未知", 0)
        }
    }
}
