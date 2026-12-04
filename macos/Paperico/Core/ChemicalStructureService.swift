import Foundation
import WebKit

struct ChemicalStructure: Codable, Hashable, Sendable {
    let computable: Bool
    let reason: String?
    let version: String
    let canonicalSmiles: String?
    let formula: String?
    let molecularWeight: Double?
    let exactMass: Double?
    let unspecifiedStereoCenters: Int?
    let fingerprint: String?
    let molBlock: String?
    let svg: String?

    init(computable: Bool, reason: String? = nil, version: String,
         canonicalSmiles: String? = nil, formula: String? = nil,
         molecularWeight: Double? = nil, exactMass: Double? = nil,
         unspecifiedStereoCenters: Int? = nil, fingerprint: String? = nil,
         molBlock: String? = nil, svg: String? = nil) {
        self.computable = computable
        self.reason = reason
        self.version = version
        self.canonicalSmiles = canonicalSmiles
        self.formula = formula
        self.molecularWeight = molecularWeight
        self.exactMass = exactMass
        self.unspecifiedStereoCenters = unspecifiedStereoCenters
        self.fingerprint = fingerprint
        self.molBlock = molBlock
        self.svg = svg
    }
}

/// The official RDKit WASM distribution runs in an isolated WebKit process with networking disabled.
@MainActor
final class ChemicalStructureService: NSObject, WKNavigationDelegate {
    private let resourceDirectory: URL
    private var webView: WKWebView?
    private var preparation: Task<Void, Error>?
    private var navigationContinuation: CheckedContinuation<Void, Error>?

    init(resourceDirectory: URL? = nil) {
        self.resourceDirectory = resourceDirectory ?? (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
            .appendingPathComponent("Resources/Chemistry", isDirectory: true)
        super.init()
    }

    func analyze(_ input: String) async throws -> ChemicalStructure {
        guard !input.isEmpty, input.count <= 100_000 else { throw PipelineError("分子结构输入无效。") }
        try await prepare()
        try Task.checkCancellation()
        guard let webView else { throw PipelineError("本地化学引擎尚未就绪。") }
        let value = try await webView.callAsyncJavaScript(
            "return JSON.stringify(window.papericoChemistry.analyze(window.rdkit, input));",
            arguments: ["input": input], in: nil, contentWorld: .page)
        try Task.checkCancellation()
        guard let json = value as? String else { throw PipelineError("本地化学引擎返回无效结果。") }
        return try JSONDecoder().decode(ChemicalStructure.self, from: Data(json.utf8))
    }

    func substructure(_ query: String, in input: String) async throws -> [Int] {
        guard !query.isEmpty, query.count <= 10_000, input.count <= 100_000 else {
            throw PipelineError("子结构查询输入无效。")
        }
        try await prepare()
        guard let webView else { throw PipelineError("本地化学引擎尚未就绪。") }
        let value = try await webView.callAsyncJavaScript(
            "return window.papericoChemistry.substructure(window.rdkit, input, query).atoms || [];",
            arguments: ["input": input, "query": query], in: nil, contentWorld: .page)
        try Task.checkCancellation()
        return value as? [Int] ?? []
    }

    private func prepare() async throws {
        if let preparation { return try await preparation.value }
        let task = Task { @MainActor in
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            let page = WKWebView(frame: .zero, configuration: configuration)
            page.navigationDelegate = self
            self.webView = page
            let source = self.resourceDirectory.appendingPathComponent("index.html")
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw PipelineError("App 缺少本地化学引擎资源。")
            }
            do {
                try await withCheckedThrowingContinuation { continuation in
                    self.navigationContinuation = continuation
                    page.loadFileURL(source, allowingReadAccessTo: self.resourceDirectory)
                }
            } catch {
                throw PipelineError("无法加载本地化学页面：\(error.localizedDescription)")
            }
            let wasm = try Data(contentsOf: self.resourceDirectory.appendingPathComponent("RDKit_minimal.wasm"))
            do {
                _ = try await page.callAsyncJavaScript("""
                    const bytes = Uint8Array.from(atob(wasm), character => character.charCodeAt(0));
                    const compiled = await WebAssembly.compile(bytes);
                    window.rdkit = await initRDKitModule({
                        instantiateWasm(imports, receive) {
                            const instance = new WebAssembly.Instance(compiled, imports);
                            receive(instance);
                            return instance.exports;
                        }
                    });
                    return window.rdkit.version();
                    """, arguments: ["wasm": wasm.base64EncodedString()], in: nil, contentWorld: .page)
            } catch {
                throw PipelineError("无法初始化本地化学运算：\(error.localizedDescription)")
            }
        }
        preparation = task
        do { try await task.value }
        catch {
            preparation = nil
            webView = nil
            throw error
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationContinuation?.resume()
        navigationContinuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationContinuation?.resume(throwing: error)
        navigationContinuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationContinuation?.resume(throwing: error)
        navigationContinuation = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        navigationContinuation?.resume(throwing: PipelineError("本地化学引擎已停止，可重试。"))
        navigationContinuation = nil
        preparation = nil
        self.webView = nil
    }
}
