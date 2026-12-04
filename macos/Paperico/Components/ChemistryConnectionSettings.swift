import SwiftUI

struct ChemistryConnectionSettings: View {
    @Environment(\.palette) private var palette
    @Environment(SettingsStore.self) private var settings
    @State private var baseUrl = "https://mineru.net"
    @State private var useExisting = true
    @State private var key = ""
    @State private var testing = false
    @State private var saving = false
    @State private var message = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MinerU.Chem").font(.system(size: 16, weight: .semibold))
            Text("分子识别使用独立的化学任务，提交前确认文档与范围。")
                .font(SheetSpec.captionFont).foregroundStyle(palette.gray500)
            TextField("服务根地址", text: $baseUrl)
                .textFieldStyle(.plain).padding(.horizontal, 14).frame(height: ControlSpec.height)
                .liquidInset(cornerRadius: ControlSpec.radius).accessibilityLabel("化学服务根地址")
            Toggle("沿用已保存的 MinerU Token", isOn: $useExisting)
            if !useExisting {
                SecureField("填写自己的 Chem Token，留空保留已存凭据", text: $key)
                    .textFieldStyle(.plain).padding(.horizontal, 14).frame(height: ControlSpec.height)
                    .liquidInset(cornerRadius: ControlSpec.radius)
            }
            HStack(spacing: 8) {
                ToolbarButton(title: "保存化学服务", icon: "checkmark", busy: saving) {
                    Task {
                        saving = true
                        defer { saving = false }
                        do {
                            try await settings.saveChemistry(baseUrl: baseUrl, useMinerUToken: useExisting, apiKey: key)
                            key = ""
                            failed = false
                            message = "化学服务配置已保存。"
                        } catch { failed = true; message = error.localizedDescription }
                    }
                }
                ToolbarButton(title: "测试连接", icon: Ic.testTube, busy: testing) {
                    Task { await testConnection() }
                }
            }
            if !message.isEmpty {
                Text(message).font(SheetSpec.captionFont)
                    .foregroundStyle(failed ? palette.danger : palette.gray600)
            }
        }
        .task {
            baseUrl = settings.chemistryConfig.baseUrl
            useExisting = settings.chemistryConfig.useMinerUToken
        }
    }

    private func testConnection() async {
        testing = true
        defer { testing = false }
        do {
            let config = try settings.chemistryTestConfig(baseUrl: baseUrl,
                useMinerUToken: useExisting, apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines))
            let result = try await ChemClient(configuration: config).probe()
            failed = !result.authenticated
            message = result.authenticated
                ? "账号有效。今日已处理 \(result.pagesProcessed ?? 0) 页，创建 \(result.jobsCreated ?? 0) 个任务。化学余量需按平台口径查询。"
                : "服务已响应，当前凭据未被识别为注册账号。"
        } catch { failed = true; message = error.localizedDescription }
    }
}
