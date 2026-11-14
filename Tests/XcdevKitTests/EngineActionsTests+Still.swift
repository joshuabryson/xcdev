import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Lookup reads, and ref taps that skip the read when the device says the element is still there.
@Suite struct EngineStillTests {
    let base = EngineActionsTests()

    func treed() -> (RunnerEngine, FakeDevice) {
        let (engine, device) = base.make()
        _ = engine.tree(TreeRequest(bundleId: EngineActionsTests.bundle, system: false, all: false))
        return (engine, device)
    }

    @Test func aRefStillThereIsTappedWithoutARead() throws {
        let (engine, device) = treed()
        device.stillThereAnswer = true
        let reads = device.snapshots
        _ = try engine.tap(base.request(.ref("e2"))).get()
        #expect(device.snapshots == reads && device.taps.count == 1 && device.stillThereAsked == ["signIn"])
    }

    @Test func aRefWhoseElementMovedIsLookedUpAgain() throws {
        let (engine, device) = treed()
        let screen = EngineActionsTests.screen
        let moved = EngineActionsTests.node(9, id: "signIn", label: "Sign In", ScreenRect(x: 16, y: 388, w: 370, h: 52))
        let content = EngineActionsTests.node(1, screen, [
            TreeBuilderTests.node(49, id: "email", value: "Email", placeholder: "Email",
                                  frame: ScreenRect(x: 32, y: 164, w: 338, h: 22)),
            moved,
            EngineActionsTests.node(9, id: "low", label: "Low", ScreenRect(x: 16, y: 560, w: 370, h: 20)),
            EngineActionsTests.node(9, id: "far", label: "Far away", ScreenRect(x: 16, y: 3574, w: 370, h: 52)),
        ])
        let window = EngineActionsTests.node(4, screen, [content])
        device.app = EngineActionsTests.node(2, label: "SampleApp", screen, [window])
        let reads = device.snapshots
        _ = try engine.tap(base.request(.ref("e2"))).get()
        #expect(device.stillThereAsked == ["signIn"] && device.snapshots == reads + 1)
        #expect(device.taps.map { "\($0.x),\($0.y)" } == ["201.0,414.0"])
    }

    @Test func aCoveredRefIsNotTappedBlind() {
        let (engine, device) = treed()
        device.alert = RunnerEngineTests.alert
        guard case .failure(let covered) = engine.tap(base.request(.ref("e2"), timeout: 0)) else {
            Issue.record("tapped"); return
        }
        #expect(covered.code == RunnerFailure.Code.notHittable && covered.message.contains("system alert"))
        #expect(device.taps.isEmpty)
    }

    @Test func lookupsAskTheDeviceForALookupRead() throws {
        let (engine, device) = treed()
        _ = try engine.tap(base.request(.id("signIn"))).get()
        #expect(device.lookups == [false, true])
    }
}
