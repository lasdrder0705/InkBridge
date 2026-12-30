import Foundation
import XCTest
@testable import InkBridgeKit

@MainActor
final class TeachingConfigurationTests: XCTestCase {

    private func makeSandbox() throws -> (
        directory: URL,
        storageURL: URL,
        keychain: InMemoryAIKeychainStore
    ) {
        let suiteName = "TeachingConfigurationTests-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return (
            directory: directory,
            storageURL: directory.appendingPathComponent("UnifiedAIProfiles.v1.json"),
            keychain: InMemoryAIKeychainStore()
        )
    }

    // MARK: 1. 旧版 3 角色 / 4 角色 JSON 向后兼容解码（缺少 teaching 键零报错）

    func testLegacySnapshotWithoutTeachingKeyDecodesCleanlyWithDefaults() throws {
        let profileID = UUID()
        let legacyFourRoleJSON = """
        {
          "schemaVersion": 1,
          "profiles": [
            {
              "id": "\(profileID.uuidString)",
              "name": "主力 Gemini",
              "provider": "google",
              "baseURL": "https://generativelanguage.googleapis.com/v1beta",
              "auth": "auto",
              "root": false,
              "defaultModel": "gemini-2.5-flash",
              "cachedModels": ["gemini-2.5-flash"],
              "isEnabled": true
            }
          ],
          "bindings": {
            "recognition": {
              "profileID": "\(profileID.uuidString)",
              "triggerMode": "manualOnly",
              "autoTriggerDelaySeconds": 1.4,
              "defaultTaskMode": "detailed",
              "timeoutSeconds": 45,
              "isEnabled": true
            },
            "authoring": {
              "profileID": "\(profileID.uuidString)",
              "modelOverride": "gemini-2.5-pro"
            },
            "critic": {},
            "realtimeVoice": {
              "profileID": "\(profileID.uuidString)",
              "preferredTransport": "auto",
              "thinkingEffort": "low",
              "enableVoicePlayback": false,
              "allowPaidCloudTTS": false,
              "enableBargeIn": true,
              "showSubtitles": true,
              "preferenceVersion": 3
            }
          },
          "migration": {
            "schemaVersion": 1,
            "bucketAMigrated": true,
            "bucketBMigrated": true,
            "migratedLegacyRecognitionIDs": []
          }
        }
        """

        let snapshot = try JSONDecoder().decode(
            UnifiedAIServiceSnapshot.self,
            from: Data(legacyFourRoleJSON.utf8)
        )
        let teaching = snapshot.bindings.teaching
        XCTAssertTrue(teaching.isEnabled)
        XCTAssertTrue(teaching.isDynamicGeometryEnabled)
        XCTAssertEqual(teaching.followMode, .followRecognition)
        XCTAssertNil(teaching.profileID)
        XCTAssertNil(teaching.modelOverride)
        XCTAssertEqual(teaching.protocolPreference, .auto)
        XCTAssertEqual(teaching.defaultStyle, .detailed)
        XCTAssertEqual(teaching.speechRate, 1.0, accuracy: 1e-9)
        XCTAssertNil(teaching.preferredLocalVoiceID, "默认端侧音色应为 nil 自动优选，不得硬编码 macOS Tingting")
        XCTAssertFalse(teaching.onDeviceSpeechRecognitionOnly)
        XCTAssertEqual(teaching.silenceCommitSeconds, 0.8, accuracy: 1e-9)
        XCTAssertTrue(teaching.handsFreeBargeInEnabled)
        XCTAssertEqual(teaching.bargeInSensitivity, 0.55, accuracy: 1e-9)
        XCTAssertFalse(teaching.autoContinueAfterBranch)
        XCTAssertTrue(teaching.showSubtitlesOnExternalDisplay)
        XCTAssertTrue(teaching.confirmMaterialBeforeSend)
        XCTAssertEqual(teaching.defaultBoardLayout, .auto)
        XCTAssertEqual(teaching.defaultGradeLevel, .auto)
        XCTAssertEqual(teaching.canvasTheme, .warmIvory)
        XCTAssertEqual(teaching.thinkingEffort, .auto)

        // 同时验证旧版 3 角色（同时缺少 realtimeVoice 与 teaching）也可通过 UnifiedAIRoleBindings 别名无错解码
        let legacyThreeRoleBindingsJSON = """
        {
          "recognition": { "profileID": "\(profileID.uuidString)" },
          "authoring": { "profileID": "\(profileID.uuidString)" },
          "critic": {}
        }
        """
        let decodedBindings = try JSONDecoder().decode(
            UnifiedAIRoleBindings.self,
            from: Data(legacyThreeRoleBindingsJSON.utf8)
        )
        XCTAssertEqual(decodedBindings.recognition.profileID, profileID)
        XCTAssertEqual(decodedBindings.teaching, AITeachingRoleBinding())
        XCTAssertFalse(decodedBindings.realtimeVoice.allowPaidCloudTTS)

        // 直接从磁盘加载旧 4 角色存档也能无损工作
        let sb = try makeSandbox()
        try Data(legacyFourRoleJSON.utf8).write(to: sb.storageURL, options: .atomic)
        let store = UnifiedAIServiceStore(storageURL: sb.storageURL, unifiedKeychain: sb.keychain)
        XCTAssertFalse(store.hasCorruptDiskSnapshot)
        XCTAssertEqual(store.profiles.count, 1)
        XCTAssertEqual(store.resolvedTeachingProfile()?.id, profileID)
        XCTAssertEqual(store.resolvedTeachingModel(), "gemini-2.5-flash")
        XCTAssertEqual(store.bindings.teaching, AITeachingRoleBinding())
    }

    // MARK: 2. 边界钳位与非法输入防护

    func testTeachingBindingBoundaryClampingAndSanitization() throws {
        // 构造器边界钳位
        let low = AITeachingRoleBinding(
            modelOverride: "   ",
            speechRate: 0.2,
            preferredLocalVoiceID: "  \n  ",
            silenceCommitSeconds: 0.05,
            bargeInSensitivity: -0.5
        )
        XCTAssertNil(low.modelOverride)
        XCTAssertNil(low.preferredLocalVoiceID)
        XCTAssertEqual(low.speechRate, 0.8, accuracy: 1e-9)
        XCTAssertEqual(low.silenceCommitSeconds, 0.4, accuracy: 1e-9)
        XCTAssertEqual(low.bargeInSensitivity, 0.1, accuracy: 1e-9)

        let high = AITeachingRoleBinding(
            modelOverride: "  gpt-4.1  ",
            speechRate: 4.0,
            preferredLocalVoiceID: "  com.apple.voice.enhanced.zh-CN.Yue  ",
            silenceCommitSeconds: 9.9,
            bargeInSensitivity: 3.5
        )
        XCTAssertEqual(high.modelOverride, "gpt-4.1")
        XCTAssertEqual(high.preferredLocalVoiceID, "com.apple.voice.enhanced.zh-CN.Yue")
        XCTAssertEqual(high.speechRate, 1.5, accuracy: 1e-9)
        XCTAssertEqual(high.silenceCommitSeconds, 2.5, accuracy: 1e-9)
        XCTAssertEqual(high.bargeInSensitivity, 1.0, accuracy: 1e-9)

        // 4 档支持语速精确匹配与最近档吸附 + NaN/Infinity 防护
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(0.8), 0.8, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(1.0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(1.25), 1.25, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(1.5), 1.5, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(0.88), 0.8, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(0.96), 1.0, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(1.2), 1.25, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(1.42), 1.5, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(.nan), 1.0, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(.infinity), 1.5, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.normalizedSpeechRate(-.infinity), 0.8, accuracy: 1e-9)

        XCTAssertEqual(AITeachingRoleBinding.clampSilenceCommitSeconds(.nan), 0.8, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.clampSilenceCommitSeconds(.infinity), 2.5, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.clampSilenceCommitSeconds(-.infinity), 0.4, accuracy: 1e-9)

        XCTAssertEqual(AITeachingRoleBinding.clampBargeInSensitivity(.nan), 0.55, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.clampBargeInSensitivity(.infinity), 1.0, accuracy: 1e-9)
        XCTAssertEqual(AITeachingRoleBinding.clampBargeInSensitivity(-.infinity), 0.1, accuracy: 1e-9)

        // JSON 越界值解码同样自动钳位
        let dirtyJSON = """
        {
          "speechRate": 12.0,
          "silenceCommitSeconds": 0.1,
          "bargeInSensitivity": 2.5,
          "modelOverride": "   ",
          "preferredLocalVoiceID": ""
        }
        """
        let decoded = try JSONDecoder().decode(AITeachingRoleBinding.self, from: Data(dirtyJSON.utf8))
        XCTAssertEqual(decoded.speechRate, 1.5, accuracy: 1e-9)
        XCTAssertEqual(decoded.silenceCommitSeconds, 0.4, accuracy: 1e-9)
        XCTAssertEqual(decoded.bargeInSensitivity, 1.0, accuracy: 1e-9)
        XCTAssertNil(decoded.modelOverride)
        XCTAssertNil(decoded.preferredLocalVoiceID)
        XCTAssertTrue(decoded.isEnabled)
        XCTAssertTrue(decoded.isDynamicGeometryEnabled)
        XCTAssertEqual(decoded.defaultGradeLevel, .auto)
        XCTAssertEqual(decoded.canvasTheme, .warmIvory)
        XCTAssertEqual(decoded.thinkingEffort, .auto)
    }

    // MARK: 3. 5 角色绑定切换、解析与持久化落盘

    func testFiveRoleBindingsSwitchingResolutionAndPersistence() throws {
        let sb = try makeSandbox()
        let store = UnifiedAIServiceStore(storageURL: sb.storageURL, unifiedKeychain: sb.keychain)

        let pRec = AIServiceProfile(
            name: "识别 OpenAI",
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o"
        )
        let pVoice = AIServiceProfile(
            name: "实时 Gemini",
            provider: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-2.5-flash"
        )
        let pTeach = AIServiceProfile(
            name: "讲题 Claude",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            defaultModel: "claude-sonnet-4-20250514"
        )
        try store.upsertProfile(pRec, apiKey: "sk-rec-secret")
        try store.upsertProfile(pVoice, apiKey: "AIza-voice-secret")
        try store.upsertProfile(pTeach, apiKey: "sk-ant-teach-secret")

        store.updateRecognitionBinding {
            $0.profileID = pRec.id
            $0.modelOverride = "gpt-4.1"
        }
        store.updateRealtimeVoiceBinding {
            $0.profileID = pVoice.id
            $0.modelOverride = "gemini-2.5-pro"
        }

        var teachingNotifications = 0
        store.onTeachingBindingChanged = {
            teachingNotifications += 1
        }

        // 1) 默认 .followRecognition：跟随笔记识别模型与 modelOverride
        XCTAssertEqual(store.bindings.teaching.followMode, .followRecognition)
        XCTAssertEqual(store.resolvedTeachingProfile()?.id, pRec.id)
        XCTAssertEqual(store.resolvedTeachingModel(), "gpt-4.1")
        let recEffective = try XCTUnwrap(store.effectiveTeachingConfiguration())
        XCTAssertEqual(recEffective.id, pRec.id)
        XCTAssertEqual(recEffective.model, "gpt-4.1")
        XCTAssertEqual(recEffective.effectiveProtocolKind, .openai)
        XCTAssertTrue(recEffective.isEnabled)

        // 2) 切换为 .followRealtimeVoice：跟随实时语音模型
        store.updateTeachingBinding {
            $0.followMode = .followRealtimeVoice
        }
        XCTAssertEqual(teachingNotifications, 1)
        XCTAssertEqual(store.resolvedTeachingProfile()?.id, pVoice.id)
        XCTAssertEqual(store.resolvedTeachingModel(), "gemini-2.5-pro")
        let voiceEffective = try XCTUnwrap(store.effectiveTeachingConfiguration())
        XCTAssertEqual(voiceEffective.id, pVoice.id)
        XCTAssertEqual(voiceEffective.model, "gemini-2.5-pro")
        XCTAssertEqual(voiceEffective.effectiveProtocolKind, .google)

        // 3) 切换为 .custom 并修改全部偏好项 + 验证边界钳位
        store.updateTeachingBinding {
            $0.isEnabled = true
            $0.isDynamicGeometryEnabled = false
            $0.followMode = .custom
            $0.profileID = pTeach.id
            $0.modelOverride = "claude-opus-4-20250514"
            $0.protocolPreference = .toolCall
            $0.defaultStyle = .hintsOnly
            $0.speechRate = 1.24 // 应吸附到 1.25
            $0.preferredLocalVoiceID = "system:female"
            $0.onDeviceSpeechRecognitionOnly = true
            $0.silenceCommitSeconds = 3.5 // 应钳位到 2.5
            $0.handsFreeBargeInEnabled = false
            $0.bargeInSensitivity = 0.02 // 应钳位到 0.1
            $0.autoContinueAfterBranch = true
            $0.showSubtitlesOnExternalDisplay = false
            $0.confirmMaterialBeforeSend = false
            $0.defaultBoardLayout = .sideBySide
            $0.defaultGradeLevel = .middle
            $0.canvasTheme = .blackboardDark
            $0.thinkingEffort = .low
        }
        XCTAssertEqual(teachingNotifications, 2)
        XCTAssertEqual(store.resolvedTeachingProfile()?.id, pTeach.id)
        XCTAssertEqual(store.resolvedTeachingModel(), "claude-opus-4-20250514")
        XCTAssertTrue(store.profile(id: pTeach.id)?.cachedModels.contains("claude-opus-4-20250514") == true)

        // 其他角色不受干扰
        XCTAssertEqual(store.resolvedRecognitionProfile()?.id, pRec.id)
        XCTAssertEqual(store.resolvedRecognitionModel(), "gpt-4.1")
        XCTAssertEqual(store.resolvedRealtimeVoiceProfile()?.id, pVoice.id)
        XCTAssertEqual(store.resolvedRealtimeVoiceModel(), "gemini-2.5-pro")

        // 禁用总开关后 effectiveTeachingConfiguration.isEnabled 为 false
        store.updateTeachingBinding { $0.isEnabled = false }
        XCTAssertEqual(store.effectiveTeachingConfiguration()?.isEnabled, false)
        store.updateTeachingBinding { $0.isEnabled = true }
        XCTAssertEqual(store.effectiveTeachingConfiguration()?.isEnabled, true)

        // 落盘重载校验全部字段无损恢复，且 JSON 不含明文密钥
        let rawJSON = try String(contentsOf: sb.storageURL, encoding: .utf8)
        XCTAssertFalse(rawJSON.contains("sk-rec-secret"))
        XCTAssertFalse(rawJSON.contains("AIza-voice-secret"))
        XCTAssertFalse(rawJSON.contains("sk-ant-teach-secret"))

        let reloaded = UnifiedAIServiceStore(storageURL: sb.storageURL, unifiedKeychain: sb.keychain)
        let t = reloaded.bindings.teaching
        XCTAssertTrue(t.isEnabled)
        XCTAssertFalse(t.isDynamicGeometryEnabled)
        XCTAssertEqual(t.followMode, .custom)
        XCTAssertEqual(t.profileID, pTeach.id)
        XCTAssertEqual(t.modelOverride, "claude-opus-4-20250514")
        XCTAssertEqual(t.protocolPreference, .toolCall)
        XCTAssertEqual(t.defaultStyle, .hintsOnly)
        XCTAssertEqual(t.speechRate, 1.25, accuracy: 1e-9)
        XCTAssertEqual(t.preferredLocalVoiceID, "system:female")
        XCTAssertTrue(t.onDeviceSpeechRecognitionOnly)
        XCTAssertEqual(t.silenceCommitSeconds, 2.5, accuracy: 1e-9)
        XCTAssertFalse(t.handsFreeBargeInEnabled)
        XCTAssertEqual(t.bargeInSensitivity, 0.1, accuracy: 1e-9)
        XCTAssertTrue(t.autoContinueAfterBranch)
        XCTAssertFalse(t.showSubtitlesOnExternalDisplay)
        XCTAssertFalse(t.confirmMaterialBeforeSend)
        XCTAssertEqual(t.defaultBoardLayout, .sideBySide)
        XCTAssertEqual(t.defaultGradeLevel, .middle)
        XCTAssertEqual(t.canvasTheme, .blackboardDark)
        XCTAssertEqual(t.thinkingEffort, .low)
        XCTAssertEqual(reloaded.effectiveTeachingConfiguration()?.thinkingEffort, .low)
    }

    // MARK: 3b. AI 讲题独立思考强度与模型能力画像（零受识别/实时语音思考档位串扰）

    func testTeachingThinkingEffortIndependentExposureAndModelCapabilityResolution() throws {
        let sb = try makeSandbox()
        let store = UnifiedAIServiceStore(storageURL: sb.storageURL, unifiedKeychain: sb.keychain)

        let pKimi = AIServiceProfile(
            name: "Kimi Code",
            provider: .openai,
            baseURL: "https://api.kimi.com/coding/v1",
            defaultModel: "k3.2-flash"
        )
        let pOpenAI = AIServiceProfile(
            name: "OpenAI",
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o"
        )
        let pGemini = AIServiceProfile(
            name: "Gemini",
            provider: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-2.5-flash"
        )
        try store.upsertProfile(pKimi, apiKey: "sk-kimi")
        try store.upsertProfile(pOpenAI, apiKey: "sk-openai")
        try store.upsertProfile(pGemini, apiKey: "AIza-gemini")

        // 1) 识别模型设为最高思考，但讲题独立 thinkingEffort 默认仍为 .auto（不被识别的 .max 覆盖）
        store.updateRecognitionBinding {
            $0.profileID = pKimi.id
            $0.modelOverride = nil
            $0.thinkingEffort = .max
        }
        XCTAssertEqual(store.bindings.teaching.followMode, .followRecognition)
        XCTAssertEqual(store.bindings.teaching.thinkingEffort, .auto)
        XCTAssertEqual(store.effectiveTeachingConfiguration()?.thinkingEffort, .auto)

        let kimiProfile = store.resolvedTeachingThinkingProfile()
        XCTAssertTrue(kimiProfile.supportsThinkingControl)
        XCTAssertEqual(kimiProfile.supportedLevels, [.low, .high, .max])
        XCTAssertEqual(kimiProfile.effectiveRealtimeLevel(for: .auto), .low)

        // 2) 识别角色覆写为非思考模型 gpt-4o 时，resolvedTeachingThinkingProfile 准确跟随覆写后的模型
        store.updateRecognitionBinding {
            $0.profileID = pOpenAI.id
            $0.modelOverride = "gpt-4o"
        }
        XCTAssertFalse(store.resolvedTeachingThinkingProfile().supportsThinkingControl)

        // 3) 识别角色覆写为推理模型 gpt-5.2 时，resolvedTeachingThinkingProfile 跟随覆写识别到思考能力
        store.updateRecognitionBinding {
            $0.modelOverride = "gpt-5.2"
        }
        let gpt52Profile = store.resolvedTeachingThinkingProfile()
        XCTAssertTrue(gpt52Profile.supportsThinkingControl)
        XCTAssertTrue(gpt52Profile.supportedLevels.contains(.minimal))

        // 4) 讲题显式调整 thinkingEffort 后，在 followRecognition / followRealtimeVoice / custom 三种模式下均忠实透出
        store.updateRealtimeVoiceBinding {
            $0.profileID = pGemini.id
            $0.thinkingEffort = .high
        }
        store.updateTeachingBinding {
            $0.followMode = .followRealtimeVoice
            $0.thinkingEffort = .minimal
        }
        XCTAssertEqual(store.effectiveTeachingConfiguration()?.thinkingEffort, .minimal)
        let geminiProfile = store.resolvedTeachingThinkingProfile()
        XCTAssertTrue(geminiProfile.supportsThinkingControl)
        XCTAssertEqual(geminiProfile.supportedLevels, [.none, .low, .medium, .high])

        store.updateTeachingBinding {
            $0.followMode = .custom
            $0.profileID = pKimi.id
            $0.modelOverride = "k3.2-flash"
            $0.thinkingEffort = .high
        }
        XCTAssertEqual(store.effectiveTeachingConfiguration()?.thinkingEffort, .high)

        // 落盘重载校验 thinkingEffort 持久保留
        let reloaded = UnifiedAIServiceStore(storageURL: sb.storageURL, unifiedKeychain: sb.keychain)
        XCTAssertEqual(reloaded.bindings.teaching.thinkingEffort, .high)
        XCTAssertEqual(reloaded.effectiveTeachingConfiguration()?.thinkingEffort, .high)
    }

    // MARK: 4. 删除服务商时安全清理与回退 bindings.teaching

    func testDeletingTeachingProfileSafelyClearsAndFallsBack() throws {
        let sb = try makeSandbox()
        let store = UnifiedAIServiceStore(storageURL: sb.storageURL, unifiedKeychain: sb.keychain)

        let p1 = AIServiceProfile(name: "主用 OpenAI", provider: .openai, defaultModel: "gpt-4o")
        let p2 = AIServiceProfile(name: "专用讲题 Gemini", provider: .google, defaultModel: "gemini-2.5-pro")
        try store.upsertProfile(p1, apiKey: "sk-1")
        try store.upsertProfile(p2, apiKey: "AIza-2")

        store.updateRecognitionBinding {
            $0.profileID = p1.id
        }
        _ = try store.selectUnifiedProfile(role: "teaching", profileID: p2.id.uuidString, model: "gemini-2.5-pro")
        XCTAssertEqual(store.bindings.teaching.followMode, .custom)
        XCTAssertEqual(store.bindings.teaching.profileID, p2.id)
        XCTAssertEqual(store.resolvedTeachingProfile()?.id, p2.id)

        var notified = 0
        store.onTeachingBindingChanged = { notified += 1 }

        // 删除 p2：teaching.profileID / modelOverride 必须安全清空并回退到跟随识别方案（p1）
        try store.deleteProfile(id: p2.id)
        XCTAssertEqual(notified, 1)
        XCTAssertNil(store.bindings.teaching.profileID)
        XCTAssertNil(store.bindings.teaching.modelOverride)
        XCTAssertEqual(store.bindings.teaching.followMode, .followRecognition)
        XCTAssertEqual(store.resolvedTeachingProfile()?.id, p1.id)
        XCTAssertEqual(store.resolvedTeachingModel(), "gpt-4o")
        XCTAssertEqual(store.effectiveTeachingConfiguration()?.id, p1.id)
        XCTAssertNil(try sb.keychain.loadAPIKey(for: p2.keychainAccount))
    }

    func testTeachingNotificationPropagatesWhenFollowedRoleChanges() throws {
        let sb = try makeSandbox()
        let store = UnifiedAIServiceStore(storageURL: sb.storageURL, unifiedKeychain: sb.keychain)

        let p1 = AIServiceProfile(name: "A", provider: .openai, defaultModel: "gpt-4o")
        let p2 = AIServiceProfile(name: "B", provider: .google, defaultModel: "gemini-2.5-flash")
        try store.upsertProfile(p1, apiKey: "sk-a")
        try store.upsertProfile(p2, apiKey: "AIza-b")

        var notified = 0
        store.onTeachingBindingChanged = { notified += 1 }

        // 默认 .followRecognition：改识别角色时同步通知讲题
        store.updateRecognitionBinding { $0.profileID = p2.id }
        XCTAssertEqual(notified, 1)
        XCTAssertEqual(store.resolvedTeachingProfile()?.id, p2.id)

        // 切到 .followRealtimeVoice：改实时语音时同步通知讲题
        store.updateTeachingBinding { $0.followMode = .followRealtimeVoice }
        XCTAssertEqual(notified, 2)
        store.updateRealtimeVoiceBinding { $0.profileID = p1.id }
        XCTAssertEqual(notified, 3)
        XCTAssertEqual(store.resolvedTeachingProfile()?.id, p1.id)
    }
}
