import Darwin
import Foundation

/// An idb companion as `companion.json` records it: its process, where it listens, and what it was started for.
struct CompanionRecord: Codable, Equatable, Sendable {
    let pid: Int32
    /// Seconds since 1970 when the kernel started the process, so a reused pid is never taken for it.
    let startTime: Double
    let executable: String
    /// The version a Homebrew Cellar path shows; nil when the path does not.
    let version: String?
    let socket: String
    /// When the clone's `launchd_sim` started, in seconds since 1970.
    let bootedAt: Double
    let startedAt: Date
    /// Whether a reply from the companion has been checked against the simulator since it started.
    var replyChecked: Bool
    /// SpringBoard's pid when the companion started; nil when it could not be read.
    var springBoardPid: Int32?
    /// The Xcode the companion was started under, so a later lookup on the clone uses the same one; nil when none.
    var developerDir: String?
    /// True for a record `restart` wrote, nil or false for one a first start wrote.
    var restarted: Bool?

    /// The size of `sockaddr_un.sun_path`: a path must be shorter, to leave room for its closing NUL.
    static let socketPathLimit = 104

    /// `<temp folder>xcd-idb-<udid>.sock`. Throws `runner_failed` for a path of 104 bytes or more, which the companion
    /// could not bind.
    static func socketPath(udid: String, tempFolder: String) throws -> String {
        let folder = tempFolder.hasSuffix("/") ? tempFolder : tempFolder + "/"
        let path = folder + "xcd-idb-\(udid).sock"
        guard path.utf8.count < socketPathLimit else {
            throw XcdError(.runnerFailed,
                           "the socket path for idb's companion is too long for a Unix socket: \(path) is "
                               + "\(path.utf8.count) bytes, and macOS takes \(socketPathLimit - 1) at most",
                           next: "report this: xcd needs a per-user temporary folder path under 55 bytes")
        }
        return path
    }

    /// The per-user temporary folder, which ends in a slash; the system's `/tmp` when it cannot be read.
    static func userTemp() -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return "/tmp/" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Whether a connection to the Unix socket at `path` is taken at once.
    static func accepts(socket path: String) -> Bool {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }

    /// `idb_companion` on PATH, then in `/opt/homebrew/bin`, then in `/usr/local/bin`; nil when none is there.
    static func executable(environment: [String: String], exists: (String) -> Bool) -> String? {
        let onPath = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for folder in onPath + ["/opt/homebrew/bin", "/usr/local/bin"] where !folder.isEmpty {
            let candidate = folder + "/idb_companion"
            if exists(candidate) { return candidate }
        }
        return nil
    }

    /// `1.7.8` for `…/Cellar/idb-companion/1.7.8/bin/idb_companion`; nil for a path that is not in a Cellar.
    static func version(ofExecutable path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let cellar = parts.firstIndex(of: "Cellar"), parts.count > cellar + 2,
              parts[cellar + 1] == "idb-companion" else { return nil }
        return parts[cellar + 2]
    }
}
