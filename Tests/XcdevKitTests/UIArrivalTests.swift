import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The look `xcd open` makes for a route's `expect`, through idb's companion: the companion answers with the
/// recordings of the sample screen, or of the Home Screen with the sample app behind it. The driver's clock moves only
/// when the engine pauses between looks, so it shows how long a look waited.
@Suite struct UIArrivalTests {
    /// Looks on `companion`'s screen for `target`.
    func look(_ companion: ScriptedCompanion, for target: String = "id:signInButton",
              timeout: Duration = .seconds(10)) async throws -> ArrivalSight {
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        return try await rig.service.look(for: target, timeout: timeout, device: "iphone", in: &rig.ctx)
    }

    /// The element is there at the first look, so the look takes no time on the driver's clock. A look that waited for
    /// the element to be gone would have waited out its 10 s instead.
    @Test func anElementThatIsThereIsFound() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let sight = try await rig.service.look(for: "id:signInButton", timeout: .seconds(10), device: "iphone",
                                               in: &rig.ctx)
        #expect(sight == .found(seconds: 0) && rig.clock.value == 1_000 && companion.screenReads == 1)
    }

    /// A look before a delivery asks for no waiting at all, and says what is on screen; a look with a timeout waits it
    /// out for an element that never comes.
    @Test func aLookWithNoTimeoutAsksTheEngineNotToWait() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let sight = try await rig.service.look(for: "id:welcome", timeout: .zero, device: "iphone", in: &rig.ctx)
        guard case .missing(let onScreen, let away, _) = sight else {
            Issue.record("a missing element was found")
            return
        }
        #expect(away == nil && onScreen.contains("Sign In"))
        // One look, and the driver never paused.
        #expect(rig.clock.value == 1_000 && companion.screenReads == 1)
        _ = try await rig.service.look(for: "id:welcome", timeout: .seconds(1), device: "iphone", in: &rig.ctx)
        #expect(abs(rig.clock.value - 1_001) < 0.15, "\(rig.clock.value)")
    }

    /// The engine keeps looking while the app is away and then says so: that is where a link that opened Safari ends.
    @Test func anAppThatIsNotInFrontIsMissingAndSaysWhy() async throws {
        let sight = try await look(try ScriptedCompanion("home"), timeout: .zero)
        #expect(sight == .missing(onScreen: [], away: "the app is in the background"))
    }

    /// An alert in front of the app is not the app arriving, and the look says why it could not tell.
    @Test func anAlertDuringTheArrivalLookIsNotArrival() async throws {
        let sight = try await look(try ScriptedCompanion("photos-alert"), timeout: .zero)
        #expect(sight == .missing(onScreen: [], away: RunnerEngine.behindAlert))
    }

    /// An element behind a sheet is in the tree but not on screen for the app's user: the look carries the wait's
    /// reason, so the arrival failure says what covers it.
    @Test func anElementBehindASheetIsMissingAndSaysWhatCoversIt() async throws {
        let sight = try await look(try ScriptedCompanion("controls-sheet"), for: "id:showSheet", timeout: .zero)
        guard case .missing(_, let away, let reason) = sight else {
            Issue.record("a covered element was found")
            return
        }
        #expect(away == nil && reason == "it is " + CoverRule.sheetClause)
    }

    @Test func aLookThatFailsThrows() async throws {
        let broken = try ScriptedCompanion { call in
            guard case .accessibilityInfo = call else { return nil }
            return .failure(RPCError(code: .internalError, message: "snapshot failed"))
        }
        let error = await #expect(throws: XcdError.self) { _ = try await look(broken) }
        #expect(error?.code == .runnerFailed && error?.message.hasPrefix("the wait failed: ") == true)
        #expect(error?.message.contains("snapshot failed") == true)
    }

    @Test func aWorktreeWithNoBuildHasNoAppToLookIn() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        try AppStateStore.save(AppState(), rig.ctx.paths)
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.look(for: "id:signIn", timeout: .zero, device: "iphone", in: &rig.ctx)
        }
        #expect(error?.code == .appNotBuilt && companion.calls.isEmpty)
    }
}
