import Foundation

public final class ModelDirectoryUse: Sendable {
    public let directory: URL
    private let handle: FileHandle

    convenience init(directory: URL, artifactID: String, service: Bool) throws {
        try self.init(directory: directory, exclusive: service && artifactID == MuseModelArtifact.id)
    }

    init(directory: URL, exclusive: Bool) throws {
        let parent = directory.deletingLastPathComponent()
        let descriptor = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw ManagedModelStoreError.notInstalled }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard flock(descriptor, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            try? handle.close()
            throw ManagedModelStoreError.inUse
        }
        self.handle = handle
        self.directory = directory
    }

    public func close() {
        try? handle.close()
    }
}
