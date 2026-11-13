import Foundation

public struct WorktreeRemoval: Codable, Sendable, Equatable {
    public let name: String
    public let project: String
    public let path: String
    /// The branch kept, or for a checkout xcd keeps, its branch; nil on a detached HEAD. Left out of the JSON when nil.
    public let branch: String?
    public let removedDevices: [String]
    /// True when the checkout or its state was already gone, so clones (if any) could not be found.
    public let stateMissing: Bool
    /// One line per screen recording stopped before the clones were deleted.
    public var stoppedRecordings: [String] = []
    /// One line per UI runner stopped (or stale runner record removed) before the clones were deleted.
    public var stoppedRunners: [String] = []
    /// Problems that `--force` removed the worktree despite, such as a failing `pre-worktree-remove` hook.
    public var warnings: [String] = []
    /// True for a checkout xcd did not make: its folder and branch were left to whatever made them.
    public var keptCheckout = false
    /// True for a checkout xcd did not make whose folder was already gone.
    public var checkoutGone = false
    /// Bytes of the checkout folder, excluding `.xcdev`, when this command deleted that folder.
    /// Nil when the folder was kept, or when `du` could not measure it.
    public var checkoutBytes: Int64?
    /// Bytes of `.xcdev` (DerivedData, SourcePackages, logs, results) this command deleted.
    public var stateBytes: Int64?
    /// Bytes simctl reported for the clones this command deleted.
    public var cloneBytes: Int64?
}

extension WorktreeService {
    /// Runs the worktree's `pre-worktree-remove` hook, then deletes its clones, the git worktree, and its registry
    /// entry. Keeps the branch. Serialized with `create` per project across processes. A checkout xcd did not make
    /// keeps its folder too, so neither the dirty check nor the hook applies: only xcd's part of it goes.
    ///
    /// A dirty worktree is refused before the hook runs, so teardown never runs for a removal that is then refused,
    /// and again after it if tracked files changed while it ran.
    /// The hook runs before the per-project lock is taken (under the worktree's own lock, as in `create`).
    /// `force` skips the dirty check and turns a failing hook into a warning in the result.
    public func remove(name: String, force: Bool = false, in ctx: WorktreeContext) async throws -> WorktreeRemoval {
        guard name != "main" else { throw XcdError(.usage, "the main worktree cannot be removed") }
        let projectRoot = ctx.location.projectRoot
        _ = try entry(named: name, projectRoot: projectRoot)   // only registered (so valid) names reach a lock path
        return try await FileLock.withLock(at: lockPath(projectRoot: projectRoot, worktree: name)) {
            let entry = try entry(named: name, projectRoot: projectRoot)
            var warnings: [String] = []
            if Disk.exists(entry.path), isXcds(entry, in: ctx) {
                if !force { try await checkClean(entry) }
                warnings = try await runPreRemoveHook(entry, force: force, in: ctx)
                // The hook may have run for minutes: tracked edits made meanwhile would be lost to
                // `git worktree remove --force`. Files the hook itself left behind are untracked and don't count.
                if !force { try await checkClean(entry, untracked: false) }
            }
            return try await FileLock.withLock(at: lockPath(projectRoot: projectRoot)) {
                try await removeLocked(name: name, warnings: warnings, in: ctx)
            }
        }
    }

    /// Throws `worktree_dirty` when the worktree has changes; `untracked: false` counts tracked files only.
    private func checkClean(_ entry: RegistryEntry, untracked: Bool = true) async throws {
        let args = ["status", "--porcelain"] + (untracked ? [] : ["--untracked-files=no"])
        let status = try await runner.runChecked(.git(args, in: entry.path))
        let changes = status.stdoutString.split(separator: "\n").map(String.init)
        if !changes.isEmpty {
            throw XcdError(.worktreeDirty, "worktree '\(entry.name)' has uncommitted changes",
                           next: "commit or stash them, or re-run `xcd wt remove \(entry.name) --force`",
                           details: Array(changes.prefix(20)))
        }
    }

    /// Runs the doomed worktree's own `pre-worktree-remove` from inside it. A failure (or an invalid config) keeps
    /// the worktree, unless `force`, which returns it as a warning instead.
    private func runPreRemoveHook(_ entry: RegistryEntry, force: Bool,
                                  in ctx: WorktreeContext) async throws -> [String] {
        guard let hooks, let state = try? WorktreeStateStore.load(WorktreePaths(root: entry.path)) else { return [] }
        do {
            guard let config = try hookConfig(worktree: entry.path, projectRoot: ctx.location.projectRoot) else {
                return []
            }
            try await hooks.run(.preWorktreeRemove, config: config,
                                context: .worktree(state, config: config, output: hooks.output), logs: ctx.paths)
            return []
        } catch var error as XcdError {
            let log = error.details.first { $0.hasPrefix("log: ") }.map { " (" + $0 + ")" } ?? ""
            if force { return [error.message + "; removed anyway because of --force" + log] }
            if error.code == .hookFailed {
                error.next = "fix hooks.pre-worktree-remove (its output is in the log), "
                    + "then re-run `xcd wt remove \(entry.name)`;"
                    + " `--force` removes it without the hook succeeding, discarding any uncommitted changes"
            }
            error.details.append("the worktree was kept")
            throw error
        }
    }

