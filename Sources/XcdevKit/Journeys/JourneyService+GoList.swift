import Foundation

/// `xcd journey go` and `xcd journey list`.
extension JourneyService {
    /// Relaunches the app and runs the path `xcdev/paths/<path>.steps`, leaving the app on its screen, holding the
    /// worktree's run lock as `run` does. It navigates; it checks nothing. A path whose status doesn't run (changed,
    /// deleted, blocked, overridden) is refused before anything is touched. A flagged lock is a note, since the path
    /// itself is not in question.
    public func go(_ path: String, device: String?, parse: @escaping StepCommandParser,
                   in ctx: inout WorktreeContext) async throws -> UIStepsReport {
        try await holdingTheRunLock(worktreeRoot: ctx.location.worktreeRoot) {
            try await goHoldingTheLock(path, device: device, parse: parse, in: &ctx)
        }
    }

    private func goHoldingTheLock(_ path: String, device: String?, parse: @escaping StepCommandParser,
                                  in ctx: inout WorktreeContext) async throws -> UIStepsReport {
        let deviceName = try ui.provisioner.deviceName(device, config: ctx.config)
        if ctx.config.allDevices[deviceName]?.isMac == true {
            throw XcdError(.platformUnsupported, "step files run on iOS simulators only for now",
                           next: "use a simulator device: --device <name>")
        }
        let library = StepLibrary(worktreeRoot: ctx.location.worktreeRoot, parse: parse)
        let all = library.names(.path)
        guard all.contains(path) else {
            let valid = all.filter(StepLibrary.isName)
            let next = Suggest.closest(to: path, in: valid, limit: 1).first.map { "did you mean '\($0)'?" }
                ?? (valid.isEmpty ? "write one: `xcd guide journeys`" : "use one of: " + valid.joined(separator: ", "))
            throw XcdError(.usage, "no path named '\(path)'", next: next)
        }
        guard StepLibrary.isName(path) else { throw StepFileReader.invalid([Self.badName(.path, path)]) }
        let plan: StepPlan
        switch await library.plan(.path, named: path, config: ctx.config) {
        case .success(let planned): plan = planned
        case .failure(let found): throw StepFileReader.invalid(found.issues)
        }
        let review = try await review(library, in: ctx)
        guard let reviewed = review.status(.path, path) else {
            throw XcdError(.internalError, "the lock review gave path \(path) no status",
                           next: "this is a bug in xcd; please report it")
        }
        guard reviewed.status.runs else { throw Self.refusal(reviewed, in: review) }
        let outcome = try await steps.run(plan, device: device, start: .relaunch, in: &ctx)
        var report = UIStepsReport(file: "\(StepLibrary.folder)/paths/\(path).steps", device: deviceName,
                                   outcome: outcome, total: plan.steps.count, worktree: ctx.state.name)
        report.reached = outcome.failure == nil ? path : nil
        if !review.flagged.isEmpty {
            report.notes.append("\(JourneyLock.file) has entries xcd did not write; "
                                + "ask the user to run `xcd journey approve --all`")
        }
        return report
    }

    /// Why `go` won't run a path that doesn't run (Ruling Q). A blocked path names what blocks it, and its `next:` is
    /// the approval of the blockers that are changed or deleted, or the run's override `next:` when an override
    /// blocks it. An overridden path gets the run's overridden message and `next:` for the subjects that override it.
    /// A changed or deleted path, or one whose causes the review does not name, says so and points to trying the edit.
    static func refusal(_ path: ReviewedFile, in review: LockReview) -> XcdError {
        let causes = review.causes(of: path)
        let overriding = causes.filter { $0.status == .overridden }
        let approvals = causes.filter { $0.status == .changed || $0.status == .deleted }
        switch path.status {
        case .blocked where !overriding.isEmpty || !approvals.isEmpty:
            let message = "path \(path.name) is blocked: " + path.because.joined(separator: ", ")
            let next = overriding.isEmpty ? JourneyRunReport.approveNext(approvals)
                                          : JourneyRunReport.overridden(overriding).next
            return XcdError(.approvalNeeded, message, next: next)
        case .overridden where !overriding.isEmpty:
            let said = JourneyRunReport.overridden(overriding)
            return XcdError(.approvalNeeded, said.message, next: said.next)
        default:
            return XcdError(.approvalNeeded, "path \(path.name) is \(path.status.rawValue)",
                            next: "try your edit with `xcd ui steps \(StepLibrary.folder)/paths/\(path.name).steps`, "
                                + "and ask the user to run `xcd journey approve path:\(path.name)`")
        }
    }

    /// Every path, journey and subject with its status, after the lock review, which adds `unreviewed` entries as
    /// every journey command does. A file whose name is not a step name is listed as a problem.
    public func list(in ctx: inout WorktreeContext) async throws -> JourneyListReport {
        let library = StepLibrary(worktreeRoot: ctx.location.worktreeRoot) { _ in
            throw XcdError(.internalError, "listing reads no step lines")
        }
        let review = try await review(library, in: ctx)
        let invalid = [StepFileKind.path, .journey].flatMap { kind in
            library.names(kind).filter { !StepLibrary.isName($0) }.map { Self.badName(kind, $0).text }
        }
        return JourneyListReport(files: review.files, subjects: review.subjects, flagged: review.flagged,
                                 waiting: review.waiting(for: nil), invalid: invalid, worktree: ctx.state.name)
    }
}
