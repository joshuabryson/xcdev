import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Home through the engine over a driver: the wait for the app to leave the front, on a busy Mac where a look can
/// stall while the app leaves (2026-11-28: the front read sent 23 ms after the press waited on the leaving app for its
/// whole 5 s and failed a press that had happened, then the wait ran on for 10 s with nothing left to ask).
extension SimulatorDriverTests {
    func home(on driver: SimulatorDriver) -> Result<ActionResult, RunnerFailure> {
        let scope = ActionScope(bundleId: Self.bundle, system: false, timeout: 1, tree: false)
        return RunnerEngine(device: driver).button(DeviceRequest(scope: scope, name: "home"))
    }

    /// A front look after the press that misses its deadline is no answer: the press stands, and the next look finds
    /// another application in front.
    @Test func aFrontLookThatStallsAfterHomeIsLookedAgain() throws {
        let fake = backend([Self.appRead()])
        fake.fronts = [FrontApp(pid: 777, isSystem: false)]
        fake.fail(.front, with: BackendError(kind: .deadline, step: "front", message: "late"))
        let clock = Clock()
        let driver = make(fake, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid]),
                          clock: clock)
        _ = try home(on: driver).get()
        #expect(fake.log == [.button, .front, .front] && fake.sent == [.button(.home)])
        #expect(driver.lastError == nil && !driver.connectionLost && clock.pauses == [0.1])
    }

    /// A read after the press that misses its deadline stops the driver, and the wait ends at once instead of
    /// polling a driver that asks nothing more.
    @Test func aMissedDeadlineAfterHomeEndsTheWaitAtOnce() {
        let fake = backend([Self.appRead()])
        fake.fronts = [FrontApp(pid: Self.springBoardPid, isSystem: true)]  // SpringBoard: only a whole read tells
        fake.fail(.read, with: BackendError(kind: .deadline, step: "read", message: "late"))
        let clock = Clock()
        let driver = make(fake, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid]),
                          clock: clock)
        _ = home(on: driver)
        #expect(fake.log == [.button, .front, .read] && driver.connectionLost)
        #expect(clock.pauses.isEmpty, "the wait paused \(clock.pauses.count) times, for \(clock.time) s")
    }

    /// Looks that keep stalling end the wait after ten seconds on the clock, not after a hundred polls.
    @Test func looksThatKeepStallingEndTheWaitOnTheClock() throws {
        let fake = backend([Self.appRead()])
        for _ in 0 ..< 20 { fake.fail(.front, with: BackendError(kind: .deadline, step: "front", message: "late")) }
        let clock = Clock(step: 5)                                            // each look costs its 5 s deadline
        let driver = make(fake, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid]),
                          clock: clock)
        _ = try home(on: driver).get()
        #expect((fake.calls[.front] ?? 0) <= 3, "\(fake.calls[.front] ?? 0) looks")
        #expect(driver.lastError == nil && !driver.connectionLost)
    }
}
