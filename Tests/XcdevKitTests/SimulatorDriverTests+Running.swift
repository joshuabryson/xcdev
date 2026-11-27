import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Whether the app still runs around an action: from the process the driver knows while it lives, else from the
/// backend's answer, so an action that ends the app is a crash and a relaunched app is not.
extension SimulatorDriverTests {
    /// Every way the app's process can stand, for `appRunning` and `appState` to be asked the same question of.
    enum Standing: CaseIterable, CustomTestStringConvertible {
        case knownAlive, relaunched, gone, foundFresh, notRunning, lookupLate, lookupLost

        var testDescription: String { "\(self)" }

        /// The driver's memory, the backend's answer, and whether the remembered process lives.
        func driver(_ test: SimulatorDriverTests) -> SimulatorDriver {
            let fake = test.backend([SimulatorDriverTests.appRead()])
            let (bundle, pid) = (SimulatorDriverTests.bundle, SimulatorDriverTests.appPid)
            let known = DriverMemory(lastGesture: nil, appPids: [bundle: pid])
            switch self {
            case .knownAlive:
                return test.make(fake, memory: known)
            case .relaunched:
                fake.pids = [bundle: 777]
                return test.make(fake, memory: known, alive: { $0 == 777 })
            case .gone:
                fake.pids = [:]
                return test.make(fake, memory: known, alive: { _ in false })
            case .foundFresh:
                return test.make(fake)
            case .notRunning:
                fake.pids = [:]
                return test.make(fake)
            case .lookupLate:
                fake.fail(.appList, with: BackendError(kind: .deadline, step: "app list", message: "late"))
                return test.make(fake)
            case .lookupLost:
                fake.fail(.appList, with: BackendError(kind: .unreachable, step: "app list", message: "gone"))
                return test.make(fake)
            }
        }
    }

    /// `appRunning` answers what `appState` would about whether the app runs at all, from the process alone.
    @Test(arguments: Standing.allCases)
    func appRunningAgreesWithAppState(_ standing: Standing) {
        let running = standing.driver(self).appRunning(Self.bundle)
        #expect(running == (standing.driver(self).appState(Self.bundle) != .notRunning))
    }

    /// The tap's target: a point, a ref the driver confirms is still there, or an element found in a read.
    static let tapTargets: [TargetSpec] = [.point(x: 201, y: 725), .ref("e1"), .id("go")]

    /// The app's process ends with the tap and no new one starts: the tap ended the app.
    @Test(arguments: tapTargets)
    func aTapThatEndsTheAppIsACrash(_ spec: TargetSpec) {
        let fake = backend([Self.appRead()])
        fake.fronts = [FrontApp(pid: Self.appPid, isSystem: false)]
        fake.elements = [Self.goButton]
        fake.pids = [:]
        // Alive until the touch goes out.
        let driver = make(fake, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid]),
                          alive: { _ in fake.sent.isEmpty })
        let tapped = engineWithSavedRef(driver).tap(target(spec))
        guard case .failure(let failure) = tapped else {
            Issue.record("a tap that ended the app succeeded")
            return
        }
        #expect(failure.code == RunnerFailure.Code.appCrashed
                && failure.message == "the app is no longer running after the tap")
        #expect(fake.sent.count == 1 && fake.calls[.appList] == 1)
    }

    // MARK: A point touch right after a gesture

    /// A point tap whose last gesture (from the ref file) ended `age` seconds ago: within 1 s the content may still
    /// be moving, so the screen is read until two reads agree before the touch; later, only the touch goes out, as
    /// every point tap's has since the read before it went (spec §7, ruling T15-G).
    @Test(arguments: [(0.5, [FakeBackend.Member.read, .read, .read, .touch]), (1.5, [.touch])])
    func aPointTapSettlesOnlyRightAfterAGesture(age: Double, calls: [FakeBackend.Member]) throws {
        let moving = Self.appRead([Self.goButton(atY: 650)])
        let fake = backend([moving, Self.appRead(), Self.appRead()])
        let driver = make(fake, memory: DriverMemory(lastGesture: 10 - age, appPids: [Self.bundle: Self.appPid]),
                          clock: Clock(at: 10))
        _ = try engineWithSavedRef(driver).tap(target(.point(x: 201, y: 725))).get()
        #expect(fake.log == calls)
        #expect(fake.sent == [.touch(.tap(ScreenPoint(x: 201, y: 725)))])
        #expect(driver.memory.lastGesture == 10)
    }

    /// A quick ref tap looks at the screen through its point read, so it makes the same calls right after a gesture
    /// as later: the settle is for touches aimed without a look.
    @Test func aQuickRefTapRightAfterAGestureMakesNoExtraRead() throws {
        let (driver, fake) = refDriver(clock: Clock(at: 10), lastGesture: 9.5)
        _ = try engineWithSavedRef(driver).tap(target(.ref("e1"))).get()
        #expect(fake.log == [.front, .pointRead, .touch])
    }

    /// The app's process ends with the tap and a new one is running: the app was relaunched, which is no crash, and
    /// the new process is remembered.
    @Test(arguments: tapTargets)
    func aRelaunchedAppIsNotGone(_ spec: TargetSpec) throws {
        let fake = backend([Self.appRead()])
        fake.fronts = [FrontApp(pid: Self.appPid, isSystem: false)]
        fake.elements = [Self.goButton]
        fake.pids = [Self.bundle: 777]
        let driver = make(fake, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid]),
                          alive: { pid in pid == 777 || fake.sent.isEmpty })
        _ = try engineWithSavedRef(driver).tap(target(spec)).get()
        #expect(fake.sent.count == 1 && driver.memory.appPids == [Self.bundle: 777])
    }
}
