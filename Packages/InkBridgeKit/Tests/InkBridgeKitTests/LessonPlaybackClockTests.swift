import Foundation
import Testing
@testable import InkBridgeKit

@Suite("答疑起播和讲写同步")
struct LessonPlaybackClockTests {
    @Test("口播已结束时补齐尾笔，估计偏差大也不出现数秒空白，静音播放保留原速")
    func finishLateBoardAfterSpeech() {
        var clock = LessonPlaybackClock(duration: 10, startAt: 3)
        clock.start(at: 1)
        for index in 1...31 {
            let before = clock.mediaTime
            let time = clock.sample(at: 1 + Double(index) / 60, source: .finishingBoard(startAt: 3), playbackRate: 1)
            #expect(time >= before && time - before < 0.24)
        }
        #expect(clock.mediaTime == 10)
        var silent = LessonPlaybackClock(duration: 10, startAt: 3)
        silent.start(at: 1)
        #expect(abs(silent.sample(at: 1.05, source: .silent, playbackRate: 1) - 3.05) < 0.0001)
    }

    @Test("冷启动等 2.5 秒，首句不抢跑，续播只从冻结位置开始", arguments: [0.0, 0.45])
    func waitForActualSpeech(startAt: Double) {
        var clock = LessonPlaybackClock(duration: 1, startAt: startAt)
        for frame in 0...150 {
            let time = clock.sample(at: Double(frame) / 60, source: .speech, playbackRate: 1)
            #expect(time == startAt)
        }
        #expect(!clock.started)
        clock.start(at: 2.5)
        let first = clock.sample(at: 2.52, source: .speech, playbackRate: 1)
        #expect(abs(first - startAt - 0.02) < 1e-8)
        clock.start(at: 2.54)
        #expect(abs(clock.sample(at: 2.55, source: .speech, playbackRate: 1) - startAt - 0.05) < 1e-8)
    }

    @Test("积压的逐词回调不触发进度跳跃，已播画面不倒退，尾帧补齐")
    func queuedSpeechMarks() {
        var clock = LessonPlaybackClock(duration: 2)
        // 词先于 didStart 到达，首笔由下一次显示刷新驱动。
        clock.noteWord(start: 0, end: 0.19, at: 5)
        #expect(clock.started)
        let first = clock.sample(at: 5.02, source: .speech, playbackRate: 1)
        #expect(abs(first - 0.02) < 1e-8)
        for index in 1...9 {
            let start = Double(index) * 0.2
            clock.noteWord(start: start, end: start + 0.18, at: 6.8)
            #expect(clock.mediaTime == first)
        }
        let next = clock.sample(at: 6.8, source: .speech, playbackRate: 1)
        #expect(next > first && next - first <= 0.081)
        clock.noteWord(start: 0, end: 0.1, at: 6.81)
        for index in 1...20 {
            let previous = clock.mediaTime
            let value = clock.sample(at: 6.8 + Double(index) / 60, source: .speech, playbackRate: 1)
            #expect(value > previous && value - previous <= 0.0201)
        }
        // 音频已结束后不跳过板书的中间帧。
        for index in 21...130 {
            let previous = clock.mediaTime
            let value = clock.sample(at: 6.8 + Double(index) / 60, source: .silent, playbackRate: 1)
            #expect(value >= previous && value - previous <= 0.017)
        }
        #expect(clock.mediaTime == 2)
    }

    @Test("PCM 首帧渲染前停表，采样位置只换算一次倍速，静音换速不补积压时间")
    func renderedAndSilentClock() {
        var clock = LessonPlaybackClock(duration: 5, startAt: 0.5)
        clock.start(at: 0)
        #expect(clock.sample(at: 2, source: .rendered(nil), playbackRate: 1.5) == 0.5)
        for i in 1...60 {
            let rendered = 0.5 + Double(i) * 1.5 / 60
            let value = clock.sample(at: 2 + Double(i) / 60, source: .rendered(rendered), playbackRate: 1.5)
            #expect(abs(value - rendered) < 1e-8)
        }
        #expect(clock.sample(at: 3.01, source: .rendered(1.5), playbackRate: 1) == 2)
        let afterStall = clock.sample(at: 6, source: .silent, playbackRate: 1)
        #expect(afterStall > 2 && afterStall < 2.07)
        let slow = clock.sample(at: 6.05, source: .silent, playbackRate: 0.8)
        #expect(abs(slow - afterStall - 0.04) < 1e-8)
    }

    @Test("词尾尚未读到下一锚点，迟到的回调不重画已显示的笔迹")
    func noReplayOnDelayedWord() throws {
        let step = LessonStep(
            say: "先看三角形。", line: "△ABC",
            speechAnchors: [LessonSpeechAnchorMark(anchorID: "a", utf16Offset: 2)],
            syncActions: [LessonSyncBeatAction(id: "s", anchor: "a", op: .drawSegment, zone: .zoneVisual,
                                               target: "row_1(x:0->50%)", durationMs: 600)]
        )
        let clip = LessonVoiceClip(sayText: step.say, duration: 2)
        var plan = LessonTimelineEngine.planStep(step, clip: clip)
        let original = try #require(plan.syncActionSchedules.first)
        let early = LessonTimelineEngine.recalibratePlan(&plan, step: step, reachedRawUTF16End: 2, actualMediaTime: 0)
        #expect(!early)
        let displayed = original.triggerTime + 0.15
        let changed = LessonTimelineEngine.recalibratePlan(
            &plan, step: step, reachedRawUTF16End: 3, actualMediaTime: displayed, displayedMediaTime: displayed
        )
        #expect(changed)
        let updated = try #require(plan.syncActionSchedules.first)
        #expect(updated.isLockedByLiveSpeech)
        #expect(updated.triggerTime == original.triggerTime && updated.endTime == original.endTime)
    }
}
