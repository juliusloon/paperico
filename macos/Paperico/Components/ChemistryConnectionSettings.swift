import SwiftUI

struct ChemistryConnectionSettings: View {
    @Environment(\.palette) private var palette
    @Environment(SettingsStore.self) private var settings
    @State private var baseUrl = "https://mineru.net"
    @State private var useExisting = true
    @State private var key = ""
    @State private var showKey = false
    @State private var testing = false
    @State private var saving = false
    @State private var message = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("MinerU.Chem")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.gray800)
                Text("分子识别使用独立的化学任务，提交前确认文档与范围。")
                    .font(.system(size: 12.5))
                    .lineSpacing(4)
                    .foregroundStyle(palette.gray500)
                    .fixedSize(horizontal: false, vertical: true)
            }
            field("服务根地址") {
                FormTextField(text: $baseUrl, placeholder: "https://mineru.net")
                    .accessibilityLabel("化学服务根地址")
            }
            Toggle("沿用已保存的 MinerU Token", isOn: $useExisting)
                .toggleStyle(.switch)
            if !useExisting {
                field("Chem Token") {
                    FormSecretField(
                        text: $key,
                        placeholder: "填写自己的 Chem Token，留空保留已存凭据",
                        visible: $showKey
                    )
                }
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
                Text(message)
                    .font(.system(size: 12.5))
                    .lineSpacing(4)
                    .foregroundStyle(failed ? palette.danger : palette.gray500)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            baseUrl = settings.chemistryConfig.baseUrl
            useExisting = settings.chemistryConfig.useMinerUToken
        }
    }

    private func field<V: View>(_ label: String, @ViewBuilder content: () -> V) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Text(label)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.gray700)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 88, alignment: .leading)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
