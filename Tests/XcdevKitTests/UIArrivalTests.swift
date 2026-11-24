import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The look `xcd open` makes for a route's `expect`, through idb's companion: the companion answers with the
/// recordings of the sample screen, or of the Home Screen with the sample app behind it.
@Suite struct UIArrivalTests {
    /// Looks on `companion`'s screen for `target`.
    func look(_ companion: ScriptedCompanion, for target: String = "id:signInButton",
              timeout: Duration = .seconds(10)) async throws -> ArrivalSight {
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        return try await rig.service.look(for: target, timeout: timeout, device: "iphone", in: &rig.ctx)
    }

    @Test func anElementThatIsThereIsFound() async throws {
        guard case .found = try await look(try ScriptedCompanion()) else {
            Issue.record("the Sign In button was not found")
            return
        }
    }

    /// A look before a delivery asks for no waiting at all, and says what is on screen.
    @Test func aLookWithNoTimeoutAsksTheEngineNotToWait() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let options = UIOptions(device: "iphone", bundle: nil, system: false, role: nil, index: nil, timeout: .zero)
        #expect(try rig.service.targetRequest("id:welcome", gone: false, options, in: rig.ctx).timeout == 0)
        let sight = try await rig.service.look(for: "id:welcome", timeout: .zero, device: "iphone", in: &rig.ctx)
        guard case .missing(let onScreen, let away) = sight else {
            Issue.record("a missing element was found")
            return
        }
        #expect(away == nil && onScreen.contains("Sign In"))
    }

    /// The engine keeps looking while the app is away and then says so: that is where a link that opened Safari ends.
    @Test func anAppThatIsNotInFrontIsMissingAndSaysWhy() async throws {
        let sight = try await look(try ScriptedCompanion("home"), timeout: .zero)
        #expect(sight == .missing(onScreen: [], away: "the app is in the background"))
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
