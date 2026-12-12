import Foundation

public struct TestReport: Reportable, ShowsWarnings {
    public enum Outcome: String, Codable, Sendable {
        case passed, failed
        case buildFailed = "build_failed"
        case noTests = "no_tests"
    }

    public let outcome: Outcome
    public let scheme: String
    public let target: String
    public let targetSummary: String
    public let seconds: Double
    public let counts: TestCounts
    public let failures: [TestFailure]
    /// The build's errors, or, when xcodebuild failed without structured errors or failing tests,
    /// its own `xcodebuild: error:` lines (or one error pointing at `logTail`).
    public let buildErrors: [Diagnostic]
    /// Whether --only or --skip was given.
    public let filtered: Bool
    /// The first --only value, used to show the parenthesized form in hints.
    public let exampleFilter: String?
    public let resultBundle: String?
    public let log: String
    /// The log's last lines, when xcodebuild failed without reporting an error.
    public let logTail: [String]?
    public let worktree: String
    /// True when xcodebuild itself crashed (exit 134) and no test had failed; nil otherwise.
    public var xcodebuildCrashed: Bool?
    /// What xcd did around the run that the reader should know, e.g. that it stopped the UI driver.
    public var notes: [String] = []
    /// Every warning xcd knows for this scheme, device, and configuration.
    public var warningCount = 0
    /// Only with `--warnings`: every warning xcd knows, this build's first.
    public var warnings: [Diagnostic]?
    /// The warnings in the files the change touched, this build's first. Nil when those files are not known.
    public var changedFileWarnings: [Diagnostic]?
    /// Touched files whose warnings are not known: they changed, and this build did not compile them.
    public var unknownChangedFiles: [String]?

    public init(outcome: Outcome, scheme: String, target: String, targetSummary: String, seconds: Double,
                counts: TestCounts, failures: [TestFailure], buildErrors: [Diagnostic], filtered: Bool,
                exampleFilter: String?, resultBundle: String?, log: String, logTail: [String]?, worktree: String) {
        self.outcome = outcome
        self.scheme = scheme
        self.target = target
        self.targetSummary = targetSummary
        self.seconds = seconds
        self.counts = counts
        self.failures = failures
        self.buildErrors = buildErrors
        self.filtered = filtered
        self.exampleFilter = exampleFilter
        self.resultBundle = resultBundle
        self.log = log
        self.logTail = logTail
        self.worktree = worktree
    }

    /// Takes the warnings xcd knows; with `all`, every one of them is listed.
    mutating func show(_ known: KnownWarnings, all: Bool) {
        warningCount = known.count
        warnings = all ? known.all : nil
        take(known)
    }

    public var text: String {
        let title: String
        switch outcome {
        case .passed: title = "tests passed"
        case .failed: title = xcodebuildCrashed == true ? "tests did not finish: xcodebuild crashed" : "tests failed"
        case .buildFailed: title = "tests did not run: build failed"
        case .noTests: title = "no tests ran"
        }
        var lines = ["\(title)  scheme=\(scheme) device=\(targetSummary)  \(DurationText.format(.seconds(seconds)))"]
        // A crash before the results were written leaves no counts to show.
        if outcome == .passed || outcome == .failed, xcodebuildCrashed != true || counts.total > 0 {
            var summary = "passed=\(counts.passed) failed=\(counts.failed) skipped=\(counts.skipped)"
            if counts.expectedFailures > 0 { summary += " expected-failures=\(counts.expectedFailures)" }
            lines.append(summary)
        }
        lines += failures.map(\.diagnostic.text)
        lines += buildErrors.map(\.text)
        lines += shownWarnings(errors: nil, more: "xcd test --warnings")
        lines += (logTail ?? []).map { "  " + $0 }
        lines += notes.map { "note: " + $0 }
        if let resultBundle { lines.append("result: \(resultBundle)") }
        lines.append("log: \(log)")
        return lines.joined(separator: "\n")
    }

    public var envelopeWorktree: String? { worktree }

    /// After xcodebuild crashed: what the results say about the tests, and how to go on. Without readable results xcd
    /// can't tell whether a test failed first. Splitting by target helps only a run not narrowed already.
    private var crashNext: String {
        let tests = counts.total > 0
            ? "this is a fault in Xcode, not in the tests that ran"
            : "xcd couldn't read which tests ran, so check the log for failures"
        let split = filtered
            ? "" : "; if it crashes again, run one test target at a time with `xcd test --only <TestTarget>`"
        return tests + "; re-run `xcd test`" + split
    }

    public var failure: XcdError? {
        if xcodebuildCrashed == true {
            let code = BuildService.abortedExitCode
            return XcdError(.testFailed, "xcodebuild crashed (exit \(code)) during the test run", next: crashNext)
        }
        switch outcome {
        case .passed:
            return nil
        case .failed:
            var seen = Set<String>()
            let ids = failures.map(\.test).filter { seen.insert($0).inserted }
            let failed = max(counts.failed, ids.count)
            guard failed > 0 else {
                // xcodebuild failed after tests ran, none of which failed; `buildErrors` says why.
                return XcdError(.testFailed, "the test run failed without a failing test",
                                next: "read the errors above and the log, then re-run `xcd test`")
            }
            let rerun = ids.isEmpty
                ? "fix the failing tests and re-run `xcd test`"
                : "fix the failing tests, then re-run them with `xcd test "
                    + ids.map { "--only " + Shell.quote($0) }.joined(separator: " ") + "`"
            return XcdError(.testFailed, "\(failed) test\(failed == 1 ? "" : "s") failed", next: rerun)
        case .buildFailed:
            return XcdError(.buildFailed,
                            "the tests did not build (\(buildErrors.count) error\(buildErrors.count == 1 ? "" : "s"))",
                            next: Diagnostic.next(after: buildErrors, rerun: "xcd test"))
        case .noTests:
            let example = (exampleFilter ?? "Target/testName").replacingOccurrences(of: "()", with: "") + "()"
            return XcdError(.testFailed, "no tests ran",
                            next: filtered
                                ? "check the --only/--skip identifiers; Swift Testing names need parentheses, "
                                    + "e.g. `\(example)`"
                                : "check that the \(scheme) scheme's test action includes test targets")
        }
    }
}
