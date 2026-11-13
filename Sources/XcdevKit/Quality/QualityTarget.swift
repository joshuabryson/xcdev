import Foundation

extension QualityScope {
    /// The scope a command's flags name. `--files` with `--all`, and `--base` with `--all`, are
    /// `usage` errors. `otherwise` says what the command does with neither flag, for the first error's next step.
    static func named(files: Bool, all: Bool, base: String?, otherwise: String) throws -> QualityScope {
        if files && all {
            throw XcdError(.usage, "--files and --all are two scopes",
                           next: "pass one of them, or neither \(otherwise)")
        }
        if all && base != nil {
            throw XcdError(.usage, "--base has no meaning with --all, which compares with nothing",
                           next: "drop one of the two")
        }
        return all ? .all : files ? .files : .lines
    }

    /// What a result's first line says when no Swift file is in scope, and whether that is a change that held none,
    /// in which case the result points at the whole project. `paths` are the ones given, relative to the worktree
    /// root.
    func nothingInScope(since base: String?, under paths: [String]) -> (summary: String, changeHeldNone: Bool) {
        let under = paths.isEmpty ? "" : " under " + paths.map { $0.isEmpty ? "." : $0 }.joined(separator: ", ")
        if let base, self != .all { return ("no Swift files changed since \(base)" + under, true) }
        return (paths.isEmpty ? "no Swift files in the project" : "no Swift files" + under, false)
    }
}

/// The Swift files one quality command covers, and what they are measured against.
struct QualityTarget: Sendable {
    let scope: QualityScope
    /// Nil with `--all`.
    let base: ResolvedBase?
    let files: [ScopedFile]
    let paths: ScopePaths
}

/// Works out what a quality command covers: `xcd lint` and `xcd format` share it.
struct TargetFinder: Sendable {
    let runner: any ProcessRunning
    /// Where paths on the command line are read from.
    let currentDirectory: String

    /// The files in scope: every Swift file git knows for `--all`, else the ones the working tree changed against
    /// the fork point, in both cases narrowed by `paths`. `base` is `--base`, taken as given.
    func target(_ scope: QualityScope, paths given: [String], base flag: String?,
                in ctx: WorktreeContext) async throws -> QualityTarget {
        let root = ctx.location.worktreeRoot
        let paths = try ScopePaths(given, from: currentDirectory, in: root)
        let finder = ChangeFinder(runner: runner)
        guard scope != .all else {
            let files = paths.narrow(try await finder.everyFile(in: root))
            return QualityTarget(scope: scope, base: nil, files: files, paths: paths)
        }
        let base = try await BaseResolver(runner: runner).resolve(in: root, flag: flag, recorded: ctx.state.base)
        let changed = try await finder.changed(in: root, since: base.forkPoint)
        return QualityTarget(scope: scope, base: base, files: paths.narrow(changed), paths: paths)
    }
}

/// What `xcd lint` and `xcd format` are given by the process they run in.
public struct QualityHost: Sendable {
    public let runner: any ProcessRunning
    /// Finds the project's linter or formatter.
    public let locator: ToolLocator
    /// Where paths on the command line are read from.
    public let currentDirectory: String
    /// Removes what a command put outside the worktree when a signal ends xcd.
    public let interrupts: Interrupts
    /// Passed to a project's own command as XCD_OUTPUT.
    public let output: OutputFormat
    public let now: @Sendable () -> Date

    public init(runner: any ProcessRunning, locator: ToolLocator, currentDirectory: String, interrupts: Interrupts,
                output: OutputFormat = .text, now: @escaping @Sendable () -> Date = { Date() }) {
        self.runner = runner
        self.locator = locator
        self.currentDirectory = currentDirectory
        self.interrupts = interrupts
        self.output = output
        self.now = now
    }

    /// Works out what a command covers, with paths read from the current directory.
    var targets: TargetFinder { TargetFinder(runner: runner, currentDirectory: currentDirectory) }
}
