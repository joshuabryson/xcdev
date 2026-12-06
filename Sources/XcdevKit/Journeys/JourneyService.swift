import Foundation

/// `xcd journey`: runs the project's journeys (`xcdev/journeys/*.steps`), each from a fresh app, after reviewing the
/// approval lock. Only journeys that are approved, unreviewed or new run; the rest wait for the user's approval or a
/// fix, and the report says which.
public struct JourneyService: Sendable {
    /// Every report says so: uninstalling an app leaves its keychain items on the simulator (plan 15b, Task 1).
    static let keychainNote = "keychain items survive a fresh start: the simulator keeps them when an app is removed"

    let builds: BuildService
    let apps: RunService
    let ui: UIService
    let media: MediaService
    let routes: @Sendable (any ArrivalLooking) -> RouteService
    /// Runs git for the lock review.
    let runner: any ProcessRunning
    /// Where the user's approval log is.
    let globalPaths: GlobalPaths
    let now: @Sendable () -> Date

    public init(builds: BuildService, apps: RunService, ui: UIService, media: MediaService,
                routes: @escaping @Sendable (any ArrivalLooking) -> RouteService, runner: any ProcessRunning,
                globalPaths: GlobalPaths, now: @escaping @Sendable () -> Date = { Date() }) {
        self.builds = builds
        self.apps = apps
        self.ui = ui
        self.media = media
        self.routes = routes
        self.runner = runner
        self.globalPaths = globalPaths
        self.now = now
    }

    /// The runner each journey's steps run on, after the journey's fresh start.
    var steps: StepRunner { StepRunner(ui: ui, apps: apps, routes: routes, media: media, now: now) }

    /// Runs every journey, or the ones `names` names, in name order, holding the worktree's run lock (refused as busy
    /// while another run or go holds it). A Mac device, a project with no journeys, an unknown name, and journeys or
    /// paths with problems are refused before anything is built or written. Then the lock is reviewed, the app is
    /// built once (unless `noBuild`), and each journey that can run starts from a fresh app. One journey's failure
    /// never stops the next; cancellation and the environment's errors stop the run (`failure(_:at:)`).
    public func run(_ names: [String], noBuild: Bool, device: String?, parse: @escaping StepCommandParser,
                    in ctx: inout WorktreeContext) async throws -> JourneyRunReport {
        try await holdingTheRunLock(worktreeRoot: ctx.location.worktreeRoot) {
            try await runHoldingTheLock(names, noBuild: noBuild, device: device, parse: parse, in: &ctx)
        }
    }

    private func runHoldingTheLock(_ names: [String], noBuild: Bool, device: String?,
                                   parse: @escaping StepCommandParser,
                                   in ctx: inout WorktreeContext) async throws -> JourneyRunReport {
        let deviceName = try ui.provisioner.deviceName(device, config: ctx.config)
        if ctx.config.allDevices[deviceName]?.isMac == true {
            throw XcdError(.platformUnsupported, "step files run on iOS simulators only for now",
                           next: "use a simulator device: --device <name>")
        }
        let library = StepLibrary(worktreeRoot: ctx.location.worktreeRoot, parse: parse)
        let all = library.names(.journey)
        let chosen = try Self.choose(names, from: all)
        let plans = try await resolve(chosen, named: !names.isEmpty, library: library, config: ctx.config)
        let review = try await review(library, in: ctx)
        let scope = JourneyScope(review: review, named: names.isEmpty ? nil : chosen, total: all.count)
        var notes: [String] = []
        let build: BuildFacts
        if noBuild {
            build = .notBuilt(finishedAt: (try? AppStateStore.load(ctx.paths))?.builds[deviceName]?.finishedAt)
        } else {
            let report = try await builds.buildNotingSetup(BuildOptions(device: device), in: &ctx)
            notes += report.notes
            build = report.succeeded ? .built : .failed(report)
        }
        var results: [JourneyResult] = []
        for name in scope.journeys {
            let status = try scope.status(of: name)
            if case .failed = build, status.status.runs {
                results.append(JourneyResult(name: name, status: status.status, result: .notRun, ms: nil,
                                             failure: nil, because: ["the build failed"]))
            } else if let plan = plans[name], status.status.runs {
                try Task.checkCancellation()
                let ran = try await run(name, plan, device: device, notes: &notes, in: &ctx)
                results.append(JourneyResult(name: name, status: status.status,
                                             result: ran.failure == nil ? .passed : .failed, ms: ran.ms,
                                             failure: ran.failure?.failure, because: [], source: ran.failure?.source))
            } else {
                results.append(JourneyResult(name: name, status: status.status, result: .notRun, ms: nil,
                                             failure: nil, because: status.because))
            }
        }
        return JourneyRunReport(results: results, paths: scope.paths, subjects: scope.subjects,
                                flagged: review.flagged, waiting: scope.waiting, partial: scope.partial, build: build,
                                notes: notes + [Self.keychainNote], device: deviceName, worktree: ctx.state.name,
                                trackedMissing: review.trackedMissing)
    }

