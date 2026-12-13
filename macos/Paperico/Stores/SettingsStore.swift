import Foundation
import Observation

// MARK: - SettingsStore(原生双 Key 配置)
// `LLMRole` lives in `Core/PipelineSettings.swift` so `PapericoCore` can compile protocol contracts.

struct LLMProfileConfig: Codable, Hashable, Sendable {
    var id: String = "primary"
    var name: String = ""
    var baseUrl: String = ""
    var model: String = ""
    var temperature: Double = 0.3
    var maxTokens: Int = AnalysisEngine.defaultMaxTokens
    var reasoningEffort: String = "medium"
    var streaming: Bool = true
    var supportsTools: Bool? = nil
    var toolsProbeVersion: Int? = nil
}

struct LLMRoleOverride: Codable, Hashable, Sendable {
    var baseUrl: String? = nil
    var model: String? = nil
    var temperature: Double? = nil
    var maxTokens: Int? = nil
    var reasoningEffort: String? = nil
    var streaming: Bool? = nil

    var isEmpty: Bool {
        (baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && (model?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && temperature == nil
            && maxTokens == nil
            && (reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && streaming == nil
    }
}

struct MinerUConfigCore: Codable, Hashable, Sendable {
    var mode: String = "cloud"
    var baseUrl: String = "https://mineru.net/api/v4"
    var localUrl: String = "http://127.0.0.1:7860"
    var defaultOptions: MinerUDefaultOptions = MinerUDefaultOptions()
}

struct ChemistryConfigCore: Codable, Sendable {
    var baseUrl = "https://mineru.net"
    var useMinerUToken = true
    var revision = 0
}

/// 设置真身在本地:LLM 配置与 MinerU 配置存 UserDefaults,两个密钥存 Keychain。
/// `settings` 是为既有视图合成的 AppSettings DTO(掩码密钥 + 默认对话预设)。
@MainActor
@Observable
final class SettingsStore: PipelineSettingsProviding, ChemistrySettingsProviding {
    private(set) var llmProfile: LLMProfileConfig
    private(set) var roleOverrides: [String: LLMRoleOverride] = [:]
    private(set) var mineruConfig: MinerUConfigCore
    private(set) var chemistryConfig: ChemistryConfigCore

    var settings: AppSettings?
    var loading = false
    private var llmCredential = ""
    private var mineruCredential = ""
    private var chemistryCredential = ""
    private var lockedAccounts: Set<KeychainStore.Account> = []
    private var credentialVersion: UInt = 0
    private var toolProbe: (base: String, model: String, key: String, supported: Bool?)?
    private var activeCredentialRead: (id: UUID, allowInteraction: Bool, task: Task<Void, Never>)?
    private let credentials: CredentialStore
    private(set) var credentialError = ""
    var credentialsNeedAuthorization: Bool { !lockedAccounts.isEmpty }
    func credentialNeedsAuthorization(_ account: KeychainStore.Account) -> Bool { lockedAccounts.contains(account) }
    private(set) var readingCredentials = false

    /// 外观等合成设置刷新后的回调(AppStore 借此做一次性迁移)。
    var onSettingsApplied: (() -> Void)?

    private let defaults: UserDefaults
    private static let llmKey = "paperico:llm-profile"
    private static let roleOverridesKey = "paperico:llm-role-overrides"
    private static let mineruKey = "paperico:mineru-config"
    private static let chemistryKey = "paperico:chemistry-config"
    private static let mineruRevisionKey = "paperico:mineru-credential-revision"
    private static let currentToolsProbeVersion = 2

    init(credentials: CredentialStore = .shared, defaults: UserDefaults = .standard) {
        self.credentials = credentials
        self.defaults = defaults
        llmProfile = Self.loadConfig(LLMProfileConfig.self, key: Self.llmKey, defaults: defaults) ?? LLMProfileConfig()
        roleOverrides = Self.loadConfig([String: LLMRoleOverride].self, key: Self.roleOverridesKey, defaults: defaults) ?? [:]
        mineruConfig = Self.loadConfig(MinerUConfigCore.self, key: Self.mineruKey, defaults: defaults) ?? MinerUConfigCore()
        chemistryConfig = Self.loadConfig(ChemistryConfigCore.self, key: Self.chemistryKey, defaults: defaults) ?? ChemistryConfigCore()
        migrateLegacyToolsProbeIfNeeded()
        settings = synthesized
    }

    private static func loadConfig<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(llmProfile) {
            defaults.set(data, forKey: Self.llmKey)
        }
        if roleOverrides.isEmpty {
            defaults.removeObject(forKey: Self.roleOverridesKey)
        } else if let data = try? JSONEncoder().encode(roleOverrides) {
            defaults.set(data, forKey: Self.roleOverridesKey)
        }
        if let data = try? JSONEncoder().encode(mineruConfig) {
            defaults.set(data, forKey: Self.mineruKey)
        }
        if let data = try? JSONEncoder().encode(chemistryConfig) {
            defaults.set(data, forKey: Self.chemistryKey)
        }
    }

    // MARK: - 视图合成

    /// 供既有视图消费的 AppSettings(密钥只出现掩码)。
    var synthesized: AppSettings {
        let key = llmCredential
        let token = mineruCredential
        let profile = ModelProfile(
            id: llmProfile.id,
            name: llmProfile.name.isEmpty ? "主要模型" : llmProfile.name,
            baseUrl: llmProfile.baseUrl,
            apiKeyMasked: Self.maskKey(key),
            apiKeyConfigured: !key.isEmpty,
            model: llmProfile.model,
            temperature: llmProfile.temperature,
            maxTokens: llmProfile.maxTokens,
            reasoningEffort: llmProfile.reasoningEffort,
            streaming: llmProfile.streaming
        )
        return AppSettings(
            modelProfiles: [profile],
            profileAssignment: ProfileAssignment(
                translationAndExtraction: "primary",
                logicChainAndSummary: "primary",
                figureVision: "primary",
                chat: "primary",
                noteSynthesis: "primary"
            ),
            mineru: MinerUSettings(
                mode: mineruConfig.mode,
                baseUrl: mineruConfig.baseUrl,
                localUrl: mineruConfig.localUrl,
                apiKey: Self.maskKey(token),
                apiKeyConfigured: !token.isEmpty,
                defaultOptions: mineruConfig.defaultOptions
            ),
            appearance: AppearanceSettings(
                accentColor: LocalPrefs.accentColor ?? "#2F6FED",
                themeMode: LocalPrefs.themeMode ?? "system",
                readingFontSize: LocalPrefs.readingFontSize ?? 18,
                bilingualLayout: "stacked"
            ),
            chatDefaults: ChatDefaults(
                presetPrompts: Self.defaultPresetPrompts,
                targetLanguage: "zh-CN",
                enableWikilinks: true
            )
        )
    }

    static let defaultPresetPrompts: [PresetPrompt] = [
        PresetPrompt(label: "总结全文", template: "请用200-300字总结这篇论文的核心内容，包括问题、方法、结果和结论。"),
        PresetPrompt(label: "总结方法", template: "请详细总结本文使用的核心方法/技术手段及其创新点。"),
        PresetPrompt(label: "亮点与创新点", template: "请列出本文的主要创新点和亮点贡献。"),
        PresetPrompt(label: "局限与未来方向", template: "请分析本文的局限性以及可能的未来研究方向。"),
        PresetPrompt(label: "提取实验设置", template: "请提取本文的实验设置，包括数据集、评价指标、基线方法和关键超参数。"),
        PresetPrompt(label: "生成自测思考题", template: "请基于本文内容生成5道思考题，帮助我检验对论文的理解程度。"),
    ]

    static func maskKey(_ key: String) -> String {
        guard key.count >= 8 else { return key.isEmpty ? "" : "****" }
        return key.prefix(4) + "****" + key.suffix(4)
    }

    // MARK: - 读写

    func fetch() async {
        loading = true
        defer { loading = false }
        llmProfile = Self.loadConfig(LLMProfileConfig.self, key: Self.llmKey, defaults: defaults) ?? llmProfile
        roleOverrides = Self.loadConfig([String: LLMRoleOverride].self, key: Self.roleOverridesKey, defaults: defaults) ?? roleOverrides
        migrateLegacyToolsProbeIfNeeded()
        mineruConfig = Self.loadConfig(MinerUConfigCore.self, key: Self.mineruKey, defaults: defaults) ?? mineruConfig
        chemistryConfig = Self.loadConfig(ChemistryConfigCore.self, key: Self.chemistryKey, defaults: defaults) ?? chemistryConfig
        await readSavedCredentials()
    }

    private func migrateLegacyToolsProbeIfNeeded() {
        let version = llmProfile.toolsProbeVersion ?? 0
        guard version < Self.currentToolsProbeVersion else { return }
        if llmProfile.supportsTools == false {
            llmProfile.supportsTools = nil
        }
        llmProfile.toolsProbeVersion = Self.currentToolsProbeVersion
        persist()
    }

    func readSavedCredentials(allowInteraction: Bool = false) async {
        while let active = activeCredentialRead {
            await active.task.value
            if !allowInteraction || active.allowInteraction || !credentialsNeedAuthorization {
                return
            }
        }
        readingCredentials = true
        let readId = UUID()
        let version = credentialVersion
        let credentials = self.credentials
        let task = Task { @MainActor [weak self] in
            let snapshot = await Task.detached {
                await credentials.readAll(allowInteraction: allowInteraction)
            }.value
            guard let self else { return }
            if self.activeCredentialRead?.id == readId {
                self.activeCredentialRead = nil
                self.readingCredentials = false
            }
            guard version == self.credentialVersion else { return }
            let llm = snapshot[.llmApiKey]
            let mineru = snapshot[.mineruToken]
            let chemistry = snapshot[.chemistryToken]
            if !llm.needsAuthorization { self.llmCredential = llm.value }
            if !mineru.needsAuthorization { self.mineruCredential = mineru.value }
            if !chemistry.needsAuthorization { self.chemistryCredential = chemistry.value }
            self.credentialError = snapshot.error
            self.lockedAccounts = Set(KeychainStore.Account.allCases.filter { snapshot[$0].needsAuthorization })
            self.settings = self.synthesized
            self.onSettingsApplied?()
        }
        activeCredentialRead = (readId, allowInteraction, task)
        await task.value
    }

    /// 保存唯一 LLM 配置并分配给所有角色;Key 非空时写入 Keychain。
    func saveLLMProfile(profile: ModelProfileCreate) async throws {
        _ = try ServiceURL.endpoint(base: LLMClient.normalizeBaseURL(profile.baseUrl), path: "/chat/completions")
        guard !profile.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PipelineError("请填写模型名称", .llmNotConfigured)
        }
        if !profile.apiKey.trimmingCharacters(in: .whitespaces).isEmpty {
            let key = profile.apiKey.trimmingCharacters(in: .whitespaces)
            try await credentials.write(key, to: .llmApiKey)
            llmCredential = key
            credentialVersion &+= 1
            lockedAccounts.remove(.llmApiKey)
        }
        let base = LLMClient.normalizeBaseURL(profile.baseUrl)
        let matchingProbe = toolProbe.flatMap { $0.base == base && $0.model == profile.model && $0.key == llmCredential ? $0 : nil }
        let previous = LLMClient.normalizeBaseURL(llmProfile.baseUrl) == base && llmProfile.model == profile.model && profile.apiKey.isEmpty ? llmProfile.supportsTools : nil
        let resolvedTools = matchingProbe != nil ? matchingProbe?.supported : previous
        llmProfile = LLMProfileConfig(
            id: profile.id ?? "primary",
            name: profile.name,
            baseUrl: profile.baseUrl,
            model: profile.model,
            temperature: profile.temperature ?? 0.3,
            maxTokens: profile.maxTokens ?? AnalysisEngine.defaultMaxTokens,
            reasoningEffort: profile.reasoningEffort ?? "medium",
            streaming: profile.streaming,
            supportsTools: resolvedTools,
            toolsProbeVersion: Self.currentToolsProbeVersion
        )
        persist()
        settings = synthesized
        onSettingsApplied?()
    }

    /// 保存 MinerU 配置;Token 非空时写入 Keychain。
    func saveMinerU(_ mineru: MinerUSettings) async throws {
        _ = try ServiceURL.endpoint(base: mineru.mode == "local" ? mineru.localUrl : mineru.baseUrl, path: "")
        if !mineru.apiKey.trimmingCharacters(in: .whitespaces).isEmpty {
            let token = mineru.apiKey.trimmingCharacters(in: .whitespaces)
            try await credentials.write(token, to: .mineruToken)
            mineruCredential = token
            defaults.set(defaults.integer(forKey: Self.mineruRevisionKey) + 1, forKey: Self.mineruRevisionKey)
            credentialVersion &+= 1
            lockedAccounts.remove(.mineruToken)
        }
        mineruConfig = MinerUConfigCore(
            mode: mineru.mode,
            baseUrl: mineru.baseUrl,
            localUrl: mineru.localUrl,
            defaultOptions: mineru.defaultOptions
        )
        persist()
        settings = synthesized
        onSettingsApplied?()
    }

    // MARK: - 管线取用

    var chemistryCredentialConfigured: Bool { !chemistryClientConfig().token.isEmpty }

    var chemistryCredentialRevision: String {
        chemistryClientConfig().accountIdentity
    }

    func chemistryClientConfig() -> ChemClient.Configuration {
        ChemClient.Configuration(baseURL: chemistryConfig.baseUrl,
            token: chemistryConfig.useMinerUToken ? mineruCredential : chemistryCredential)
    }

    func chemistryTestConfig(baseUrl: String, useMinerUToken: Bool, apiKey: String) throws -> ChemClient.Configuration {
        try validateChemistryOrigin(baseUrl, useMinerUToken: useMinerUToken)
        let token: String
        if useMinerUToken { token = mineruCredential }
        else { token = apiKey.isEmpty ? chemistryCredential : apiKey }
        return ChemClient.Configuration(baseURL: baseUrl, token: token)
    }

    private func validateChemistryOrigin(_ baseUrl: String, useMinerUToken: Bool) throws {
        let target = try ChemClient.Configuration(baseURL: baseUrl, token: "").endpoint("")
        if useMinerUToken {
            let source = try ServiceURL.endpoint(base: mineruConfig.baseUrl, path: "")
            guard target.scheme == source.scheme, target.host == source.host, target.port == source.port else {
                throw PipelineError("沿用 Token 时请使用相同服务域名。其他服务请单独填写对应凭据。")
            }
        }
    }

    func saveChemistry(baseUrl: String, useMinerUToken: Bool, apiKey: String) async throws {
        let base = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        try validateChemistryOrigin(base, useMinerUToken: useMinerUToken)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !useMinerUToken, base != chemistryConfig.baseUrl, key.isEmpty {
            throw PipelineError("更换化学服务地址时，请填写该服务的凭据。")
        }
        if !useMinerUToken && !key.isEmpty {
            try await credentials.write(key, to: .chemistryToken)
            chemistryCredential = key
            lockedAccounts.remove(.chemistryToken)
            credentialVersion &+= 1
        }
        chemistryConfig = ChemistryConfigCore(baseUrl: base, useMinerUToken: useMinerUToken,
                                              revision: chemistryConfig.revision + 1)
        persist()
    }

    func roleOverride(for role: LLMRole) -> LLMRoleOverride? {
        roleOverrides[role.rawValue]
    }

    func setRoleOverride(_ override: LLMRoleOverride?, for role: LLMRole) {
        if let override, !override.isEmpty {
            roleOverrides[role.rawValue] = override
        } else {
            roleOverrides.removeValue(forKey: role.rawValue)
        }
        persist()
    }

    /// 按 `LLMRole` 返回对应模型配置（优先应用分角色覆盖，否则回退主配置）；
    /// 笔记合成固定钳位思考强度 <= `"low"`，避免浪费输出预算。
    func llmConfig(for role: LLMRole) -> AnalysisEngine.LLMConfig {
        let override = roleOverrides[role.rawValue]
        let rawBase = override?.baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = LLMClient.normalizeBaseURL((rawBase?.isEmpty == false ? rawBase! : llmProfile.baseUrl))
        let rawModel = override?.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (rawModel?.isEmpty == false ? rawModel! : llmProfile.model)
        let temperature = override?.temperature ?? llmProfile.temperature
        let maxTokens = override?.maxTokens ?? llmProfile.maxTokens
        let streaming = override?.streaming ?? llmProfile.streaming
        let baseEffort = (override?.reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? override!.reasoningEffort!
            : llmProfile.reasoningEffort
        let effort: String
        switch role {
        case .notes:
            let raw = baseEffort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            effort = (raw == "off" || raw == "none" || raw == "low") ? raw : "low"
        case .translation, .summary, .chat:
            effort = baseEffort
        }
        let matchesPrimary = (baseURL == LLMClient.normalizeBaseURL(llmProfile.baseUrl) && model == llmProfile.model)
        return AnalysisEngine.LLMConfig(
            baseURL: baseURL,
            apiKey: llmCredential,
            model: model,
            reasoningEffort: effort,
            temperature: temperature,
            maxTokens: maxTokens,
            streaming: streaming,
            supportsTools: matchesPrimary ? llmProfile.supportsTools : nil
        )
    }

    func invalidateTools(for config: AnalysisEngine.LLMConfig) {
        guard config.baseURL == LLMClient.normalizeBaseURL(llmProfile.baseUrl), config.model == llmProfile.model, config.apiKey == llmCredential else { return }
        llmProfile.supportsTools = nil
        llmProfile.toolsProbeVersion = Self.currentToolsProbeVersion
        toolProbe = nil
        persist()
    }

    func updateToolsSupport(_ supported: Bool?, for config: AnalysisEngine.LLMConfig) {
        guard config.baseURL == LLMClient.normalizeBaseURL(llmProfile.baseUrl), config.model == llmProfile.model, config.apiKey == llmCredential else { return }
        llmProfile.supportsTools = supported
        llmProfile.toolsProbeVersion = Self.currentToolsProbeVersion
        toolProbe = (config.baseURL, config.model, config.apiKey, supported)
        persist()
    }

    func mineruClientConfig() -> MinerUClient.Config {
        MinerUClient.Config(
            mode: mineruConfig.mode,
            baseUrl: mineruConfig.baseUrl,
            localUrl: mineruConfig.localUrl,
            token: mineruCredential,
            options: mineruConfig.defaultOptions
        )
    }

    // MARK: - 连通性探测(原 /api/settings/test-* 的原生等价)

    func testLLM(baseUrl: String, apiKey: String, model: String) async -> TestConnectionResult {
        let result = await LLMProbe.testLLM(
            baseURL: baseUrl, apiKey: apiKey, model: model,
            savedKey: llmCredential
        )
        if result.success {
            let base = LLMClient.normalizeBaseURL(baseUrl)
            let key = apiKey.isEmpty ? llmCredential : apiKey
            toolProbe = (base, model, key, result.supportsTools)
            if base == LLMClient.normalizeBaseURL(llmProfile.baseUrl), model == llmProfile.model, key == llmCredential {
                llmProfile.supportsTools = result.supportsTools
                llmProfile.toolsProbeVersion = Self.currentToolsProbeVersion
                persist()
            }
        }
        return TestConnectionResult(
            success: result.success,
            message: result.message,
            supportsReasoning: result.supportsReasoning,
            reasoningLevels: result.reasoningLevels,
            defaultMaxOutputTokens: result.defaultMaxOutputTokens,
            supportsTools: result.supportsTools
        )
    }

    func testMinerU(mode: String, baseUrl: String, localUrl: String, apiKey: String) async -> TestConnectionResult {
        let config = MinerUClient.Config(
            mode: mode,
            baseUrl: baseUrl,
            localUrl: localUrl,
            token: apiKey,
            options: mineruConfig.defaultOptions
        )
        let result = await MinerUClient.testMinerU(config: config, savedToken: mineruCredential)
        return TestConnectionResult(success: result.success, message: result.message)
    }
}
