import Foundation

public struct WorktreeContext: Sendable {
    public let location: ProjectLocation
    public let config: XcdevConfig
    public var state: WorktreeState
    /// `--xcode` for this command only. Never written to worktree.json.
    public var xcodeOverride: XcodeInstall?
    /// The main checkout's `.xcdev.yml` when `config` is borrowed from it, since this checkout's branch has none.
    public var borrowedConfig: String?
    /// `--idle` for this command only, in seconds (0 = off). Set by `Services.open`; never written to worktree.json.
    public var idleOverride: Int?
    /// Whether this command has checked the pinned Xcode against `xcode:` (`DeviceProvisioner.ensureXcode`).
    public var xcodePinChecked = false
    /// The files `config` was merged from, in merge order (`CheckoutConfig.sources`). Set by `WorktreeOpener`.
    public var configSources: [String] = []

    public init(location: ProjectLocation, config: XcdevConfig, state: WorktreeState,
                xcodeOverride: XcodeInstall? = nil, borrowedConfig: String? = nil) {
        self.location = location
        self.config = config
        self.state = state
        self.xcodeOverride = xcodeOverride
        self.borrowedConfig = borrowedConfig
    }

    public var paths: WorktreePaths { WorktreePaths(root: location.worktreeRoot) }
    /// The Xcode this command uses: the override, else the worktree's pinned one.
    public var xcode: XcodeInstall? { xcodeOverride ?? state.xcode }
}

public struct WorktreeService: Sendable {
    public let runner: any ProcessRunning
    public let globalPaths: GlobalPaths
    /// Runs `post-worktree-create` and `pre-worktree-remove`. Nil runs no hooks.
    public let hooks: HookRunner?
    /// Stops a removed worktree's screen recordings.
    public let detached: any DetachedProcessLaunching
    /// Where opening a checkout leaves notes for the command's result.
    public var notes = Notes()

    public init(runner: any ProcessRunning, globalPaths: GlobalPaths, hooks: HookRunner? = nil,
                detached: any DetachedProcessLaunching = SystemDetachedProcesses()) {
        self.runner = runner
        self.globalPaths = globalPaths
        self.hooks = hooks
        self.detached = detached
    }

    var registry: Registry { Registry(paths: globalPaths) }

    /// `worktrees.root` with `{project}` filled in: a leading `~/` is the home folder (as for `ui.media.dir`), and a
    /// relative path is under the project root.
    public func worktreesDirectory(for ctx: WorktreeContext) -> String {
        var template = ctx.config.worktreesRoot.replacingOccurrences(of: "{project}", with: ctx.location.projectName)
        if template.hasPrefix("~/") { template = NSHomeDirectory() + template.dropFirst(1) }
        let absolute = template.hasPrefix("/") ? template : ctx.location.projectRoot + "/" + template
        return URL(fileURLWithPath: absolute).standardizedFileURL.path
    }

    /// The per-project lock that serializes create and remove across processes.
    func lockPath(projectRoot: String) -> String {
        let key = String(projectRoot.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return globalPaths.locksDirectory + "/worktrees-" + key + ".lock"
    }

    /// One worktree's lock, held (before the project lock, never after it) for a whole create or remove,
    /// including its hook. `worktree` is a validated name, so it is safe in a file name.
    func lockPath(projectRoot: String, worktree: String) -> String {
        String(lockPath(projectRoot: projectRoot).dropLast(".lock".count)) + "--" + worktree + ".lock"
    }

    func entry(named name: String, projectRoot: String) throws -> RegistryEntry {
        let entries = try registry.entries()
        guard let entry = entries.first(where: { $0.projectRoot == projectRoot && $0.name == name }) else {
            throw XcdError(.worktreeNotFound, "no worktree named '\(name)' in this project",
                           next: "run `xcd wt list` to see this project's worktrees")
        }
        return entry
    }

    /// Clears a stale registry entry left by an interrupted creation. The checkout on disk is removed only
    /// when it is provably xcd's (matching state id) and clean; otherwise only the entry is dropped.
    func discardStale(_ entry: RegistryEntry, projectRoot: String) async throws {
        if FileManager.default.fileExists(atPath: entry.path) {
            let stored = try? WorktreeStateStore.load(WorktreePaths(root: entry.path))
            var clean = false
            if stored?.id == entry.id,
               let status = try? await runner.run(.git(["status", "--porcelain"], in: entry.path)), status.succeeded {
                clean = status.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard clean else {
                try await registry.remove(id: entry.id)
                throw XcdError(.usage,
                               "'\(entry.name)' was left half-created at \(entry.path) and has changes or isn't xcd's",
                               next: "inspect it, then remove it with `git worktree remove \(Shell.quote(entry.path))` "
                                   + "and re-run `xcd wt create \(entry.name)`")
            }
            _ = try? await runner.run(.git(["worktree", "remove", "--force", entry.path], in: projectRoot))
        }
        _ = try? await runner.run(.git(["worktree", "prune"], in: projectRoot))
        try await registry.remove(id: entry.id)
    }

    func currentBranch(at path: String) async -> String? {
        guard let out = try? await runner.run(.git(["rev-parse", "--abbrev-ref", "HEAD"], in: path)),
              out.succeeded else { return nil }
        let branch = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return branch == "HEAD" ? nil : branch
    }

    static func validate(name: String) throws {
        let pattern = #"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$"#
        let valid = name.range(of: pattern, options: .regularExpression) != nil
            && name != "main" && !name.hasSuffix(".lock") && !name.contains("..")
        guard valid else {
            throw XcdError(.usage, "'\(name)' is not a valid worktree name",
                           next: "use letters, digits, '.', '_' or '-' (not 'main'), e.g. `xcd wt create login-flow`")
        }
    }
}
