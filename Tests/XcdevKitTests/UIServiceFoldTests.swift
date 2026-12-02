import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd sim fold` through the clone's idb companion: the hinge check before anything starts, the clone's lock, the
/// restart rule the `ui` commands have, and what a fold that fails says.
@Suite struct UIServiceFoldTests {
    static let yaml = """
    version: 1
    project: App.xcodeproj
    defaultDevice: duo
    devices:
      duo: { type: "iPhone Duo" }
      iphone: { type: "iPhone 18 Pro" }
    """
    static let gone = RPCError(code: .unavailable, message: "the socket closed")

    /// The Duo as its companion shows it: closed, with the cover lit, until a hinge event opens it flat on the inner
    /// display. `hid` throws `hidError` instead when one is given, and the Duo then stays closed.
    static func duo(hidError: RPCError? = nil) throws -> ScriptedCompanion {
        let opened = Shared(false)
        return try ScriptedCompanion("duo-closed", afterInput: hidError == nil ? "duo-open" : nil) { call in
            switch call {
            case .hid:
                if let hidError { return .failure(hidError) }
                opened.set(true)
                return nil
            case .hingeAngle:
                return .angle(opened.value ? 180 : 0)
            default:
                return nil
            }
        }
    }

    static func rig(_ companions: [any CompanionCalls]) throws -> SimulatorUIRig {
        try SimulatorUIRig(companions, yaml: yaml, catalog: SimulatorUIRig.duoCatalog)
    }

    /// The one stream a fold sends: the hinge event alone.
    static func hinge(_ degrees: Double) -> [Idb_HIDEvent] {
        [Idb_HIDEvent.with { $0.hinge = .with { $0.angle = degrees } }]
    }

    /// The `log:` line of the duo clone's companion.
    static func companionLog(_ rig: SimulatorUIRig) throws -> String {
        let udid = try #require(rig.ctx.state.devices["duo"]?.udid)
        return "log: " + DeviceFiles(udid: udid, globalPaths: rig.service.companions.globalPaths).companionLog
    }

    /// What `fold` throws.
    static func foldError(_ options: FoldOptions, _ rig: SimulatorUIRig) async -> XcdError? {
        await #expect(throws: XcdError.self) { _ = try await rig.service.fold(options, in: &rig.ctx) }
    }

    @Test func foldWithNoArgumentReportsAndSendsNothing() async throws {
        let companion = try Self.duo()
        let rig = try Self.rig([companion])
        defer { rig.remove() }
        let report = try await rig.service.fold(FoldOptions(), in: &rig.ctx)
        #expect(report.posture == "closed" && report.angle == 0 && report.display == "cover")
        #expect(report.route == nil && report.verified && !report.already)
        #expect(report.device == "duo" && report.udid == rig.ctx.state.devices["duo"]?.udid)
        #expect(report.text == "posture: closed (0°)  display: cover  orientation: portrait")
        #expect(companion.hidStreams.isEmpty && rig.detached.starts.count == 1)
    }

    @Test func openIsSentThroughTheCompanionAndVerified() async throws {
        let companion = try Self.duo()
        let rig = try Self.rig([companion])
        defer { rig.remove() }
        let report = try await rig.service.fold(FoldOptions(posture: .open), in: &rig.ctx)
        #expect(report.posture == "open" && report.angle == 180 && report.display == "inner")
        #expect(report.route == "direct" && report.verified && !report.already)
        #expect(report.text == "posture: open (180°)  display: inner  orientation: portrait  route: direct")
        #expect(companion.hidStreams == [Self.hinge(180)])
    }

    /// A second open finds the Duo open on the companion the first one started, so nothing is sent and no route named.
    @Test func aFoldThatIsAlreadyThereSendsNothing() async throws {
        let companion = try Self.duo()
        let rig = try Self.rig([companion])
        defer { rig.remove() }
        _ = try await rig.service.fold(FoldOptions(posture: .open), in: &rig.ctx)
        let report = try await rig.service.fold(FoldOptions(posture: .open), in: &rig.ctx)
        #expect(report.already && report.verified && report.route == nil && report.angle == 180)
        #expect(report.text.hasSuffix("orientation: portrait  (already there, nothing sent)"))
        #expect(companion.hidStreams.count == 1 && rig.detached.starts.count == 1)
    }

    /// The simulator not knowing its orientation, or not answering for it, leaves it out of the report.
    @Test func anOrientationThatCannotBeReadIsLeftOut() async throws {
        let companion = try ScriptedCompanion("duo-closed") { call in
            switch call {
            case .hingeAngle: return .angle(0)
            case .getOrientation: return .failure(RPCError(code: .internalError, message: "no orientation"))
            default: return nil
            }
        }
        let rig = try Self.rig([companion])
        defer { rig.remove() }
        let report = try await rig.service.fold(FoldOptions(), in: &rig.ctx)
        #expect(report.orientation == nil && report.text == "posture: closed (0°)  display: cover")
    }

    /// What a screenshot or recording of a foldable captures: the display it shows, read as a fold with no argument
    /// reads it, with nothing sent.
    @Test func theShownDisplayIsReadWithNothingSent() async throws {
        let companion = try Self.duo()
        let rig = try Self.rig([companion])
        defer { rig.remove() }
        #expect(try await rig.service.foldDisplay(device: nil, in: &rig.ctx) == .cover)
        #expect(companion.hidStreams.isEmpty)
        _ = try await rig.service.fold(FoldOptions(posture: .open), in: &rig.ctx)
        #expect(try await rig.service.foldDisplay(device: "duo", in: &rig.ctx) == .inner)
        #expect(companion.hidStreams.count == 1 && rig.detached.starts.count == 1)
    }

    @Test func theShownDisplayIsNotReadWhileAUICommandRuns() async throws {
        let companion = try Self.duo()
        let rig = try Self.rig([companion])
        defer { rig.remove() }
        let clone = try await rig.service.provisioner.ensure("duo", in: &rig.ctx)
        let lock = DeviceFiles(udid: clone.udid, globalPaths: rig.service.companions.globalPaths).uiLock
        let error = try await FileLock.withLock(at: lock) {
            await #expect(throws: XcdError.self) { _ = try await rig.service.foldDisplay(device: nil, in: &rig.ctx) }
        }
        #expect(error?.code == UIService.busy.code && error?.message == UIService.busy.message)
        #expect(companion.calls.isEmpty)
    }

    @Test func aDeviceWithoutAHingeIsRefusedBeforeAnythingStarts() async throws {
        let companion = try Self.duo()
        let rig = try Self.rig([companion])
        defer { rig.remove() }
        let alone = await Self.foldError(FoldOptions(device: "iphone"), rig)
        #expect(alone?.code == .platformUnsupported && alone?.message == "device 'iphone' (iPhone 18 Pro) has no hinge")
        #expect(alone?.next == "add a foldable under `devices:` in .xcdev.yml, "
            + "e.g. `duo: { type: \"iPhone Duo\", runtime: \"27.1\" }`")
        // Making the duo's clone boots nothing, and lets the hint name it.
        _ = try await rig.service.provisioner.ensure("duo", in: &rig.ctx)
        let error = await Self.foldError(FoldOptions(device: "iphone"), rig)
        #expect(error?.code == .platformUnsupported && error?.next == "pass --device duo")
        #expect(!rig.worktree.runner.commandLines.contains { $0.contains("simctl boot") })
        #expect(rig.detached.starts.isEmpty && companion.calls.isEmpty)
    }

    @Test func aFoldWhileAUICommandRunsIsRefused() async throws {
        let companion = try Self.duo()
        let rig = try Self.rig([companion])
        defer { rig.remove() }
        let clone = try await rig.service.provisioner.ensure("duo", in: &rig.ctx)
        let lock = DeviceFiles(udid: clone.udid, globalPaths: rig.service.companions.globalPaths).uiLock
        let error = try await FileLock.withLock(at: lock) {
            await Self.foldError(FoldOptions(posture: .open), rig)
        }
        #expect(error?.code == UIService.busy.code && error?.message == UIService.busy.message
                && error?.next == UIService.busy.next)
        #expect(companion.calls.isEmpty && rig.detached.starts.isEmpty)
    }

    /// The hinge request is an absolute angle, so sending it once more on a new companion ends where one send does.
    @Test func aFoldIsResentOnceOnANewCompanion() async throws {
        let lost = try Self.duo(hidError: Self.gone)
        let fresh = try Self.duo()
        let rig = try Self.rig([lost, fresh])
        defer { rig.remove() }
        let report = try await rig.service.fold(FoldOptions(posture: .open), in: &rig.ctx)
        #expect(report.verified && report.angle == 180 && report.display == "inner" && report.route == "direct")
        #expect(rig.detached.starts.count == 2)
        #expect(lost.hidStreams == [Self.hinge(180)] && fresh.hidStreams == [Self.hinge(180)])
    }

    @Test func aSecondLossDuringAFoldIsRunnerFailed() async throws {
        let (first, second) = (try Self.duo(hidError: Self.gone), try Self.duo(hidError: Self.gone))
        let rig = try Self.rig([first, second])
        defer { rig.remove() }
        let error = await Self.foldError(FoldOptions(posture: .open), rig)
        #expect(error?.code == .runnerFailed)
        #expect(error?.message == "idb's companion stopped answering again right after a restart")
        #expect(error?.next == "run `xcd ui stop`, then retry")
        #expect(try error?.details == [Self.companionLog(rig)])
        #expect(rig.detached.starts.count == 2 && first.hidStreams.count == 1 && second.hidStreams.count == 1)
    }

    /// A companion that answers with an error of its own is alive: the fold failed, and nothing is restarted.
    @Test func aCompanionErrorIsPostureFailedNamingTheStep() async throws {
        let refusing = try Self.duo(hidError: RPCError(code: .internalError, message: "no hinge"))
        let rig = try Self.rig([refusing])
        defer { rig.remove() }
        let error = await Self.foldError(FoldOptions(posture: .open), rig)
        #expect(error?.code == .postureFailed && error?.message == "the fold failed at the hinge")
        #expect(error?.next == "run `xcd sim fold` to see the posture, then `xcd doctor`")
        #expect(try error?.details == ["no hinge", Self.companionLog(rig)])
        #expect(rig.detached.starts.count == 1 && refusing.hidStreams.count == 1)
    }

    @Test func aMissedDeadlineIsRunnerFailedNamingTheStep() async throws {
        let late = try Self.duo(hidError: RPCError(code: .deadlineExceeded, message: "late"))
        let rig = try Self.rig([late])
        defer { rig.remove() }
        let error = await Self.foldError(FoldOptions(posture: .open), rig)
        #expect(error?.code == .runnerFailed)
        #expect(error?.message == "idb's companion did not answer the hinge within 10.0s")
        #expect(error?.next == "run `xcd ui stop`, then retry")
        #expect(try error?.details == [Self.companionLog(rig)])
        #expect(rig.detached.starts.count == 1)
    }

    /// The hinge event is taken, but the angle stays at 0 and the cover stays lit. The 5 s go by on the driver's
    /// clock, which moves only when the driver pauses.
    @Test func aDisplayThatNeverAgreesIsPostureFailedNamingWhatWasSeen() async throws {
        let stuck = try ScriptedCompanion("duo-closed") { call in
            guard case .hingeAngle = call else { return nil }
            return .angle(0)
        }
        let rig = try Self.rig([stuck])
        defer { rig.remove() }
        let error = await Self.foldError(FoldOptions(posture: .open), rig)
        #expect(error?.code == .postureFailed)
        #expect(error?.message == "the simulator did not show the hinge at 180° within 5.0s")
        #expect(error?.next == "run `xcd sim fold` to see the posture it is in, then `xcd doctor`")
        #expect(error?.details == ["seen: hinge 0°, display cover"])
        #expect(stuck.hidStreams == [Self.hinge(180)] && rig.clock.value >= 1_005)
    }

    @Test func postureFailedNamesNoRoute() {
        let summary = ErrorCode.postureFailed.summary
        #expect(!summary.contains("route") && !summary.contains("pose pipeline"))
        #expect(summary == "A foldable's hinge could not be set: idb's companion failed at a step, or the simulator "
            + "did not show the new posture within 5 s; details say what was seen.")
    }
}
