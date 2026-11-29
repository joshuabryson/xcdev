import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// xcd's fold logic over a foldable backend, with a clock that moves only when the driver pauses.
@Suite struct FoldDriverTests {
    /// A clock that starts at 100 and moves by each pause.
    private final class Clock {
        var time = 100.0
        var moved: Double { time - 100 }
    }

    private func driver(_ fake: FakeFoldable, _ clock: Clock = Clock()) -> FoldDriver {
        FoldDriver(backend: fake, now: { clock.time }, pause: { clock.time += $0 })
    }

    @Test func aStateReadSendsNothing() throws {
        let fake = FakeFoldable(angles: [0], displays: [.cover])
        let state = try driver(fake).state()
        #expect(state == FoldState(degrees: 0, display: .cover, orientation: nil))
        #expect(state.posture == .closed)
        #expect(fake.sent.isEmpty)
    }

    @Test func alreadyThereSendsNothing() throws {
        let fake = FakeFoldable(angles: [178.4], displays: [.inner])
        let verdict = try driver(fake).fold(to: 180)
        #expect(verdict.already && verdict.verified)
        #expect(fake.sent.isEmpty)
    }

    @Test func openIsSentOnceAndVerifiedWhenTheAngleAndTheDisplayAgree() throws {
        let fake = FakeFoldable(angles: [0, 40, 120, 180], displays: [.cover, .inner])
        let verdict = try driver(fake).fold(to: 180)
        #expect(fake.sent == [180])
        #expect(verdict.verified && !verdict.already)
        #expect(verdict.state.degrees == 180 && verdict.state.display == .inner)
    }

    @Test func aHalfFoldThatRestsPastNinetyIsVerified() throws {
        let fake = FakeFoldable(angles: [180, 94.62], displays: [.inner])
        let verdict = try driver(fake).fold(to: 90)
        #expect(verdict.verified)
        #expect(verdict.state.degrees == 94.62 && verdict.state.posture == .half)
    }

    @Test func theRightAngleWithTheCoverStillLitKeepsWaiting() throws {
        let fake = FakeFoldable(angles: [180], displays: Array(repeating: .cover, count: 10) + [.inner])
        let clock = Clock()
        let verdict = try driver(fake, clock).fold(to: 180)
        #expect(verdict.verified && verdict.state.display == .inner)
        #expect(clock.moved < 5)
    }

    @Test func anAngleThatRestsOutsideTheToleranceIsUnverifiedWithTheAngleShown() throws {
        let fake = FakeFoldable(angles: [90, 127], displays: [.inner])
        let clock = Clock()
        let verdict = try driver(fake, clock).fold(to: 120)
        #expect(!verdict.verified && !verdict.already)
        #expect(verdict.state.degrees == 127)
        #expect(fake.sent == [120])
        #expect(clock.moved >= 5)
    }

    @Test func anAngleThatArrivesOnlyOnTheReadAfterTheDeadlineIsVerified() throws {
        // Reads: the state, then two polls (the clock jumps past the deadline at the first pause), then the final one.
        let fake = FakeFoldable(angles: [0, 0, 0, 180], displays: [.inner])
        let clock = Clock()
        let late = FoldDriver(backend: fake, now: { clock.time }, pause: { _ in clock.time += FoldDriver.timeout })
        let verdict = try late.fold(to: 180)
        #expect(verdict.verified && !verdict.already)
        #expect(verdict.state.degrees == 180)
    }

    @Test func aDisplayThatNeverAgreesIsFoldNotShown() {
        let fake = FakeFoldable(angles: [0], displays: [.cover])
        let clock = Clock()
        #expect(throws: FoldNotShown(requested: 180,
                                     seen: FoldState(degrees: 0, display: .cover, orientation: nil))) {
            try driver(fake, clock).fold(to: 180)
        }
        #expect(clock.moved >= 5)
    }

    @Test(arguments: [(FoldDisplay.cover, 0.0, true), (.inner, 0, false), (.inner, 90, true), (.cover, 90, false),
                      (.cover, 60, true), (.inner, 60, true), (.cover, 180, false),
    ])
    func theDisplayRule(display: FoldDisplay, requested: Double, agrees: Bool) {
        #expect(FoldDriver.displayAgrees(display, requested: requested) == agrees)
    }

    @Test func withoutAnActiveDisplayTheSideComesFromTheAngle() throws {
        #expect(try driver(FakeFoldable(angles: [84.9], displays: [nil])).state().display == .cover)
        #expect(try driver(FakeFoldable(angles: [85], displays: [nil])).state().display == .inner)
    }

    @Test func aBackendErrorIsThrownAsIs() {
        let failure = BackendError(kind: .failed, step: "hinge", message: "no")
        let fake = FakeFoldable(angles: [0], displays: [.cover])
        fake.fail("hinge", with: failure)
        #expect(throws: failure) { try driver(fake).fold(to: 180) }
        #expect(fake.calls == ["hinge angle", "describe", "orientation", "hinge"])
    }

    @Test func anOrientationThatCannotBeReadIsLeftOut() throws {
        let failure = BackendError(kind: .deadline, step: "orientation", message: "late")
        let read = FakeFoldable(angles: [0], displays: [.cover], orientation: .portrait)
        read.fail("orientation", with: failure)
        #expect(try driver(read).state().orientation == nil)

        let fold = FakeFoldable(angles: [0, 180], displays: [.cover, .inner], orientation: .portrait)
        fold.fail("orientation", with: failure)
        fold.fail("orientation", with: failure)
        let verdict = try driver(fold).fold(to: 180)
        #expect(verdict.verified && verdict.state.orientation == nil)
    }
}
