import SwiftUI

/// StateObject 延迟执行初始化表达式，避免窗口重排时构造随后又被 SwiftUI 丢弃的讲题会话。
/// 具体状态由各控制器的 Observation 属性驱动，宿主只负责它们的生命周期。
@MainActor
class LessonSessionOwner: ObservableObject {
    let controller: LessonSessionController
    private var editorVoice: LiveVoiceSessionController?

    init(windowID: String) {
        controller = LessonSessionController(windowID: windowID)
    }

    /// 首页讲题不需要编辑器的实时语音助手。
    var liveVoice: LiveVoiceSessionController {
        if let editorVoice { return editorVoice }
        let voice = LiveVoiceSessionController()
        editorVoice = voice
        return voice
    }

    func detachHost() {
        // 先通知语音助手退出讲题，再解除设置、保存及语音移交回调。
        if controller.isPresented || controller.isSessionActive { controller.endSession() }
        controller.onSessionActiveChanged = nil
        controller.onOpenAISettings = nil
        controller.onCommitSave = nil
        editorVoice?.onRequestEnterTeachingMode = nil
        editorVoice?.stop()
        editorVoice = nil
    }
}
