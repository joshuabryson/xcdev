import Darwin
import Foundation

/// idb's companion, as `xcd ui` uses it: that it is installed, and what it left behind. Looks at nothing it could
/// start, and signals no companion: a companion that is running is never stopped here. Without a supervisor in the
/// environment (only the CLI gives one) it looks at nothing at all. What an older xcd left, sim agents and a released
/// xcd's UI runner and its build cache, is reported whether or not the companion is installed.
///
/// A companion leaves by itself (idle, or when its clone shuts down) and keeps its record, so a record whose process
/// is gone is the normal end of one while its clone still exists. It is a leftover only once the clone is gone.
public struct IdbCompanionCheck: DoctorCheck {
    public let id = "idb"
    public init() { /* stateless */ }

    static let socketPrefix = "xcd-idb-"
    static let socketSuffix = ".sock"

    // MARK: - What is there

    /// Every clone folder that holds a companion record, in udid order.
    private func records(_ companions: CompanionSupervisor,
                         _ env: DoctorEnvironment) -> [(udid: String, record: CompanionRecord)] {
        Disk.names(in: env.globalPaths.devicesDirectory).compactMap { udid in
            companions.record(udid: udid).map { (udid, $0) }
        }
    }

    /// The udids of the `xcd-idb-<udid>.sock` files in the per-user temporary folder.
    private func socketUdids(_ companions: CompanionSupervisor) -> [String] {
        Disk.names(in: companions.tempFolder()).compactMap { name in
            guard name.hasPrefix(Self.socketPrefix), name.hasSuffix(Self.socketSuffix),
                  name.count > Self.socketPrefix.count + Self.socketSuffix.count else { return nil }
            return String(name.dropFirst(Self.socketPrefix.count).dropLast(Self.socketSuffix.count))
        }
    }

    /// The clone's simulator name when doctor's snapshot lists simulators, else its udid.
    func name(of udid: String, _ env: DoctorEnvironment) -> String {
        env.catalog?.device(udid: udid)?.name ?? udid
    }

    /// Whether the clone is gone: false when the catalog could not be read, so nothing is called a leftover then.
    private func isGone(_ udid: String, _ env: DoctorEnvironment) -> Bool {
        guard let catalog = env.catalog else { return false }
        return catalog.device(udid: udid) == nil
    }

    /// What `xcd ui stop` is told to stop: the clone's name in `.xcdev.yml` when some worktree recorded it.
    private func stopCommand(for udid: String, _ env: DoctorEnvironment) -> String {
        let device = env.states.values.lazy.compactMap { state in
            state.devices.first { $0.value.udid == udid }?.key
        }.first
        return "run `xcd ui stop" + (device.map { " --device \($0)" } ?? "") + "`, then retry"
    }

    // MARK: - The row

    static func summaryLine(path: String, version: String?, checked: Bool, exited: Int = 0) -> String {
        "idb_companion \(version ?? "version unknown") at \(path); "
            + (checked ? "its reply passed xcd's check" : "not yet checked")
            + (exited > 0 ? "; \(exited) record\(exited == 1 ? "" : "s") of companions that have exited" : "")
    }

    /// The companion xcd would start now, whether the last one it started has had a reply checked, and how many
    /// records belong to companions that have exited. Nil when `idb_companion` is not installed, which `detect`
    /// reports.
    public func summary(_ env: DoctorEnvironment) -> String? {
        guard let companions = env.companions else { return nil }
        guard let path = CompanionRecord.executable(environment: companions.environment,
                                                    exists: companions.isExecutable) else {
            return Self.needsIdb(env) ? nil : Self.notNeededNote
        }
        let found = records(companions, env)
        let exited = found.filter { !companions.isCompanion($0.record, udid: $0.udid) }.count
        return Self.summaryLine(path: path,
                                version: CompanionRecord.version(ofExecutable: Disk.realPath(path) ?? path),
                                checked: found.map(\.record).max { $0.startedAt < $1.startedAt }?.replyChecked
                                    ?? false,
                                exited: exited)
    }

    // MARK: - Detecting

    public func detect(_ env: DoctorEnvironment) async -> [DoctorProblem] {
        guard let companions = env.companions else { return [] }
        var problems = missing(companions, env)
        let found = records(companions, env)
        for (udid, record) in found {
            if !companions.isCompanion(record, udid: udid) {
                guard isGone(udid, env) else { continue }
                problems.append(DoctorProblem(
                    check: id, message: "idb's companion for \(udid) has exited, its clone is gone, and its "
                        + "record is left", action: .forgetCompanion, fix: "delete the record and its socket",
                    subject: udid))
            } else if !companions.accepts(record.socket) {
                problems.append(DoctorProblem(
                    check: id, message: "idb's companion for \(name(of: udid, env)) is running but not answering",
                    next: stopCommand(for: udid, env)))
            }
        }
        let recorded = Set(found.map(\.udid))
        for udid in socketUdids(companions) where !recorded.contains(udid) && isGone(udid, env) {
            guard let socket = try? CompanionRecord.socketPath(udid: udid, tempFolder: companions.tempFolder()),
                  !companions.accepts(socket) else { continue }
            problems.append(DoctorProblem(
                check: id, message: "a socket for idb's companion for \(udid) is left at \(socket), its clone is "
                    + "gone, and nothing listens on it", action: .forgetCompanion, fix: "delete the socket",
                subject: udid))
        }
        problems += await foreign(companions, found, env)
        problems += await agents(companions, env)
        // A runner before its cache: `--fix` stops it first, and the cache is then no longer in use.
        problems += await runners(companions, env)
        problems += await runnerCache(env)
        return problems
    }

    /// What the row says when the companion is not installed and nothing here needs it.
    static let notNeededNote = "idb_companion is not installed; only `xcd ui` on iPhone and iPad simulators needs it"

