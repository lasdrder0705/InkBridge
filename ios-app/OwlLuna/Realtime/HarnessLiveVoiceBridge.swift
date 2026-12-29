import Foundation
import InkBridgeKit
import UIKit

// MARK: - 场景 A（Harness 课件工坊）实时语音联动协议与桥接中枢

/// Harness 工坊当前运行态快照（与 Web 侧 `window.labReadVoiceState()` 契约 1:1 对齐）。
struct HarnessLiveVoiceState: Equatable, Sendable {
    var busy: Bool
    var chatID: String
    var title: String
    var page: Int
    var linked: Bool

    init(
        busy: Bool = false,
        chatID: String = "",
        title: String = "",
        page: Int = 0,
        linked: Bool = false
    ) {
        self.busy = busy
        self.chatID = chatID
        self.title = title
        self.page = page
        self.linked = linked
    }
}

/// Harness 课件工坊宿主（`CourseAuthoringView` / `LabHost`）需实现的最小协议，用于承接实时语音联动指令。
@MainActor
protocol HarnessLiveVoiceDelegate: AnyObject {
    /// 读取工坊当前是否忙碌、当前页码、课件标题与绑定状态。
    func readVoiceState() async -> HarnessLiveVoiceState
    /// 将实时语音工具产出的 `CoursewareLiveActionCommand` 下发给 `window.labVoiceDispatch(...)`。
    func dispatchVoiceCommand(_ command: CoursewareLiveActionCommand) async -> String
    /// 截取当前课件预览画面，供实时多模态模型边看边改。
    func capturePreviewSnapshot() async -> UIImage?
    /// 读取当前幻灯片/章节的精简文本摘要。
    func currentSlideSummary() async -> String?
    /// 在课件预览或工坊画面上直接执行点击、滑动、翻页等 UI 交互动作。
    func performPreviewUIAction(_ command: UIInteractionCommand) async -> String
}

/// 场景 A 实时语音与 Harness 课件工坊之间的洁净桥接层：
/// - 负责在 `CourseAuthoringView` / `Host.swift` 接入前提供完整的协议定义、弱引用注册表与 JS 调度脚本生成器；
/// - 严格对齐 Web 侧 `window.labVoiceDispatch({ op, page, instruction })` 与 `window.labReadVoiceState()` 契约，
///   支持逐页创建/修改、运行中实时纠偏（`steer_running`）、翻页与视觉复检。
@MainActor
final class HarnessLiveVoiceBridge {
    static let shared = HarnessLiveVoiceBridge()

    private struct WeakDelegateEntry {
        let id: ObjectIdentifier
        weak var delegate: (any HarnessLiveVoiceDelegate)?
    }

    private var entries: [WeakDelegateEntry] = []

    /// 当一条课件联动指令完成派发时回调，供 UI 显示克制单行状态提示。
    var onActionDispatched: ((_ command: CoursewareLiveActionCommand, _ resultSummary: String) -> Void)?

    var activeDelegate: (any HarnessLiveVoiceDelegate)? {
        pruneDeadDelegates()
        return entries.last?.delegate
    }

    var isHarnessConnected: Bool {
        activeDelegate != nil
    }

    func register(_ delegate: any HarnessLiveVoiceDelegate) {
        let key = ObjectIdentifier(delegate)
        entries.removeAll { $0.id == key || $0.delegate == nil }
        entries.append(WeakDelegateEntry(id: key, delegate: delegate))
    }

    func unregister(_ delegate: any HarnessLiveVoiceDelegate) {
        let key = ObjectIdentifier(delegate)
        entries.removeAll { $0.id == key || $0.delegate == nil }
    }

    func readState() async -> HarnessLiveVoiceState? {
        guard let delegate = activeDelegate else { return nil }
        return await delegate.readVoiceState()
    }

    func capturePreviewSnapshot() async -> UIImage? {
        guard let delegate = activeDelegate else { return nil }
        return await delegate.capturePreviewSnapshot()
    }

    func currentSlideSummary() async -> String? {
        guard let delegate = activeDelegate else { return nil }
        return await delegate.currentSlideSummary()
    }

    func performUIAction(_ command: UIInteractionCommand) async -> String {
        guard let delegate = activeDelegate else {
            return #"{"ok":false,"detail":"工坊未连接"}"#
        }
        return await delegate.performPreviewUIAction(command)
    }

    /// 执行一条来自实时语音模型的课件联动指令，返回可供 `sendToolResult` 回传的 JSON 字符串。
    func dispatch(_ command: CoursewareLiveActionCommand) async -> String {
        guard let delegate = activeDelegate else {
            return Self.encodeToolResult(
                ok: false,
                op: command.op.rawValue,
                detail: "当前未打开 AI 课件工坊，请先展开右侧分屏或进入课件工坊。"
            )
        }
        let outcome = await delegate.dispatchVoiceCommand(command)
        onActionDispatched?(command, outcome)
        return Self.encodeToolResult(
            ok: true,
            op: command.op.rawValue,
            detail: outcome
        )
    }

    // MARK: - Web 侧 `window.labVoiceDispatch` / `window.labReadVoiceState` 标准化 JS 负载

    /// 生成供 `WKWebView.callAsyncJavaScript` 直接执行的 `window.labVoiceDispatch` 调用负载。
    static func makeDispatchPayload(for command: CoursewareLiveActionCommand) -> [String: Any] {
        var payload: [String: Any] = [
            "op": command.op.rawValue,
            "instruction": command.instruction
        ]
        if let page = command.page {
            payload["page"] = page
        }
        return payload
    }

    /// 供 `Host.swift` 通过 `callAsyncJavaScript` 调用的统一异步脚本（接收 `payload` 参数）。
    static let dispatchAsyncJavaScript = """
    if (typeof window.labVoiceDispatch !== 'function') {
      return JSON.stringify({ ok: false, error: 'labVoiceDispatch_unavailable' });
    }
    const res = await window.labVoiceDispatch(payload);
    return typeof res === 'string' ? res : JSON.stringify(res ?? { ok: true });
    """

    /// 供 `Host.swift` 读取工坊状态的统一脚本。
    static let readVoiceStateJavaScript = """
    (function() {
      if (typeof window.labReadVoiceState !== 'function') return null;
      return window.labReadVoiceState();
    })();
    """

    private func pruneDeadDelegates() {
        entries.removeAll { $0.delegate == nil }
    }

    private static func encodeToolResult(ok: Bool, op: String, detail: String) -> String {
        let dict: [String: Any] = [
            "ok": ok,
            "op": op,
            "detail": detail
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return #"{"ok":false}"#
        }
        return json
    }
}
