import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunnerEngineTests {
    @Test func aSnapshotThatFailsOnceDoesNotEndATapOrAWait() throws {
        let (engine, device) = make(FakeDevice(app: Self.appWithoutKeyboard, system: Self.home))
        device.snapshotsToFail = 1
        #expect(try engine.tap(request(.id("signIn"), timeout: 1)).get().element?.identifier == "signIn")
        #expect(device.taps.count == 1 && device.pauses == 1)
        device.snapshotsToFail = 1
        #expect(try engine.wait(request(.id("signIn"), timeout: 1)).get().element?.identifier == "signIn")
        #expect(device.pauses == 2)
    }

    @Test func aSnapshotThatKeepsFailingIsReportedAtTheDeadline() {
        let (engine, device) = make()
        device.failSnapshots = true
        guard case .failure(let tap) = engine.tap(request(.id("signIn"), timeout: 0.5)) else {
            Issue.record("tapped"); return
        }
        #expect(tap.code == RunnerFailure.Code.internal && tap.message == "the tap failed: snapshot failed")
        #expect(device.pauses >= 4 && device.taps.isEmpty)
        device.pauses = 0
        guard case .failure(let wait) = engine.wait(request(.id("signIn"), timeout: 0.5)) else {
            Issue.record("met"); return
        }
        #expect(wait.code == RunnerFailure.Code.internal && wait.message == "the wait failed: snapshot failed"
                && device.pauses >= 4)
        // The last look decides: a snapshot that works again at the end gives the ordinary answer.
        device.failSnapshots = false
        device.snapshotsToFail = 2
        guard case .failure(let missing) = engine.tap(request(.id("never"), timeout: 0.5)) else {
            Issue.record("tapped"); return
        }
        #expect(missing.code == RunnerFailure.Code.notFound)
    }

    @Test func theTimeoutIsClamped() {
        let (engine, device) = make()
        _ = engine.tap(request(.id("never"), timeout: 1e9))
        #expect(device.pauses >= 1100 && device.pauses <= 1200)             // 120 s at 0.1 s
        device.pauses = 0
        _ = engine.tap(request(.id("never"), timeout: .nan))
        #expect(device.pauses == 0)
        _ = engine.wait(request(.id("never"), timeout: -5))
        #expect(device.pauses == 0)
    }

    @Test func waitingForAGoneRefAndForAPoint() throws {
        let (engine, _) = make()
        guard case .failure(let unknown) = engine.wait(request(.ref("e9"), timeout: 0.2, gone: true)) else {
            Issue.record("met"); return
        }
        #expect(unknown.code == RunnerFailure.Code.staleRef)                // never issued: unknown, not gone
        guard case .failure(let point) = engine.wait(request(.point(x: 1, y: 2))) else { Issue.record("met"); return }
        #expect(point.code == RunnerFailure.Code.badRequest && point.message.contains("point"))
    }

    @Test func aKnownRefWhoseElementWentIsGone() throws {
        let (engine, device) = make()
        _ = try engine.tree(TreeRequest(bundleId: "b", system: false, all: false)).get()
        device.app = TreeBuilderTests.node(2, frame: Self.screen, [])
        #expect(try engine.wait(request(.ref("e1"), gone: true)).get().element == nil)
    }

    @Test func waitReturnsWhenTheElementAppearsOrGoes() throws {
        let (engine, device) = make()
        #expect(try engine.wait(request(.id("signIn"))).get().element?.identifier == "signIn")
        #expect(device.pauses == 0)
        guard case .failure(let timeout) = engine.wait(request(.id("never"), timeout: 0.5)) else {
            Issue.record("met"); return
        }
        #expect(timeout.code == RunnerFailure.Code.waitTimeout && !timeout.seen.isEmpty)
        #expect(try engine.wait(request(.id("never"), gone: true)).get().element == nil)  // already gone
        guard case .failure(let stays) = engine.wait(request(.id("signIn"), timeout: 0.5, gone: true)) else {
            Issue.record("met"); return
        }
        #expect(stays.code == RunnerFailure.Code.waitTimeout)
        #expect(try engine.wait(request(.id("far"), gone: true)).get().element == nil)    // off screen counts as gone
    }
}

/// Waits for what a sheet, dialog, popover or the app's alert covers.
extension RunnerEngineTests {
    static let sheetReason = "it is behind a sheet, dialog or popover"
    static let sheetNext = "close it first with its own close or cancel button (`xcd ui tree` lists it after the "
        + "covered elements), then retry"

