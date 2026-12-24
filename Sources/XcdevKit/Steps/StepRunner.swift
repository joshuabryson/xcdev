import Foundation

/// Who started the app before the steps: the answer decides whether a plain leading `open` may start it.
public enum StepStart: Sendable, Equatable {
    /// The runner relaunches the app with the plan's preset, unless a leading `open` restarts it.
    case relaunch
    /// The caller already started the app, as `xcd journey run` does after its fresh start. The runner does not
    /// relaunch.
    case started
    /// Nobody started the app: `xcd ui steps` with no `preset` or `from`.
    case none
}

/// Runs a resolved plan on one simulator. The start comes first, outside the batch: the relaunch, then a leading
/// `open`, whose look for the route's `expect` takes the UI lock on its own. A leading `open` that restarts the app
/// takes the relaunch's place. A plain leading `open` after the relaunch, or after the caller's own start
/// (`StepStart`), only sends to the running app: when the app is not running any more, it fails the start and does not
/// start the app again. Every other step then runs inside one UI batch, until the first failure. An `open` there only
/// sends to the running app: when the app is not running, the step fails and the app is not started, since a fresh
/// start would hide what ended it. A failure's tree is read before the batch ends; its screenshot is taken once
/// the batch has let go of the lock, which a foldable's capture takes. What the start throws is a failed start; an
/// error from before any step runs, such as a busy clone or a missing build (looked for before the start), is thrown.
public struct StepRunner: Sendable {
    /// How long a relaunch watches the app for a crash before the steps start.
    public static let crashWindow: Duration = .seconds(1)

    let ui: UIService
    let apps: RunService
    let routes: @Sendable (any ArrivalLooking) -> RouteService
    let media: MediaService
    let now: @Sendable () -> Date
    /// A `pause` line's wait; the tests record it instead.
    let pause: @Sendable (Duration) async throws -> Void

    public init(ui: UIService, apps: RunService, routes: @escaping @Sendable (any ArrivalLooking) -> RouteService,
                media: MediaService, now: @escaping @Sendable () -> Date = { Date() },
                pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.ui = ui
        self.apps = apps
        self.routes = routes
        self.media = media
        self.now = now
        self.pause = pause
    }

    public func run(_ plan: StepPlan, device: String?, start: StepStart,
                    in ctx: inout WorktreeContext) async throws -> StepRunOutcome {
        let began = now()
        let opening = Self.leadingOpen(plan)
        if start == .relaunch || opening != nil { try requireBuild(device: device, in: ctx) }
        var outcome = try await starting(plan, opening: opening, device: device, mode: start, in: &ctx)
        let rest = opening == nil ? plan.steps : Array(plan.steps.dropFirst())
        if outcome.failure == nil, !rest.isEmpty {
            let ran = try await ui.batched(device: device, in: &ctx) { batchedUI, ctx in
                try await steps(rest, on: batchedUI, device: device, in: &ctx)
            }
            outcome.done += ran.done
            outcome.failure = ran.failure
        }
        if var failure = outcome.failure {
            failure.screenshot = await screenshot(device: device, notes: &failure.notes, in: &ctx)
            outcome.failure = failure
        }
        outcome.ms = ms(since: began)
        return outcome
    }

    /// The first step and its words, when it is an `open`.
    private static func leadingOpen(_ plan: StepPlan) -> (step: PlannedStep, words: [String])? {
        guard let first = plan.steps.first, case .open(_, let words) = first.line.step else { return nil }
        return (first, words)
    }

    /// The build the start launches, looked for before anything runs: a missing one is thrown, not a failed start.
    private func requireBuild(device: String?, in ctx: WorktreeContext) throws {
        let name = try ui.provisioner.deviceName(device, config: ctx.config)
        _ = try RunService.product(for: name, requested: device, in: ctx)
    }

    /// The relaunch when one is asked for and no leading `open` restarts the app, then the leading `open`. A failure
    /// is the run's, with the tree as it is then.
    private func starting(_ plan: StepPlan, opening: (step: PlannedStep, words: [String])?, device: String?,
                          mode: StepStart, in ctx: inout WorktreeContext) async throws -> StepRunOutcome {
        var outcome = StepRunOutcome(done: [], failure: nil, ms: 0)
        if mode == .relaunch, !plan.restartsAtStart {
            outcome.failure = try await relaunched(plan, device: device, in: &ctx)
        }
        if outcome.failure == nil, let opening {
            // A preset on an `open` that does not restart the app would make it restart. After a relaunch or the
            // caller's start, a plain `open` that finds the app stopped must not start it again.
            let refusing = mode != .none && !plan.restartsAtStart
            let options = Self.openOptions(device, preset: plan.restartsAtStart ? plan.preset : nil,
                                           notRunning: refusing ? Self.notRunningAfterStart : nil)
            outcome.failure = try await openFirst(opening, options, done: &outcome.done, in: &ctx)
        }
        if var failure = outcome.failure {
            failure.tree = await tree(on: ui, for: nil, device: device, notes: &failure.notes, in: &ctx)
            outcome.failure = failure
        }
        return outcome
    }

