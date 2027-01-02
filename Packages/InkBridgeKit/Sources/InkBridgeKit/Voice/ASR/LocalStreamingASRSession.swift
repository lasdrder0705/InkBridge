import Foundation
#if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
import SherpaOnnxC
#endif

// MARK: - 实时低延迟伪流式本地语音识别会话（Silero VAD + 300ms Pre-Roll + 周期增量转写）

/// 实时语音识别会话发出的增量与终识事件（供 `RealtimeAudioEngine` / 课堂连续语音直接消费）。
public enum LocalStreamingASREvent: Sendable, Equatable {
    /// 检测到用户开口说话。
    case speechStarted
    /// 说话过程中的周期增量局部识别文本（用于低延迟实时上屏）。
    case partial(String)
    /// 句末静音断句或手动收口后的完整最终识别结果。
    case final(LocalASRResult)
    /// 检测到声学活动并结束，但未能识别出有效文字（例如咳嗽、桌面轻敲等噪声）。
    case speechEndedEmpty
}

/// 面向实时语音协同与 AI 讲题连续语音的低延迟伪流式本地 ASR 会话控制器：
/// - 以 512 采样点（32ms @ 16kHz）为帧单位喂入内置 `silero_vad.int8.onnx`（无 `SherpaOnnxC` 平台自动降级为能量门限分帧）；
/// - 维护 300ms（4800 采样点）Pre-Roll 环形前置缓冲，彻底防止句首吞字；
/// - 说话激活期间每累积约 550ms 新语音触发一次 SenseVoice 增量解码输出 `.partial(...)`；
/// - 句末静音达阈值或单句超最大时长时对整句执行最终识别输出 `.final(...)` 并复位句段状态。
public actor LocalStreamingASRSession {
    public static let sampleRate: Int = 16_000
    public static let frameWindowSize: Int = 512

    // MARK: - 配置与依赖

    private let engine: any LocalASREngineProtocol
    private let vadModelURL: URL?
    private let preRollSamples: Int
    private let partialIntervalSamples: Int
    private let endpointSilenceSamples: Int
    private let maxUtteranceSamples: Int
    private let energySpeechThreshold: Float

    // MARK: - VAD 与句段状态

    #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
    private var vadBox: NativeStreamingVADBox?
    #endif
    private var didAttemptVADInit: Bool = false

    private var frameRemainder: [Float] = []
    private var preRollBuffer: [Float] = []
    private var activeUtteranceSamples: [Float] = []
    private var isInSpeech: Bool = false
    private var samplesSinceLastPartial: Int = 0
    private var trailingSilenceSamples: Int = 0
    private var consecutiveEnergySpeechFrames: Int = 0
    private var lastEmittedPartial: String = ""
    private var isDecodingPartial: Bool = false
    private var sessionGeneration: UInt64 = 0

    public init(
        engine: any LocalASREngineProtocol = SherpaSenseVoiceEngine.shared,
        vadModelURL: URL? = LocalVoiceBundledResources.sileroVADModelURL(),
        preRollMilliseconds: Int = 300,
        partialIntervalMilliseconds: Int = 550,
        endpointSilenceMilliseconds: Int = 650,
        maxUtteranceSeconds: Double = 15.0
    ) {
        self.engine = engine
        self.vadModelURL = vadModelURL
        let sr = Self.sampleRate
        self.preRollSamples = max(Self.frameWindowSize, (max(0, preRollMilliseconds) * sr) / 1_000)
        self.partialIntervalSamples = max(Self.frameWindowSize, (max(100, partialIntervalMilliseconds) * sr) / 1_000)
        self.endpointSilenceSamples = max(Self.frameWindowSize, (max(120, endpointSilenceMilliseconds) * sr) / 1_000)
        self.maxUtteranceSamples = max(sr, Int(max(1.0, maxUtteranceSeconds) * Double(sr)))
        self.energySpeechThreshold = 0.015
    }

    // MARK: - 公开流式 API

    /// 喂入一段 16kHz 单声道 Float32 `[-1, 1]` 实时音频采样，按时间顺序返回本批次触发的识别事件。
    public func appendPCM16k(
        _ samples: [Float],
        language: LocalASRLanguageMode = .auto,
        contextHints: [String] = []
    ) async -> [LocalStreamingASREvent] {
        guard !samples.isEmpty else { return [] }

        ensureVADInitializedIfNeeded()
        let entryGeneration = sessionGeneration
        var events: [LocalStreamingASREvent] = []

        frameRemainder.append(contentsOf: samples)

        var frameOffset = 0
        let win = Self.frameWindowSize

        while frameOffset + win <= frameRemainder.count {
            guard sessionGeneration == entryGeneration else { return events }
            let frame = Array(frameRemainder[frameOffset..<(frameOffset + win)])
            frameOffset += win

            let step = processSingleFrame(frame)
            if step.didStartSpeech {
                events.append(.speechStarted)
            }

            if let completedSamples = step.completedUtteranceSamples {
                let finalEvent = await finalizeUtteranceSamples(
                    completedSamples,
                    generation: entryGeneration,
                    language: language,
                    contextHints: contextHints
                )
                if let finalEvent {
                    events.append(finalEvent)
                }
                continue
            }

            if isInSpeech,
               !isDecodingPartial,
               trailingSilenceSamples == 0,
               samplesSinceLastPartial >= partialIntervalSamples {
                let snapshot = activeUtteranceSamples
                samplesSinceLastPartial = 0
                if let partialText = await decodePartialSnapshot(
                    snapshot,
                    generation: entryGeneration,
                    language: language,
                    contextHints: contextHints
                ) {
                    events.append(.partial(partialText))
                }
            }
        }

        if frameOffset > 0 {
            if frameOffset >= frameRemainder.count {
                frameRemainder.removeAll(keepingCapacity: true)
            } else {
                frameRemainder.removeFirst(frameOffset)
            }
        }

        return events
    }

    /// 强制结束当前尚未收口的语音段并执行最终解码（例如用户说完立即关闭麦克风或主动结束发言）。
    public func finishCurrentUtterance(
        language: LocalASRLanguageMode = .auto,
        contextHints: [String] = []
    ) async -> LocalStreamingASREvent? {
        let entryGeneration = sessionGeneration

        if isInSpeech {
            // 若正处于发言态且残留不足 1 帧的尾音，一并纳入最终识别，绝不丢尾字
            if !frameRemainder.isEmpty {
                activeUtteranceSamples.append(contentsOf: frameRemainder)
            }
            frameRemainder.removeAll(keepingCapacity: true)
            let utterance = activeUtteranceSamples
            clearActiveUtteranceState(resetVAD: true)
            return await finalizeUtteranceSamples(
                utterance,
                generation: entryGeneration,
                language: language,
                contextHints: contextHints
            )
        }

        // 极短口令刚起声尚未满连续帧门限（如刚说「撤销」「下一页」立刻点静音）：仅在确实检测到过有效能量帧时抢救结算
        let hasShortBurstSpeech = consecutiveEnergySpeechFrames > 0
            || (!frameRemainder.isEmpty && computeFrameRMS(frameRemainder) >= energySpeechThreshold)
        if hasShortBurstSpeech {
            var burst = preRollBuffer
            burst.append(contentsOf: frameRemainder)
            frameRemainder.removeAll(keepingCapacity: true)
            preRollBuffer.removeAll(keepingCapacity: true)
            clearActiveUtteranceState(resetVAD: true)
            if burst.count >= Self.frameWindowSize {
                return await finalizeUtteranceSamples(
                    burst,
                    generation: entryGeneration,
                    language: language,
                    contextHints: contextHints
                )
            }
            return nil
        }

        frameRemainder.removeAll(keepingCapacity: true)
        resetVADHandle()
        preRollBuffer.removeAll(keepingCapacity: true)
        return nil
    }

    /// 彻底复位会话状态、环形前置缓冲与底层 VAD（切会话、Barge-In 或错误恢复时调用）。
    public func reset() {
        sessionGeneration &+= 1
        frameRemainder.removeAll(keepingCapacity: true)
        preRollBuffer.removeAll(keepingCapacity: true)
        clearActiveUtteranceState(resetVAD: true)
    }

    /// 供诊断/测试读取当前是否处于语音激活态。
    public var isSpeechActive: Bool {
        isInSpeech
    }

    /// 供诊断/测试读取当前会话是否成功启用了原生 Silero VAD（而非能量门限降级）。
    public var isUsingSileroVAD: Bool {
        ensureVADInitializedIfNeeded()
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        return vadBox != nil
        #else
        return false
        #endif
    }

    // MARK: - 内部单帧 VAD 状态机

    private struct FrameStepResult {
        var didStartSpeech: Bool = false
        var completedUtteranceSamples: [Float]? = nil
    }

    private func processSingleFrame(_ frame: [Float]) -> FrameStepResult {
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        if let vad = vadBox?.pointer {
            return processFrameWithSileroVAD(frame, vad: vad)
        }
        #endif
        return processFrameWithEnergyFallback(frame)
    }

    #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
    private func processFrameWithSileroVAD(_ frame: [Float], vad: OpaquePointer) -> FrameStepResult {
        var result = FrameStepResult()

        frame.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, base, Int32(buf.count))
            }
        }

        let vadDetected = SherpaOnnxVoiceActivityDetectorDetected(vad) != 0
        let poppedSegment = drainCompletedSileroSegment(from: vad)

        if !isInSpeech {
            appendToPreRoll(frame)
            // 同步记录有效能量帧计数：正常流式仍严格由 Silero VAD 决定起音，
            // 仅当用户说完短句尚未满 Silero 激活窗便主动点静音（finishCurrentUtterance）时用于抢救尾音
            if computeFrameRMS(frame) >= energySpeechThreshold {
                consecutiveEnergySpeechFrames += 1
            } else {
                consecutiveEnergySpeechFrames = 0
            }
            if vadDetected {
                beginSpeechFromPreRoll()
                result.didStartSpeech = true
                if let poppedSegment, !poppedSegment.isEmpty {
                    // 极短整句在同一帧内开启并闭合
                    let utterance = activeUtteranceSamples.count >= poppedSegment.count
                        ? activeUtteranceSamples
                        : poppedSegment
                    clearActiveUtteranceState(resetVAD: false)
                    result.completedUtteranceSamples = utterance
                }
            } else if let poppedSegment, !poppedSegment.isEmpty {
                // Silero VAD 在低门限瞬态下直接产出了完整语音段（先发 speechStarted 再收口）
                result.didStartSpeech = true
                result.completedUtteranceSamples = poppedSegment
                preRollBuffer.removeAll(keepingCapacity: true)
            }
            return result
        }

        // 已处于说话激活态
        activeUtteranceSamples.append(contentsOf: frame)
        samplesSinceLastPartial += frame.count

        if let poppedSegment, !poppedSegment.isEmpty {
            let utterance = activeUtteranceSamples
            clearActiveUtteranceState(resetVAD: false)
            result.completedUtteranceSamples = utterance
            return result
        }

        if vadDetected {
            trailingSilenceSamples = 0
        } else {
            trailingSilenceSamples += frame.count
        }

        if trailingSilenceSamples >= endpointSilenceSamples || activeUtteranceSamples.count >= maxUtteranceSamples {
            let utterance = activeUtteranceSamples
            clearActiveUtteranceState(resetVAD: true)
            result.completedUtteranceSamples = utterance
        }

        return result
    }

    private func drainCompletedSileroSegment(from vad: OpaquePointer) -> [Float]? {
        var merged: [Float] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
            guard let segPtr = SherpaOnnxVoiceActivityDetectorFront(vad) else {
                SherpaOnnxVoiceActivityDetectorPop(vad)
                break
            }
            let count = Int(segPtr.pointee.n)
            if count > 0, let ptr = segPtr.pointee.samples {
                merged.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))
            }
            SherpaOnnxDestroySpeechSegment(segPtr)
            SherpaOnnxVoiceActivityDetectorPop(vad)
        }
        return merged.isEmpty ? nil : merged
    }
    #endif

    private func processFrameWithEnergyFallback(_ frame: [Float]) -> FrameStepResult {
        var result = FrameStepResult()
        let rms = computeFrameRMS(frame)
        let active = rms >= energySpeechThreshold

        if !isInSpeech {
            appendToPreRoll(frame)
            if active {
                consecutiveEnergySpeechFrames += 1
                // 连续 2 帧（64ms）超过门限判定正式开口，过滤瞬时脉冲噪声
                if consecutiveEnergySpeechFrames >= 2 {
                    beginSpeechFromPreRoll()
                    result.didStartSpeech = true
                }
            } else {
                consecutiveEnergySpeechFrames = 0
            }
            return result
        }

        // 已处于说话激活态
        activeUtteranceSamples.append(contentsOf: frame)
        samplesSinceLastPartial += frame.count

        if active {
            trailingSilenceSamples = 0
        } else {
            trailingSilenceSamples += frame.count
        }

        if trailingSilenceSamples >= endpointSilenceSamples || activeUtteranceSamples.count >= maxUtteranceSamples {
            let utterance = activeUtteranceSamples
            clearActiveUtteranceState(resetVAD: false)
            result.completedUtteranceSamples = utterance
        }

        return result
    }

    // MARK: - 缓冲与解码辅助

    private func appendToPreRoll(_ frame: [Float]) {
        preRollBuffer.append(contentsOf: frame)
        if preRollBuffer.count > preRollSamples {
            preRollBuffer.removeFirst(preRollBuffer.count - preRollSamples)
        }
    }

    private func beginSpeechFromPreRoll() {
        isInSpeech = true
        activeUtteranceSamples = preRollBuffer
        preRollBuffer.removeAll(keepingCapacity: true)
        samplesSinceLastPartial = 0
        trailingSilenceSamples = 0
        consecutiveEnergySpeechFrames = 0
        lastEmittedPartial = ""
    }

    private func clearActiveUtteranceState(resetVAD: Bool) {
        isInSpeech = false
        activeUtteranceSamples.removeAll(keepingCapacity: true)
        samplesSinceLastPartial = 0
        trailingSilenceSamples = 0
        consecutiveEnergySpeechFrames = 0
        lastEmittedPartial = ""
        isDecodingPartial = false
        if resetVAD {
            resetVADHandle()
        }
    }

    private func decodePartialSnapshot(
        _ samples: [Float],
        generation: UInt64,
        language: LocalASRLanguageMode,
        contextHints: [String]
    ) async -> String? {
        guard !samples.isEmpty else { return nil }
        isDecodingPartial = true
        defer { isDecodingPartial = false }

        do {
            let result = try await engine.transcribePCM16k(
                samples,
                language: language,
                contextHints: contextHints
            )
            guard sessionGeneration == generation, isInSpeech else { return nil }
            let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != lastEmittedPartial else { return nil }
            lastEmittedPartial = trimmed
            return trimmed
        } catch {
            return nil
        }
    }

    private func finalizeUtteranceSamples(
        _ samples: [Float],
        generation: UInt64,
        language: LocalASRLanguageMode,
        contextHints: [String]
    ) async -> LocalStreamingASREvent? {
        guard !samples.isEmpty else { return .speechEndedEmpty }
        do {
            let result = try await engine.transcribePCM16k(
                samples,
                language: language,
                contextHints: contextHints
            )
            guard sessionGeneration == generation else { return nil }
            let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .speechEndedEmpty }
            return .final(result)
        } catch {
            guard sessionGeneration == generation else { return nil }
            return .speechEndedEmpty
        }
    }

    private func ensureVADInitializedIfNeeded() {
        guard !didAttemptVADInit else { return }
        didAttemptVADInit = true

        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        guard let url = vadModelURL, FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        let silenceSec = Float(endpointSilenceSamples) / Float(Self.sampleRate)
        let maxSpeechSec = Float(maxUtteranceSamples) / Float(Self.sampleRate)

        let created: OpaquePointer? = url.path.withCString { modelPtr in
            "cpu".withCString { providerPtr in
                "".withCString { emptyPtr in
                    var config = SherpaOnnxVadModelConfig()
                    config.silero_vad = SherpaOnnxSileroVadModelConfig(
                        model: modelPtr,
                        threshold: 0.45,
                        min_silence_duration: silenceSec,
                        min_speech_duration: 0.12,
                        window_size: Int32(Self.frameWindowSize),
                        max_speech_duration: maxSpeechSec
                    )
                    config.ten_vad = SherpaOnnxTenVadModelConfig(
                        model: emptyPtr,
                        threshold: 0.5,
                        min_silence_duration: silenceSec,
                        min_speech_duration: 0.12,
                        window_size: 256,
                        max_speech_duration: maxSpeechSec
                    )
                    config.sample_rate = Int32(Self.sampleRate)
                    config.num_threads = 1
                    config.provider = providerPtr
                    config.debug = 0
                    return SherpaOnnxCreateVoiceActivityDetector(&config, max(30.0, maxSpeechSec + 10.0))
                }
            }
        }
        if let ptr = created {
            vadBox = NativeStreamingVADBox(pointer: ptr)
        }
        #endif
    }

    private func resetVADHandle() {
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        if let vad = vadBox?.pointer {
            SherpaOnnxVoiceActivityDetectorReset(vad)
        }
        #endif
    }

    private func computeFrameRMS(_ frame: [Float]) -> Float {
        guard !frame.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in frame {
            sumSq += s * s
        }
        return sqrt(sumSq / Float(frame.count))
    }
}

// MARK: - RAII VAD 原生句柄容器

#if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
private final class NativeStreamingVADBox: @unchecked Sendable {
    let pointer: OpaquePointer

    init(pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        SherpaOnnxDestroyVoiceActivityDetector(pointer)
    }
}
#endif
