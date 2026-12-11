import Foundation

extension WorktreeService {
    /// Creates `<worktrees root>/<name>` on branch `<name>` (reusing the branch if it exists), then runs the new
    /// checkout's `post-worktree-create` hook. Never clones simulators. Idempotent, and serialized per project
    /// across processes.
    ///
    /// The hook can take 30 minutes, so it runs outside the per-project lock, which is held only to add the
    /// checkout and again to mark it ready (or roll it back). The worktree's own lock is held throughout, so no
    /// other create or remove of this name can see it half-made, while other worktrees are never blocked.
    public func create(name: String, from ref: String? = nil,
                       in ctx: WorktreeContext) async throws -> (state: WorktreeState, created: Bool) {
        let made = try await createTracked(name: name, from: ref, in: ctx)
        return (made.state, made.created)
    }

    /// Runs a new checkout's hook outside the per-project lock, then marks it ready under it; rolls it back when
    /// either fails.
    private func finish(_ checkout: Checkout, in ctx: WorktreeContext) async throws -> CreatedWorktree {
        let projectRoot = ctx.location.projectRoot
        do {
            let hookRan = try await runPostCreateHook(checkout.state, in: ctx)
            let state = try await FileLock.withLock(at: lockPath(projectRoot: projectRoot)) {
                try await markReady(checkout.state)
            }
            return CreatedWorktree(state: state, created: true, branchCreated: checkout.branchCreated,
                                   packagesSeeded: checkout.packagesSeeded, hookRan: hookRan)
        } catch {
            _ = try? await FileLock.withLock(at: lockPath(projectRoot: projectRoot)) {
                await rollBack(checkout.state, worktreeAdded: true, branchCreated: checkout.branchCreated)
            }
            throw Self.notCreated(error, name: checkout.state.name, branchCreated: checkout.branchCreated)
        }
    }

    /// Reloads the state first: the hook may have run xcd in the new worktree, pinning an Xcode or cloning a simulator.
    private func markReady(_ state: WorktreeState) async throws -> WorktreeState {
        let paths = WorktreePaths(root: state.path)
        var ready = try WorktreeStateStore.load(paths) ?? state
        ready.status = .ready
        try WorktreeStateStore.save(ready, paths)
        try await registry.upsert(RegistryEntry(ready))
        return ready
    }

    /// A failed create's error, saying what to fix and what the rollback kept.
    static func notCreated(_ error: any Error, name: String, branchCreated: Bool) -> any Error {
        guard var error = error as? XcdError else { return error }
        switch error.code {
        case .hookFailed:
            error.next = HookRunner.userAdvice(error, adding: ", then re-run `xcd wt create \(name)`")
                ?? "fix hooks.post-worktree-create (its output is in the log), then re-run `xcd wt create \(name)`"
        case .configInvalid:
            error.next = "fix .xcdev.yml on branch '\(name)', then re-run `xcd wt create \(name)`"
        default:
            break
        }
        error.details.append(branchCreated
            ? "the worktree was not created: its checkout and branch were rolled back"
            : "the worktree was not created: its checkout was rolled back, "
                + "and branch '\(name)', which already existed, was kept")
        return error
    }

    /// Runs the new checkout's `post-worktree-create`, logging to the calling worktree so the log survives a rollback.
    /// True when the new checkout's `post-worktree-create` ran. False when none is configured.
    private func runPostCreateHook(_ state: WorktreeState, in ctx: WorktreeContext) async throws -> Bool {
        guard let hooks, let config = try hookConfig(worktree: state.path, projectRoot: ctx.location.projectRoot) else {
            return false
        }
        let log = try await hooks.run(.postWorktreeCreate, config: config,
                                      context: .worktree(state, config: config, output: hooks.output), logs: ctx.paths)
        return log != nil
    }

    /// The result of the locked part of `create`: an `incomplete` new checkout, or an existing ready one.
    private struct Checkout: Sendable {
        var state: WorktreeState
        var created: Bool
        var branchCreated: Bool
        var packagesSeeded = false
    }

