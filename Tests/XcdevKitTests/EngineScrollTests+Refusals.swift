import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What a scroll-to refuses or waits out: a covered list, a ref or a point, an `--in` that matches nothing, and a
/// system alert; and its route.
extension EngineScrollTests {
    /// A sheet up over `bigList`, in the order iOS lists it: the list, the dismiss region, then the sheet.
    static let sheet = EngineActionsTests.node(1, ScreenRect(x: 8, y: 415, w: 386, h: 459), [
        EngineActionsTests.node(1, id: CoverRule.dismissRegion, label: "dismiss popup", screen),
        EngineActionsTests.node(9, id: "closeSheet", label: "Close", ScreenRect(x: 24, y: 600, w: 100, h: 44)),
    ])

    @Test func aCoveredListIsRefusedWithTheCoversWords() {
        let (engine, device) = make(Self.bigList(extra: Self.bars + [Self.sheet]))
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 150"), timeout: 0.3)) else {
            Issue.record("found"); return
        }
        #expect(failure.code == RunnerFailure.Code.notHittable)
        #expect(failure.message == "the element is " + CoverRule.sheetClause && failure.scroll == nil)
        #expect(device.drags.isEmpty)
    }

    @Test func aCoveredTargetIsRefusedWithTheCoversWords() {
        let (engine, device) = make(Self.bigList(extra: Self.bars + [Self.sheet]))
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 2"), timeout: 0.3)) else {
            Issue.record("found"); return
        }
        #expect(failure.code == RunnerFailure.Code.notHittable)
        #expect(failure.message == "the element is " + CoverRule.sheetClause)
        #expect(failure.frame == ScreenRect(x: 16, y: 272, w: 370, h: 52) && device.drags.isEmpty)
    }

    @Test func aRefOrAPointIsRefused() {
        let (engine, device) = make(Self.bigList())
        let refused = [
            request(.ref("e3")), request(.point(x: 10, y: 10)),
            request(.label("Item 9"), within: .ref("e3")), request(.label("Item 9"), within: .point(x: 10, y: 10)),
        ]
        for scroll in refused {
            guard case .failure(let failure) = engine.scrollTo(scroll) else { Issue.record("scrolled"); continue }
            #expect(failure.code == RunnerFailure.Code.badRequest, "\(scroll)")
        }
        #expect(device.snapshots == 0 && device.drags.isEmpty)
    }

    @Test func anInThatMatchesNothingIsNotFound() {
        let (engine, device) = make(Self.bigList())
        let scroll = request(.label("Item 150"), within: .id("nowhere"), timeout: 0.5)
        guard case .failure(let failure) = engine.scrollTo(scroll) else { Issue.record("found"); return }
        #expect(failure.code == RunnerFailure.Code.notFound && failure.scroll == nil)
        #expect(device.drags.isEmpty && device.pauses >= 4)
    }

    /// The alert comes up after the first drag and stays: the step waits for it on the same clock as its drags, then
    /// fails as a tap behind it does.
    @Test func anAlertMidScrollWaitsOnTheSameClock() {
        let list = Self.bigList()
        list.onDrag = { number, device in
            if number == 1 { device.alert = RunnerEngineTests.alert }
        }
        let (engine, device) = make(list)
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 150"), timeout: 2)) else {
            Issue.record("found"); return
        }
        #expect(failure.code == RunnerFailure.Code.notHittable && failure.message == RunnerEngine.behindAlert)
        #expect(failure.scroll == nil && device.drags.count == 1)
        #expect(device.clock > 1.8 && device.clock <= 2 + 1e-9 && device.pauses > 10)
    }

    /// A success, and a failure that carries its stop: `--in` names the navigation bar, where there is no list.
    @Test func theRequestRoundTripsThroughTheScrollPath() throws {
        #expect(RunnerProtocol.scrollPath == "/scroll")
        for scroll in [request(.label("Item 20")), request(.label("Item 150"), within: .id("Lists"))] {
            let (direct, _) = make(Self.bigList())
            let (routed, _) = make(Self.bigList())
            let reply = try JSONDecoder().decode(
                RunnerReply<ActionResult>.self,
                from: routed.handle(path: RunnerProtocol.scrollPath, body: try JSONEncoder().encode(scroll)))
            switch direct.scrollTo(scroll) {
            case .success(let result): #expect(reply.result == result && result.drags == 2)
            case .failure(let failure): #expect(reply.failure == failure && failure.scroll != nil)
            }
        }
    }
}
