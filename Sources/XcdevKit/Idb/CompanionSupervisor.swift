import Darwin
import Foundation

/// The clone a companion serves, and where its leftovers may be.
struct CompanionTarget: Sendable {
    let udid: String
    /// The `.xcdev.yml` name, for messages and the leftover runner.
    let device: String
    /// The worktree that owns the clone.
    let paths: WorktreePaths
    let developerDir: String?
}

/// Starts, finds, restarts, and stops each clone's `idb_companion`, and keeps its record. xcd has no resident process,
/// so the caller holds the clone's lock around `companion` and `restart`.
struct CompanionSupervisor: Sendable {
    let detached: any DetachedProcessLaunching
    let runner: any ProcessRunning
    let globalPaths: GlobalPaths
    let environment: [String: String]
    let tempFolder: @Sendable () -> String
    let accepts: @Sendable (String) -> Bool
    let now: @Sendable () -> Date
    let sleep: @Sendable (Duration) async throws -> Void
    let isExecutable: @Sendable (String) -> Bool

    /// How long a new companion gets to take connections, and how often it is asked.
    static let startWait = Duration.seconds(10)
    static let pollInterval = Duration.milliseconds(50)
    /// SIGTERM ends a companion; after this long it is killed.
    static let stopTimeout = Duration.seconds(5)
    /// A restart of a companion that started less than this many seconds ago gives up.
    static let restartWindow: TimeInterval = 60
    static let processName = "idb_companion"
    static let agentMarker = "_sim-agent"
    static let installLines = ["brew tap meta/fb", "brew trust meta/fb", "brew install meta/fb/idb-companion"]

    init(detached: any DetachedProcessLaunching, runner: any ProcessRunning, globalPaths: GlobalPaths,
         environment: [String: String], tempFolder: @escaping @Sendable () -> String = { CompanionRecord.userTemp() },
         accepts: @escaping @Sendable (String) -> Bool = { CompanionRecord.accepts(socket: $0) },
         now: @escaping @Sendable () -> Date = { Date() },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.detached = detached
        self.runner = runner
        self.globalPaths = globalPaths
        self.environment = environment
        self.tempFolder = tempFolder
        self.accepts = accepts
        self.now = now
        self.sleep = sleep
        self.isExecutable = isExecutable
    }

    // MARK: - Finding

    /// The clone's record, if it can be read.
    func record(udid: String) -> CompanionRecord? {
        let file = DeviceFiles(udid: udid, globalPaths: globalPaths).companionRecord
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else { return nil }
        return try? JSONCoding.decoder.decode(CompanionRecord.self, from: data)
    }

    /// The clone's companion when it can be used: its record, its process running as a companion for this udid, and its
    /// socket taking connections. Asks neither simctl nor ps.
    func live(udid: String) -> CompanionRecord? {
        guard let record = record(udid: udid), isCompanion(record, udid: udid), accepts(record.socket) else {
            return nil
        }
        return record
    }

    /// Whether the recorded process still runs, and is an `idb_companion` started for `udid`: a pid the system has
    /// handed to another program is not one.
    func isCompanion(_ record: CompanionRecord, udid: String) -> Bool {
        guard let current = detached.inspector.identity(of: record.pid), current.startTime == record.startTime else {
            return false
        }
        let arguments = current.arguments
        guard arguments.contains(where: { $0.contains(Self.processName) }) else { return false }
        return zip(arguments, arguments.dropFirst()).contains { $0 == "--udid" && $1 == udid }
    }

    // MARK: - Starting

    /// The clone's live companion, else a new one. A companion this xcd did not record is never stopped or adopted.
    func companion(for target: CompanionTarget) async throws -> CompanionRecord {
        if let live = live(udid: target.udid) { return live }
        return try await start(target, restarted: false)
    }

    /// A new companion after the connection to the old one was lost. Throws `runner_failed` when the companion it
    /// replaces was itself a restart that started under a minute ago: it keeps stopping.
    func restart(for target: CompanionTarget) async throws -> CompanionRecord {
        if let replaced = record(udid: target.udid) {
            let age = now().timeIntervalSince(replaced.startedAt)
            if replaced.restarted == true, age >= 0, age < Self.restartWindow {
                throw failure(target, "idb's companion for \(target.device) stopped twice within a minute")
            }
        }
        return try await start(target, restarted: true)
    }

