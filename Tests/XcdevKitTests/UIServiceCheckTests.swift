import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `UIService.expect` over the sample recording: `rememberMe`'s value is "0", `tapCount`'s label is `taps: 0`,
/// `disabledButton` is disabled, `house` is selected and `globe` is not.
@Suite struct UIServiceCheckTests {
    static let next = "look at the element in the tree: fix the app, or the check if it expects the wrong thing"

    /// The error a check that never holds gives, within 0.3 s.
    func failure(_ target: String, _ condition: ExpectCondition) async throws -> XcdError {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        var options = SimulatorUIRig.options
        options.timeout = .milliseconds(300)
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.expect(target, condition, options, in: &rig.ctx)
        }
        return try #require(error)
    }

    func expectFailed(_ target: String, _ condition: ExpectCondition, says message: String) async throws {
        let error = try await failure(target, condition)
        #expect(error.code == .checkFailed && error.code.exitCode == 1)
        #expect(error.message == message)
        #expect(error.details.contains("checked for 0.3s"))
        #expect(error.next == Self.next)
    }

    @Test func aCheckThatHoldsPasses() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let options = SimulatorUIRig.options
        let checks: [(String, ExpectCondition)] = [
            ("id:rememberMe", .value("0")), ("id:tapCount", .label("taps: 0")), ("id:disabledButton", .disabled),
            ("id:house", .selected), ("id:globe", .unselected),
        ]
        for (target, condition) in checks {
            #expect(try await rig.service.expect(target, condition, options, in: &rig.ctx).element != nil)
        }
    }

    @Test func aFailedValueSaysWhatItWas() async throws {
        try await expectFailed("id:rememberMe", .value("1"), says: "id:rememberMe's value is \"0\", not \"1\"")
    }

    @Test func aFailedContainsSaysWhatItWas() async throws {
        try await expectFailed("id:rememberMe", .valueContains("9"),
                               says: "id:rememberMe's value is \"0\", which does not contain \"9\"")
    }

    @Test func aFailedLabelSaysWhatItWas() async throws {
        try await expectFailed("id:tapCount", .label("taps: 1"),
                               says: "id:tapCount's label is \"taps: 0\", not \"taps: 1\"")
    }

    @Test func anEnabledElementIsNotDisabled() async throws {
        try await expectFailed("id:signInButton", .disabled, says: "id:signInButton is enabled, not disabled")
    }

    @Test func aDisabledElementIsNotEnabled() async throws {
        try await expectFailed("id:disabledButton", .enabled, says: "id:disabledButton is disabled, not enabled")
    }

    @Test func aSelectedElementIsNotUnselected() async throws {
        try await expectFailed("id:house", .unselected, says: "id:house is selected, not unselected")
    }

    @Test func anUnselectedElementIsNotSelected() async throws {
        try await expectFailed("id:globe", .selected, says: "id:globe is not selected")
    }

    @Test func anElementThatNeverAppearedSaysWhatIsOnScreen() async throws {
        try await expectFailed("id:nothing", .present, says: "id:nothing did not appear within 0.3s")
        let error = try await failure("id:nothing", .present)
        #expect(error.details.contains { $0.hasPrefix("on screen: ") && $0.contains("signInButton") })
    }

    @Test func anElementThatStayedSaysSo() async throws {
        try await expectFailed("id:signInButton", .gone, says: "id:signInButton was still on screen after 0.3s")
    }

    @Test func aStateCheckOfAMissingElementSaysItCouldNotBeChecked() async throws {
        try await expectFailed("id:nothing", .value("x"),
                               says: "id:nothing is not on screen, so its value could not be checked")
        let error = try await failure("id:nothing", .selected)
        #expect(error.message == "id:nothing is not on screen, so its state could not be checked")
        #expect(error.details.contains { $0.hasPrefix("on screen: ") })
    }

    @Test func aMissingValueIsSaidSo() async throws {
        try await expectFailed("id:signInButton", .value("x"), says: "id:signInButton has no value, not \"x\"")
        try await expectFailed("id:signInButton", .valueContains("x"),
                               says: "id:signInButton has no value, so it does not contain \"x\"")
    }

    @Test func aCheckBehindAnAlertIsReportedAsAWaitIs() {
        let alert = RunnerFailure(code: RunnerFailure.Code.waitTimeout, message: RunnerEngine.behindAlert,
                                  seen: ["OK"])
        for condition in [ExpectCondition.present, .gone, .value("x"), .selected] {
            let error = UIService.checkError(alert, target: "id:a", condition, timeout: .seconds(1))
            let wait = UIRunnerErrors.error(alert, target: "id:a", timeout: .seconds(1))
            #expect(error.code == .waitTimeout && error.message == wait.message && error.next == wait.next)
            #expect(error.details.isEmpty)
        }
    }

    /// What blocks the element follows each kind of check's own words.
    @Test func aCheckOnABlockedElementSaysWhatBlocksIt() {
        let reason = "it is behind a sheet, dialog or popover"
        func said(_ code: String, _ message: String, _ condition: ExpectCondition) -> String {
            let failure = RunnerFailure(code: code, message: message, reason: reason)
            return UIService.checkError(failure, target: "id:showSheet", condition, timeout: .seconds(1)).message
        }
        let waited = RunnerFailure.Code.waitTimeout
        #expect(said(waited, "the element did not appear", .present)
                == "id:showSheet did not appear within 1.0s: " + reason)
        #expect(said(waited, "the element is still on screen", .gone)
                == "id:showSheet was still on screen after 1.0s: " + reason)
        #expect(said(RunnerFailure.Code.notFound, "no element matches", .selected)
                == "id:showSheet is not on screen, so its state could not be checked: " + reason)
    }

    /// What blocks the element says what to do, as a wait's reason does; a check without one keeps its own advice.
    @Test func aCheckOnABlockedElementSaysWhatToDo() {
        func next(_ code: String, _ message: String, _ condition: ExpectCondition, reason: String?) -> String? {
            let failure = RunnerFailure(code: code, message: message, reason: reason)
            return UIService.checkError(failure, target: "id:a", condition, timeout: .seconds(1)).next
        }
        let (waited, missing) = (RunnerFailure.Code.waitTimeout, RunnerFailure.Code.notFound)
        #expect(next(waited, "the element did not appear", .present, reason: "it is behind a sheet, dialog or popover")
                == "close it first with its own close or cancel button (`xcd ui tree` lists it after the covered "
                + "elements), then retry")
        let far = "it is in the tree, but its centre is off the screen (frame 24,3600 100x44; screen 402x874)"
        #expect(next(missing, "no element matches", .value("x"), reason: far)
                == "scroll it into view, then retry; `xcd ui tree --all` lists off-screen elements")
        #expect(next(waited, "the element did not appear", .present, reason: nil) == Self.next)
        #expect(next(missing, "no element matches", .value("x"), reason: nil) == Self.next)
    }

    @Test func aFailedStateCheckWithNoCandidateIsReportedUnchanged() {
        let bare = RunnerFailure(code: RunnerFailure.Code.checkFailed, message: "the condition does not hold")
        let error = UIService.checkError(bare, target: "id:a", .enabled, timeout: .seconds(1))
        #expect(error.code == .runnerFailed && error.code != .checkFailed)
    }

    @Test func checkTextWritesTheConditionAsAStepDoes() {
        #expect(UIService.checkText(.valueContains("a b")) == "value~\"a b\"")
        #expect(UIService.checkText(.value("3")) == "value \"3\"")
        #expect(UIService.checkText(.label("x")) == "label \"x\"")
        #expect(UIService.checkText(.gone) == "gone")
        #expect(UIService.checkText(.enabled) == "enabled")
        #expect(UIService.checkText(.present).isEmpty)
    }
}
