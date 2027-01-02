import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
import XCTest
@testable import InkBridgeKit

final class LessonLetterSpeechTests: XCTestCase {
    private let example = "点A在直线MN上，∠DBN=x，∠ECP=y，∠ABN=5x，∠ACP=5y。看点F1。"

    func testSystemVoiceSpellsGeometryInEnglishAndKeepsRawAnchors() {
        let raw = "\u{1D538}" + example
        let norm = NeuTTSMathSpeechNormalizer.normalizeForLesson(raw, target: .systemVoice)
        let runs = LessonSystemSpeechRun.split(norm.spokenText)
        let spellingRuns = runs.filter(\.isSpelling)
        let spelled = spellingRuns.map { $0.text.filter(\.isLetter) }
        XCTAssertEqual(
            spelled,
            ["A", "M", "N", "D", "B", "N", "x", "E", "C", "P", "y", "A", "B", "N", "x", "A", "C", "P", "y", "F"]
        )
        XCTAssertTrue(spellingRuns.allSatisfy { $0.text.filter(\.isLetter).count == 1 })
        XCTAssertTrue(norm.spokenText.contains("五倍x"))
        XCTAssertTrue(norm.spokenText.contains("五倍y"))
        XCTAssertTrue(norm.spokenText.contains("F 一"))

        let nsRaw = raw as NSString
        for run in spellingRuns {
            let letter = try! XCTUnwrap(run.text.first(where: \.isLetter))
            let mapped = norm.mapSpokenRangeToRaw(LessonUTF16Range(start: run.utf16Offset, end: run.utf16Offset + 1))
            XCTAssertEqual(
                nsRaw.substring(with: NSRange(location: mapped.start, length: mapped.end - mapped.start)),
                String(letter)
            )
        }
    }

    func testAdjacentSpellingDelaysAndMidSentenceResumeOffsets() {
        let norm = NeuTTSMathSpeechNormalizer.normalizeForLesson(example, target: .systemVoice)
        let runs = LessonSystemSpeechRun.split(norm.spokenText)
        guard let dIndex = runs.firstIndex(where: { $0.isSpelling && $0.spellingLetter == "D" }) else {
            XCTFail("未找到字母 D 的拼读段")
            return
        }
        XCTAssertEqual(runs[dIndex + 1].spellingLetter, "B")
        XCTAssertEqual(runs[dIndex + 2].spellingLetter, "N")

        let dDelay = LessonSystemSpeechRun.utteranceDelays(at: dIndex, in: runs)
        let bDelay = LessonSystemSpeechRun.utteranceDelays(at: dIndex + 1, in: runs)
        let nDelay = LessonSystemSpeechRun.utteranceDelays(at: dIndex + 2, in: runs)
        XCTAssertEqual(dDelay.pre, 0.01, accuracy: 1e-6)
        XCTAssertEqual(dDelay.post, 0.0, accuracy: 1e-6)
        XCTAssertEqual(bDelay.pre, 0.0, accuracy: 1e-6)
        XCTAssertEqual(bDelay.post, 0.0, accuracy: 1e-6)
        XCTAssertEqual(nDelay.pre, 0.0, accuracy: 1e-6)
        XCTAssertEqual(nDelay.post, 0.03, accuracy: 1e-6)

        // 重复相同字母（如 CC₁ 中的 C C）必须保留柔和气口防止叠粘
        let repeatedNorm = NeuTTSMathSpeechNormalizer.normalizeForLesson("面BCC₁B₁中CC₁=2", target: .systemVoice)
        let repeatedRuns = LessonSystemSpeechRun.split(repeatedNorm.spokenText)
        guard let firstC = repeatedRuns.firstIndex(where: {
            $0.isSpelling && $0.spellingLetter == "C"
        }) else {
            XCTFail("未找到重复字母 C")
            return
        }
        XCTAssertEqual(repeatedRuns[firstC + 1].spellingLetter, "C")
        let ccDelay = LessonSystemSpeechRun.utteranceDelays(at: firstC, in: repeatedRuns)
        XCTAssertGreaterThanOrEqual(ccDelay.post, 0.035)

        // 模拟暂停/拖动进度条从 MN 中间或 DBN 中间续播，全局 UTF-16 偏移仍必须 100% 精确回映原文
        let nsSpoken = norm.spokenText as NSString
        let nsRaw = example as NSString
        let resumeOffsets = [
            runs.first(where: { $0.isSpelling && $0.spellingLetter == "N" })!.utf16Offset,
            runs[dIndex + 1].utf16Offset
        ]
        for startOffset in resumeOffsets {
            let remaining = nsSpoken.substring(from: startOffset)
            for run in LessonSystemSpeechRun.split(remaining) where run.isSpelling {
                let globalOffset = startOffset + run.utf16Offset
                let expectedLetter = String(run.text.first(where: \.isLetter)!)
                let mapped = norm.mapSpokenRangeToRaw(LessonUTF16Range(start: globalOffset, end: globalOffset + 1))
                XCTAssertEqual(
                    nsRaw.substring(with: NSRange(location: mapped.start, length: mapped.end - mapped.start)),
                    expectedLetter
                )
            }
        }
    }

