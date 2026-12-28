import CryptoKit
import Foundation
import ModelLibraryFeature

struct MuseRelease: Codable {
    let repository: String
    let revision: String
    let manifestSHA256: String
    let files: [ModelArtifactFile]

    func artifact(matching reference: ModelArtifact) throws -> ModelArtifact {
        let mismatch = ManagedModelStoreError.contractMismatch("Muse inventory")
        let manifest = Data(files.map { "\($0.sha256)  \($0.path)\n" }.joined().utf8)
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        guard ModelDownload(repository: repository, revision: revision).isValid,
            manifestSHA256 != MuseModelArtifact.manifestSHA256,
            files.map(\.path) == reference.files.dropLast().map(\.path),
            files.allSatisfy({
                $0.bytes > 0 && $0.sha256.utf8.count == 64 && $0.sha256.unicodeScalars.allSatisfy(hex.contains)
            }),
            files.filter({ $0.path.hasPrefix("tokenizer/") })
                == reference.files.filter({ $0.path.hasPrefix("tokenizer/") }),
            SHA256.hash(data: manifest).map({ String(format: "%02x", $0) }).joined() == manifestSHA256
        else { throw mismatch }
        let inventory =
            files + [
                ModelArtifactFile(
                    path: MuseModelArtifact.manifestPath,
                    bytes: Int64(manifest.count), sha256: manifestSHA256)
            ]
        var size: Int64 = 0
        for file in inventory {
            guard file.bytes <= Int64.max - size else { throw mismatch }
            size += file.bytes
        }
        return ModelArtifact(
            id: reference.id, title: "INT8 · " + String(revision.prefix(10)), contract: reference.contract,
            platforms: [.macOS],
            sizeBytes: size, upstream: ModelUpstream(repository: repository, revision: revision), files: inventory,
            localBundle: ModelLocalBundle(
                manifestSHA256: manifestSHA256, profileID: reference.id,
                manifestPath: MuseModelArtifact.manifestPath))
    }
}
