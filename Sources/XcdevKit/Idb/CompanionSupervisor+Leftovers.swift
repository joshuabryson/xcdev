import Darwin
import Foundation

/// What an older xcd may have left on a clone: `xcd _sim-agent` processes, and the UI runner a released xcd ran, an
/// `xcodebuild test-without-building`. Both are found by their arguments, never by a record. The runner part stays for
/// one release after the runner went (R5), then goes with the `idb` row's leftover parts.
extension CompanionSupervisor {
    static let agentMarker = "_sim-agent"
    /// The action a released xcd's UI runner ran `xcodebuild` with.
    static let runnerMarker = "test-without-building"
    /// The folder in xcd's cache a released xcd built its UI runner in (`runnerFolder`).
    static let runnerPathMarker = "/ui-runner/"
    /// SIGTERM ends xcodebuild in under a second; after this long it is killed.
    static let runnerStopTimeout = Duration.seconds(10)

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

    /// The UI runners a released xcd left: for `udid`, or for any clone when it is nil. Stops none.
    func leftoverRunners(udid: String?) async -> [ProcessIdentity] {
        let candidates = (try? await ProcessLookup(runner: runner).pids(named: "xcodebuild")) ?? []
        return candidates.sorted().compactMap { detached.inspector.identity(of: $0) }.filter {
            isLeftoverRunner($0.arguments, udid: udid)
        }
    }

    /// `<cache>/ui-runner/`, where a released xcd built its UI runner: the runner's test run and its result bundle
    /// are both under it.
    var runnerFolder: String { globalPaths.cacheDirectory + Self.runnerPathMarker }

    /// Whether an `xcodebuild` with these arguments is a released xcd's UI runner: it holds `test-without-building`,
    /// an argument under `runnerFolder`, and, with `udid`, the argument `id=<udid>`. A person's own test run has no
    /// argument under xcd's cache, even from a folder of their own named `ui-runner`, and a released xcd building its
    /// runner has no `test-without-building`.
    func isLeftoverRunner(_ arguments: [String], udid: String?) -> Bool {
        let folder = runnerFolder
        return arguments.contains(Self.runnerMarker) && arguments.contains { $0.hasPrefix(folder) }
            && (udid.map { arguments.contains("id=" + $0) } ?? true)
    }

    /// Stops the UI runners a released xcd left on the clone `udid`, with SIGTERM, then removes the worktree's
    /// record of `device`'s runner. Says what it did.
    func reapLeftoverRunners(udid: String, device: String, paths: WorktreePaths) async -> [String] {
        var notes: [String] = []
        for process in await leftoverRunners(udid: udid) {
            let outcome = await detached.stop(process, marker: Self.runnerMarker, signal: SIGTERM,
                                              timeout: Self.runnerStopTimeout)
            if outcome != .notRunning { notes.append("stopped a leftover UI runner") }
        }
        let record = paths.stateDirectory + "/ui-runner-\(device).json"
        if access(record, F_OK) == 0, unlink(record) == 0 { notes.append("removed the leftover UI runner record") }
        return notes
    }
}
