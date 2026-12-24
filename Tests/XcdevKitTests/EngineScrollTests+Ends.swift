import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// How a scroll-to ends without its element: the list ended, never moved, is not there, or the element is behind,
/// or the time ran out.
extension EngineScrollTests {
    @Test func theListEndingFailsWithTheDragCount() {
        let list = Self.bigList()
        let (engine, device) = make(list)
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 999"))) else {
            Issue.record("found"); return
        }
        #expect(failure.code == RunnerFailure.Code.notFound)
        #expect(failure.scroll == ScrollStop(kind: .ended, drags: device.drags.count))
        #expect(list.moves.suffix(2) == [0, 0] && list.moves.dropLast(2).allSatisfy { $0 > 0 })
        #expect(list.offset == list.maxOffset)
        #expect(device.snapshots == device.drags.count + 1, "one look before each drag and one after the last")
    }

    @Test func oneDragThatMovesNothingIsNotTheEnd() throws {
        let list = Self.bigList(stillDrags: [3])
        let (engine, _) = make(list)
        let result = try engine.scrollTo(request(.label("Item 150"))).get()
        #expect(result.element?.label == "Item 150" && list.moves[2] == 0)
    }

    /// At offset 43.4 the first drag, a full one, leaves `Item 19`'s centre 5 pt past the band's edge, so the next is
    /// aimed: 45 pt, which this list refuses, as a control under a finger that rests still at touchdown keeps the
    /// touch. The drag after it is a full one, not the same short drag again.
    @Test func aShortDragThatMovesNothingIsFollowedByAFullOne() throws {
        let list = Self.bigList(offset: 43.4)
        list.stillBelow = 55
        let (engine, device) = make(list)
        let result = try engine.scrollTo(request(.label("Item 19"))).get()
        #expect(result.element?.label == "Item 19" && result.drags == 3 && list.moves[1] == 0)
        let full = 0.6 * Self.bandLength + 20
        let lengths = device.drags.map(Self.length)
        #expect(lengths.count == 3, "\(lengths)")
        for (length, wanted) in zip(lengths, [full, 45, full]) {
            #expect(abs(length - wanted) < 1e-6, "\(lengths)")
        }
    }

    /// The same refused short drag, then a full one that moves nothing either: two still drags in a row still end
    /// the list.
    @Test func aStillShortDragAndAStillFullOneEndTheList() throws {
        let list = Self.bigList(offset: 43.4, stillDrags: [3])
        list.stillBelow = 55
        let (engine, device) = make(list)
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 19"))) else {
            Issue.record("found"); return
        }
        #expect(failure.scroll == ScrollStop(kind: .ended, drags: 3) && list.moves.suffix(2) == [0, 0])
        let last = try #require(device.drags.last)
        #expect(abs(Self.length(last) - (0.6 * Self.bandLength + 20)) < 1e-6)
    }

    @Test func aListThatDoesNotMoveFailsAfterTwoDrags() {
        let (engine, device) = make(Self.bigList(rows: Self.items(5)))
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 9"))) else {
            Issue.record("found"); return
        }
        #expect(failure.code == RunnerFailure.Code.notFound)
        #expect(failure.scroll == ScrollStop(kind: .stuck, drags: 2) && device.drags.count == 2)
    }

    @Test func noScrollAreaUnderTheStartFailsAtOnce() {
        let device = FakeDevice(app: RunnerEngineTests.appWithoutKeyboard, system: RunnerEngineTests.home)
        let engine = RunnerEngine(device: device)
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 9"))) else {
            Issue.record("found"); return
        }
        #expect(failure.code == RunnerFailure.Code.notFound)
        #expect(failure.scroll == ScrollStop(kind: .noList, drags: 0))
        #expect(device.drags.isEmpty && device.pauses == 0)
    }

    /// At offset 140, `Item 3` crosses the list's top edge, so it is built, with its centre above the band.
    @Test func anElementOnTheOtherSideFailsAtOnce() {
        let list = Self.bigList(offset: 140)
        #expect(list.rowFrame(2).midY < Self.band.lowerBound)
        let (engine, device) = make(list)
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 3"))) else {
            Issue.record("found"); return
        }
        #expect(failure.code == RunnerFailure.Code.notFound)
        #expect(failure.scroll == ScrollStop(kind: .otherSide, drags: 0))
        #expect(device.drags.isEmpty && device.pauses == 0)
    }

    /// Each drag takes 0.3 s and its slow finish 0.15 s on the device's clock, and a look waits 0.1 s: one second
    /// holds two drags.
    @Test func theTimeLimitEndsTheStepWithTheDragCount() {
        let (engine, device) = make(Self.bigList())
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 150"), timeout: 1)) else {
            Issue.record("found"); return
        }
        #expect(failure.code == RunnerFailure.Code.waitTimeout)
        #expect(failure.scroll == ScrollStop(kind: .timedOut, drags: device.drags.count) && device.drags.count == 2)
        #expect(device.snapshots == 3, "a look after each drag, the last one after the time ran out")
    }

    /// The second drag, the aimed one that brings `Item 20` in, ends at 1.0 s, as the time runs out: one last look
    /// sees the element there, and the step passes.
    @Test func theDragTheTimeRunsOutOnIsLookedAt() throws {
        let (engine, device) = make(Self.bigList())
        let result = try engine.scrollTo(request(.label("Item 20"), timeout: 1)).get()
        #expect(result.element?.label == "Item 20" && result.drags == 2 && device.drags.count == 2)
        // 0.45 s a drag and 0.1 s between looks add up to 1 s less a rounding error.
        #expect(Self.band.contains(try Self.centre(result).y) && (999...1000).contains(result.ms), "\(result.ms) ms")
    }

    /// The time runs out on the first drag, which builds `Item 20` past the band's edge: the last look keeps the stop
    /// rule, so the time-out stands.
    @Test func theLastLookKeepsTheStopRule() {
        let (engine, _) = make(Self.bigList())
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 20"), timeout: 0.5)) else {
            Issue.record("found"); return
        }
        #expect(failure.scroll == ScrollStop(kind: .timedOut, drags: 1))
    }

    /// The connection is lost during the second drag, as the time runs out: the last look can't be trusted, so the
    /// time-out stands.
    @Test func theTimeOutStandsWhenTheConnectionIsLost() {
        let list = Self.bigList()
        list.onDrag = { number, device in
            if number == 2 { device.connectionLost = true }
        }
        let (engine, _) = make(list)
        guard case .failure(let failure) = engine.scrollTo(request(.label("Item 20"), timeout: 1)) else {
            Issue.record("found"); return
        }
        #expect(failure.scroll == ScrollStop(kind: .timedOut, drags: 2))
    }

    /// A system alert comes up during the second drag, as the time runs out. Like every look, the last one passes
    /// nothing while it is up, not even the alert's own button.
    @Test func theLastLookPassesNothingBehindAnAlert() {
        let list = Self.bigList()
        list.onDrag = { number, device in
            if number == 2 { device.alert = RunnerEngineTests.alert }
        }
        let (engine, _) = make(list)
        guard case .failure(let failure) = engine.scrollTo(request(.label("Allow"), timeout: 1)) else {
            Issue.record("found"); return
        }
        #expect(failure.scroll == ScrollStop(kind: .timedOut, drags: 2))
    }
}