    /// Relaunches the app with the plan's preset. The failure is what the launch threw (such as a failed post-launch
    /// hook), or the app's end in the crash window; nil when the app ran.
    private func relaunched(_ plan: StepPlan, device: String?,
                            in ctx: inout WorktreeContext) async throws -> StepFailure? {
        let options = LaunchOptions(preset: plan.preset, crashWindow: Self.crashWindow)
        let report: RunReport
        do {
            report = try await apps.launch(device: device, options: options, in: &ctx)
        } catch let error as XcdError {
            return StepFailure(.startFailed, at: nil, error: error)
        }
        guard let error = report.failure else { return nil }
        return StepFailure(.startFailed, at: nil, error: Self.ended(error, crash: report.crash, log: report.appLog,
                                                                    output: report.appOutput))
    }

    /// Opens the leading route, noted in `done` when it arrived; one that restarts the app starts it with the plan's
    /// preset. The failure is on its line: what the open threw (such as a failed post-launch hook or an unregistered
    /// scheme), or the report's failure.
    private func openFirst(_ opening: (step: PlannedStep, words: [String]), _ options: OpenOptions,
                           done: inout [StepDone], in ctx: inout WorktreeContext) async throws -> StepFailure? {
        let began = now()
        let report: OpenReport
        do {
            report = try await routes(ui).open(try OpenRequest.parse(opening.words), options, in: &ctx)
        } catch let error as XcdError {
            return StepFailure(.startFailed, at: opening.step, error: error)
        }
        guard let error = report.failure else {
            done.append(StepDone(opening.step, ms: ms(since: began)))
            return nil
        }
        return StepFailure(Self.startedAndEnded(report) ? .startFailed : .unreachable, at: opening.step,
                           error: Self.openError(report, error))
    }

    /// Whether an `open` started the app, which then ended: it failed to start it. Any other failed `open` did not
    /// arrive.
    private static func startedAndEnded(_ report: OpenReport) -> Bool {
        report.appEnded && report.app?.state != .running
    }

    /// Runs `steps` in order on the batch's service until one fails, whose tree is read there.
    private func steps(_ steps: [PlannedStep], on batchedUI: UIService, device: String?,
                       in ctx: inout WorktreeContext) async throws -> StepRunOutcome {
        var ran = StepRunOutcome(done: [], failure: nil, ms: 0)
        for step in steps {
            let began = now()
            do {
                try await perform(step.line.step, on: batchedUI, device: device, in: &ctx)
            } catch let error as XcdError {
                var failure = StepFailure(Self.kind(of: step), at: step, error: error)
                failure.tree = await tree(on: batchedUI, for: step, device: device, notes: &failure.notes, in: &ctx)
                ran.failure = failure
                return ran
            }
            ran.done.append(StepDone(step, ms: ms(since: began)))
        }
        return ran
    }

    /// In a path or an `open`: the way in moved. Else a check, or an action.
    private static func kind(of step: PlannedStep) -> StepFailureKind {
        if step.inPath { return .unreachable }
        switch step.line.step {
        case .open: return .unreachable
        case .action(let action) where action.isCheck: return .checkFailed
        default: return .stepFailed
        }
    }

    /// Step files run on simulators only: a Mac device (by its resolved name) is refused, in 15a's words, before
    /// anything runs.
    static func refuseMac(_ device: String, config: XcdevConfig) throws {
        guard config.allDevices[device]?.isMac == true else { return }
        throw XcdError(.platformUnsupported, "step files run on iOS simulators only for now",
                       next: "use a simulator device: --device <name>")
    }

    /// What an `open` after the first step says when the app is not running.
    static let notRunning = XcdError(
        .appCrashed, "the app was not running when this line began, so the route was not opened",
        next: "an earlier step may have ended the app: check its logs with `xcd logs`, then run the steps again",
        details: ["an open after the first step sends to the running app and never starts it"])

    /// What a plain leading `open` says when the app was started for the run and is not running any more.
    static let notRunningAfterStart = XcdError(
        .appCrashed, "the app was not running when this line began, so the route was not opened",
        next: "the app ended soon after it was started: check its crash report and `xcd logs`, fix it, then run again",
        details: ["a first open after the app was started sends to the running app and never starts it again"])

