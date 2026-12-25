import Foundation

/// Files only the user may read: folder 0700, file 0600, written whole or not at all.
enum PrivateFile {
    struct WriteFailed: Error {}

    static func prepare(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard chmod(directory.path, 0o700) == 0 else { throw WriteFailed() }
    }

    /// False only when there is nothing at all at the path; anything that cannot be looked at counts as there.
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        return errno != ENOENT
    }

    /// Writes through a temporary file of its own. With `replacing` false an existing file is left as it is.
    static func write(_ data: Data, to url: URL, replacing: Bool = true) throws {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw WriteFailed() }
        defer { unlink(temporary.path) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard fchmod(descriptor, 0o600) == 0 else { throw WriteFailed() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        if replacing {
            guard rename(temporary.path, url.path) == 0 else { throw WriteFailed() }
        } else {
            guard link(temporary.path, url.path) == 0 || errno == EEXIST else { throw WriteFailed() }
        }
    }
}
