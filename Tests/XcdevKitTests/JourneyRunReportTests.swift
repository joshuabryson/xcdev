import Foundation
import Testing
@testable import XcdevKit

/// What `xcd journey run` prints: a summary, a line per journey with the failure block of `xcd ui steps` under a
/// failed one, the paths, the flags, the partial line, the build, and the notes; the run's result follows the
/// precedence; JSON carries one object for the run.
@Suite struct JourneyRunReportTests {
    static let keychain = "keychain items survive a fresh start: the simulator keeps them when an app is removed"
    static let failedNext = "fix what each failure shows (xcd guide journeys says what each kind means); a committed "
        + "journey or path changes only with the user's approval"

    static let checkFailure: StepFailure = {
        let error = XcdError(.checkFailed, "id:rememberMe's value is \"0\", not \"1\"", next: "look at the element",
                             details: ["checked for 0.3s"])
        return StepFailure(kind: .checkFailed, file: "xcdev/journeys/b.steps", line: 3,
                           text: "expect id:rememberMe value \"1\"", error: error,
                           tree: "app dev.xcdev.SampleApp\ne1 button \"Gear\"", screenshot: "/media/shot.png",
                           notes: [])
    }()

    static func file(_ kind: LockEntry.Kind, _ name: String, _ status: JourneyStatus,
                     because: [String] = []) -> ReviewedFile {
        ReviewedFile(kind: kind, name: name, status: status, because: because)
    }

    static func result(_ name: String, _ status: JourneyStatus, _ outcome: JourneyResult.Outcome, ms: Int? = nil,
                       failure: StepFailure? = nil, because: [String] = []) -> JourneyResult {
        JourneyResult(name: name, status: status, result: outcome, ms: ms, failure: failure, because: because)
    }

    static func report(results: [JourneyResult] = [], subjects: [ReviewedFile] = [], flagged: [String] = [],
                       waiting: [ReviewedFile] = [], partial: (ran: Int, of: Int)? = nil,
                       build: BuildFacts = .built) -> JourneyRunReport {
        JourneyRunReport(results: results, paths: [], subjects: subjects, flagged: flagged, waiting: waiting,
                         partial: partial, build: build, notes: [keychain], device: "iphone", worktree: "main")
    }

    /// A named run with one journey of each outcome, a changed path, and a flagged lock.
    static var mixed: JourneyRunReport {
        JourneyRunReport(
            results: [
                result("a", .new, .passed, ms: 1_200),
                result("b", .approved, .failed, ms: 2_460, failure: checkFailure),
                result("c", .changed, .notRun),
                result("d", .blocked, .notRun, because: ["path home (changed)"]),
            ],
            paths: [file(.path, "home", .changed), file(.path, "sign-in", .approved)],
            subjects: [file(.hook, "post-launch", .unreviewed)],
            flagged: ["xcdev/journeys.lock:3 is not a line xcd writes"],
            waiting: [file(.path, "home", .changed), file(.journey, "c", .changed)],
            partial: (ran: 4, of: 6), build: .notBuilt(finishedAt: Date(timeIntervalSince1970: 1_790_040_000)),
            notes: [keychain], device: "iphone", worktree: "main")
    }

