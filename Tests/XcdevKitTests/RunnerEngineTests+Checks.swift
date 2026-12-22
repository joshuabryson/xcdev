import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunnerEngineTests {
    /// A button with a value, a disabled button, a text with a count, a selected tab, a title with a value, an empty
    /// text field, a button far below the screen, and two "Delete" buttons, one of them also far below the screen.
    static let checks = checksScene(remembered: "0")

    static func checksScene(remembered: String) -> SnapshotNode {
        TreeBuilderTests.node(2, label: "SampleApp", frame: screen, [
            TreeBuilderTests.node(4, frame: screen, [
                TreeBuilderTests.node(1, frame: screen, [
                    TreeBuilderTests.node(9, id: "remember", value: remembered,
                                          frame: ScreenRect(x: 24, y: 100, w: 100, h: 44)),
                    TreeBuilderTests.node(9, id: "later", frame: ScreenRect(x: 24, y: 160, w: 100, h: 44),
                                          enabled: false),
                    TreeBuilderTests.node(48, id: "count", label: "taps: 0",
                                          frame: ScreenRect(x: 24, y: 220, w: 100, h: 44)),
                    SnapshotNode(elementType: 9, identifier: "home", label: "", value: nil, placeholder: nil,
                                 frame: ScreenRect(x: 24, y: 280, w: 100, h: 44), enabled: true, selected: true,
                                 children: []),
                    TreeBuilderTests.node(9, label: "Delete", frame: ScreenRect(x: 24, y: 340, w: 100, h: 44)),
                    TreeBuilderTests.node(9, label: "Delete", frame: ScreenRect(x: 24, y: 3574, w: 100, h: 44)),
                    TreeBuilderTests.node(49, id: "city", value: "New York",
                                          frame: ScreenRect(x: 24, y: 400, w: 100, h: 44)),
                    TreeBuilderTests.node(49, id: "email", placeholder: "Email",
                                          frame: ScreenRect(x: 24, y: 460, w: 100, h: 44)),
                    TreeBuilderTests.node(9, id: "far", frame: ScreenRect(x: 24, y: 3600, w: 100, h: 44)),
                ]),
            ]),
        ])
    }

    func check(_ target: TargetSpec, _ condition: ExpectCondition,
               timeout: Double = 0.5) -> Result<ActionResult, RunnerFailure> {
        let (engine, _) = make(FakeDevice(app: Self.checks, system: Self.home))
        return engine.expect(ExpectRequest(target: request(target, timeout: timeout), condition: condition))
    }

    @Test func aConditionThatHoldsPassesWithTheElement() throws {
        #expect(try check(.id("remember"), .value("0")).get().element?.identifier == "remember")
        #expect(try check(.id("count"), .label("taps: 0")).get().element != nil)
        #expect(try check(.id("later"), .disabled).get().element != nil)
        #expect(try check(.id("home"), .selected).get().element != nil)
        #expect(try check(.id("remember"), .valueContains("0")).get().element != nil)
        #expect(try check(.id("remember"), .enabled).get().element != nil)
        #expect(try check(.id("remember"), .unselected).get().element != nil)
        #expect(try check(.id("nothing"), .gone).get().element == nil)
    }

    @Test func aValuePartMatchesInAnyCase() throws {
        #expect(try check(.id("city"), .valueContains("NEW YORK")).get().element?.identifier == "city")
        #expect(try check(.id("city"), .valueContains("york")).get().element != nil)
        guard case .failure(let exact) = check(.id("city"), .value("new york")) else { Issue.record("passed"); return }
        #expect(exact.code == RunnerFailure.Code.checkFailed)               // an exact value is case sensitive
    }

    /// An empty field has no value: idb gives its placeholder, which the translation drops. `value ""` holds on it.
    @Test func anEmptyValueHoldsOnAFieldWithNoValue() throws {
        #expect(try check(.id("email"), .value("")).get().element?.identifier == "email")
        guard case .failure(let filled) = check(.id("remember"), .value("")) else { Issue.record("passed"); return }
        #expect(filled.code == RunnerFailure.Code.checkFailed && filled.candidates.first?.value == "0")
    }

    @Test func aConditionThatNeverHoldsFailsWithWhatTheElementHeld() {
        guard case .failure(let failure) = check(.id("remember"), .value("1")) else { Issue.record("passed"); return }
        #expect(failure.code == RunnerFailure.Code.checkFailed && failure.candidates.first?.value == "0")
    }

    // Review Focus 4
    @Test func aStateCheckOnTwoMatchesIsAmbiguousEvenWhenOneIsOffScreen() {
        guard case .failure(let failure) = check(.label("Delete"), .enabled) else { Issue.record("passed"); return }
        #expect(failure.code == RunnerFailure.Code.ambiguous)
        #expect(failure.candidates.map(\.frame.y).sorted() == [340, 3574])
    }

    @Test func aMissingElementIsNotFoundWithWhatIsOnScreen() {
        guard case .failure(let failure) = check(.id("nope"), .enabled) else { Issue.record("passed"); return }
        #expect(failure.code == RunnerFailure.Code.notFound && failure.seen.contains("taps: 0"))
    }

    @Test func aLoneOffScreenMatchIsNotOnScreenForAStateCheck() {
        guard case .failure(let failure) = check(.id("far"), .enabled) else { Issue.record("passed"); return }
        #expect(failure.code == RunnerFailure.Code.notFound && failure.seen.contains("taps: 0"))
    }

    static let farReason =
        "it is in the tree, but its centre is off the screen (frame 24,3600 100x44; screen 402x874)"

    /// Goal 2: a wait or a state check that finds its element off the screen says so, with the frame and the screen.
    @Test func aWaitForAnOffScreenElementGivesItsFrame() {
        let (engine, _) = make(FakeDevice(app: Self.checks, system: Self.home))
        guard case .failure(let wait) = engine.wait(request(.id("far"), timeout: 0.3)) else {
            Issue.record("met"); return
        }
        #expect(wait.message == "the element did not appear" && wait.reason == Self.farReason)
        let mapped = UIRunnerErrors.error(wait, target: "id:far", timeout: .seconds(1))
        #expect(mapped.message == "id:far did not appear within 1.0s: " + Self.farReason)
        #expect(mapped.next == "scroll it into view, then retry; `xcd ui tree --all` lists off-screen elements")
        guard case .failure(let value) = check(.id("far"), .value("x"), timeout: 0.3) else {
            Issue.record("checked"); return
        }
        #expect(value.code == RunnerFailure.Code.notFound && value.reason == Self.farReason)
        let said = UIService.checkError(value, target: "id:far", .value("x"), timeout: .seconds(1))
        #expect(said.message == "id:far is not on screen, so its value could not be checked: " + Self.farReason)
    }

    @Test func aStateCheckOnACoveredElementFails() {
        let (engine, _) = make(FakeDevice(app: CoverRuleTests.sheet, system: Self.home))
        let outcome = engine.expect(ExpectRequest(target: request(.id("showSheet"), timeout: 0.3), condition: .enabled))
        guard case .failure(let failure) = outcome else { Issue.record("checked"); return }
        #expect(failure.code == RunnerFailure.Code.notFound && failure.reason == Self.sheetReason)
        let said = UIService.checkError(failure, target: "id:showSheet", .enabled, timeout: .seconds(1))
        #expect(said.message
                == "id:showSheet is not on screen, so its state could not be checked: it is behind a sheet, dialog or "
                + "popover")
    }

    @Test func presenceFollowsWait() throws {
        #expect(try check(.label("Delete"), .present).get().element?.offscreen == false)
    }

    @Test func goneFailsWhileTheElementStaysOnScreen() {
        let (engine, device) = make(FakeDevice(app: Self.checks, system: Self.home))
        let outcome = engine.expect(ExpectRequest(target: request(.id("remember"), timeout: 0.5), condition: .gone))
        guard case .failure(let failure) = outcome else { Issue.record("passed"); return }
        #expect(failure.code == RunnerFailure.Code.waitTimeout && device.pauses >= 4)
    }

    @Test func theCheckPollsUntilItsTimeout() {
        let (engine, device) = make(FakeDevice(app: Self.checks, system: Self.home))
        _ = engine.expect(ExpectRequest(target: request(.id("remember"), timeout: 0.5), condition: .value("1")))
        #expect(device.pauses >= 4 && device.pauses <= 6)
    }

    @Test func aConditionThatHoldsOnALaterLookPasses() throws {
        let (engine, device) = make(FakeDevice(app: Self.checks, system: Self.home))
        device.onPause = { $0.app = Self.checksScene(remembered: "1") }
        let result = try engine.expect(
            ExpectRequest(target: request(.id("remember"), timeout: 2), condition: .value("1"))).get()
        #expect(result.element?.value == "1" && device.pauses == 1)
    }

    @Test func aCheckBehindAnAlertWaitsAsAWaitDoes() {
        let (engine, device) = make(FakeDevice(app: Self.checks, system: Self.home))
        device.alert = Self.alert
        device.readsAppBehindAlerts = false
        let outcome = engine.expect(ExpectRequest(target: request(.id("remember"), timeout: 0.5), condition: .enabled))
        guard case .failure(let failure) = outcome else { Issue.record("passed"); return }
        #expect(failure.code == RunnerFailure.Code.waitTimeout && failure.message == RunnerEngine.behindAlert)
        #expect(!failure.seen.isEmpty)
    }

    @Test func theEngineServesThePath() throws {
        let (engine, _) = make(FakeDevice(app: Self.checks, system: Self.home))
        let body = try JSONEncoder().encode(
            ExpectRequest(target: request(.id("remember")), condition: .value("0")))
        let reply = try JSONDecoder().decode(RunnerReply<ActionResult>.self,
                                             from: engine.handle(path: "/expect", body: body))
        #expect(reply.ok)
    }
}
