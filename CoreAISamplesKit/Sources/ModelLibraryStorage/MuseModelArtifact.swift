import CryptoKit
import Foundation
import ModelLibraryFeature

public enum MuseModelArtifact {
    public static let id = "muse-glimmer-1.5-30b-coreai-int8"
    public static let contract = id + "-v1"
    public static let manifestSHA256 = "fd82f850aba22020c464cbeac86a3365aa2bf46bf3621328dd8f877de94e5626"
    static let manifestPath = "SHA256SUMS"

    public static func make() throws -> ModelArtifact {
        guard let url = Bundle.module.url(forResource: "muse-mac-files", withExtension: "json") else {
            throw ManagedModelStoreError.invalidDefinition
        }
        let files = try JSONDecoder().decode([ModelArtifactFile].self, from: Data(contentsOf: url))
        let manifest = files.filter { $0.path != manifestPath }.map { "\($0.sha256)  \($0.path)\n" }.joined()
        try validateManifest(Data(manifest.utf8))
        guard files.count == 44,
            files.contains(
                ModelArtifactFile(path: manifestPath, bytes: Int64(manifest.utf8.count), sha256: manifestSHA256))
        else { throw ManagedModelStoreError.invalidDefinition }
        return ModelArtifact(
            id: id, title: "INT8", contract: contract, platforms: [.macOS],
            sizeBytes: files.reduce(0) { $0 + $1.bytes },
            upstream: ModelUpstream(
                repository: "meta-models/Muse-Glimmer-1.5-30B", revision: "4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa"),
            files: files,
            localBundle: ModelLocalBundle(manifestSHA256: manifestSHA256, profileID: id, manifestPath: manifestPath))
    }

    public static func selected(in library: URL) throws -> ModelArtifact {
        let reference = try make()
        let url = library.appending(path: "MuseRelease.json")
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return reference }
            throw ManagedModelStoreError.invalidDefinition
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= 65_536 else {
            throw ManagedModelStoreError.invalidDefinition
        }
        let pin = try JSONDecoder().decode(MuseRelease.self, from: Data(contentsOf: url))
        return try pin.artifact(matching: reference)
    }

    static func validateManifest(_ data: Data, expected: String? = manifestSHA256) throws {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == expected else { throw ManagedModelStoreError.contractMismatch("Muse SHA256SUMS") }
    }
}