    /// A screen with `behind` on it and a sheet up with `inSheet`, in the order iOS lists them.
    static func sheet(behind: [SnapshotNode], inSheet: [SnapshotNode]) -> SnapshotNode {
        TreeBuilderTests.node(2, label: "SampleApp", frame: screen, [
            TreeBuilderTests.node(4, frame: screen, [
                TreeBuilderTests.node(1, frame: screen, behind),
                TreeBuilderTests.node(1, frame: ScreenRect(x: 8, y: 415, w: 386, h: 459), [
                    TreeBuilderTests.node(1, id: CoverRule.dismissRegion, label: "dismiss popup", frame: screen),
                ] + inSheet),
            ]),
        ])
    }

    /// A sheet over a long list: the list's last row is below the screen, and behind the sheet.
    static let sheetOverList = sheet(behind: [
        TreeBuilderTests.node(9, id: "row1", label: "Row 1", frame: ScreenRect(x: 24, y: 100, w: 354, h: 44)),
        TreeBuilderTests.node(9, id: "row99", label: "Row 99", frame: ScreenRect(x: 24, y: 3600, w: 354, h: 44)),
    ], inSheet: [
        TreeBuilderTests.node(9, id: "closeSheet", label: "Close", frame: ScreenRect(x: 24, y: 600, w: 100, h: 44)),
    ])

    /// A Delete on the screen, behind the sheet, and the sheet's own Delete, below the screen.
    static let deleteOnBothSides = sheet(behind: [
        TreeBuilderTests.node(9, id: "deleteBehind", label: "Delete", frame: ScreenRect(x: 24, y: 300, w: 100, h: 44)),
    ], inSheet: [
        TreeBuilderTests.node(9, id: "deleteInSheet", label: "Delete",
                              frame: ScreenRect(x: 24, y: 3600, w: 100, h: 44)),
    ])

