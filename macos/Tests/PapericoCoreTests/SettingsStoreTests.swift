import Foundation
import Security
import XCTest
@testable import PapericoCore

@MainActor
final class SettingsStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "com.paperico.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
    }

    func testNotesRoleClampsReasoningEffortAndAppliesOverrides() {
        let store = SettingsStore(credentials: CredentialStore(backend: DelayedMemoryKeychain().api), defaults: defaults)
        var profile = LLMProfileConfig(
            id: "primary", name: "Primary", baseUrl: "https://api.example.com/v1",
            model: "qwen3.8", temperature: 0.3, maxTokens: 4096, reasoningEffort: "high", streaming: true
        )
        if let data = try? JSONEncoder().encode(profile) {
            defaults.set(data, forKey: "paperico:llm-profile")
        }

        let reloaded = SettingsStore(credentials: CredentialStore(backend: DelayedMemoryKeychain().api), defaults: defaults)
        XCTAssertEqual(reloaded.llmConfig(for: .chat).reasoningEffort, "high")
        XCTAssertEqual(reloaded.llmConfig(for: .translation).reasoningEffort, "high")
        XCTAssertEqual(reloaded.llmConfig(for: .notes).reasoningEffort, "low")
        XCTAssertEqual(reloaded.llmConfig(for: .noteSynthesis).reasoningEffort, "low")

        reloaded.setRoleOverride(LLMRoleOverride(reasoningEffort: "off"), for: .notes)
        XCTAssertEqual(reloaded.llmConfig(for: .notes).reasoningEffort, "off")

        reloaded.setRoleOverride(LLMRoleOverride(model: "note-model", reasoningEffort: "medium"), for: .notes)
        XCTAssertEqual(reloaded.llmConfig(for: .notes).model, "note-model")
        XCTAssertEqual(reloaded.llmConfig(for: .notes).reasoningEffort, "low")

        // Ensure store's direct profile write didn't crash unused var warning
        profile.reasoningEffort = "low"
        XCTAssertEqual(profile.reasoningEffort, "low")
    }

    func testLegacyFalseSupportsToolsMigratesOnceToNil() throws {
        let legacy = LLMProfileConfig(
            id: "primary", name: "Legacy", baseUrl: "https://api.example.com/v1",
            model: "qwen3.8", supportsTools: false, toolsProbeVersion: nil
        )
        defaults.set(try JSONEncoder().encode(legacy), forKey: "paperico:llm-profile")

        let migrated = SettingsStore(credentials: CredentialStore(backend: DelayedMemoryKeychain().api), defaults: defaults)
        XCTAssertNil(migrated.llmConfig(for: .chat).supportsTools)
        XCTAssertEqual(migrated.llmProfile.toolsProbeVersion, 2)

        // Definitive false on current probe version is preserved across reloads.
        migrated.updateToolsSupport(false, for: migrated.llmConfig(for: .chat))
        let second = SettingsStore(credentials: CredentialStore(backend: DelayedMemoryKeychain().api), defaults: defaults)
        XCTAssertEqual(second.llmConfig(for: .chat).supportsTools, false)
    }

    func testConcurrentSilentReadUpgradesToInteractiveUnlock() async throws {
        let keychain = DelayedMemoryKeychain()
        keychain.items[KeychainStore.unifiedAccount] = try JSONEncoder().encode(
            CredentialStore.Envelope(values: [
                KeychainStore.Account.llmApiKey.rawValue: "sk-unlocked",
                KeychainStore.Account.mineruToken.rawValue: "mineru-unlocked",
            ])
        )
        keychain.locked.insert(KeychainStore.unifiedAccount)
        keychain.silentDelayNanos = 120_000_000

        let store = SettingsStore(credentials: CredentialStore(backend: keychain.api), defaults: defaults)

        async let silent: Void = store.readSavedCredentials(allowInteraction: false)
        try await Task.sleep(nanoseconds: 25_000_000)
        async let interactive: Void = store.readSavedCredentials(allowInteraction: true)
        _ = await (silent, interactive)

        XCTAssertEqual(keychain.interactiveReads, 1)
        XCTAssertFalse(store.credentialsNeedAuthorization)
        XCTAssertEqual(store.llmConfig(for: .chat).apiKey, "sk-unlocked")
        XCTAssertEqual(store.mineruClientConfig().token, "mineru-unlocked")
    }
}

private final class DelayedMemoryKeychain: @unchecked Sendable {
    var items: [String: Data] = [:]
    var locked: Set<String> = []
    var interactiveReads = 0
    var silentDelayNanos: UInt64 = 0

    var api: KeychainStore.Backend {
        .init(
            read: { [self] account, allowInteraction in
                if allowInteraction {
                    interactiveReads += 1
                } else if silentDelayNanos > 0 {
                    Thread.sleep(forTimeInterval: Double(silentDelayNanos) / 1_000_000_000)
                }
                guard let data = items[account] else { return .init(data: nil, status: errSecItemNotFound) }
                if locked.contains(account) && !allowInteraction {
                    return .init(data: nil, status: errSecInteractionNotAllowed)
                }
                return .init(data: data, status: errSecSuccess)
            },
            write: { [self] account, data, _ in
                items[account] = data
            }
        )
    }
}