    /// One step; an `open` whose report has a failure throws it, as does one that finds the app stopped.
    private func perform(_ step: Step, on batchedUI: UIService, device: String?,
                         in ctx: inout WorktreeContext) async throws {
        switch step {
        case .preset, .from:
            return      // a plan's steps hold neither
        case .pause(let duration):
            try await pause(duration)
        case .open(_, let words):
            let options = Self.openOptions(device, preset: nil, notRunning: Self.notRunning)
            let report = try await routes(batchedUI).open(try OpenRequest.parse(words), options, in: &ctx)
            if let failure = report.failure { throw Self.openError(report, failure) }
        case .action(let action):
            try await act(action.with(device: device), on: batchedUI, in: &ctx)
        }
    }

    private func act(_ action: StepAction, on ui: UIService, in ctx: inout WorktreeContext) async throws {
        switch action {
        case .tap(let target, let options): _ = try await ui.tap(target, options, in: &ctx)
        case .longPress(let target, let duration, let options):
            _ = try await ui.longPress(target, duration: duration, options, in: &ctx)
        case .type(let text, let typing, let options): _ = try await ui.type(text, typing, options, in: &ctx)
        case .swipe(let swipe, let options): _ = try await ui.swipe(swipe, options, in: &ctx)
        case .scrollTo(let target, let scroll, let options):
            _ = try await ui.scrollTo(target, scroll, options, in: &ctx)
        case .button(let name, let options): _ = try await ui.button(name, options, in: &ctx)
        case .rotate(let name, let options): _ = try await ui.rotate(name, options, in: &ctx)
        case .wait(let target, let gone, let options): _ = try await ui.wait(target, gone: gone, options, in: &ctx)
        case .expect(let target, let condition, let options):
            _ = try await ui.expect(target, condition, options, in: &ctx)
        }
    }

    /// `notRunning`, the error an `open` fails with when the app is stopped instead of starting it; nil lets it start.
    /// Every caller names both, so a nil is never a default.
    private static func openOptions(_ device: String?, preset: String?, notRunning: XcdError?) -> OpenOptions {
        var options = OpenOptions(device: device, preset: preset, cold: false, dryRun: false)
        options.notRunning = notRunning
        return options
    }

    /// The tree the failing action searched (the Home Screen's for a `--system` step), as `ui tree` prints it, or nil
    /// with a note. A relaunch or an `open` shows the app's.
    private func tree(on ui: UIService, for step: PlannedStep?, device: String?, notes: inout [String],
                      in ctx: inout WorktreeContext) async -> String? {
        var options = UIOptions(device: device, bundle: nil, system: false, role: nil, index: nil, timeout: .seconds(2))
        if case .action(let action)? = step?.line.step {
            options.bundle = action.options.bundle
            options.system = action.options.system
        }
        do {
            return try await ui.tree(all: false, options, in: &ctx).text
        } catch {
            notes.append("the tree could not be read: " + Self.words(error))
            return nil
        }
    }

    /// A screenshot where `ui screenshot` saves one, or nil with a note.
    private func screenshot(device: String?, notes: inout [String], in ctx: inout WorktreeContext) async -> String? {
        do {
            return try await media.screenshot(device: device, out: nil, in: &ctx).path
        } catch {
            notes.append("no screenshot: " + Self.words(error))
            return nil
        }
    }

    private static func words(_ error: any Error) -> String { (error as? XcdError)?.message ?? "\(error)" }

    private func ms(since began: Date) -> Int { Int((now().timeIntervalSince(began) * 1000).rounded()) }
}

/// An app that ended while xcd watched it, said for a step run: the reports keep its crash, last output, and log in
/// their own text, which a step run does not print, and their `next:` names their own command.
extension StepRunner {
    /// An `open`'s failure: when the app ended, with what the report knew of it.
    private static func openError(_ report: OpenReport, _ error: XcdError) -> XcdError {
        guard report.appEnded else { return error }
        return ended(error, crash: report.crash, log: report.app?.log, output: report.appOutput)
    }

    /// The error's message and code, then the crash and its frames, the report's path, the app's last output, and
    /// its log, with a `next:` that says where to look and to run the steps again.
    static func ended(_ error: XcdError, crash: CrashReport?, log: String?, output: [String]?) -> XcdError {
        var details = error.details
        if let crash {
            details.append("crash: " + [crash.exception, crash.termination].compactMap { $0 }.joined(separator: ", "))
            details += crash.frames.map { "  " + $0 }
            details.append("report: \(crash.path)")
        }
        if let output, !output.isEmpty {
            details.append("app output (last lines):")
            details += output.map { "  " + $0 }
        }
        if let log { details.append("app log: \(log)") }
        let next: String
        if let crash {
            next = "fix the crash (its report: \(crash.path)), then run the steps again"
        } else if let log {
            next = "check the app's output in \(log) and its logs with `xcd logs`, then run the steps again"
        } else {
            next = "check the app's logs with `xcd logs`, then run the steps again"
        }
        return XcdError(error.code, error.message, next: next, details: details)
    }
}
