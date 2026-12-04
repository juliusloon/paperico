import SwiftUI

// MARK: - 本地服务环境

@MainActor
@Observable
final class AppServices {
    let library: PaperLibrary
    let pipeline: PaperPipeline
    let chemistry: ChemistryCoordinator

    init(library: PaperLibrary, pipeline: PaperPipeline, chemistry: ChemistryCoordinator) {
        self.library = library
        self.pipeline = pipeline
        self.chemistry = chemistry
    }
}