    /// Reviews `xcdev/journeys.lock` against the step files, git and the user's approval log, writing what the review
    /// adds. Presets, routes and the hook are fingerprinted from `.xcdev.yml` alone, and compared with `ctx.config`.
    func review(_ library: StepLibrary, in ctx: WorktreeContext) async throws -> LockReview {
        let reviewer = LockReviewer(git: GitHistory(runner: runner, root: ctx.location.worktreeRoot),
                                    log: ApprovalLog.at(globalPaths: globalPaths,
                                                        projectRoot: ctx.location.projectRoot),
                                    library: library, now: now)
        return try await reviewer.review(tracked: Self.tracked(in: ctx), merged: ctx.config)
    }

    /// `.xcdev.yml` alone, from the worktree root; nil when it is missing or does not parse on its own.
    static func tracked(in ctx: WorktreeContext) -> XcdevConfig? {
        let file = (ctx.location.worktreeRoot as NSString).appendingPathComponent(ConfigLoader.fileName)
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
        return try? ConfigLoader.parse(main: text)
    }

    /// Starts the journey from a fresh app and runs its steps, then turns the device back to portrait when a step
    /// turned it, a turn that fails being a note. What the start or the steps throw is sorted by `failure(_:at:)`. The
    /// failure, and how long the journey took.
    private func run(_ name: String, _ plan: StepPlan, device: String?, notes: inout [String],
                     in ctx: inout WorktreeContext) async throws -> (failure: JourneyFailure?, ms: Int) {
        let began = now()
        let failure = try await attempt(plan, device: device, in: &ctx)
        if Self.rotates(plan) {
            let portrait = UIOptions(device: device, bundle: nil, system: true, role: nil, index: nil,
                                     timeout: .seconds(2))
            do {
                _ = try await ui.rotate(DeviceOrientation.portrait.rawValue, portrait, in: &ctx)
            } catch let cancelled as CancellationError {
                throw cancelled
            } catch {
                let why = (error as? XcdError)?.message ?? "\(error)"
                notes.append("journey \(name) turned the device, which could not be turned back to portrait: \(why)")
            }
        }
        return (failure, Int((now().timeIntervalSince(began) * 1000).rounded()))
    }

    /// The fresh start, launching the app unless the first step's `open` restarts it, then the steps, told the app was
    /// started. A start that fails fails the journey with no line, at `the fresh start`; what the start or the steps
    /// throw is sorted by `failure(_:at:)`.
    private func attempt(_ plan: StepPlan, device: String?,
                         in ctx: inout WorktreeContext) async throws -> JourneyFailure? {
        do {
            let started = try await apps.freshStart(device: device, preset: plan.preset,
                                                    launch: !plan.restartsAtStart, in: &ctx)
            if let report = started, let error = report.failure {
                let ended = StepRunner.ended(error, crash: report.crash, log: report.appLog, output: report.appOutput)
                return JourneyFailure(failure: StepFailure(.startFailed, at: nil, error: ended),
                                      source: JourneyFailure.freshStart)
            }
        } catch {
            return try Self.failure(error, at: JourneyFailure.freshStart)
        }
        do {
            let failure = try await steps.run(plan, device: device, start: .started, in: &ctx).failure
            return failure.map { JourneyFailure(failure: $0, source: $0.line == nil ? JourneyFailure.run : nil) }
        } catch {
            return try Self.failure(error, at: JourneyFailure.run)
        }
    }