    /// The full path: retire what is there, turn on the clone's accessibility, start a companion, and wait until its
    /// socket takes connections.
    private func start(_ target: CompanionTarget, restarted: Bool) async throws -> CompanionRecord {
        guard let executable = CompanionRecord.executable(environment: environment, exists: isExecutable) else {
            throw XcdError(.toolMissing, "idb's companion (idb_companion) is not installed",
                           next: "ask the user to install idb's companion with the commands above, then retry",
                           details: Self.installLines)
        }
        let socket = try CompanionRecord.socketPath(udid: target.udid, tempFolder: tempFolder())
        let files = DeviceFiles(udid: target.udid, globalPaths: globalPaths)
        _ = await stop(udid: target.udid)
        unlink(socket)
        _ = await reapLeftoverAgents(udid: target.udid)
        _ = await Runners.stopAll(in: target.paths, device: target.device, udid: target.udid, detached: detached)
        // The clone may never have had an app launched by xcd (booted by `xcd sim boot`, xcodebuild, Device Hub, or a
        // ui command after a shutdown), and without accessibility on its system side no read names the front app. Its
        // switches being on is not enough after a reboot, so the system side is told at every start. A failed write
        // never stops the start. The step and the two lookups are separate processes, so they run at once; the
        // companion starts only when all three have finished.
        async let accessibility: Void? = try? SimctlClient(runner: runner, developerDir: target.developerDir)
            .enableAccessibility(udid: target.udid, alwaysTellTheSystem: true)
        async let booted = CloneBoot.startTime(udid: target.udid, runner: runner, inspector: detached.inspector)
        async let springBoardLookup = springBoardPid(udid: target.udid, developerDir: target.developerDir)
        let (_, bootedAt, springBoard) = await (accessibility, booted, springBoardLookup)
        try Disk.makeFolder(files.folder)
        let process: ProcessIdentity
        do {
            process = try detached.start(invocation(executable, socket, target, files), log: files.companionLog)
        } catch {
            throw launchFailure(target, executable: executable, error)
        }
        try await waitUntilAccepting(process, socket: socket, target)
        let record = CompanionRecord(pid: process.pid, startTime: process.startTime, executable: executable,
                                     version: CompanionRecord.version(ofExecutable: Disk.realPath(executable)
                                         ?? executable),
                                     socket: socket, bootedAt: bootedAt ?? now().timeIntervalSince1970,
                                     startedAt: now(), replyChecked: false, springBoardPid: springBoard,
                                     developerDir: target.developerDir, restarted: restarted)
        do {
            try save(record, udid: target.udid)
        } catch {
            _ = await detached.stop(process, marker: nil, signal: SIGTERM, timeout: Self.stopTimeout)
            unlink(socket)
            throw failure(target, "idb's companion for \(target.device) could not be recorded: "
                + error.localizedDescription)
        }
        return record
    }

    private func invocation(_ executable: String, _ socket: String, _ target: CompanionTarget,
                            _ files: DeviceFiles) -> Invocation {
        Invocation(executable,
                   ["--udid", target.udid, "--grpc-domain-sock", socket, "--terminate-offline", "true",
                    "--idle-shutdown-time", "900", "--log-file-path", files.companionLog, "--log-level", "info",
                   ],
                   environment: target.developerDir.map { ["DEVELOPER_DIR": $0] } ?? [:])
    }

    /// Polls the socket every `pollInterval` for up to `startWait`. A companion that ends first, or does not take
    /// connections in time, is a failure, and one still running is stopped.
    private func waitUntilAccepting(_ process: ProcessIdentity, socket: String,
                                    _ target: CompanionTarget) async throws {
        let deadline = now().addingTimeInterval(DurationText.seconds(Self.startWait))
        while !accepts(socket) {
            let message: String
            if !detached.inspector.isRunning(process) {
                message = "idb's companion for \(target.device) stopped before it was ready"
            } else if now() >= deadline {
                message = "idb's companion for \(target.device) did not start within "
                    + DurationText.format(Self.startWait)
            } else {
                try await sleep(Self.pollInterval)
                continue
            }
            _ = await detached.stop(process, marker: nil, signal: SIGTERM, timeout: Self.stopTimeout)
            unlink(socket)
            throw failure(target, message)
        }
    }

