import Darwin
import Foundation

/// idb's companion, as `xcd ui` uses it: that it is installed, and what it left behind. Looks at nothing it could
/// start, and signals no companion: a companion that is running is never stopped here.
public struct IdbCompanionCheck: DoctorCheck {
    public let id = "idb"
    public init() { /* stateless */ }

    static let socketPrefix = "xcd-idb-"
    static let socketSuffix = ".sock"
    static let recordName = "companion.json"

    // MARK: - What is there

    private func udids(_ env: DoctorEnvironment) -> [String] {
        Disk.names(in: env.globalPaths.devicesDirectory)
    }

    /// Every clone folder that holds a companion record, in udid order.
    private func records(_ env: DoctorEnvironment) -> [(udid: String, record: CompanionRecord)] {
        let companions = env.companionSupervisor
        return udids(env).compactMap { udid in companions.record(udid: udid).map { (udid, $0) } }
    }

    /// The udids of the `xcd-idb-<udid>.sock` files in the per-user temporary folder.
    private func socketUdids(_ env: DoctorEnvironment) -> [String] {
        let folder = env.companionSupervisor.tempFolder()
        return Disk.names(in: folder).compactMap { name in
            guard name.hasPrefix(Self.socketPrefix), name.hasSuffix(Self.socketSuffix),
                  name.count > Self.socketPrefix.count + Self.socketSuffix.count else { return nil }
            return String(name.dropFirst(Self.socketPrefix.count).dropLast(Self.socketSuffix.count))
        }
    }

    /// The clone's simulator name when doctor's snapshot lists simulators, else its udid.
    private func name(of udid: String, _ env: DoctorEnvironment) -> String {
        env.catalog?.device(udid: udid)?.name ?? udid
    }

    /// What `xcd ui stop` is told to stop: the clone's name in `.xcdev.yml` when some worktree recorded it.
    private func stopCommand(for udid: String, _ env: DoctorEnvironment) -> String {
        let device = env.states.values.lazy.compactMap { state in
            state.devices.first { $0.value.udid == udid }?.key
        }.first
        return "run `xcd ui stop" + (device.map { " --device \($0)" } ?? "") + "`, then retry"
    }

    // MARK: - The row

    static func summaryLine(path: String, version: String?, checked: Bool) -> String {
        "idb_companion \(version ?? "version unknown") at \(path); "
            + (checked ? "its reply passed xcd's check" : "not yet checked")
    }

    /// The companion xcd would start now, and whether the last one it started has had a reply checked. Nil when
    /// `idb_companion` is not installed, which `detect` reports.
    public func summary(_ env: DoctorEnvironment) -> String? {
        let companions = env.companionSupervisor
        guard let path = CompanionRecord.executable(environment: companions.environment,
                                                    exists: companions.isExecutable) else { return nil }
        let last = records(env).map(\.record).max { $0.startedAt < $1.startedAt }
        return Self.summaryLine(path: path,
                                version: CompanionRecord.version(ofExecutable: Disk.realPath(path) ?? path),
                                checked: last?.replyChecked ?? false)
    }

    // MARK: - Detecting

    public func detect(_ env: DoctorEnvironment) async -> [DoctorProblem] {
        let companions = env.companionSupervisor
        var problems = missing(companions)
        let found = records(env)
        for (udid, record) in found {
            if !companions.isCompanion(record, udid: udid) {
                problems.append(DoctorProblem(
                    check: id, message: "the record of idb's companion for \(name(of: udid, env)) names a process "
                        + "that is no longer that companion",
                    action: .forgetCompanion, fix: "delete the record and its socket",
                    subject: DeviceFiles(udid: udid, globalPaths: env.globalPaths).companionRecord))
            } else if !companions.accepts(record.socket) {
                problems.append(DoctorProblem(
                    check: id, message: "idb's companion for \(name(of: udid, env)) is running but not answering",
                    next: stopCommand(for: udid, env)))
            }
        }
        let recorded = Set(found.map(\.udid))
        for udid in socketUdids(env) where !recorded.contains(udid) {
            let socket = (companions.tempFolder() as NSString)
                .appendingPathComponent(Self.socketPrefix + udid + Self.socketSuffix)
            guard !companions.accepts(socket) else { continue }
            problems.append(DoctorProblem(
                check: id, message: "a socket for idb's companion for \(name(of: udid, env)) is left at \(socket) "
                    + "and nothing listens on it", action: .forgetCompanion, fix: "delete the socket", subject: socket))
        }
        problems += await foreign(found, env)
        problems += await agents(env)
        return problems
    }

