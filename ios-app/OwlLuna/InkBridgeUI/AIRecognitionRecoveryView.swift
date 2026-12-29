import SwiftUI
import InkBridgeKit

/// 仅在钥匙串中还有未关联的旧方案，或刚完成精确匹配时显示。
struct AIRecognitionRecoveryView: View {
    let coordinator: AIInkCaptureCoordinator
    @State private var entries: [SavedKey] = []
    @State private var selected: SavedKey?
    @State private var unreadable = false

    private struct SavedKey: Identifiable {
        let id: UUID
        let modified: Date
        var label: String {
            let date = modified == .distantPast ? "已保存" : modified.formatted(date: .abbreviated, time: .shortened)
            return date + " · " + id.uuidString.prefix(4)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if coordinator.matchedProfileIDs.contains(coordinator.activeConfiguration.id) {
                Text("已从本机记录找回识别地址和密钥。原模型无法确认，请检查下方模型名称。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if unreadable {
                Button("暂时无法读取已存密钥，点此重试", action: refresh)
            } else if !entries.isEmpty {
                Text("找回已存密钥").font(.headline)
                Text("以下密钥仍在本机钥匙串里。按保存时间选择，填入原服务地址即可重新使用，无需重新输入密钥。")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(entries) { entry in
                    Button { selected = entry } label: {
                        Label(entry.label, systemImage: "key")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: refresh)
        .onChange(of: coordinator.configurationCatalog.presets.map(\.id)) { _, _ in refresh() }
        .sheet(item: $selected, onDismiss: refresh) { entry in
            RestoreForm(coordinator: coordinator, entry: entry)
        }
    }

    private func refresh() {
        do {
            entries = try coordinator.unlinkedProfiles().map { SavedKey(id: $0.key, modified: $0.value) }
                .sorted { $0.modified > $1.modified }
            unreadable = false
        } catch {
            unreadable = true
        }
    }

    private struct RestoreForm: View {
        let coordinator: AIInkCaptureCoordinator
        let entry: SavedKey
        @Environment(\.dismiss) private var dismiss
        @State private var provider = AIProviderKind.openAICompatible
        @State private var endpoint = ""
        @State private var model = ""
        @State private var error: String?

        private var address: String { endpoint.trimmingCharacters(in: .whitespacesAndNewlines) }
        private var valid: Bool {
            guard let url = URL(string: address, encodingInvalidCharacters: false),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
                  url.query == nil, url.fragment == nil else { return false }
            return true
        }

        var body: some View {
            NavigationStack {
                Form {
                    Section {
                        Label(entry.label, systemImage: "key.fill")
                        Picker("协议", selection: $provider) {
                            ForEach(AIProviderKind.allCases, id: \.self) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        TextField("原服务地址（Base URL）", text: $endpoint)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("填入官方地址") { endpoint = provider.defaultBaseURL }
                        TextField("模型名称，留空使用 \(provider.defaultModel)", text: $model)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    } footer: {
                        Text("请确认这是原来使用该密钥的服务。恢复只在本机新建方案，使用识别或测试连接时才发送请求。")
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .navigationTitle("恢复识别方案")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("恢复并选用", action: restore).disabled(!valid)
                    }
                }
            }
        }

        private func restore() {
            let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanHost = URL(string: address)?.host ?? provider.displayName
            let preset = AIConfiguration(id: entry.id, presetName: cleanHost,
                                         provider: provider, baseURL: address, model: name.isEmpty ? nil : name,
                                         triggerMode: .manualOnly)
            guard valid, !coordinator.configurationCatalog.presets.contains(where: { $0.id == entry.id }),
                  coordinator.hasAPIKey(for: preset) else {
                error = "此密钥已关联其他方案或暂时不可用，请返回刷新。"
                return
            }
            coordinator.upsertConfiguration(preset, select: true)
            dismiss()
        }
    }
}