    func testWordsAndUnitsAreNotSpelledAsPoints() {
        let text = "iPad、API、Swift、MP3、https://x.y/a，5kg，sin30°，点A和线段A B。"
        let spoken = NeuTTSMathSpeechNormalizer.normalizeForSystemVoice(text)
        let runs = LessonSystemSpeechRun.split(spoken)
        XCTAssertEqual(runs.filter(\.isSpelling).map { $0.text.filter(\.isLetter) }, ["A", "A", "B"])
        XCTAssertTrue(spoken.contains("千克"))
        XCTAssertTrue(spoken.contains("正弦"))
        XCTAssertEqual(Set(LessonSystemSpeechRun.letterIPA.keys), Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
        XCTAssertTrue(LessonSystemSpeechRun.letterIPA.values.allSatisfy { !$0.contains("ː") })

        #if canImport(AVFoundation)
        let zh = AVSpeechSynthesisVoice(language: "zh-CN")
        let en = AVSpeechSynthesisVoice(language: "en-US")
        for run in runs {
            let utterance = run.makeUtterance(primaryVoice: zh, spellingVoice: en)
            XCTAssertEqual((utterance.speechString as NSString).length, (run.text as NSString).length)
        }
        #endif
    }

    #if canImport(AVFoundation) && os(macOS)
    func testSystemVoiceSynthesizesDistinctLetterEnvelopesForAdjacentGeometryPoints() throws {
        guard let enVoice = AVSpeechSynthesisVoice(language: "en-US") else {
            throw XCTSkip("当前测试环境无 en-US 系统语音")
        }
        let zhVoice = AVSpeechSynthesisVoice(language: "zh-CN")

        func synthesizePCM(_ utterance: AVSpeechUtterance) -> (samples: [Float], sampleRate: Double)? {
            let synth = AVSpeechSynthesizer()
            let done = DispatchSemaphore(value: 0)
            var samples: [Float] = []
            var sampleRate: Double = 22_050
            var finished = false
            synth.write(utterance) { raw in
                guard let buffer = raw as? AVAudioPCMBuffer, buffer.frameLength > 0 else {
                    if !finished {
                        finished = true
                        done.signal()
                    }
                    return
                }
                sampleRate = buffer.format.sampleRate
                let count = Int(buffer.frameLength)
                if let ptr = buffer.floatChannelData?[0] {
                    samples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))
                } else if let ptr = buffer.int16ChannelData?[0] {
                    for i in 0..<count {
                        samples.append(Float(ptr[i]) / 32_768.0)
                    }
                }
            }
            let deadline = Date().addingTimeInterval(6.0)
            while done.wait(timeout: .now()) != .success {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                if Date() > deadline { return nil }
            }
            return samples.isEmpty ? nil : (samples, sampleRate)
        }

        func voicedIslands(in samples: [Float], sampleRate: Double) -> [(start: Double, end: Double)] {
            let win = max(1, Int(sampleRate * 0.01))
            var rms: [Float] = []
            var i = 0
            while i + win <= samples.count {
                var sum: Float = 0
                for j in i..<(i + win) { sum += samples[j] * samples[j] }
                rms.append(sqrt(sum / Float(win)))
                i += win
            }
            let peak = rms.max() ?? 0
            let threshold = max(0.008, peak * 0.10)
            var raw: [(Double, Double)] = []
            var inVoice = false
            var start = 0.0
            for (idx, value) in rms.enumerated() {
                let t = Double(idx) * 0.01
                if value >= threshold && !inVoice {
                    inVoice = true
                    start = t
                } else if value < threshold && inVoice {
                    inVoice = false
                    raw.append((start, t))
                }
            }
            if inVoice {
                raw.append((start, Double(rms.count) * 0.01))
            }
            var merged: [(Double, Double)] = []
            for island in raw {
                if let last = merged.last, island.0 - last.1 < 0.025 {
                    merged[merged.count - 1] = (last.0, island.1)
                } else {
                    merged.append(island)
                }
            }
            return merged
        }