    /// Whether the project doctor runs in has an iPhone or iPad simulator device, the only devices `xcd ui` drives
    /// through the companion. A device's type is looked up in the catalog the way `DeviceResolver` does, and its
    /// product family decides; a type the catalog does not list (or no catalog) counts when its name begins
    /// "iPhone" or "iPad". A device whose `platform` is not iOS is never one. No project, no `.xcdev.yml`, or no
    /// devices: false.
    static func needsIdb(_ env: DoctorEnvironment) -> Bool {
        guard let devices = env.project?.config?.devices else { return false }
        return devices.values.contains { spec in
            if let platform = spec.platform, platform.caseInsensitiveCompare("iOS") != .orderedSame { return false }
            guard let type = spec.type else { return false }
            let known = env.catalog?.deviceTypes.first {
                $0.name.caseInsensitiveCompare(type) == .orderedSame || $0.identifier == type
            }
            if let family = known?.productFamily { return family == "iPhone" || family == "iPad" }
            return type.hasPrefix("iPhone") || type.hasPrefix("iPad")
        }
    }

    private func missing(_ companions: CompanionSupervisor, _ env: DoctorEnvironment) -> [DoctorProblem] {
        guard CompanionRecord.executable(environment: companions.environment,
                                         exists: companions.isExecutable) == nil, Self.needsIdb(env) else { return [] }
        let install = CompanionSupervisor.installLines.joined(separator: "; ")
        let problem = DoctorProblem(
            check: id, message: "idb's companion (idb_companion) is not installed",
            next: "ask the user to install idb's companion (\(install)), then run `xcd doctor` again")
        return [problem]
    }

    /// An `idb_companion --udid <udid>` that xcd did not record, for a clone that has a record.
    private func foreign(_ companions: CompanionSupervisor, _ found: [(udid: String, record: CompanionRecord)],
                         _ env: DoctorEnvironment) async -> [DoctorProblem] {
        guard !found.isEmpty else { return [] }
        let pids = (try? await ProcessLookup(runner: companions.runner)
            .pids(named: CompanionSupervisor.processName)) ?? []
        var problems: [DoctorProblem] = []
        for pid in pids.sorted() {
            guard let process = companions.detached.inspector.identity(of: pid) else { continue }
            let arguments = process.arguments
            for (flag, value) in zip(arguments, arguments.dropFirst()) where flag == "--udid" {
                guard let entry = found.first(where: { $0.udid == value }),
                      entry.record.pid != pid || entry.record.startTime != process.startTime else { continue }
                problems.append(DoctorProblem(
                    check: id, message: "another idb_companion also serves \(name(of: value, env)) (pid \(pid))",
                    next: "xcd did not start it: ask the user whether to stop it (`kill \(pid)`), then retry"))
            }
        }
        return problems
    }

    /// `xcd _sim-agent` processes, which nothing starts any more.
    private func agents(_ companions: CompanionSupervisor, _ env: DoctorEnvironment) async -> [DoctorProblem] {
        await companions.leftoverAgents(udid: nil).map { process in
            let udid = process.arguments.dropFirst(2).first
            return DoctorProblem(
                check: id, message: "a sim agent from an older xcd is still running (pid \(process.pid)"
                    + (udid.map { " for \(name(of: $0, env))" } ?? "") + ")",
                action: .stopSimAgent, fix: "stop it", subject: String(process.pid))
        }
    }

    // MARK: - Fixing

    /// Looks again before acting: a record whose process is back, a socket something now listens on, a clone that
    /// is back, an agent or runner that ended, and a runner cache in use are left alone. A file that is already gone
    /// counts as done.
    public func fix(_ problem: DoctorProblem, _ env: DoctorEnvironment) async throws {
        guard let companions = env.companions, let subject = problem.subject else { return }
        switch problem.action {
        case .forgetCompanion?:
            try forget(udid: subject, companions, env)
        case .stopSimAgent?:
            await stopAgent(pid: subject, companions)
        case .stopRunner?:
            await stopRunner(pid: subject, companions)
        case .deleteRunnerCache?:
            try await deleteRunnerCache(subject, companions, env)
        default:
            return
        }
    }

    /// Removes the clone's record and socket, or only the socket when there is no record.
    private func forget(udid: String, _ companions: CompanionSupervisor, _ env: DoctorEnvironment) throws {
        if !isGone(udid, env) {
            throw DoctorLeftAlone(note: "the simulator for idb's companion \(udid) exists again; left alone")
        }
        let record = companions.record(udid: udid)
        if let record, companions.isCompanion(record, udid: udid) {
            throw DoctorLeftAlone(note: "idb's companion for \(udid) is running again; left alone")
        }
        // The socket may be another xcd home's companion for the same clone: it goes only when nothing listens.
        let socket = record?.socket
            ?? (try? CompanionRecord.socketPath(udid: udid, tempFolder: companions.tempFolder()))
        if let socket, companions.accepts(socket) {
            throw DoctorLeftAlone(note: "the socket \(socket) is in use; left alone")
        }
        if let socket { unlink(socket) }
        guard record != nil, companions.record(udid: udid) == record else { return }
        let file = DeviceFiles(udid: udid, globalPaths: env.globalPaths).companionRecord
        do {
            try FileManager.default.removeItem(atPath: file)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }

    private func stopAgent(pid subject: String, _ companions: CompanionSupervisor) async {
        guard let pid = Int32(subject), let process = companions.detached.inspector.identity(of: pid),
              process.arguments.dropFirst().first == CompanionSupervisor.agentMarker else { return }
        _ = await companions.detached.stop(process, marker: CompanionSupervisor.agentMarker, signal: SIGTERM,
                                           timeout: CompanionSupervisor.stopTimeout)
    }
}
