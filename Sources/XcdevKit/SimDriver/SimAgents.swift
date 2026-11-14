import Darwin
import Foundation

/// A sim agent as `driver.json` records it: its process, and what it was started from. A later command uses an agent
/// only when the fingerprint is the command's own, so a rebuilt xcd or another Xcode gets an agent of its own.
struct SimAgentRecord: Codable, Sendable, Equatable {
    let pid: Int32
    /// Seconds since 1970 when the kernel started the process, so a reused pid is never taken for it.
    let startTime: Double
    let fingerprint: String
    let developerDir: String

    var process: ProcessIdentity { ProcessIdentity(pid: pid, startTime: startTime, arguments: []) }
}

/// Each clone's sim agent, `xcd _sim-agent <udid>`, as other commands see it: its record, whether it is live, and how
/// it is stopped. `SimAgent` is the agent itself.
public enum SimAgents {
    /// The argument that identifies a sim agent's process, so a reused pid is never taken for one.
    public static let marker = "_sim-agent"
    /// Seconds a live agent's socket gets to take a connection.
    static let acceptLimit = 0.2
    /// SIGTERM ends an agent at once; after this long it is killed.
    static let stopTimeout = Duration.seconds(5)

    /// This process's executable, as `Services.xcdExecutable` names it.
    static var ownExecutable: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }

    /// What an agent was started from: the executable's path, size, and modification time, and the Xcode. The path's
    /// links are resolved first, so the command that starts an agent through the installed link (`Services`'s
    /// `xcdExecutable`) and the agent that names itself by its own path (`ownExecutable`) compute the same one.
    static func fingerprint(executable: String, developerDir: String) -> String {
        let path = Disk.realPath(executable) ?? executable
        var info = stat()
        guard stat(path, &info) == 0 else { return [path, "missing", developerDir].joined(separator: "|") }
        let modified = "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        return [path, String(info.st_size), modified, developerDir].joined(separator: "|")
    }

    /// Nil when there is no record or it cannot be read.
    static func record(_ files: DeviceFiles) -> SimAgentRecord? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: files.driverRecord)) else { return nil }
        return try? JSONCoding.decoder.decode(SimAgentRecord.self, from: data)
    }

    /// Writes the record for its owner only: to a file of its own first, which is then moved into place, so a reader
    /// never finds half of one.
    static func save(_ record: SimAgentRecord, in files: DeviceFiles) throws {
        try Disk.makeFolder(files.folder)
        let data = try JSONCoding.encoder(pretty: true).encode(record)
        let temporary = files.driverRecord + ".\(UUID().uuidString).tmp"
        do {
            try Runners.writePrivate(data, to: temporary)
            guard rename(temporary, files.driverRecord) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    /// Whether the clone's agent can be used: its process runs with the marker, it was started from `fingerprint`,
    /// and its socket takes a connection within 0.2 s.
    static func live(_ files: DeviceFiles, fingerprint: String, inspector: any ProcessInspecting) -> Bool {
        guard let record = record(files), record.fingerprint == fingerprint,
              inspector.isRunning(record.process, marker: marker),
              let connection = try? AgentSocket.connect(to: files.driverSocket, within: acceptLimit) else {
            return false
        }
        close(connection)
        return true
    }

    /// When the clone's agents were last started, for the crash-loop rule; empty when there is no log or it cannot be
    /// read.
    static func starts(_ files: DeviceFiles) -> [Date] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: files.driverStarts)) else { return [] }
        return (try? JSONCoding.decoder.decode([Date].self, from: data)) ?? []
    }

    static func saveStarts(_ starts: [Date], in files: DeviceFiles) throws {
        try Disk.makeFolder(files.folder)
        try JSONCoding.encoder(pretty: false).encode(starts).write(to: URL(fileURLWithPath: files.driverStarts),
                                                                   options: .atomic)
    }

    /// Stops the clone's agent with SIGTERM, then removes its socket and record, but only while the record still names
    /// that process: a newer agent's files are left alone. Says what it did; nil when there was no record.
    static func stop(udid: String, globalPaths: GlobalPaths, detached: any DetachedProcessLaunching) async -> String? {
        let files = DeviceFiles(udid: udid, globalPaths: globalPaths)
        guard let stopped = record(files) else { return nil }
        let outcome = await detached.stop(stopped.process, marker: marker, signal: SIGTERM, timeout: stopTimeout)
        if record(files)?.pid == stopped.pid {
            unlink(files.driverSocket)
            unlink(files.driverRecord)
        }
        return outcome == .notRunning ? "removed the stale sim agent record" : "stopped the sim agent"
    }
}