    private func addCheckout(name: String, from ref: String?, in ctx: WorktreeContext) async throws -> Checkout {
        let projectRoot = ctx.location.projectRoot
        let existing = try checkName(name, in: ctx)
        if let existing, existing.status == .ready, FileManager.default.fileExists(atPath: existing.path) {
            return Checkout(state: try await reopen(existing), created: false, branchCreated: false)
        }
        let branchExists = try await runner.run(
            .git(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"], in: projectRoot)).succeeded
        if ref != nil, branchExists {
            throw XcdError(.usage, "branch '\(name)' already exists, so --from can't be applied",
                           next: "drop --from to reuse the branch, or pick another name")
        }
        if let existing { try await discardStale(existing, projectRoot: projectRoot) }

        let path = worktreesDirectory(for: ctx) + "/" + name
        let state = WorktreeState(id: UUID().uuidString, name: name, project: ctx.location.projectName,
                                  projectRoot: projectRoot, path: path, branch: name, xcode: nil, devices: [:],
                                  status: .incomplete, createdAt: Date())
        try await registry.upsert(RegistryEntry(state))
        return try await addWorktree(state, branchExists: branchExists, from: ref)
    }

    /// The state of a ready worktree of xcd's. One whose state was deleted is set up again, under the project's lock,
    /// which `create` holds.
    private func reopen(_ existing: RegistryEntry) async throws -> WorktreeState {
        if let stored = try WorktreeStateStore.load(WorktreePaths(root: existing.path)) { return stored }
        let location = ProjectLocation(projectRoot: existing.projectRoot, worktreeRoot: existing.path)
        return try await FirstUseSetup(service: self).registerHoldingLock(location, hookPending: false)
    }

    /// Adds the git worktree of a registered `incomplete` state, saves the state in it, and seeds its packages. Rolls
    /// back what it made when a step fails.
    private func addWorktree(_ incomplete: WorktreeState, branchExists: Bool,
                             from ref: String?) async throws -> Checkout {
        var state = incomplete
        var worktreeAdded = false
        do {
            let args = branchExists
                ? ["worktree", "add", state.path, state.name]
                : ["worktree", "add", "-b", state.name, state.path, ref ?? "HEAD"]
            var add = Invocation.git(args, in: state.projectRoot)
            add.timeout = .seconds(600)          // checking out a large repo can take minutes
            try await runner.runChecked(add,
                                        next: "check that the --from ref exists and the branch isn't checked out "
                                            + "elsewhere")
            worktreeAdded = true
            state.path = Paths.canonical(state.path)
            let paths = WorktreePaths(root: state.path)
            try WorktreeStateStore.save(state, paths)
            let seeded = try await seedSourcePackages(from: state.projectRoot, into: paths)
            return Checkout(state: state, created: true, branchCreated: !branchExists, packagesSeeded: seeded)
        } catch {
            await rollBack(state, worktreeAdded: worktreeAdded, branchCreated: worktreeAdded && !branchExists)
            throw error
        }
    }

    /// The project's resolved packages are copied into a new checkout, so it doesn't resolve them again.
    /// True when the copy ran.
    @discardableResult
    func seedSourcePackages(from projectRoot: String, into paths: WorktreePaths) async throws -> Bool {
        Disk.remove(paths.partialSourcePackages)
        let seed = WorktreePaths(root: projectRoot).sourcePackages
        guard FileManager.default.fileExists(atPath: seed) else { return false }
        guard !Disk.exists(paths.sourcePackages) else { return false }
        // APFS clonefile copy: instant and space-free until files diverge. Copied beside it and moved in, so an
        // interrupted copy never looks like the packages.
        try await runner.runChecked(Invocation("/bin/cp", ["-c", "-R", seed, paths.partialSourcePackages]))
        try await runner.runChecked(Invocation("/bin/mv", [paths.partialSourcePackages, paths.sourcePackages]))
        return true
    }

    /// Undoes a creation attempt: only what it created, never a checkout or branch that was already there.
    /// Simulators cloned into the new checkout (by xcd run from its hook) are deleted with it.
    /// The caller holds the project lock.
    private func rollBack(_ state: WorktreeState, worktreeAdded: Bool, branchCreated: Bool) async {
        let projectRoot = state.projectRoot
        if worktreeAdded {
            if let stored = try? WorktreeStateStore.load(WorktreePaths(root: state.path)) {
                _ = try? await deleteClones(of: stored)
            }
            _ = try? await runner.run(.git(["worktree", "remove", "--force", state.path], in: projectRoot))
        }
        if branchCreated {
            _ = try? await runner.run(.git(["branch", "-D", state.name], in: projectRoot))
        }
        _ = try? await runner.run(.git(["worktree", "prune"], in: projectRoot))
        try? await registry.remove(id: state.id)
    }

    /// `create`, plus whether the branch, the package copy, and the hook happened, for the create report.
    func createTracked(name: String, from ref: String? = nil, in ctx: WorktreeContext) async throws -> CreatedWorktree {
        try Self.validate(name: name)
        let projectRoot = ctx.location.projectRoot
        return try await FileLock.withLock(at: lockPath(projectRoot: projectRoot, worktree: name)) {
            let checkout = try await FileLock.withLock(at: lockPath(projectRoot: projectRoot)) {
                try await addCheckout(name: name, from: ref, in: ctx)
            }
            guard checkout.created else { return CreatedWorktree(state: checkout.state, created: false) }
            return try await finish(checkout, in: ctx)
        }
    }
}