        let cases: [(spoken: String, expectedCount: Int)] = [
            ("M N", 2),
            ("D B N", 3),
            ("E C P", 3)
        ]

        for testCase in cases {
            let runs = LessonSystemSpeechRun.split(testCase.spoken)
            XCTAssertEqual(runs.count, testCase.expectedCount)
            var combined: [Float] = []
            var rate: Double = 22_050
            for (index, run) in runs.enumerated() {
                let utterance = run.makeUtterance(primaryVoice: zhVoice, spellingVoice: enVoice)
                utterance.rate = LessonSystemSpeechRun.spellingBaseRate
                guard let result = synthesizePCM(utterance) else {
                    throw XCTSkip("AVSpeechSynthesizer.write 在当前环境未输出音频")
                }
                rate = result.sampleRate
                let delays = LessonSystemSpeechRun.utteranceDelays(at: index, in: runs)
                if delays.pre > 0 {
                    combined.append(contentsOf: [Float](repeating: 0, count: Int(rate * delays.pre)))
                }
                combined.append(contentsOf: result.samples)
                if delays.post > 0 {
                    combined.append(contentsOf: [Float](repeating: 0, count: Int(rate * delays.post)))
                }
            }
            let islands = voicedIslands(in: combined, sampleRate: rate)
            XCTAssertEqual(islands.count, testCase.expectedCount, "\(testCase.spoken) 必须产出 \(testCase.expectedCount) 个独立清晰的字母发声包络，实际：\(islands)")
            for island in islands {
                let dur = island.end - island.start
                XCTAssertGreaterThanOrEqual(dur, 0.15, "\(testCase.spoken) 存在吞字过短字母：\(islands)")
                XCTAssertLessThanOrEqual(dur, 0.48, "\(testCase.spoken) 存在元音异常拉长：\(islands)")
            }
            for (prev, next) in zip(islands, islands.dropFirst()) {
                XCTAssertGreaterThanOrEqual(next.start - prev.end, 0.10, "\(testCase.spoken) 相邻字母间隔过小易粘连：\(islands)")
            }
        }
    }
    #endif

    func testOfflineAudioAndTimingForMathLetters() async throws {
        let environment = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: environment["NEUTTS_TEST_MODEL_DIR"] ?? "/tmp/neutts-test-models", isDirectory: true)
        guard LocalVoiceRuntimeSupport.isNeuTTSAvailable,
              FileManager.default.fileExists(atPath: dir.appendingPathComponent("neutts-backbone-q8_0.gguf").path),
              FileManager.default.fileExists(atPath: dir.appendingPathComponent("neutts-decoder-q8_0.gguf").path)
        else { throw XCTSkip("未安装本地 NeuTTS 测试语音包") }

        let engine = NeuTTSLocalEngine(modelDirectoryURL: dir,
                                       enableANEAccelerationOverride: false,
                                       enableMathNormalizationOverride: true,
                                       defaultVoiceIDOverride: "neutts:lin")
        let text = example
        let raw = text as NSString
        let offsets = (0..<raw.length).filter { i in
            guard let c = UnicodeScalar(raw.character(at: i)) else { return false }
            return c.isASCII && CharacterSet.letters.contains(c)
        }
        let (pcm, marks, rate) = try await engine.synthesizeCompletePCM24k(
            text: text, voiceID: "neutts:lin", language: "zh", speechRate: 1.0
        )
        let letters = marks.filter { offsets.contains($0.utf16Location) && $0.utf16Length == 1 }
        XCTAssertEqual(letters.map(\.utf16Location), offsets)
        var previousEnd = 0.0
        for mark in letters {
            let end = try XCTUnwrap(mark.endSeconds)
            XCTAssertGreaterThanOrEqual(end - mark.startSeconds, 0.15)
            XCTAssertGreaterThanOrEqual(mark.startSeconds - previousEnd, 0.07)
            XCTAssertLessThanOrEqual(end, Double(pcm.count / 2) / Double(rate) + 0.001)
            previousEnd = end
        }
        if let path = environment["LESSON_LETTER_SAMPLE_WAV"] {
            let wav = RealtimeWAVEncoder.encodePCM16ToWAV(pcm16Data: pcm, sampleRate: rate, channels: 1)
            try wav.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}
