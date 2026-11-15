import Foundation

/// Sim agents xcd started: a clone's `driver.json` whose process is not running as an agent. A live agent removes its
/// own files when it ends, so one left behind means the agent was killed or crashed.
public struct SimAgentsCheck: DoctorCheck {
    public let id = "sim-agents"
    public init() { /* stateless */ }

    func files(_ env: DoctorEnvironment) -> [DeviceFiles] {
        Disk.names(in: env.globalPaths.devicesDirectory).map { DeviceFiles(udid: $0, globalPaths: env.globalPaths) }
    }

    func isStale(_ files: DeviceFiles, _ env: DoctorEnvironment) -> Bool {
        guard let record = SimAgents.record(files) else { return false }
        return !env.detached.inspector.isRunning(record.process, marker: SimAgents.marker)
    }

    public func detect(_ env: DoctorEnvironment) async -> [DoctorProblem] {
        files(env).filter { isStale($0, env) }.map {
            DoctorProblem(check: id, message: "a stale sim agent record: \($0.driverRecord) names a process that is "
                                                  + "no longer running",
                          action: .forgetSimAgent, fix: "delete the record and its socket", subject: $0.driverRecord)
        }
    }

    /// Looks again before deleting: an agent that came up since doctor looked is left alone.
    public func fix(_ problem: DoctorProblem, _ env: DoctorEnvironment) async throws {
        guard let record = problem.subject, let files = files(env).first(where: { $0.driverRecord == record }),
              SimAgents.record(files) != nil else { return }
        guard isStale(files, env) else {
            throw DoctorLeftAlone(note: "the sim agent in \(record) is running again; left alone")
        }
        unlink(files.driverSocket)
        try FileManager.default.removeItem(atPath: files.driverRecord)
    }
}
