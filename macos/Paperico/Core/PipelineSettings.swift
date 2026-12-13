import Foundation

/// LLM 角色解析占位:支持按角色可选覆盖，未设置时回退到主配置。
enum LLMRole: String, Codable, CaseIterable, Sendable, Equatable {
    case translation   // 翻译 + 实体抽取
    case summary       // 逻辑链 + 摘要
    case chat          // 对话
    case notes         // 笔记合成

    static let noteSynthesis: LLMRole = .notes
}

@MainActor
protocol PipelineSettingsProviding: AnyObject {
    var loading: Bool { get }
    var readingCredentials: Bool { get }
    var credentialsNeedAuthorization: Bool { get }
    func readSavedCredentials(allowInteraction: Bool) async
    func llmConfig(for role: LLMRole) -> AnalysisEngine.LLMConfig
    func mineruClientConfig() -> MinerUClient.Config
    func invalidateTools(for config: AnalysisEngine.LLMConfig)
}

extension PipelineSettingsProviding {
    func readSavedCredentials() async {
        await readSavedCredentials(allowInteraction: false)
    }
}

@MainActor
protocol ChemistrySettingsProviding: AnyObject {
    var credentialsNeedAuthorization: Bool { get }
    var chemistryCredentialConfigured: Bool { get }
    var chemistryCredentialRevision: String { get }
    func readSavedCredentials(allowInteraction: Bool) async
    func llmConfig(for role: LLMRole) -> AnalysisEngine.LLMConfig
    func chemistryClientConfig() -> ChemClient.Configuration
}

extension ChemistrySettingsProviding {
    func readSavedCredentials() async {
        await readSavedCredentials(allowInteraction: false)
    }
}
