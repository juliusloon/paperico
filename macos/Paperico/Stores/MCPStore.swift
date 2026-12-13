import Foundation
import Observation
import Security
import PapericoMCP

/// App-owned lifecycle and credentials; the protocol package never opens a library.
@MainActor
@Observable
final class MCPStore {
    private(set) var enabled = UserDefaults.standard.bool(forKey: "paperico:mcp-enabled")
    private(set) var busy = false
    private(set) var endpoint = ""
    private(set) var token = ""
    private(set) var error = ""
    var running: Bool { !endpoint.isEmpty }

    private let server: PapericoMCPServer
    private let credentials: CredentialStore
    private var lifecycleTask: Task<Void, Never>?
    var onCredentialsRead: (() async -> Void)?

    init(library: PaperLibrary, credentials: CredentialStore = .shared) {
        self.credentials = credentials
        server = PapericoMCPServer { name, arguments in
            let result = try await library.automationQuery(name, arguments: arguments)
            return PapericoMCPPayload(json: result.json, image: result.image, mimeType: result.mimeType)
        }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = lifecycleTask
        let next = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            self.busy = true
            await operation()
        }
        lifecycleTask = next
        Task { @MainActor [weak self] in
            await next.value
            guard let self, self.lifecycleTask == next else { return }
            self.busy = false
            self.lifecycleTask = nil
        }
        return next
    }

    func restore() async {
        guard enabled else { return }
        let task = enqueue { [weak self] in
            guard let self, self.enabled, !self.running else { return }
            await self.start(allowInteraction: false)
        }
        await task.value
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: "paperico:mcp-enabled")
        _ = enqueue { [weak self] in
            guard let self else { return }
            if self.enabled {
                await self.start(allowInteraction: true)
            } else {
                self.endpoint = ""
                self.token = ""
                self.error = ""
                await self.server.stop()
            }
        }
    }

    func retry() {
        _ = enqueue { [weak self] in
            guard let self, self.enabled, !self.running else { return }
            await self.start(allowInteraction: true)
        }
    }

    func rotateToken() {
        guard enabled else { return }
        _ = enqueue { [weak self] in
            guard let self, self.enabled else { return }
            do {
                let value = try Self.newToken()
                try await self.credentials.write(value, to: .mcpToken)
                self.endpoint = ""
                self.token = ""
                await self.server.stop()
                await self.start(allowInteraction: true)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func start(allowInteraction: Bool) async {
        guard enabled, !running else { return }
        error = ""
        do {
            let snapshot = await credentials.readAll(allowInteraction: allowInteraction)
            await onCredentialsRead?()
            let saved = snapshot[.mcpToken]
            guard !saved.needsAuthorization else { throw AutomationError("MCP 凭据需要钥匙串授权，请点击重试。") }
            var value = saved.value
            if value.isEmpty {
                // Automatic startup must not create an interactive keychain item.
                guard allowInteraction else { throw AutomationError("MCP 凭据缺失，请点击重试以创建。") }
                value = try Self.newToken()
                try await credentials.write(value, to: .mcpToken)
            }
            let preferred = UInt16(exactly: UserDefaults.standard.integer(forKey: "paperico:mcp-port")) ?? 0
            let url: URL
            do { url = try await server.start(token: value, port: preferred) }
            catch {
                guard preferred != 0 else { throw error }
                // If another process owns the remembered port, choose a fresh one.
                url = try await server.start(token: value)
            }
            UserDefaults.standard.set(url.port ?? 0, forKey: "paperico:mcp-port")
            token = value
            endpoint = url.absoluteString
        } catch { self.error = error.localizedDescription }
    }

    var clientConfiguration: String {
        guard running else { return "" }
        let value: [String: Any] = ["mcpServers": ["paperico": ["url": endpoint, "headers": ["Authorization": "Bearer \(token)"]]]]
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func newToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw AutomationError("无法生成 MCP 访问凭据。")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