    private func failure(_ target: CompanionTarget, _ message: String) -> XcdError {
        let log = DeviceFiles(udid: target.udid, globalPaths: globalPaths).companionLog
        return XcdError(.runnerFailed, message, next: "run `xcd ui stop`, then retry", details: ["log: \(log)"])
    }

    /// A companion that could not be launched, or that ended as it started. The launcher's own next step, which names
    /// the log, is kept; one that could not be launched at all is likely a broken install, which is the user's to fix.
    private func launchFailure(_ target: CompanionTarget, executable: String, _ error: any Error) -> XcdError {
        let log = DeviceFiles(udid: target.udid, globalPaths: globalPaths).companionLog
        let launcher = error as? XcdError
        return XcdError(.runnerFailed, "idb's companion for \(target.device) could not start: "
                            + (launcher?.message ?? error.localizedDescription),
                        next: launcher?.next ?? "check that `\(executable) --version` runs; if it does not, ask the "
                            + "user to reinstall idb's companion (`brew reinstall meta/fb/idb-companion`), then retry",
                        details: (launcher?.details ?? []) + ["log: \(log)"])
    }

    // MARK: - Stopping

    /// What `stop` says when it stopped a running companion, which a caller may compare its answer with.
    static let stoppedNote = "stopped idb's companion"
    /// What `stop` says when the recorded companion had already gone and only its record and socket were removed.
    static let staleNote = "removed the stale companion record"

    /// Stops the clone's recorded companion, then removes its socket and record while the record still names that
    /// process. A process that is not that companion any more is left alone. Says what it did (`stoppedNote` or
    /// `staleNote`); nil when nothing was recorded.
    func stop(udid: String) async -> String? {
        guard let stopped = record(udid: udid) else { return nil }
        let running = isCompanion(stopped, udid: udid)
        if running {
            let identity = ProcessIdentity(pid: stopped.pid, startTime: stopped.startTime, arguments: [])
            _ = await detached.stop(identity, marker: nil, signal: SIGTERM, timeout: Self.stopTimeout)
        }
        let current = record(udid: udid)
        let removed = current?.pid == stopped.pid && current?.startTime == stopped.startTime
        if removed {
            unlink(stopped.socket)
            unlink(DeviceFiles(udid: udid, globalPaths: globalPaths).companionRecord)
        }
        if running { return Self.stoppedNote }
        return removed ? Self.staleNote : nil
    }

    /// The `xcd _sim-agent` processes an earlier xcd left: for `udid`, or for any clone when it is nil. Found by their
    /// arguments (the one after the executable is `_sim-agent`, and the udid is an argument of its own). Stops none.
    func leftoverAgents(udid: String?) async -> [ProcessIdentity] {
        let candidates = (try? await ProcessLookup(runner: runner).pids(named: "xcd")) ?? []
        return candidates.sorted().compactMap { detached.inspector.identity(of: $0) }.filter { process in
            process.arguments.dropFirst().first == Self.agentMarker
                && (udid.map { process.arguments.contains($0) } ?? true)
        }
    }

    /// Stops the `xcd _sim-agent <udid>` processes an earlier xcd left, and removes the agent's socket and record.
    /// Says what it did.
    func reapLeftoverAgents(udid: String) async -> [String] {
        var notes: [String] = []
        for process in await leftoverAgents(udid: udid) {
            let outcome = await detached.stop(process, marker: Self.agentMarker, signal: SIGTERM,
                                              timeout: Self.stopTimeout)
            if outcome != .notRunning { notes.append("stopped a leftover sim agent") }
        }
        let files = DeviceFiles(udid: udid, globalPaths: globalPaths)
        let present = [files.driverSocket, files.driverRecord].filter { access($0, F_OK) == 0 }
        present.forEach { unlink($0) }
        if !present.isEmpty { notes.append("removed the leftover sim agent files") }
        return notes
    }

    // MARK: - The record

