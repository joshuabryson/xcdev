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

/// One start of a clone's agent in `driver-starts.json`: its process, when it was started, and whether it has ended
/// cleanly. An agent that died, stopped answering, or never became ready leaves its start unclean.
struct AgentStart: Codable, Sendable, Equatable {
    let pid: Int32
    /// The kernel's start time of the process, as in `SimAgentRecord`.
    let startTime: Double
    let startedAt: Date
    var clean: Bool
}

/// Why an agent is stopped, which decides whether its start counts against the crash-loop rule.
enum AgentStopReason: Sendable {
    /// `ui stop`, choosing the runner, UI tests, or retiring an agent of another xcd or Xcode: the agent is asked to
    /// exit, and its start is marked clean however it ended.
    case deliberate
    /// To start it again after it failed: it is signalled at once, and its start keeps counting. Asked to exit, it
    /// would mark its own start clean.
    case failure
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
    /// How long an agent asked to exit gets before it is signalled, and how often its process is looked at meanwhile.
    /// One that is not handling a request is gone within milliseconds.
    static let exitWait = Duration.seconds(2)
    static let exitPoll = Duration.milliseconds(20)
    /// How many of a clone's starts `driver-starts.json` keeps.
    static let startsKept = 8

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

    /// Reads the clone's starts under a lock on their log, lets `body` change them, and writes them back when it did,
    /// keeping the newest `startsKept`. An agent marks its own start while a command may be adding one, so neither
    /// loses the other's change. A log that cannot be read counts as empty.
    @discardableResult
    static func withStarts<Result>(in files: DeviceFiles, _ body: (inout [AgentStart]) -> Result) throws -> Result {
        try Disk.makeFolder(files.folder)
        let descriptor = open(files.driverStarts, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }                 // which lets go of the lock
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        let data = (try? FileHandle(fileDescriptor: descriptor).readToEnd()) ?? Data()
        let read = (try? JSONCoding.decoder.decode([AgentStart].self, from: data)) ?? []
        var starts = read
        let result = body(&starts)
        guard starts != read else { return result }
        let encoded = try JSONCoding.encoder(pretty: false).encode(Array(starts.suffix(startsKept)))
        // The write is checked before the file is cut to its length: a write that failed leaves the log as it was.
        let written = encoded.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
        guard written == encoded.count, ftruncate(descriptor, off_t(encoded.count)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return result
    }

    /// Marks the start of the agent `process` clean: its clone was not booted, it was idle, or it was asked to end; or
    /// a command retired it because another xcd or Xcode started it.
    static func markClean(_ process: ProcessIdentity, in files: DeviceFiles) {
        _ = try? withStarts(in: files) { starts in
            for index in starts.indices
            where starts[index].pid == process.pid && starts[index].startTime == process.startTime {
                starts[index].clean = true
            }
        }
    }

    /// Stops the clone's agent, then removes its socket and record, but only while the record still names that
    /// process: a newer agent's files are left alone. A deliberate stop asks the agent to exit, which closes its
    /// connections, and signals it only when it is still running `exitWait` later; then its start is marked clean. A
    /// stop after a failure signals it at once. `sleep` paces the wait. Says what it did; nil when there was no record.
    static func stop(udid: String, globalPaths: GlobalPaths, detached: any DetachedProcessLaunching,
                     reason: AgentStopReason,
                     sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async
        -> String? {
        let files = DeviceFiles(udid: udid, globalPaths: globalPaths)
        guard let stopped = record(files) else { return nil }
        let running = detached.inspector.isRunning(stopped.process, marker: marker)
        var exited = false
        if running, reason == .deliberate {
            exited = await askedToExit(stopped, files: files, inspector: detached.inspector, sleep: sleep)
        }
        if running, !exited {
            _ = await detached.stop(stopped.process, marker: marker, signal: SIGTERM, timeout: stopTimeout)
        }
        if reason == .deliberate { markClean(stopped.process, in: files) }
        if record(files)?.pid == stopped.pid {
            unlink(files.driverSocket)
            unlink(files.driverRecord)
        }
        return running ? "stopped the sim agent" : "removed the stale sim agent record"
    }

    /// Sends the agent `/exit` over its socket without waiting for the answer, then waits up to `exitWait` for its
    /// process to end. False when its socket does not take the request, or it is still running.
    private static func askedToExit(_ agent: SimAgentRecord, files: DeviceFiles, inspector: any ProcessInspecting,
                                    sleep: @Sendable (Duration) async throws -> Void) async -> Bool {
        guard let connection = try? AgentSocket.connect(to: files.driverSocket, within: acceptLimit),
              let request = try? JSONEncoder().encode(AgentEnvelope(path: SimAgent.exitPath, body: Data())) else {
            return false
        }
        _ = AgentSocket.prepare(connection, readLimit: acceptLimit, writeLimit: acceptLimit)
        let sent = AgentSocket.write(request + [0x0A], to: connection)
        close(connection)
        guard sent else { return false }
        for _ in 0..<Int(exitWait / exitPoll) {
            if !inspector.isRunning(agent.process) { return true }
            try? await sleep(exitPoll)
        }
        return !inspector.isRunning(agent.process)
    }

    /// Forgets the clone's recent starts, so a command after a deliberate stop is not refused as a crash loop and does
    /// not tell the person that refs from earlier trees are gone.
    static func forgetStarts(_ files: DeviceFiles) {
        unlink(files.driverStarts)
    }
}
