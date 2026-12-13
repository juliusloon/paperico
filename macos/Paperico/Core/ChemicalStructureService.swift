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
    var hbd: Int? = nil
    var hba: Int? = nil
    var tpsa: Double? = nil
    var rotatableBonds: Int? = nil
    var ringCount: Int? = nil
    var clogP: Double? = nil
    var heavyAtomCount: Int? = nil
    var fsp3: Double? = nil
    var aromaticRings: Int? = nil
    var heteroatoms: Int? = nil
    var amideBonds: Int? = nil
    var lipinskiHBA: Int? = nil
    var lipinskiHBD: Int? = nil
    var inchi: String? = nil
    var inchiKey: String? = nil
    var qed: Double? = nil
    var structuralAlerts: [String]? = nil
    var fragmentCount: Int? = nil
    var isMultiCoreMixture: Bool? = nil
    var parentCanonicalSmiles: String? = nil
    var parentInchiKey: String? = nil
    var hasPlaceholderAtom: Bool? = nil
    var structureSource: String? = nil
    var structureConflict: String? = nil

    enum CodingKeys: String, CodingKey {
        case computable, reason, version, canonicalSmiles, formula, molecularWeight, exactMass
        case unspecifiedStereoCenters, fingerprint, molBlock, svg, hbd, hba, tpsa
        case rotatableBonds, ringCount, clogP, heavyAtomCount, fsp3, aromaticRings
        case heteroatoms, amideBonds, lipinskiHBA, lipinskiHBD, inchi, inchiKey
        case qed, structuralAlerts, fragmentCount, isMultiCoreMixture
        case parentCanonicalSmiles, parentInchiKey, hasPlaceholderAtom
        case structureSource, structureConflict
    }

    private enum AltCodingKeys: String, CodingKey {
        case lipinskiHba, lipinskiHbd
    }

    init(computable: Bool, reason: String? = nil, version: String,
         canonicalSmiles: String? = nil, formula: String? = nil,
         molecularWeight: Double? = nil, exactMass: Double? = nil,
         unspecifiedStereoCenters: Int? = nil, fingerprint: String? = nil,
         molBlock: String? = nil, svg: String? = nil,
         hbd: Int? = nil, hba: Int? = nil, tpsa: Double? = nil,
         rotatableBonds: Int? = nil, ringCount: Int? = nil, clogP: Double? = nil,
         heavyAtomCount: Int? = nil, fsp3: Double? = nil, aromaticRings: Int? = nil,
         heteroatoms: Int? = nil, amideBonds: Int? = nil,
         lipinskiHBA: Int? = nil, lipinskiHBD: Int? = nil,
         inchi: String? = nil, inchiKey: String? = nil,
         qed: Double? = nil, structuralAlerts: [String]? = nil,
         fragmentCount: Int? = nil, isMultiCoreMixture: Bool? = nil,
         parentCanonicalSmiles: String? = nil, parentInchiKey: String? = nil,
         hasPlaceholderAtom: Bool? = nil,
         structureSource: String? = nil, structureConflict: String? = nil) {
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
        self.hbd = hbd
        self.hba = hba
        self.tpsa = tpsa
        self.rotatableBonds = rotatableBonds
        self.ringCount = ringCount
        self.clogP = clogP
        self.heavyAtomCount = heavyAtomCount
        self.fsp3 = fsp3
        self.aromaticRings = aromaticRings
        self.heteroatoms = heteroatoms
        self.amideBonds = amideBonds
        self.lipinskiHBA = lipinskiHBA
        self.lipinskiHBD = lipinskiHBD
        self.inchi = inchi
        self.inchiKey = inchiKey
        self.qed = qed
        self.structuralAlerts = structuralAlerts
        self.fragmentCount = fragmentCount
        self.isMultiCoreMixture = isMultiCoreMixture
        self.parentCanonicalSmiles = parentCanonicalSmiles
        self.parentInchiKey = parentInchiKey
        self.hasPlaceholderAtom = hasPlaceholderAtom
        self.structureSource = structureSource
        self.structureConflict = structureConflict
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try decoder.container(keyedBy: AltCodingKeys.self)
        computable = try c.decode(Bool.self, forKey: .computable)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        version = try c.decode(String.self, forKey: .version)
        canonicalSmiles = try c.decodeIfPresent(String.self, forKey: .canonicalSmiles)
        formula = try c.decodeIfPresent(String.self, forKey: .formula)
        molecularWeight = try c.decodeIfPresent(Double.self, forKey: .molecularWeight)
        exactMass = try c.decodeIfPresent(Double.self, forKey: .exactMass)
        unspecifiedStereoCenters = try c.decodeIfPresent(Int.self, forKey: .unspecifiedStereoCenters)
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        molBlock = try c.decodeIfPresent(String.self, forKey: .molBlock)
        svg = try c.decodeIfPresent(String.self, forKey: .svg)
        hbd = try c.decodeIfPresent(Int.self, forKey: .hbd)
        hba = try c.decodeIfPresent(Int.self, forKey: .hba)
        tpsa = try c.decodeIfPresent(Double.self, forKey: .tpsa)
        rotatableBonds = try c.decodeIfPresent(Int.self, forKey: .rotatableBonds)
        ringCount = try c.decodeIfPresent(Int.self, forKey: .ringCount)
        clogP = try c.decodeIfPresent(Double.self, forKey: .clogP)
        heavyAtomCount = try c.decodeIfPresent(Int.self, forKey: .heavyAtomCount)
        fsp3 = try c.decodeIfPresent(Double.self, forKey: .fsp3)
        aromaticRings = try c.decodeIfPresent(Int.self, forKey: .aromaticRings)
        heteroatoms = try c.decodeIfPresent(Int.self, forKey: .heteroatoms)
        amideBonds = try c.decodeIfPresent(Int.self, forKey: .amideBonds)
        lipinskiHBA = try c.decodeIfPresent(Int.self, forKey: .lipinskiHBA)
            ?? (try alt.decodeIfPresent(Int.self, forKey: .lipinskiHba))
        lipinskiHBD = try c.decodeIfPresent(Int.self, forKey: .lipinskiHBD)
            ?? (try alt.decodeIfPresent(Int.self, forKey: .lipinskiHbd))
        inchi = try c.decodeIfPresent(String.self, forKey: .inchi)
        inchiKey = try c.decodeIfPresent(String.self, forKey: .inchiKey)
        qed = try c.decodeIfPresent(Double.self, forKey: .qed)
        structuralAlerts = try c.decodeIfPresent([String].self, forKey: .structuralAlerts)
        fragmentCount = try c.decodeIfPresent(Int.self, forKey: .fragmentCount)
        isMultiCoreMixture = try c.decodeIfPresent(Bool.self, forKey: .isMultiCoreMixture)
        parentCanonicalSmiles = try c.decodeIfPresent(String.self, forKey: .parentCanonicalSmiles)
        parentInchiKey = try c.decodeIfPresent(String.self, forKey: .parentInchiKey)
        hasPlaceholderAtom = try c.decodeIfPresent(Bool.self, forKey: .hasPlaceholderAtom)
        structureSource = try c.decodeIfPresent(String.self, forKey: .structureSource)
        structureConflict = try c.decodeIfPresent(String.self, forKey: .structureConflict)
    }

    /// Tanimoto similarity on binary Morgan fingerprint bitstrings (`"0"` / `"1"`).
    static func tanimoto(_ lhs: String?, _ rhs: String?) -> Double? {
        guard let lhs, let rhs, !lhs.isEmpty, lhs.utf8.count == rhs.utf8.count else { return nil }
        var intersection = 0
        var union = 0
        let one = UInt8(ascii: "1")
        for (a, b) in zip(lhs.utf8, rhs.utf8) {
            if a == one || b == one {
                union += 1
                if a == one && b == one { intersection += 1 }
            }
        }
        guard union > 0 else { return nil }
        return Double(intersection) / Double(union)
    }
}

