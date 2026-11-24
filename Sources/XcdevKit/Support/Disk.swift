import Foundation

/// The folder operations a scratch folder needs. Each call uses a file manager of its own, since nothing is kept
/// from one call to the next.
enum Disk {
    /// Makes the folder and the folders on the way to it. One that is already there is left as it is.
    static func makeFolder(_ path: String) throws {
        try FileManager().createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    /// Deletes the folder and what it holds. Nothing happens when it is not there.
    static func remove(_ path: String) {
        try? FileManager().removeItem(atPath: path)
    }

    /// Renames the file or folder to `destination`, which must not exist.
    static func move(_ path: String, to destination: String) throws {
        try FileManager().moveItem(atPath: path, toPath: destination)
    }

    /// The regular files under the folder, relative to it, in order. Empty when it is not a folder. Links are left out.
    static func files(under path: String) -> [String] {
        let below = (try? FileManager().subpathsOfDirectory(atPath: path)) ?? []
        return below.sorted().filter { isRegularFile(path + "/" + $0) }
    }

    /// The names of what the folder holds, one level down only, in order. Empty when it is not a folder.
    static func names(in path: String) -> [String] {
        ((try? FileManager().contentsOfDirectory(atPath: path)) ?? []).sorted()
    }

    /// Whether something is at `path`. A link is followed, so one that leads nowhere is not there.
    static func exists(_ path: String) -> Bool {
        access(path, F_OK) == 0
    }

    /// `path` with its links resolved and every name as the disk spells it, or nil when nothing is there.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isRegularFile(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    /// Whether `path` is a file this process may run. A link is followed, as Homebrew's commands are links.
    static func isExecutable(_ path: String) -> Bool {
        access(path, X_OK) == 0 && isRegularFile(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    /// When the file at `path` last changed, or nil when nothing is there.
    static func modificationDate(_ path: String) -> Date? {
        (try? FileManager().attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Writes `data` to `path` for its owner only: to a file of its own first, which is then moved into place, so a
    /// reader never finds half of it and a replaced file is replaced whole. Throws a `POSIXError`; nothing is left
    /// behind when it does.
    static func writePrivately(_ data: Data, to path: String) throws {
        let temporary = path + ".\(UUID().uuidString).tmp"
        do {
            try createPrivate(data, to: temporary)
            guard rename(temporary, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    /// Creates `file`, which must not exist yet, readable and writable by its owner only, and writes `data` to it.
    /// A file that could not be written in full is removed.
    static func createPrivate(_ data: Data, to file: String) throws {
        let descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        // The mode asked for is narrowed by the process's umask; this makes it exactly the owner's.
        var failure = fchmod(descriptor, 0o600) == 0 ? nil : POSIXErrorCode(rawValue: errno) ?? .EIO
        data.withUnsafeBytes { bytes in
            var written = 0
            while failure == nil, written < bytes.count, let base = bytes.baseAddress {
                let count = write(descriptor, base + written, bytes.count - written)
                if count >= 0 {
                    written += count
                } else if errno != EINTR {
                    failure = POSIXErrorCode(rawValue: errno) ?? .EIO
                }
            }
        }
        guard let failure else { return }
        unlink(file)
        throw POSIXError(failure)
    }
}
