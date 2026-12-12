// swift-tools-version: 5.9
import PackageDescription

// Exercise persistence/concurrency/archive code without booting SwiftUI or calling paid APIs.
let package = Package(
    name: "PapericoCore",
    platforms: [.macOS("15.0")],
    products: [.library(name: "PapericoCore", targets: ["PapericoCore"])],
    dependencies: [.package(path: "MCP")],
    targets: [
        .target(
            name: "PapericoCore", path: "Paperico",
            exclude: ["App", "Assets.xcassets", "Chat", "Components", "Pages", "Stores", "Resources", "paperico.icon",
                      "Core/PaperPipeline.swift", "Core/ChemistryCoordinator.swift", "Core/ChemistryResultImporter.swift",
                      "Support/AppBootstrap.swift", "Support/Info-extra.plist", "Support/LocalPrefs.swift", "Support/MarkdownExporter.swift",
                      "Support/Paperico.entitlements", "Support/PaperMarkdown.swift", "Support/ReaderPerf.swift"],
            sources: ["Models/Models.swift", "Models/ChemistryModels.swift", "Models/ChemistryWorkflow.swift", "Models/PaperStatus.swift", "Support/AppPaths.swift",
                      "Core/SourceDocuments.swift", "Core/ChemistryWorkflowLibrary.swift", "Core/ChemistryAnalysis.swift", "Core/LiteratureRelations.swift", "Core/ReadingIndex.swift", "Core/ReaderEvidence.swift", "Core/ReaderShortcuts.swift", "Core/ChemistryContext.swift", "Core/ChemClient.swift", "Core/ChemicalStructureService.swift", "Core/ChemistryLibrary.swift", "Core/PDFEvidenceGeometry.swift",
                      "Core/KeychainStore.swift", "Core/PaperLibrary.swift", "Core/MethodGroup.swift", "Core/AppRelease.swift", "Core/LibraryAutomation.swift", "Core/LibraryIndex.swift", "Core/LibraryIndexMigrations.swift", "Core/LibraryFiles.swift", "Core/MarkdownTable.swift",
                      "Core/ChatService.swift", "Core/ChatSource.swift", "Core/LibraryContextRetriever.swift", "Core/ChatLibraryToolExecutor.swift", "Core/ChatAgent.swift", "Core/ChatRevision.swift", "Core/ReaderAnnotations.swift", "Core/DocumentProgress.swift", "Core/PaperOutline.swift", "Core/PaperContentScope.swift", "Core/PaperMetadata.swift", "Core/MetadataRecognition.swift", "Core/ZoteroBibParser.swift", "Core/ZoteroImport.swift", "Core/OrphanSelection.swift",
                      "Core/JobGate.swift", "Core/ChatContextBuilder.swift", "Core/AnalysisEngine.swift", "Core/LLMClient.swift", "Core/LLMAgentTransport.swift", "Core/MinerUClient.swift", "Core/ServiceErrors.swift", "Core/ServiceURL.swift", "Core/ZipArchive.swift"]
        ),
        .testTarget(name: "PapericoCoreTests", dependencies: ["PapericoCore"], path: "Tests/PapericoCoreTests", exclude: ["Fixtures"]),
        .testTarget(name: "PapericoMCPTests", dependencies: ["PapericoCore", .product(name: "PapericoMCP", package: "MCP")],
                    path: "Tests/PapericoMCPTests", exclude: ["__Snapshots__"])
    ]
)
