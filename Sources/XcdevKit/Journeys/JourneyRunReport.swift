import Foundation

/// One journey of a run: passed or failed, with its failure and how long it took, or not run, with why.
public struct JourneyResult: Codable, Sendable {
    public let name: String
    public let status: JourneyStatus
    public let result: Outcome
    /// From its fresh start to its last step; nil when it did not run.
    public let ms: Int?
    public let failure: StepFailure?
    /// What blocks or overrides it, as the lock review names it; for a journey not run because the build failed, that.
    public let because: [String]
    /// What a failure with no line failed at: `the fresh start`, or `the run` for an error the step runner threw.
    var source: String?

    public enum Outcome: String, Codable, Sendable { case passed, failed, notRun = "not_run" }
}

/// The build a run used: one it made, the latest one recorded (`--no-build`), or one that failed, in which case no
/// journey ran.
public enum BuildFacts: Encodable, Sendable {
    case built
    case notBuilt(finishedAt: Date?)
    case failed(BuildReport)

    private enum CodingKeys: String, CodingKey { case built, finishedAt, failed }

    /// `{built: true}`, `{built: false, finishedAt: <date or null>}`, or `{built: false, failed: <the build>}`.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .built:
            try container.encode(true, forKey: .built)
        case .notBuilt(let finishedAt):
            try container.encode(false, forKey: .built)
            try container.encode(finishedAt, forKey: .finishedAt)
        case .failed(let build):
            try container.encode(false, forKey: .built)
            try container.encode(build, forKey: .failed)
        }
    }

    /// Its lines in the report: one, or the failed build's own report.
    var lines: [String] {
        switch self {
        case .built: return ["build: built now"]
        case .notBuilt(let finishedAt?): return ["build: the build of \(finishedAt.ISO8601Format()) (--no-build)"]
        case .notBuilt(nil): return ["build: none recorded (--no-build)"]
        case .failed(let build): return [build.text]
        }
    }
}

/// What `xcd journey run` found: each journey it covers, the paths and the presets, routes and hook they use, the
/// lock's flags, what waits for the user's approval, and the build. Its failure follows the precedence: the build, then
/// a journey that failed, then anything flagged, waiting or overridden, then a journey that did not run.
public struct JourneyRunReport: Reportable {
    public let results: [JourneyResult]
    public let paths: [ReviewedFile]
    /// The presets, routes and hook in use.
    public let subjects: [ReviewedFile]
    public let flagged: [String]
    public let waiting: [ReviewedFile]
    /// For a named run: the journeys named, of every journey in the project.
    public let partial: (ran: Int, of: Int)?
    public let build: BuildFacts
    public let notes: [String]
    public let device: String
    public let worktree: String
    /// `.xcdev.yml` alone is missing or invalid, so every subject in use is overridden (`LockReview.trackedMissing`).
    var trackedMissing = false

    private enum CodingKeys: String, CodingKey {
        case results, paths, subjects, flagged, waiting, partial, build, notes, device, worktree
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(results, forKey: .results)
        try container.encode(paths, forKey: .paths)
        try container.encode(subjects, forKey: .subjects)
        try container.encode(flagged, forKey: .flagged)
        try container.encode(waiting, forKey: .waiting)
        try container.encodeIfPresent(partial.map { PartialRun(ran: $0.ran, total: $0.of) }, forKey: .partial)
        try container.encode(build, forKey: .build)
        try container.encode(notes, forKey: .notes)
        try container.encode(device, forKey: .device)
        try container.encode(worktree, forKey: .worktree)
    }

    public var envelopeWorktree: String? { worktree }

    public var text: String {
        let count = { (outcome: JourneyResult.Outcome) in self.results.filter { $0.result == outcome }.count }
        let took = DurationText.format(.milliseconds(results.compactMap(\.ms).reduce(0, +)))
        let counts = "\(count(.passed)) passed, \(count(.failed)) failed, \(count(.notRun)) not run"
        var lines = ["journeys on \(device): \(counts) (\(took))"]
        lines += results.flatMap(Self.lines(of:))
        if !paths.isEmpty {
            lines.append("paths: " + paths.map { "\($0.name) \($0.status.rawValue)" }.joined(separator: " · "))
        }
        lines += flagged.map { "flagged: " + $0 }
        if let partial { lines.append("partial: \(partial.ran) of \(partial.of) journeys") }
        lines += build.lines
        lines += notes.map { "note: " + $0 }
        return lines.joined(separator: "\n")
    }

