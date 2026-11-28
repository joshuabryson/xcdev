import Darwin
import Foundation

/// The `idb` row's part for what a released xcd's UI runner left (R5): runners still running on a clone, and the
/// runner's build cache. Both go a release after the runner, with `CompanionSupervisor+Leftovers.swift`.
extension IdbCompanionCheck {
    /// Where a released xcd built its UI runner.
    static func runnerCache(_ globalPaths: GlobalPaths) -> String { globalPaths.cacheDirectory + "/ui-runner" }

    /// The lock a released xcd held while it built its UI runner in that cache.
    static func runnerBuildLock(_ globalPaths: GlobalPaths) -> String {
        globalPaths.locksDirectory + "/ui-runner-build.lock"
    }

    static let runnerCacheInUse = "the UI runner's build cache is in use by an older xcd; left alone"

    // MARK: - Detecting

    /// One problem for each UI runner a released xcd left, on any clone.
    func runners(_ companions: CompanionSupervisor, _ env: DoctorEnvironment) async -> [DoctorProblem] {
        await companions.leftoverRunners(udid: nil).map { process in
            let udid = process.arguments.first { $0.hasPrefix("id=") && $0.count > 3 }.map { String($0.dropFirst(3)) }
            return DoctorProblem(
                check: id, message: "a UI runner from an older xcd is still running (pid \(process.pid)"
                    + (udid.map { " for \(name(of: $0, env))" } ?? "") + ")",
                action: .stopRunner, fix: "stop it", subject: String(process.pid))
        }
    }

    /// The runner's build cache, with the space it uses, when it is there.
    func runnerCache(_ env: DoctorEnvironment) async -> [DoctorProblem] {
        let cache = Self.runnerCache(env.globalPaths)
        guard Disk.exists(cache) else { return [] }
        let size = await DiskUsage(runner: env.runner).bytes(of: [cache])[cache].map(ByteText.format)
            ?? "an unknown amount of space"
        let problem = DoctorProblem(check: id, message: "the UI runner's build cache from an older xcd uses \(size) "
                                        + "in \(cache)",
                                    action: .deleteRunnerCache, fix: "delete it", subject: cache)
        return [problem]
    }

    // MARK: - Fixing

    /// Looks again: a pid that is no longer a released xcd's UI runner is left alone.
    func stopRunner(pid subject: String, _ companions: CompanionSupervisor) async {
        guard let pid = Int32(subject), let process = companions.detached.inspector.identity(of: pid),
              companions.isLeftoverRunner(process.arguments, udid: nil) else { return }
        _ = await companions.detached.stop(process, marker: CompanionSupervisor.runnerMarker, signal: SIGTERM,
                                           timeout: CompanionSupervisor.runnerStopTimeout)
    }

    /// Deletes the cache while holding the runner's build lock, taken without waiting. A released xcd building the
    /// runner holds that lock, and a runner still running on any clone reads its build from the cache: either way it
    /// is left alone. A cache that is already gone counts as done.
    func deleteRunnerCache(_ subject: String, _ companions: CompanionSupervisor,
                           _ env: DoctorEnvironment) async throws {
        let cache = Self.runnerCache(env.globalPaths)
        guard subject == cache else { return }
        let deleted: Bool? = try await FileLock.withLockIfFree(at: Self.runnerBuildLock(env.globalPaths)) {
            guard await companions.leftoverRunners(udid: nil).isEmpty else { return false }
            try Self.removeFolder(cache)
            return true
        }
        guard deleted == true else { throw DoctorLeftAlone(note: Self.runnerCacheInUse) }
    }

    private static func removeFolder(_ folder: String) throws {
        do {
            try FileManager().removeItem(atPath: folder)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }
}