    /// An error from a journey's fresh start or its steps, sorted as Ruling S says. Cancellation is thrown. So is an
    /// `XcdError` whose code exits 3, the environment's (a busy clone, a companion that won't start, a simulator that
    /// fails an install): every later journey would meet it too, so it stops the run as the run's own error. An
    /// interrupt stops the run that way, since no command starts once the handler has fired. Any other error is the
    /// journey's failure with no line, at `source`; one that is not an `XcdError` is a bug in xcd, said as the
    /// renderer says one.
    static func failure(_ error: any Error, at source: String) throws -> JourneyFailure {
        if error is CancellationError { throw error }
        if let error = error as? XcdError, error.code.exitCode == 3 { throw error }
        let said = error as? XcdError
            ?? XcdError(.internalError, "\(error)", next: "this is a bug in xcd; please report it")
        return JourneyFailure(failure: StepFailure(.startFailed, at: nil, error: said), source: source)
    }

    /// Whether a step turns the device.
    private static func rotates(_ plan: StepPlan) -> Bool {
        plan.steps.contains { step in
            if case .action(.rotate) = step.line.step { return true }
            return false
        }
    }
}

/// A journey's failure, and what it failed at when no line asks for it.
struct JourneyFailure {
    static let freshStart = "the fresh start"
    /// An error the step runner threw.
    static let run = "the run"

    let failure: StepFailure
    /// `freshStart` or `run` for a failure with no line; nil for one on a line.
    let source: String?
}

/// One `xcd journey run` or `xcd journey go` at a time in a worktree (Ruling T), so one's fresh start never lands in
/// another's steps. The `ui` lock stays free meanwhile, so a post-launch hook may run `xcd ui`.
extension JourneyService {
    static let busy = XcdError(.runnerFailed, "another xcd journey run or go is running in this worktree",
                               next: "wait for it to finish, then run again")

    /// `<worktree>/.xcdev/journey-run.lock`.
    static func runLock(worktreeRoot: String) -> String {
        WorktreePaths(root: worktreeRoot).stateDirectory + "/journey-run.lock"
    }

    /// Runs `body` holding the run lock, making `.xcdev/` when needed; refused as busy while another holds it.
    func holdingTheRunLock<T: Sendable>(worktreeRoot: String, _ body: () async throws -> T) async throws -> T {
        guard let done = try await FileLock.withLockIfFree(at: Self.runLock(worktreeRoot: worktreeRoot), body) else {
            throw Self.busy
        }
        return done
    }
}

/// Which journeys a run covers and what they use, from the lock review: every journey and everything reviewed in a
/// full run; in a named run, the journeys named and the paths, presets, routes and hook they use.
private struct JourneyScope {
    let review: LockReview
    /// The journeys named, sorted; nil for a full run.
    let named: [String]?
    /// Every journey file in the project.
    let total: Int

    /// The keys of what the named journeys and their `from` chains use; nil for a full run.
    private var keys: Set<String>? {
        named.map { names in
            names.reduce(into: Set<String>()) { keys, name in keys.formUnion(review.uses[name] ?? []) }
        }
    }

    private func covers(_ file: ReviewedFile) -> Bool { keys?.contains(file.key) ?? true }

    /// The journeys named, or every journey the review knows, a deleted one too, in name order.
    var journeys: [String] {
        named ?? review.files.filter { $0.kind == .journey }.map(\.name).sorted()
    }

    func status(of journey: String) throws -> ReviewedFile {
        guard let status = review.status(.journey, journey) else {
            throw XcdError(.internalError, "the lock review gave journey \(journey) no status",
                           next: "this is a bug in xcd; please report it")
        }
        return status
    }

