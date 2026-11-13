import Foundation
import Synchronization
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension PostureServiceTests {
    /// What asking a clone that stays closed to open through `route` throws.
    func openingAClosedClone(through route: FakeRoute) async throws -> XcdError? {
        var (service, ctx) = try setup(routes: [route])
        try stubBeforeAndAfter(route, before: line("2026-10-17 18:33:20.000", "0.0", "fullyClosed"),
                               after: "devicectl-displays-closed.json", afterLines: "")
        return await #expect(throws: XcdError.self) { try await service.fold(FoldOptions(posture: .open), in: &ctx) }
    }

    /// What asking `service` to open a clone that shows closed, before any send and after it, throws.
    func openingAClosedClone(with service: PostureService, in ctx: inout WorktreeContext) async throws -> XcdError? {
        try stubDisplays("devicectl-displays-closed.json")
        worktree.runner.stub(["xcrun", "simctl", "spawn"],
                             stdout: line("2026-10-17 18:33:20.000", "0.0", "fullyClosed"))
        return await #expect(throws: XcdError.self) { try await service.fold(FoldOptions(posture: .open), in: &ctx) }
    }

    @Test func aDisplayThatNeverAgreesIsPostureFailed() async throws {
        defer { worktree.remove() }
        let error = try await openingAClosedClone(through: FakeRoute())
        #expect(error?.code == .postureFailed)
        #expect(error?.message == "the simulator did not show the hinge at 180° within 5.0s")
        #expect(error?.next == "run `xcd sim fold` to see the posture it is in, then `xcd doctor`")
        #expect(error?.details == ["seen: display cover, screen portrait"])
    }

    @Test func anUnavailableRouteIsPostureFailedWithItsReason() async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        route.state.withLock {
            $0 = .unavailable("direct route, libxpc: xpc_connection_enable_sim2host_4sim is missing on this macOS; "
                              + "this needs an xcd change")
        }
        let error = try await openingAClosedClone(through: route)
        #expect(error?.code == .postureFailed)
        #expect(error?.message == "no route can reach the simulator's pose pipeline")
        #expect(error?.details.first?.hasPrefix("direct: ") == true)
    }

    @Test func aRouteThatFailsAtAStepIsPostureFailedNamingTheStep() async throws {
        defer { worktree.remove() }
        final class FailingRoute: PostureRoute, Sendable {
            let id = PostureRouteID.direct
            func availability(_ ctx: PostureContext) -> RouteAvailability { .available }
            func apply<Result: Sendable>(_ request: PostureRequest, _ ctx: PostureContext,
                                         holdingUntil witness: () async throws -> Result) async throws -> Result {
                throw VendorEventError(step: "lookup com.apple.coredevice.feature.remote.hid.vendordefined",
                                       detail: "no port; is the clone booted?")
            }
        }
        var (service, ctx) = try setup(routes: [FailingRoute()])
        let error = try await openingAClosedClone(with: service, in: &ctx)
        #expect(error?.code == .postureFailed)
        #expect(error?.message
                == "the direct route failed at lookup com.apple.coredevice.feature.remote.hid.vendordefined")
        #expect(error?.details == ["no port; is the clone booted?"])
    }

    @Test func withoutAMatchingRecipeNothingIsSent() async throws {
        defer { worktree.remove() }
        let route = FakeRoute()
        var (service, ctx) = try setup(routes: [route])
        // The built-in needs 27.1.
        try FileManager.default.removeItem(atPath: worktree.root + "/home/posture-recipes.json")
        let error = try await openingAClosedClone(with: service, in: &ctx)
        #expect(error?.code == .postureFailed)
        #expect(error?.message == "no posture recipe matches Xcode 27.0 (27A266a) and iOS 27.0")
        #expect(error?.next == "add a `direct` entry for them to \(worktree.root)/home/posture-recipes.json")
        #expect(route.applied.withLock { $0 }.isEmpty)
    }
}
