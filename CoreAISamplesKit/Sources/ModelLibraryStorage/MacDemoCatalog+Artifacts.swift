import Foundation
import ModelLibraryFeature

extension MacDemoCatalog {
    public static func make(searchTerms: [String: [String]] = [:]) throws -> ModelCatalog {
        try make(searchTerms: searchTerms, selection: MuseModelArtifact.make())
    }

    public static func make(library: URL) throws -> ModelCatalog {
        let selection = try? MuseModelArtifact.selected(in: library)
        return try make(searchTerms: [:], selection: selection ?? MuseModelArtifact.make())
    }

    private static func make(searchTerms: [String: [String]], selection: ModelArtifact) throws -> ModelCatalog {
        try make(
            searchTerms: searchTerms, speechArtifact: IrodoriModelArtifact.makeReferenceDownload(platforms: [.macOS]),
            voxcpmArtifact: VoxCPMModelArtifact.makeDownload(), ocrArtifact: TeleOCRModelArtifact.make(),
            qwenArtifact: LanguageModelArtifacts.qwen(), clefArtifact: LanguageModelArtifacts.clef(),
            jevArtifact: JEVModelArtifact.make(), chronosArtifact: ChronosModelArtifact.make(),
            museArtifact: selection)
    }
}