    @Test func aMixedReportShowsEachJourneyAndTheRun() throws {
        let report = Self.mixed
        #expect(Renderer.report(report, command: "journey run", format: .text, notes: []) == """
        journeys on iphone: 1 passed, 1 failed, 2 not run (3.7s)
          passed  a  new  1.2s
          failed  b  approved  2.5s
              ✗ xcdev/journeys/b.steps:3  expect id:rememberMe value "1"
            failed (check_failed): id:rememberMe's value is "0", not "1"
              checked for 0.3s
            screenshot: /media/shot.png
            tree:
              app dev.xcdev.SampleApp
              e1 button "Gear"
            next: look at the element
          not run  c  changed: waiting for the user's approval
          not run  d  blocked: path home (changed)
        paths: home changed · sign-in approved
        flagged: xcdev/journeys.lock:3 is not a line xcd writes
        partial: 4 of 6 journeys
        build: the build of 2026-09-22T01:20:00Z (--no-build)
        note: \(Self.keychain)
        next: \(Self.failedNext)
        """)
    }

    /// A failed journey beats everything waiting for the user, which the details still name.
    @Test func aFailedJourneyBeatsAWaitingOne() throws {
        let failure = try #require(Self.mixed.failure)
        #expect(failure.code == .journeyFailed && failure.message == "1 of 2 journeys failed")
        #expect(failure.next == Self.failedNext)
        #expect(failure.details == [
            "xcdev/journeys.lock has entries xcd did not write",
            "2 waiting for the user's approval: path home, journey c",
        ])
    }

    @Test func waitingNamesEveryEntryAndTheApproveCommand() throws {
        let report = Self.report(results: [Self.result("a", .changed, .notRun)],
                                 waiting: [Self.file(.journey, "a", .changed), Self.file(.preset, "seeded", .changed)])
        let failure = try #require(report.failure)
        #expect(failure.code == .approvalNeeded && failure.code.exitCode == 1)
        #expect(failure.message == "2 waiting for the user's approval: journey a, preset seeded")
        #expect(failure.next
                    == "ask the user to run `xcd journey approve journey:a preset:seeded` in their own terminal")
    }

    /// A flag comes first, since `approve --all` also walks what is waiting; the rest are details.
    @Test func aFlagComesBeforeWaitingAndOverrides() throws {
        let overridden = [Self.file(.preset, "seeded", .overridden), Self.file(.route, "item", .overridden)]
        let report = Self.report(subjects: overridden, flagged: ["xcdev/journeys.lock:2 is not a line xcd writes"],
                                 waiting: [Self.file(.journey, "a", .changed)])
        let failure = try #require(report.failure)
        #expect(failure.code == .approvalNeeded)
        #expect(failure.message == "xcdev/journeys.lock has entries xcd did not write")
        #expect(failure.next == "ask the user to run `xcd journey approve --all` in their own terminal")
        #expect(failure.details == [
            "1 waiting for the user's approval: journey a",
            "preset seeded, route item are redefined in .xcdev.local.yml, so the journeys that use them can't run",
        ])
    }

    /// Each failed journey's own `next:` ends its block: the run's `next:` is one line for every failure.
    @Test func eachFailureEndsWithItsOwnNext() {
        let crash = XcdError(.appCrashed, "SampleApp crashed 0.4s after launch",
                             next: "fix the crash (its report: /r/a.ips), then run the steps again",
                             details: ["report: /r/a.ips"])
        let failure = StepFailure(kind: .startFailed, file: nil, line: nil, text: nil, error: crash, tree: nil,
                                  screenshot: nil, notes: [])
        var result = Self.result("a", .new, .failed, ms: 500, failure: failure)
        result.source = "the fresh start"
        #expect(Self.report(results: [result]).text == """
        journeys on iphone: 0 passed, 1 failed, 0 not run (0.5s)
          failed  a  new  0.5s
              ✗ the fresh start
            failed (start_failed): SampleApp crashed 0.4s after launch
              report: /r/a.ips
            next: fix the crash (its report: /r/a.ips), then run the steps again
        build: built now
        note: \(Self.keychain)
        """)
    }

    /// The pass guard: a journey that did not run, with nothing waiting, flagged or overridden to say why, still
    /// fails the run.
    @Test func aJourneyThatDidNotRunFailsTheRunWithNoOtherCause() throws {
        let results = [
            Self.result("a", .new, .passed, ms: 900),
            Self.result("b", .blocked, .notRun, because: ["path home (changed)"]),
        ]
        let report = Self.report(results: results)
        let failure = try #require(report.failure)
        #expect(failure.code == .approvalNeeded && failure.message == "journey b did not run (blocked)")
        #expect(failure.next == "see why with `xcd journey list`")
    }

    @Test func aPassingRunHasNoFailure() {
        let report = Self.report(results: [Self.result("a", .unreviewed, .passed, ms: 900)],
                                 subjects: [Self.file(.hook, "post-launch", .approved)])
        #expect(report.failure == nil)
        #expect(report.text == """
        journeys on iphone: 1 passed, 0 failed, 0 not run (0.9s)
          passed  a  unreviewed  0.9s
        build: built now
        note: \(Self.keychain)
        """)
    }

    @Test func aMacroAwaitingApprovalGetsTheApprovalAdvice() {
        let error = Diagnostic(.error, "Macro “M” from package “P” must be enabled before it can be used")
        let failed = BuildReport(succeeded: false, scheme: "App", target: "iphone", targetSummary: "iphone",
                                 seconds: 1.5, errors: [error], warningCount: 0, warnings: nil, product: nil,
                                 log: "/logs/build.log", resultBundle: nil, logTail: nil, worktree: "main")
        let report = Self.report(results: [Self.result("a", .new, .notRun, because: ["the build failed"])],
                                 build: .failed(failed))
        #expect(report.failure?.next?.hasPrefix("ask the user to enable the macro in Xcode") == true)
        #expect(report.failure?.next?.hasSuffix("then re-run `xcd journey run`") == true)
    }

    @Test func eachBuildSaysWhichBuildRan() throws {
        #expect(Self.report(build: .notBuilt(finishedAt: nil)).text.contains("\nbuild: none recorded (--no-build)\n"))
        let error = Diagnostic(.error, "no such module", file: "/a.swift", line: 1, column: 8)
        let failed = BuildReport(succeeded: false, scheme: "App", target: "iphone", targetSummary: "iphone",
                                 seconds: 1.5, errors: [error], warningCount: 0, warnings: nil, product: nil,
                                 log: "/logs/build.log", resultBundle: nil, logTail: nil, worktree: "main")
        let report = Self.report(results: [Self.result("a", .new, .notRun, because: ["the build failed"])],
                                 build: .failed(failed))
        #expect(report.failure == XcdError(.buildFailed, "build failed with 1 error",
                                           next: "fix the errors and re-run `xcd journey run`"))
        // The build's own report stands in the build line's place.
        #expect(failed.text.hasPrefix("build failed  scheme=App device=iphone  1.5s\n/a.swift:1:8: error: "))
        #expect(report.text == """
        journeys on iphone: 0 passed, 0 failed, 1 not run (0.0s)
          not run  a  new: the build failed
        \(failed.text)
        note: \(Self.keychain)
        """)
    }

    @Test func jsonIsOneObjectForTheRun() throws {
        let rendered = Renderer.report(Self.mixed, command: "journey run", format: .json, notes: [])
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(rendered.utf8)) as? [String: Any])
        #expect(envelope["ok"] as? Bool == false && envelope["worktree"] as? String == "main")
        #expect((envelope["error"] as? [String: Any])?["code"] as? String == "journey_failed")
        let data = try #require(envelope["data"] as? [String: Any])
        let keys = "results paths subjects flagged waiting partial build notes device worktree"
        #expect(Set(data.keys) == Set(keys.split(separator: " ").map(String.init)))
        #expect(data["partial"] as? [String: Int] == ["ran": 4, "of": 6])
        let build = try #require(data["build"] as? [String: Any])
        #expect(build["built"] as? Bool == false && build["finishedAt"] as? String == "2026-09-22T01:20:00Z")
        let results = try #require(data["results"] as? [[String: Any]])
        #expect(Set(results[0].keys) == ["name", "status", "result", "ms", "because"])
        #expect(results.map { $0["result"] as? String } == ["passed", "failed", "not_run", "not_run"])
        #expect((results[1]["failure"] as? [String: Any])?["kind"] as? String == "check_failed")
        #expect(results[3]["because"] as? [String] == ["path home (changed)"] && results[3]["ms"] == nil)
        let waiting = try #require(data["waiting"] as? [[String: Any]])
        #expect(waiting.map { $0["kind"] as? String } == ["path", "journey"])
        #expect(data["device"] as? String == "iphone" && data["notes"] as? [String] == [Self.keychain])
    }

    @Test func eachBuildIsWrittenInJSON() throws {
        func build(_ facts: BuildFacts) throws -> [String: Any] {
            let data = try JSONCoding.encoder(pretty: false).encode(Self.report(build: facts))
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["partial"] == nil)
            return try #require(object["build"] as? [String: Any])
        }
        #expect(try build(.built).keys.sorted() == ["built"])
        let none = try build(.notBuilt(finishedAt: nil))
        #expect(none.keys.sorted() == ["built", "finishedAt"] && none["finishedAt"] is NSNull)
        let failed = BuildReport(succeeded: false, scheme: "App", target: "iphone", targetSummary: "iphone",
                                 seconds: 1, errors: [], warningCount: 0, warnings: nil, product: nil, log: "/l",
                                 resultBundle: nil, logTail: nil, worktree: "main")
        let broken = try build(.failed(failed))
        #expect(broken["built"] as? Bool == false)
        #expect((broken["failed"] as? [String: Any])?["scheme"] as? String == "App")
    }

    @Test func theTwoCodesAreTaskFailures() {
        #expect(ErrorCode.journeyFailed.rawValue == "journey_failed" && ErrorCode.journeyFailed.exitCode == 1)
        #expect(ErrorCode.approvalNeeded.rawValue == "approval_needed" && ErrorCode.approvalNeeded.exitCode == 1)
        #expect(ErrorCode.journeyFailed.summary == "xcd journey run ran a journey that failed; each failure says "
                    + "where, which kind, and shows the tree and a screenshot.")
        #expect(ErrorCode.approvalNeeded.summary == "A journey, path, preset, route, or hook changed since the user "
                    + "approved it, or xcdev/journeys.lock has entries xcd did not write; only the user can approve "
                    + "them, with xcd journey approve in their own terminal.")
    }
}