    private func missing(_ companions: CompanionSupervisor) -> [DoctorProblem] {
        guard CompanionRecord.executable(environment: companions.environment,
                                         exists: companions.isExecutable) == nil else { return [] }
        let install = CompanionSupervisor.installLines.joined(separator: "; ")
        let problem = DoctorProblem(check: id, message: "idb's companion (idb_companion) is not installed",
                                    next: "install it: " + install)
        return [problem]
    }

    /// An `idb_companion --udid <udid>` that xcd did not record, for a clone that has a record.
    private func foreign(_ found: [(udid: String, record: CompanionRecord)],
                         _ env: DoctorEnvironment) async -> [DoctorProblem] {
        guard !found.isEmpty else { return [] }
        let companions = env.companionSupervisor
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
    private func agents(_ env: DoctorEnvironment) async -> [DoctorProblem] {
        await env.companionSupervisor.leftoverAgents(udid: nil).map { process in
            let udid = process.arguments.dropFirst(2).first
            return DoctorProblem(
                check: id, message: "a sim agent from an older xcd is still running (pid \(process.pid)"
                    + (udid.map { " for \(name(of: $0, env))" } ?? "") + ")",
                action: .stopSimAgent, fix: "stop it", subject: String(process.pid))
        }
    }

    // MARK: - Fixing

    /// Looks again before acting: a record whose process is back, a socket something now listens on, and an agent
    /// that ended are left alone.
    public func fix(_ problem: DoctorProblem, _ env: DoctorEnvironment) async throws {
        guard let subject = problem.subject else { return }
        switch problem.action {
        case .forgetCompanion?:
            if (subject as NSString).lastPathComponent == Self.recordName {
                try forgetRecord(at: subject, env)
            } else {
                try forgetSocket(at: subject, env)
            }
        case .stopSimAgent?:
            await stopAgent(pid: subject, env)
        default:
            return
        }
    }

    private func forgetRecord(at file: String, _ env: DoctorEnvironment) throws {
        let companions = env.companionSupervisor
        let udid = ((file as NSString).deletingLastPathComponent as NSString).lastPathComponent
        guard let record = companions.record(udid: udid) else { return }
        guard !companions.isCompanion(record, udid: udid), companions.record(udid: udid) == record else {
            throw DoctorLeftAlone(note: "idb's companion for \(name(of: udid, env)) is running again; left alone")
        }
        // The socket may be another xcd home's companion for the same clone: it goes only when nothing listens.
        if !companions.accepts(record.socket) { unlink(record.socket) }
        try FileManager.default.removeItem(atPath: file)
    }

    private func forgetSocket(at socket: String, _ env: DoctorEnvironment) throws {
        let companions = env.companionSupervisor
        let file = (socket as NSString).lastPathComponent
        let udid = String(file.dropFirst(Self.socketPrefix.count).dropLast(Self.socketSuffix.count))
        guard companions.record(udid: udid) == nil, !companions.accepts(socket) else {
            throw DoctorLeftAlone(note: "the socket \(socket) is in use again; left alone")
        }
        unlink(socket)
    }

    private func stopAgent(pid subject: String, _ env: DoctorEnvironment) async {
        let companions = env.companionSupervisor
        guard let pid = Int32(subject), let process = companions.detached.inspector.identity(of: pid),
              process.arguments.dropFirst().first == CompanionSupervisor.agentMarker else { return }
        _ = await companions.detached.stop(process, marker: CompanionSupervisor.agentMarker, signal: SIGTERM,
                                           timeout: CompanionSupervisor.stopTimeout)
    }
}