    /// Notes that a reply from the companion was checked against the simulator. Nothing when there is no record.
    func markChecked(udid: String) throws {
        guard var record = record(udid: udid), !record.replyChecked else { return }
        record.replyChecked = true
        try save(record, udid: udid)
    }

    /// Looks SpringBoard's pid up again and rewrites the record with it; nil, and the record unchanged, when it
    /// cannot be read or there is no record.
    func refreshSpringBoard(udid: String) async -> Int32? {
        guard var record = record(udid: udid),
              let pid = await springBoardPid(udid: udid,
                                             developerDir: record.developerDir ?? environment["DEVELOPER_DIR"])
        else { return nil }
        record.springBoardPid = pid
        guard (try? save(record, udid: udid)) != nil else { return nil }
        return pid
    }

    /// SpringBoard's pid: from the host's process list, one `ps` of about 0.1 s, else from the clone's `launchctl
    /// list`, a `simctl spawn` of about 0.7 s. Nil when neither finds it, which never fails a start.
    private func springBoardPid(udid: String, developerDir: String?) async -> Int32? {
        if let pid = await springBoardInProcessList(udid: udid) { return pid }
        return await springBoardInLaunchctl(udid: udid, developerDir: developerDir)
    }

    private func springBoardInProcessList(udid: String) async -> Int32? {
        let list = Invocation("/bin/ps", ["-ww", "-axo", "pid=,ppid=,command="], timeout: .seconds(30))
        guard let output = try? await runner.run(list), output.succeeded else { return nil }
        return Self.springBoard(inProcessList: output.stdoutString, udid: udid)
    }

    /// SpringBoard's pid in `ps -axo pid=,ppid=,command=`'s output: a simulator's SpringBoard is a host process whose
    /// parent is the clone's `launchd_sim`, whose command line names the clone's
    /// `…/Devices/<udid>/data/var/run/launchd_bootstrap.plist` (seen on iOS 27.2: the same pid `launchctl list`
    /// gives). Another clone's SpringBoard has another `launchd_sim`. Nil when the clone's is not listed.
    static func springBoard(inProcessList list: String, udid: String) -> Int32? {
        let processes = list.split(separator: "\n").compactMap(ListedProcess.init)
        let bootstrap = "/\(udid)/data/var/run/launchd_bootstrap.plist"
        let launchds = Set(processes.filter { $0.command.contains("launchd_sim") && $0.command.contains(bootstrap) }
            .map(\.pid))
        return processes.first { launchds.contains($0.parent) && $0.runs("/SpringBoard.app/SpringBoard") }?.pid
    }

    /// One line of `ps -axo pid=,ppid=,command=`.
    private struct ListedProcess {
        let pid: Int32
        let parent: Int32
        let command: String

        init?(_ line: Substring) {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else { return nil }
            self.pid = pid
            self.parent = parent
            command = String(fields[2])
        }

        /// Whether the executable is the one at a path ending in `path`, whose own path may hold spaces.
        func runs(_ path: String) -> Bool { command.hasSuffix(path) || command.contains(path + " ") }
    }

    /// SpringBoard's pid from the clone's `launchctl list`: the line labelled `com.apple.SpringBoard`. Any failure,
    /// or a `-` in the pid column, gives nil.
    private func springBoardInLaunchctl(udid: String, developerDir: String?) async -> Int32? {
        let list = Invocation.xcrun(["simctl", "spawn", udid, "launchctl", "list"], developerDir: developerDir,
                                    timeout: .seconds(10))
        guard let output = try? await runner.run(list), output.succeeded else { return nil }
        for line in output.stdoutString.split(separator: "\n") {
            let columns = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            if columns.count >= 3, columns[2] == "com.apple.SpringBoard" { return Int32(columns[0]) }
        }
        return nil
    }

    /// Writes the record for its owner only, whole or not at all.
    private func save(_ record: CompanionRecord, udid: String) throws {
        let files = DeviceFiles(udid: udid, globalPaths: globalPaths)
        try Disk.makeFolder(files.folder)
        try Disk.writePrivately(JSONCoding.encoder(pretty: true).encode(record), to: files.companionRecord)
    }
}