    @Test func aWaitForACoveredElementFailsSayingWhatCoversIt() throws {
        let (engine, device) = make(FakeDevice(app: CoverRuleTests.sheet, system: Self.home))
        guard case .failure(let failure) = engine.wait(request(.id("showSheet"), timeout: 0.5)) else {
            Issue.record("met"); return
        }
        #expect(failure.code == RunnerFailure.Code.waitTimeout && failure.message == "the element did not appear")
        #expect(failure.reason == Self.sheetReason && device.pauses >= 4)
        let mapped = UIRunnerErrors.error(failure, target: "id:showSheet", timeout: .seconds(1))
        #expect(mapped.code == .waitTimeout
                && mapped.message == "id:showSheet did not appear within 1.0s: it is behind a sheet, dialog or popover")
        #expect(mapped.next == Self.sheetNext)
        // The reason crosses the wire the engine answers on.
        let body = try JSONEncoder().encode(request(.id("showSheet"), timeout: 0.2))
        let reply = try JSONDecoder().decode(RunnerReply<ActionResult>.self,
                                             from: engine.handle(path: "/wait", body: body))
        #expect(reply.failure?.reason == Self.sheetReason)
    }

    @Test func aCoveredElementIsNotGone() {
        let (engine, _) = make(FakeDevice(app: CoverRuleTests.sheet, system: Self.home))
        guard case .failure(let failure) = engine.wait(request(.id("showSheet"), timeout: 0.5, gone: true)) else {
            Issue.record("gone"); return
        }
        #expect(failure.code == RunnerFailure.Code.waitTimeout && failure.message == "the element is still on screen")
        #expect(failure.reason == Self.sheetReason)
        let mapped = UIRunnerErrors.error(failure, target: "id:showSheet", timeout: .seconds(1))
        #expect(mapped.message == "id:showSheet is still on screen after 1.0s: it is behind a sheet, dialog or popover")
        #expect(mapped.next == Self.sheetNext)
    }

    // Review Focus 1: scrolling can't help until the sheet closes.
    @Test func aCoveredElementOffScreenIsReportedCovered() {
        let (engine, _) = make(FakeDevice(app: Self.sheetOverList, system: Self.home))
        for gone in [false, true] {
            guard case .failure(let failure) = engine.wait(request(.id("row99"), timeout: 0.3, gone: gone)) else {
                Issue.record("passed, gone: \(gone)"); continue
            }
            #expect(failure.reason == Self.sheetReason, "gone: \(gone)")
        }
        let check = engine.expect(ExpectRequest(target: request(.id("row99"), timeout: 0.3), condition: .enabled))
        guard case .failure(let state) = check else { Issue.record("checked"); return }
        #expect(state.code == RunnerFailure.Code.notFound && state.reason == Self.sheetReason)
    }

    /// The tap half of Review Focus 1: a covered row below the screen is refused for its cover, not for being off the
    /// screen, since scrolling to it would not help.
    @Test func aTapOnACoveredElementOffScreenNamesTheSheet() {
        let (engine, device) = make(FakeDevice(app: Self.sheetOverList, system: Self.home))
        guard case .failure(let refused) = engine.tap(request(.id("row99"), timeout: 0.3)) else {
            Issue.record("tapped"); return
        }
        #expect(refused.code == RunnerFailure.Code.notHittable
                && refused.message == "the element is " + CoverRule.sheetClause)
        let mapped = UIRunnerErrors.error(refused, target: "id:row99", timeout: .seconds(1))
        #expect(mapped.next == Self.sheetNext && !(mapped.message.contains("off screen")))
        #expect(device.events.isEmpty)
    }

    /// `type --into` taps its field first, so a covered field below the screen is refused for its cover, and nothing
    /// is typed.
    @Test func typingIntoACoveredFieldOffScreenNamesTheSheet() {
        let (engine, device) = make(FakeDevice(app: Self.sheetOverList, system: Self.home))
        let scope = ActionScope(bundleId: "dev.xcdev.SampleApp", system: false, timeout: 0.3, tree: false)
        let typing = TypeRequest(scope: scope, text: "milk",
                                 into: ElementQuery(target: .id("row99"), role: nil, index: nil), clear: false,
                                 submit: false)
        guard case .failure(let refused) = engine.enterText(typing) else { Issue.record("typed"); return }
        #expect(refused.code == RunnerFailure.Code.notHittable
                && refused.message == "the element is " + CoverRule.sheetClause)
        #expect(device.events.isEmpty)
    }

    /// For a gone wait, a covered match outranks an uncovered one off the screen: it is there, so the target is not
    /// gone. `--index` picks among the uncovered matches only, so it never reaches the covered one.
    @Test func aCoveredMatchOutranksAnUncoveredOneOffScreenForAGoneWait() throws {
        let (engine, _) = make(FakeDevice(app: Self.deleteOnBothSides, system: Self.home))
        guard case .failure(let failure) = engine.wait(request(.label("Delete"), timeout: 0.3, gone: true)) else {
            Issue.record("gone"); return
        }
        #expect(failure.code == RunnerFailure.Code.waitTimeout && failure.reason == Self.sheetReason)
        guard case .failure(let picked) = engine.wait(request(.label("Delete"), timeout: 0.3, index: 0)) else {
            Issue.record("met"); return
        }
        #expect(picked.reason == Self.farReason)
        #expect(try engine.wait(request(.label("Delete"), timeout: 0.3, gone: true, index: 0)).get().element == nil)
    }

    /// A wait for an element to appear takes the uncovered match off the screen over a covered one, as a tap does, so
    /// both say to scroll to the sheet's own Delete, not to close the sheet and lose what is in it.
    @Test func aPresentWaitTakesTheUncoveredMatchOffScreenAsATapDoes() {
        let (engine, device) = make(FakeDevice(app: Self.deleteOnBothSides, system: Self.home))
        guard case .failure(let wait) = engine.wait(request(.label("Delete"), timeout: 0.3)) else {
            Issue.record("met"); return
        }
        #expect(wait.code == RunnerFailure.Code.waitTimeout && wait.reason == Self.farReason)
        guard case .failure(let tap) = engine.tap(request(.label("Delete"), timeout: 0.3)) else {
            Issue.record("tapped"); return
        }
        for failure in [wait, tap] {
            let mapped = UIRunnerErrors.error(failure, target: "label:Delete", timeout: .seconds(1))
            #expect(mapped.next == UIRunnerErrors.offScreenNext, "\(failure.code)")
        }
        #expect(device.events.isEmpty)
    }

    /// Two uncovered matches on screen are not ambiguous for a wait: it takes the first, as it did before covers were
    /// set aside. `--index` counts the uncovered matches, as a tap's does.
    @Test func waitsStillTakeTheFirstUncoveredMatch() throws {
        let app = EngineActionsTests.sheetApp([EngineActionsTests.sheetClose, EngineActionsTests.secondSheetClose])
        let (engine, _) = make(FakeDevice(app: app, system: Self.home))
        #expect(try engine.wait(request(.label("Close"))).get().element?.identifier == "closeSheet")
        #expect(try engine.wait(request(.label("Close"), index: 1)).get().element?.identifier == "closeSheetTwo")
    }

    /// An element with no size is not on screen, though its centre may be: the wait does not say the centre is off.
    @Test func aWaitForAnElementWithNoSizeOnScreenGivesNoReason() {
        let app = TreeBuilderTests.node(2, label: "SampleApp", frame: Self.screen, [
            TreeBuilderTests.node(9, id: "flat", frame: ScreenRect(x: 24, y: 100, w: 100, h: 0)),
        ])
        let (engine, _) = make(FakeDevice(app: app, system: Self.home))
        guard case .failure(let failure) = engine.wait(request(.id("flat"), timeout: 0.3)) else {
            Issue.record("met"); return
        }
        #expect(failure.message == "the element did not appear" && failure.reason == nil)
    }
}
