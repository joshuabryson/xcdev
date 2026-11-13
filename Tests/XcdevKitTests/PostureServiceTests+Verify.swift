import Foundation
import Synchronization
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension PostureServiceTests {
    /// SpringBoard logs its own angle, not the one sent: 120° from closed is 118.3°. That is within 3°, so it is
    /// verified, and the report gives the angle the simulator shows.
    @Test func anAngleTheSimulatorRoundsIsVerifiedWithTheAngleItShows() async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:33:20.000", "0.0", "fullyClosed"),
                               after: "devicectl-displays-open.json",
                               afterLines: line("2026-10-17 20:00:01.000", "118.3", "partiallyOpen"))
        let report = try await service.fold(FoldOptions(degrees: 120), in: &ctx)
        #expect(report.verified && report.posture == "half" && report.angle == 118.3)
        #expect(report.text.hasPrefix("posture: half (118°)  display: inner"))
    }

    /// iOS 27.2 leaves the hinge 2.6° past a half fold: from open SpringBoard's last line says 87.4°, which is the
    /// half fold, verified with the angle shown. The angles and states are an iOS 27.2 Duo clone's, 2026-11-11.
    @Test func aHalfFoldThatStopsPastNinetyDegreesIsVerified() async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        let lines = line("2026-10-17 20:00:01.000", "174.0", "partiallyOpen+toClosed")
            + line("2026-10-17 20:00:01.900", "87.4", "partiallyOpen+foldAvoidance")
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:40:00.000", "180.0", "openFlat"),
                               after: "devicectl-displays-open.json",
                               afterLines: lines, from: "devicectl-displays-open.json")
        let report = try await service.fold(FoldOptions(posture: .half), in: &ctx)
        #expect(route.applied.withLock { $0 } == [.hinge(degrees: 90)])
        #expect(report.verified && report.posture == "half" && report.angle == 87.4)
        #expect(report.text.hasPrefix("posture: half (87°)  display: inner"))
    }

    /// devicectl can say the cover is on for seconds after SpringBoard has completed the switch to the inner display:
    /// a `COMPLETED:` line newer than the send stands for it. On an iOS 27.2 Duo clone, 2026-11-11, devicectl still
    /// said cover 3.6 s after this switch.
    @Test func aCompletedSwitchAfterTheSendVerifiesOpenWhileDevicectlStillSaysCover() async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        let lines = line("2026-10-17 20:00:01.000", "12.3", "closed+toOpen")
            + completed("2026-10-17 20:00:01.600", ".cover:aux .inner:pri", "180.0", "openFlat")
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:33:20.000", "0.0", "fullyClosed"),
                               after: "devicectl-displays-closed.json", afterLines: lines)
        let report = try await service.fold(FoldOptions(posture: .open), in: &ctx)
        #expect(report.verified && report.posture == "open" && report.angle == 180 && report.display == "inner",
                "\(report.text)")
    }

    /// Only a switch completed after the send counts: an older one says nothing about this request.
    @Test func aCompletedSwitchFromBeforeTheSendDoesNotVerify() async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:33:20.000", "0.0", "fullyClosed"),
                               after: "devicectl-displays-closed.json",
                               afterLines: completed("2026-10-17 18:50:00.000", ".cover:aux .inner:pri", "180.0",
                                                     "openFlat"))
        let error = await #expect(throws: XcdError.self) {
            try await service.fold(FoldOptions(posture: .open), in: &ctx)
        }
        #expect(error?.code == .postureFailed && error?.details == ["seen: display cover, screen portrait"])
    }

    /// From open, the cover comes on after the send and no line follows: that proves 0°, and no other angle.
    @Test(arguments: [(FoldOptions(posture: .closed), true), (FoldOptions(degrees: 30), false)])
    func theCoverWithoutALineVerifiesOnlyZeroDegrees(options: FoldOptions, verified: Bool) async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:40:00.000", "180.0", "openFlat"),
                               after: "devicectl-displays-closed.json",
                               afterLines: "", from: "devicectl-displays-open.json")
        let request = try #require(options.request)
        let report = try await service.fold(options, in: &ctx)
        #expect(route.applied.withLock { $0 } == [request])
        #expect(report.verified == verified)
        #expect(report.text.hasPrefix("posture: closed  display: cover  orientation: portrait  route: direct"))
    }

    /// A hinge request turns nothing, so `closed` from open reports the orientation of the read before the send (the
    /// boot's last update, landscape-left), not devicectl's word, which is the closed Home Screen's and stays
    /// portrait. 0° from the inner display reads no log, so there is no newer update to take.
    @Test func closedReportsTheOrientationOfTheReadBeforeTheSendNotTheScreens() async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        let before = line("2026-10-17 18:40:00.000", "180.0", "openFlat")
            + update("2026-10-17 18:41:00.000", "landscapeLeft")
        try stubBeforeAndAfter(route, before: before, after: "devicectl-displays-closed.json", afterLines: "",
                               from: "devicectl-displays-open.json")
        let report = try await service.fold(FoldOptions(posture: .closed), in: &ctx)
        #expect(route.applied.withLock { $0 } == [.hinge(degrees: 0)])
        #expect(report.verified && report.posture == "closed" && report.orientation == "landscape-left")
    }

    /// `open` from closed: an update newer than the send names the orientation; without one the read before the send
    /// does, while devicectl's open word (`landscapeRight`, the quarter-turned screen) would map to portrait.
    @Test(arguments: [("", "landscape-left"), ("portrait", "portrait")])
    func openTakesTheUpdateAfterTheSendElseTheOrientationOfTheReadBefore(word: String,
                                                                         orientation: String) async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        let opened = line("2026-10-17 20:00:01.000", "180.0", "openFlat")
            + (word.isEmpty ? "" : update("2026-10-17 20:00:01.500", word))
        let before = line("2026-10-17 18:33:20.000", "0.0", "fullyClosed")
            + update("2026-10-17 18:34:00.000", "landscapeLeft")
        try stubBeforeAndAfter(route, before: before, after: "devicectl-displays-open.json", afterLines: opened)
        let report = try await service.fold(FoldOptions(posture: .open), in: &ctx)
        #expect(report.verified && report.posture == "open" && report.orientation == orientation)
    }

    /// The cover stays on up to 85°, so a cover that was already on proves nothing about 0°: from
    /// 61.7° `closed` is sent, and only a hinge line within 1° of 0° newer than the send verifies it; none is
    /// `verified: false`, not `posture_failed`, since the display cannot disagree.
    @Test(arguments: [("", false), ("0.0", true)])
    func aCoverThatWasAlreadyOnVerifiesZeroDegreesOnlyByItsLine(degrees: String, verified: Bool) async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:33:20.000", "61.7", "closed"),
                               after: "devicectl-displays-closed.json",
                               afterLines: degrees.isEmpty
                                   ? "" : line("2026-10-17 20:00:01.000", degrees, "fullyClosed"))
        let report = try await service.fold(FoldOptions(posture: .closed), in: &ctx)
        #expect(route.applied.withLock { $0 } == [.hinge(degrees: 0)])
        #expect(report.verified == verified && report.display == "cover" && report.angle == (verified ? 0 : nil))
    }

    /// Below 90° either display may be on, since the Duo swaps displays at 85°: the line decides.
    @Test func aSmallAngleOnTheInnerDisplayIsVerifiedByItsLine() async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:33:20.000", "0.0", "fullyClosed"),
                               after: "devicectl-displays-open.json",
                               afterLines: line("2026-10-17 20:00:01.000", "30.0", "partiallyOpen"))
        let report = try await service.fold(FoldOptions(degrees: 30), in: &ctx)
        #expect(report.verified && report.angle == 30 && report.display == "inner")
    }

    /// At 60° the Duo keeps the cover on, and SpringBoard's line says 61.7° `closed`: the display agrees and the line
    /// is within 3°, so it is verified. At 50° the same line is not, so it is unverified rather than `posture_failed`.
    @Test(arguments: [(60.0, true), (50.0, false)])
    func anAngleOnTheCoverIsVerifiedByItsLineAndNeverPostureFailed(degrees: Double, verified: Bool) async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:33:20.000", "0.0", "fullyClosed"),
                               after: "devicectl-displays-closed.json",
                               afterLines: line("2026-10-17 20:00:01.000", "61.7", "closed"))
        let report = try await service.fold(FoldOptions(degrees: degrees), in: &ctx)
        #expect(route.applied.withLock { $0 } == [.hinge(degrees: degrees)])
        #expect(report.verified == verified && report.display == "cover" && report.angle == 61.7)
    }

    /// The hinge's display rule: the cover at 0°, the inner display from 90°, either one between.
    @Test func theDisplayRuleFollowsTheDuosSwapAt85Degrees() {
        let cover = DisplaysRead(innerActive: false, deviceOrientation: "portrait")
        let inner = DisplaysRead(innerActive: true, deviceOrientation: "landscapeRight")
        #expect(PostureReader.displaysAgree(.hinge(degrees: 0), cover)
                && !PostureReader.displaysAgree(.hinge(degrees: 0), inner))
        #expect(PostureReader.displaysAgree(.hinge(degrees: 89), cover)
                && PostureReader.displaysAgree(.hinge(degrees: 89), inner))
        #expect(!PostureReader.displaysAgree(.hinge(degrees: 90), cover)
                && PostureReader.displaysAgree(.hinge(degrees: 90), inner))
    }

    /// The cover alone suffices for 0° only when the inner display was active before the send; never
    /// for another angle or a turn.
    @Test func theCoverSufficesForZeroDegreesOnlyWhenTheInnerDisplayWasActiveBefore() {
        let fromOpen = PostureState(innerActive: true, degrees: 180, posture: .open)
        let fromCover = PostureState(innerActive: false, degrees: 61.7)
        #expect(PostureReader.displaysSuffice(PostureChange(.hinge(degrees: 0), from: fromOpen)))
        #expect(!PostureReader.displaysSuffice(PostureChange(.hinge(degrees: 0), from: fromCover)))
        #expect(!PostureReader.displaysSuffice(PostureChange(.hinge(degrees: 30), from: fromOpen)))
        #expect(!PostureReader.displaysSuffice(PostureChange(.orientation(.portrait), from: fromOpen)))
    }

    /// A line newer than the send verifies `open` only within 3° of 180°; the inner display is on in every case, and
    /// the report gives the line's angle either way.
    @Test(arguments: [(177.0, true), (176.0, false), (90.0, false)])
    func aLineVerifiesOpenOnlyWithinThreeDegrees(degrees: Double, verified: Bool) async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:33:20.000", "0.0", "fullyClosed"),
                               after: "devicectl-displays-open.json",
                               afterLines: line("2026-10-17 20:00:01.000", String(degrees),
                                                Posture.nearest(degrees).springBoardState))
        let report = try await service.fold(FoldOptions(posture: .open), in: &ctx)
        #expect(report.verified == verified && report.display == "inner" && report.angle == degrees)
    }
}
