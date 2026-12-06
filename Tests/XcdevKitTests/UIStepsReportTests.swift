import Foundation
import Testing
@testable import XcdevKit

/// What `xcd ui steps` prints: a summary, a line per step that held, and the failure with its evidence; JSON carries
/// the same with the failure as `StepFailure` writes it.
@Suite struct UIStepsReportTests {
    static let done = [
        StepDone(file: "<stdin>", line: 1, text: "tap id:gearButton", ms: 120),
        StepDone(file: "<stdin>", line: 3, text: "expect id:tapCount", ms: 45),
    ]
    static let next = "look at the element in the tree: fix the app, or the check if it expects the wrong thing"

    static func report(done: [StepDone], failure: StepFailure?, ms: Int, total: Int) -> UIStepsReport {
        UIStepsReport(file: "<stdin>", device: "iphone", outcome: StepRunOutcome(done: done, failure: failure, ms: ms),
                      total: total, worktree: "main")
    }

    static var failing: UIStepsReport {
        let error = XcdError(.checkFailed, "id:rememberMe's value is \"0\", not \"1\"", next: next,
                             details: ["checked for 0.3s"])
        let failure = StepFailure(kind: .checkFailed, file: "<stdin>", line: 4,
                                  text: "expect id:rememberMe value \"1\"", error: error,
                                  tree: "app dev.xcdev.SampleApp\ne1 button \"Gear\"", screenshot: "/media/shot.png",
                                  notes: ["the tree was slow"])
        return report(done: done, failure: failure, ms: 2_460, total: 5)
    }

    @Test func aPassingReportListsEachStep() {
        let report = Self.report(done: Self.done, failure: nil, ms: 1_234, total: 2)
        #expect(report.failure == nil)
        #expect(Renderer.report(report, command: "ui steps", format: .text, notes: []) == """
        ran 2 steps on iphone in 1.2s
          ✓ <stdin>:1  tap id:gearButton  120ms
          ✓ <stdin>:3  expect id:tapCount  45ms
        """)
    }

    @Test func aFailingReportShowsTheFailureAndItsEvidence() throws {
        let report = Self.failing
        let failure = try #require(report.failure)
        #expect(failure.code == .checkFailed && failure.next == Self.next && failure.details == ["checked for 0.3s"])
        #expect(failure.message == "<stdin>:4: id:rememberMe's value is \"0\", not \"1\"")
        #expect(Renderer.report(report, command: "ui steps", format: .text, notes: []) == """
        ran 2 of 5 steps on iphone in 2.5s
          ✓ <stdin>:1  tap id:gearButton  120ms
          ✓ <stdin>:3  expect id:tapCount  45ms
          ✗ <stdin>:4  expect id:rememberMe value "1"
        failed (check_failed): id:rememberMe's value is "0", not "1"
          checked for 0.3s
        screenshot: /media/shot.png
        tree:
          app dev.xcdev.SampleApp
          e1 button "Gear"
        note: the tree was slow
        next: \(Self.next)
        """)
    }

    @Test func aRelaunchFailureHasNoLine() throws {
        let error = XcdError(.appCrashed, "the app crashed 0.4s after launch", next: "fix the crash, then run again")
        let failure = StepFailure(kind: .startFailed, file: nil, line: nil, text: nil, error: error, tree: nil,
                                  screenshot: nil, notes: ["the tree could not be read: busy"])
        let report = Self.report(done: [], failure: failure, ms: 900, total: 1)
        #expect(report.failure?.message == "the relaunch failed: the app crashed 0.4s after launch")
        #expect(report.failure?.code == .appCrashed && report.failure?.code.exitCode == 1)
        #expect(Renderer.report(report, command: "ui steps", format: .text, notes: []) == """
        ran 0 of 1 step on iphone in 0.9s
          ✗ the relaunch
        failed (start_failed): the app crashed 0.4s after launch
        note: the tree could not be read: busy
        next: fix the crash, then run again
        """)
    }

    @Test func oneStepIsOneStep() {
        let report = Self.report(done: [Self.done[0]], failure: nil, ms: 100, total: 1)
        #expect(report.text.hasPrefix("ran 1 step on iphone in 0.1s\n"))
    }

    @Test func jsonCarriesTheStepsAndTheFailure() throws {
        let rendered = Renderer.report(Self.failing, command: "ui steps", format: .json, notes: [])
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(rendered.utf8)) as? [String: Any])
        #expect(envelope["ok"] as? Bool == false && envelope["worktree"] as? String == "main")
        let error = try #require(envelope["error"] as? [String: Any])
        #expect(error["code"] as? String == "check_failed")
        #expect((error["message"] as? String)?.hasPrefix("<stdin>:4: ") == true)
        let data = try #require(envelope["data"] as? [String: Any])
        #expect(Set(data.keys) == ["file", "device", "total", "steps", "failure", "ms", "worktree"])
        #expect(data["file"] as? String == "<stdin>" && data["device"] as? String == "iphone")
        #expect(data["total"] as? Int == 5 && data["ms"] as? Int == 2_460 && data["worktree"] as? String == "main")
        let steps = try #require(data["steps"] as? [[String: Any]])
        #expect(steps.map { $0["line"] as? Int } == [1, 3] && steps.first?["ms"] as? Int == 120)
        let failure = try #require(data["failure"] as? [String: Any])
        #expect(failure["kind"] as? String == "check_failed" && failure["line"] as? Int == 4)
        #expect(failure["tree"] as? String == "app dev.xcdev.SampleApp\ne1 button \"Gear\"")
        #expect(failure["screenshot"] as? String == "/media/shot.png")
        let stepError = try #require(failure["error"] as? [String: Any])
        #expect(stepError["message"] as? String == "id:rememberMe's value is \"0\", not \"1\"")
    }

    @Test func aPassingRunHasNoFailureInJSON() throws {
        let report = Self.report(done: Self.done, failure: nil, ms: 10, total: 2)
        let rendered = Renderer.report(report, command: "ui steps", format: .json, notes: [])
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(rendered.utf8)) as? [String: Any])
        let data = try #require(envelope["data"] as? [String: Any])
        #expect(envelope["ok"] as? Bool == true && envelope["error"] == nil && data["failure"] == nil)
    }
}