    /// A journey's line, with the failure block of `xcd ui steps` under a failed one, ending with the failure's own
    /// `next:`.
    private static func lines(of result: JourneyResult) -> [String] {
        let took = DurationText.format(.milliseconds(result.ms ?? 0))
        let waiting = "waiting for the user's approval"
        switch result.result {
        case .passed:
            return ["  passed  \(result.name)  \(result.status.rawValue)  \(took)"]
        case .failed:
            var block = result.failure.map {
                UIStepsReport.lines(of: $0, start: result.source ?? JourneyFailure.freshStart)
            } ?? []
            if let next = result.failure?.error.next { block.append("next: " + next) }
            return ["  failed  \(result.name)  \(result.status.rawValue)  \(took)"] + block.map { "    " + $0 }
        case .notRun:
            let why = result.because.isEmpty ? waiting : result.because.joined(separator: ", ")
            return ["  not run  \(result.name)  \(result.status.rawValue): \(why)"]
        }
    }

    public var failure: XcdError? {
        if case .failed(let build) = build {
            return XcdError(.buildFailed, build.failure?.message ?? "build failed",
                            next: "fix the errors and re-run `xcd journey run`")
        }
        let approvals = approvalProblems
        let ran = results.filter { $0.result != .notRun }
        let failed = ran.filter { $0.result == .failed }
        if !failed.isEmpty {
            return XcdError(.journeyFailed, "\(failed.count) of \(ran.count) journeys failed",
                            next: "fix what each failure shows (xcd guide journeys says what each kind means); a "
                                + "committed journey or path changes only with the user's approval",
                            details: approvals.map(\.message))
        }
        if let first = approvals.first {
            return XcdError(.approvalNeeded, first.message, next: first.next,
                            details: approvals.dropFirst().map(\.message))
        }
        return notRun
    }

    /// The pass guard: a run passes only when every journey it covers ran. The lock review never leaves a journey
    /// unrun with nothing waiting, flagged or overridden to say why; this keeps a pass from hiding one if it did.
    private var notRun: XcdError? {
        let said = results.filter { $0.result == .notRun }.map {
            "journey \($0.name) did not run (\($0.status.rawValue))"
        }
        guard let first = said.first else { return nil }
        return XcdError(.approvalNeeded, first, next: "see why with `xcd journey list`",
                        details: Array(said.dropFirst()))
    }

    /// What waits for the user or a fix, first what `approve --all` clears with the rest: the flags, then what is
    /// waiting for approval, then what `.xcdev.local.yml` redefines.
    private var approvalProblems: [(message: String, next: String)] {
        var problems: [(message: String, next: String)] = []
        if !flagged.isEmpty {
            problems.append(("\(JourneyLock.file) has entries xcd did not write",
                             "ask the user to run `xcd journey approve --all` in their own terminal"))
        }
        if !waiting.isEmpty {
            let names = waiting.map { "\($0.kind.rawValue) \($0.name)" }.joined(separator: ", ")
            problems.append(("\(waiting.count) waiting for the user's approval: \(names)",
                             Self.approveNext(waiting)))
        }
        let overridden = subjects.filter { $0.status == .overridden }
        if !overridden.isEmpty { problems.append(Self.overridden(overridden, trackedMissing: trackedMissing)) }
        return problems
    }

    /// What to ask the user to approve: `waiting`'s keys, in their order.
    static func approveNext(_ waiting: [ReviewedFile]) -> String {
        "ask the user to run `xcd journey approve \(waiting.map(\.key).joined(separator: " "))` in their own terminal"
    }

    /// What the run says of the subjects `.xcdev.local.yml` redefines; with `trackedMissing`, every subject in use is
    /// overridden because `.xcdev.yml` doesn't read alone, which is what to fix.
    static func overridden(_ subjects: [ReviewedFile], trackedMissing: Bool) -> (message: String, next: String) {
        if trackedMissing {
            return (".xcdev.yml is missing or invalid on its own, so the journeys that use presets, routes, or the "
                        + "hook can't run",
                    "fix .xcdev.yml so it reads without .xcdev.local.yml")
        }
        let names = subjects.map { "\($0.kind.rawValue) \($0.name)" }.joined(separator: ", ")
        let (verb, them) = subjects.count == 1 ? ("is", "it") : ("are", "them")
        return ("\(names) \(verb) redefined in .xcdev.local.yml, so the journeys that use \(them) can't run",
                "remove the override from .xcdev.local.yml, or ask the user")
    }
}

/// A named run's journeys, of every journey: `{"ran": n, "of": m}`.
private struct PartialRun: Encodable {
    let ran: Int
    let total: Int

    private enum CodingKeys: String, CodingKey {
        case ran
        case total = "of"
    }
}
