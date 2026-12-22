import ApplicationServices
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A driver that cannot read the app behind a system alert: the engine acts on the alert's own elements and
/// otherwise waits for the alert to be answered.
@Suite struct EngineAlertTests {
    func make(readsBehind: Bool = false) -> (RunnerEngine, FakeDevice) {
        let device = FakeDevice(app: RunnerEngineTests.appWithoutKeyboard, system: RunnerEngineTests.home)
        device.alert = RunnerEngineTests.alert
        device.readsAppBehindAlerts = readsBehind
        return (RunnerEngine(device: device), device)
    }

    func request(_ target: TargetSpec, timeout: Double = 0.3, gone: Bool = false) -> TargetRequest {
        TargetRequest(bundleId: "dev.xcdev.SampleApp", system: false, target: target, role: nil, index: nil,
                      timeout: timeout, gone: gone)
    }

    @Test func anAppTargetBehindAnAlertIsNotHittableAtTheTimeout() {
        let (engine, device) = make()
        guard case .failure(let failure) = engine.tap(request(.id("signIn"))) else { Issue.record("tapped"); return }
        #expect(failure.code == RunnerFailure.Code.notHittable && failure.message == RunnerEngine.behindAlert)
        #expect(device.pauses >= 2 && device.taps.isEmpty)
    }

    @Test func aStaleRefBehindAnAlertWaits() {
        let (engine, device) = make()
        guard case .failure(let failure) = engine.tap(request(.ref("e5"))) else { Issue.record("tapped"); return }
        #expect(failure.code == RunnerFailure.Code.notHittable && failure.message == RunnerEngine.behindAlert)
        #expect(device.pauses >= 2)
    }

    @Test func anAlertButtonIsFoundWithoutSystem() throws {
        let (engine, device) = make()
        _ = try engine.tap(request(.label("Allow"))).get()
        #expect(device.taps.map { "\($0.x),\($0.y)" } == ["201.0,481.0"])
    }

    @Test func waitGoneNeverSucceedsBehindAnAlert() {
        let (engine, _) = make()
        guard case .failure(let failure) = engine.wait(request(.id("spinner"), gone: true)) else {
            Issue.record("met"); return
        }
        #expect(failure.code == RunnerFailure.Code.waitTimeout && failure.message == RunnerEngine.behindAlert)
    }

    @Test func aWaitBehindAnAlertTimesOutWithTheReason() {
        let (engine, _) = make()
        guard case .failure(let failure) = engine.wait(request(.id("done"))) else { Issue.record("met"); return }
        #expect(failure.code == RunnerFailure.Code.waitTimeout && failure.message == RunnerEngine.behindAlert)
        #expect(failure.seen.contains("Allow"))
    }

    @Test func theDefaultDeviceReadsBehindAlerts() {
        let (engine, _) = make(readsBehind: true)
        guard case .failure(let failure) = engine.tap(request(.id("signIn"), timeout: 0)) else {
            Issue.record("tapped"); return
        }
        #expect(failure.code == RunnerFailure.Code.notHittable
                && failure.message == "the element is covered by a system alert")
    }

    /// A driver that does not override the protocol's members gets the defaults: it reads the app behind alerts and
    /// its connection is never lost.
    @Test func aDriverThatOverridesNothingGetsTheProtocolDefaults() {
        let driver: DeviceDriving = MacDriver(pid: 7, api: FakeAccessibility(app: FakeApp(windows: [])))
        #expect(driver.readsAppBehindAlerts && !driver.connectionLost)
    }

    /// A Mac app's own tree holds its system dialogs as alerts, so the Mac driver must not mark what comes before
    /// them as covered: only the simulator drivers do.
    @Test func theMacDriverMarksNothingCovered() {
        let driver: DeviceDriving = MacDriver(pid: 7, api: FakeAccessibility(app: FakeApp(windows: [])))
        #expect(!driver.marksCovers)
    }

    @Test func aLostConnectionEndsThePollAtOnce() {
        let (engine, device) = make()
        device.failSnapshots = true
        device.connectionLost = true
        guard case .failure(let failure) = engine.wait(request(.id("x"), timeout: 30)) else {
            Issue.record("met"); return
        }
        #expect(failure.code == RunnerFailure.Code.internal)
        #expect(device.snapshots == 1 && device.pauses == 0)
    }
}