    /// Shuts down and deletes the simulators cloned for `state`. Returns their device names, sorted.
    func deleteClones(of state: WorktreeState) async throws -> [String] {
        guard !state.devices.isEmpty else { return [] }
        let simctl = SimctlClient(runner: runner, developerDir: state.xcode?.developerDir)
        var removed: [String] = []
        for (deviceName, device) in state.devices.sorted(by: { $0.key < $1.key }) {
            _ = try? await simctl.shutdown(udid: device.udid)
            try await simctl.delete(udid: device.udid)
            removed.append(deviceName)
        }
        return removed
    }

    private func removeLocked(name: String, warnings: [String],
                              in ctx: WorktreeContext) async throws -> WorktreeRemoval {
        let projectRoot = ctx.location.projectRoot
        let entry = try entry(named: name, projectRoot: projectRoot)
        let exists = Disk.exists(entry.path)
        let state = exists ? try WorktreeStateStore.load(WorktreePaths(root: entry.path)) : nil
        let stopped = exists
            ? await Recordings.stopAll(in: WorktreePaths(root: entry.path), detached: detached, now: Date()) : []
        let runners = exists ? await Runners.stopAll(in: WorktreePaths(root: entry.path), detached: detached) : []
        await endWatchdogs(of: state)
        let keepsCheckout = !isXcds(entry, in: ctx)
        let freed = await freedDisk(of: entry, state: state, keepsCheckout: keepsCheckout)
        let removedDevices = if let state { try await deleteClones(of: state) } else { [String]() }
        let branch = keepsCheckout ? await keptBranch(state, at: entry.path, exists: exists) : state?.branch ?? name
        if keepsCheckout {
            Disk.remove(WorktreePaths(root: entry.path).stateDirectory)
        } else {
            try await removeCheckout(entry, exists: exists, projectRoot: projectRoot)
        }
        try await registry.remove(id: entry.id)
        return WorktreeRemoval(name: name, project: ctx.location.projectName, path: entry.path, branch: branch,
                               removedDevices: removedDevices, stateMissing: state == nil,
                               stoppedRecordings: stopped.map(\.note), stoppedRunners: runners, warnings: warnings,
                               keptCheckout: keepsCheckout, checkoutGone: keepsCheckout && !exists,
                               checkoutBytes: freed.checkoutBytes, stateBytes: freed.stateBytes,
                               cloneBytes: freed.cloneBytes)
    }

    /// Ends the idle watchdog and lease of every clone of `state`, so none outlives its simulator.
    private func endWatchdogs(of state: WorktreeState?) async {
        let watchdogs = Watchdogs(leases: DeviceLeases(globalPaths: globalPaths), detached: detached)
        for device in state?.devices.values.sorted(by: { $0.udid < $1.udid }) ?? [] { await watchdogs.end(device.udid) }
    }

    /// Removes the git worktree of one of xcd's own worktrees, and whatever is left of its folder.
    private func removeCheckout(_ entry: RegistryEntry, exists: Bool, projectRoot: String) async throws {
        if exists {
            // Cleanliness was checked around the hook (or the caller forced), so --force only lets git
            // delete ignored build state such as .xcdev/.
            try await runner.runChecked(.git(["worktree", "remove", "--force", entry.path], in: projectRoot),
                                        next: "close anything using the worktree, "
                                            + "then re-run `xcd wt remove \(entry.name)`")
        }
        _ = try? await runner.run(.git(["worktree", "prune"], in: projectRoot))
        if Disk.exists(entry.path) { Disk.remove(entry.path) }
    }

    /// Whether `entry`'s checkout is one `create` made: a folder directly inside this project's worktrees folder. Any
    /// other belongs to whatever made it, the user or an agent's tool, even one nested inside
    /// an xcd worktree.
    func isXcds(_ entry: RegistryEntry, in ctx: WorktreeContext) -> Bool {
        Paths.canonical((entry.path as NSString).deletingLastPathComponent)
            == Paths.canonical(worktreesDirectory(for: ctx))
    }

    /// The branch of a checkout xcd leaves in place: the one git reports now while its folder is there (the state's
    /// is only what it had at first use), else the state's; nil on a detached HEAD.
    private func keptBranch(_ state: WorktreeState?, at path: String, exists: Bool) async -> String? {
        if exists { return await currentBranch(at: path) }
        return state?.branch
    }
}