struct MoleculeFragmentInfo: Codable, Hashable, Identifiable, Sendable {
    let index: Int
    let canonicalSmiles: String
    let formula: String?
    let molecularWeight: Double?
    let heavyAtomCount: Int
    let inchiKey: String?
    let svg: String?
    let isSaltOrSolvent: Bool

    var id: Int { index }
}

struct SplitFragmentsResult: Codable, Hashable, Sendable {
    let computable: Bool
    let reason: String?
    let fragmentCount: Int
    let isMultiCoreMixture: Bool
    let parentCanonicalSmiles: String?
    let parentInchiKey: String?
    let fragments: [MoleculeFragmentInfo]
}

struct MCSDiffResult: Codable, Hashable, Sendable {
    let computable: Bool
    let reason: String?
    let mcsSmarts: String?
    let matchedAtomsA: [Int]?
    let matchedAtomsB: [Int]?
    let svgA: String?
    let svgB: String?
    let deltaMW: Double?
    let deltaClogP: Double?
    let deltaTPSA: Double?
    let deltaFsp3: Double?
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

    func analyzeCandidate(smiles: String, molBlock: String, smilesUnexpanded: String) async throws -> ChemicalStructure {
        guard smiles.count <= 100_000, molBlock.count <= 500_000, smilesUnexpanded.count <= 100_000 else {
            throw PipelineError("分子结构输入无效。")
        }
        let trimmedSmiles = smiles.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMolBlock = molBlock.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSmiles.isEmpty && trimmedMolBlock.isEmpty {
            return ChemicalStructure(computable: false, reason: "未提供分子结构输入。", version: "2026.09.3")
        }
        try await prepare()
        try Task.checkCancellation()
        guard let webView else { throw PipelineError("本地化学引擎尚未就绪。") }
        let value = try await webView.callAsyncJavaScript(
            "return JSON.stringify(window.papericoChemistry.analyzeCandidate(window.rdkit, smiles, molBlock, smilesUnexpanded));",
            arguments: ["smiles": smiles, "molBlock": molBlock, "smilesUnexpanded": smilesUnexpanded],
            in: nil, contentWorld: .page)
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

    func renderReactionSvg(_ reactionSmiles: String, width: Int = 480, height: Int = 180) async throws -> String? {
        let trimmed = reactionSmiles.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100_000 else { return nil }
        try await prepare()
        try Task.checkCancellation()
        guard let webView else { throw PipelineError("本地化学引擎尚未就绪。") }
        let value = try await webView.callAsyncJavaScript(
            "return window.papericoChemistry.renderReactionSvg(window.rdkit, rxn, width, height);",
            arguments: ["rxn": trimmed, "width": width, "height": height],
            in: nil, contentWorld: .page)
        try Task.checkCancellation()
        guard let svg = value as? String, !svg.isEmpty else { return nil }
        return svg
    }

    func splitFragments(_ input: String) async throws -> SplitFragmentsResult {
        guard !input.isEmpty, input.count <= 100_000 else { throw PipelineError("分子结构输入无效。") }
        try await prepare()
        try Task.checkCancellation()
        guard let webView else { throw PipelineError("本地化学引擎尚未就绪。") }
        let value = try await webView.callAsyncJavaScript(
            "return JSON.stringify(window.papericoChemistry.splitFragments(window.rdkit, input));",
            arguments: ["input": input], in: nil, contentWorld: .page)
        try Task.checkCancellation()
        guard let json = value as? String else { throw PipelineError("本地化学引擎返回无效结果。") }
        return try JSONDecoder().decode(SplitFragmentsResult.self, from: Data(json.utf8))
    }

    func computeMCSDiff(_ smilesA: String, _ smilesB: String) async throws -> MCSDiffResult {
        guard !smilesA.isEmpty, !smilesB.isEmpty, smilesA.count <= 100_000, smilesB.count <= 100_000 else {
            throw PipelineError("对比结构输入无效。")
        }
        try await prepare()
        try Task.checkCancellation()
        guard let webView else { throw PipelineError("本地化学引擎尚未就绪。") }
        let value = try await webView.callAsyncJavaScript(
            "return JSON.stringify(window.papericoChemistry.computeMCSDiff(window.rdkit, a, b));",
            arguments: ["a": smilesA, "b": smilesB], in: nil, contentWorld: .page)
        try Task.checkCancellation()
        guard let json = value as? String else { throw PipelineError("本地化学引擎返回无效结果。") }
        return try JSONDecoder().decode(MCSDiffResult.self, from: Data(json.utf8))
    }

    private func prepare() async throws {
        if let preparation { return try await preparation.value }
        let task = Task<Void, Error> { @MainActor [self] in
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
                try await withTaskCancellationHandler {
                    let timeoutTask = Task { @MainActor [weak self = self] in
                        try await Task.sleep(for: .seconds(30))
                        if let pending = self?.navigationContinuation {
                            self?.navigationContinuation = nil
                            pending.resume(throwing: PipelineError("本地化学页面加载超时。"))
                        }
                    }
                    defer { timeoutTask.cancel() }
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        if Task.isCancelled {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        self.navigationContinuation = continuation
                        page.loadFileURL(source, allowingReadAccessTo: self.resourceDirectory)
                    }
                } onCancel: {
                    Task { @MainActor [weak self = self] in
                        if let pending = self?.navigationContinuation {
                            self?.navigationContinuation = nil
                            pending.resume(throwing: CancellationError())
                        }
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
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
