import Foundation

/// `xcd ui steps`: reads step text, checks every line and the paths it starts from, then runs it on one simulator.
/// Nothing touches the simulator while any line has a problem.
public struct StepsService: Sendable {
    let runner: StepRunner

    public init(runner: StepRunner) {
        self.runner = runner
    }

    /// Reads `text` as scratch steps named `file` and runs it. Every problem in the text and in the paths it starts
    /// from is thrown at once; a Mac device is refused. A `from` or `preset` line relaunches the app first.
    public func run(text: String, file: String, device: String?, parse: @escaping StepCommandParser,
                    in ctx: inout WorktreeContext) async throws -> UIStepsReport {
        let (read, readIssues) = await StepFileReader.read(text, file: file, name: file, kind: .scratch,
                                                           parse: parse)
        let library = StepLibrary(worktreeRoot: ctx.location.worktreeRoot, parse: parse)
        let plan: StepPlan
        switch await library.plan(read, readIssues: readIssues, config: ctx.config) {
        case .success(let resolved): plan = resolved
        case .failure(let found): throw StepFileReader.invalid(found.issues)
        }
        let name = try runner.ui.provisioner.deviceName(device, config: ctx.config)
        if ctx.config.allDevices[name]?.isMac == true {
            throw XcdError(.platformUnsupported, "step files run on iOS simulators only for now",
                           next: "use a simulator device: --device <name>")
        }
        let start: StepStart = read.from != nil || read.preset != nil ? .relaunch : .none
        let outcome = try await runner.run(plan, device: device, start: start, in: &ctx)
        return UIStepsReport(file: file, device: name, outcome: outcome, total: plan.steps.count,
                             worktree: ctx.state.name)
    }
}

/// What `xcd ui steps` ran: each step that held, and the one it stopped at with the tree and a screenshot.
public struct UIStepsReport: Reportable {
    public let file: String
    public let device: String
    public let outcome: StepRunOutcome
    /// The steps the run would have run, the paths' included.
    public let total: Int
    public let worktree: String
    /// The path `xcd journey go` ran to, leaving the app on its screen; nil for any other run.
    public var reached: String?
    public var notes: [String] = []

    private enum CodingKeys: String, CodingKey {
        case file, device, total, steps, failure, ms, worktree, reached, notes
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(file, forKey: .file)
        try container.encode(device, forKey: .device)
        try container.encode(total, forKey: .total)
        try container.encode(outcome.done, forKey: .steps)
        try container.encodeIfPresent(outcome.failure, forKey: .failure)
        try container.encode(outcome.ms, forKey: .ms)
        try container.encode(worktree, forKey: .worktree)
        try container.encodeIfPresent(reached, forKey: .reached)
        if !notes.isEmpty { try container.encode(notes, forKey: .notes) }
    }

    public var envelopeWorktree: String? { worktree }

    /// The step's own error, so the exit code is the step's, its message led by where the step is.
    public var failure: XcdError? {
        guard let stopped = outcome.failure else { return nil }
        var error = stopped.error
        if let file = stopped.file, let line = stopped.line {
            error.message = "\(file):\(line): " + error.message
        } else {
            error.message = "the relaunch failed: " + error.message
        }
        return error
    }

    public var text: String {
        let ran = outcome.done.count
        let count = outcome.failure == nil ? ran : total
        let steps = outcome.failure == nil ? "\(ran)" : "\(ran) of \(total)"
        let took = DurationText.format(.milliseconds(outcome.ms))
        var lines = ["ran \(steps) step\(count == 1 ? "" : "s") on \(device) in \(took)"]
        if let reached, outcome.failure == nil { lines = ["reached \(reached) on \(device) in \(took)"] }
        lines += outcome.done.map { "  ✓ \($0.file):\($0.line)  \($0.text)  \($0.ms)ms" }
        if let stopped = outcome.failure { lines += Self.lines(of: stopped) }
        lines += notes.map { "note: " + $0 }
        return lines.joined(separator: "\n")
    }

    /// Where the run stopped, why, and the evidence; `start` names what a failure with no line failed at. The
    /// renderer adds the error's `next:`.
    static func lines(of failure: StepFailure, start: String = "the relaunch") -> [String] {
        var lines: [String]
        if let file = failure.file, let line = failure.line {
            lines = ["  ✗ \(file):\(line)  \(failure.text ?? "")"]
        } else {
            lines = ["  ✗ " + start]
        }
        lines.append("failed (\(failure.kind.rawValue)): \(failure.error.message)")
        lines += failure.error.details.map { "  " + $0 }
        if let screenshot = failure.screenshot { lines.append("screenshot: \(screenshot)") }
        if let tree = failure.tree {
            lines.append("tree:")
            lines += tree.components(separatedBy: "\n").map { "  " + $0 }
        }
        lines += failure.notes.map { "note: " + $0 }
        return lines
    }
}