    var paths: [ReviewedFile] { review.files.filter { $0.kind == .path && covers($0) } }
    var subjects: [ReviewedFile] { review.subjects.filter { $0.status != .unused && covers($0) } }
    var waiting: [ReviewedFile] { review.waiting(for: named) }
    var partial: (ran: Int, of: Int)? { named.map { ($0.count, total) } }
}

/// Which journeys a run covers, and every journey and path it will run, resolved.
extension JourneyService {
    /// The journeys named, deduplicated and sorted, or every journey. A project with none is not configured, and a
    /// name with no file is a usage error.
    static func choose(_ names: [String], from all: [String]) throws -> [String] {
        guard !all.isEmpty else {
            throw XcdError(.notConfigured, "there are no journeys in \(StepLibrary.folder)/journeys",
                           next: "write one for what you built: `xcd guide journeys`")
        }
        for name in names where !all.contains(name) {
            let next = Suggest.closest(to: name, in: all, limit: 1).first.map { "did you mean '\($0)'?" }
                ?? "use one of: " + all.joined(separator: ", ")
            throw XcdError(.usage, "no journey named '\(name)'", next: next)
        }
        return names.isEmpty ? all : Set(names).sorted()
    }

    /// The plan of each journey in `chosen`, by name, or every problem in the journeys and the paths they start from.
    /// A file whose name is not a step name is a problem in a full run, or when a journey named is that file or starts
    /// from it.
    func resolve(_ chosen: [String], named: Bool, library: StepLibrary,
                 config: XcdevConfig) async throws -> [String: StepPlan] {
        let badPaths = library.names(.path).filter { !StepLibrary.isName($0) }
        var usedPaths = Set(badPaths)
        if named {
            usedPaths = []
            for name in chosen { usedPaths.formUnion(await chainNames(of: name, library: library)) }
        }
        var issues = badPaths.filter(usedPaths.contains).map { Self.badName(.path, $0) }
            + chosen.filter { !StepLibrary.isName($0) }.map { Self.badName(.journey, $0) }
        var plans: [String: StepPlan] = [:]
        for name in chosen where StepLibrary.isName(name) {
            switch await library.plan(.journey, named: name, config: config) {
            case .success(let plan): plans[name] = plan
            case .failure(let found): issues += found.issues.filter { !issues.contains($0) }
            }
        }
        guard issues.isEmpty else { throw StepFileReader.invalid(issues) }
        return plans
    }

    /// The issue for a file under `xcdev/` whose name is not a step name.
    static func badName(_ kind: StepFileKind, _ name: String) -> StepIssue {
        let folder = kind == .path ? "paths" : "journeys"
        return StepIssue(file: "\(StepLibrary.folder)/\(folder)/\(name).steps", line: nil,
                         message: "'\(name)' is not a step file name: use lower case letters, digits, and -, "
                             + "with / between folders")
    }

    /// The names the journey's `from` line and its paths' `from` lines give, near to far, whatever their lines hold
    /// otherwise. The chain ends at a name that is not a step name, a missing file, or a loop.
    private func chainNames(of journey: String, library: StepLibrary) async -> [String] {
        var names: [String] = []
        var next = await fromName(.journey, journey, library: library)
        while let name = next, !names.contains(name) {
            names.append(name)
            next = StepLibrary.isName(name) ? await fromName(.path, name, library: library) : nil
        }
        return names
    }

    /// The name the file's `from` line gives; nil when it has none or can't be read.
    private func fromName(_ kind: StepFileKind, _ name: String, library: StepLibrary) async -> String? {
        let folder = kind == .path ? "paths" : "journeys"
        let file = "\(StepLibrary.folder)/\(folder)/\(name).steps"
        let path = (library.worktreeRoot as NSString).appendingPathComponent(file)
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let (read, _) = await StepFileReader.read(text, file: file, name: name, kind: kind, parse: library.parse)
        return read.from?.name
    }
}
