import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `SimulatorDriver` over a fake backend: the app's state, its tree and the system's, the settle after a gesture, the
/// wait for an app's first tree, and a connection that is lost. Time moves only on the test's clock.
@Suite struct SimulatorDriverTests {
    static let bundle = "dev.xcdev.SampleApp"
    static let appPid: Int32 = 501
    static let springBoardPid: Int32 = 70
    static let screen = ScreenRect(x: 0, y: 0, w: 402, h: 874)
    /// What idb's companion can do.
    static let idb = BackendCapabilities(buttons: [.home], rotates: true, readsAppBehindAlerts: false,
                                         imagePasteboard: false)

    /// The driver's clock: it moves when the driver pauses, and by `step` each time it is read.
    final class Clock {
        var time: Double
        let step: Double
        private(set) var pauses: [Double] = []

        init(at time: Double = 0, step: Double = 0) {
            self.time = time
            self.step = step
        }

        func now() -> Double {
            defer { time += step }
            return time
        }

        func pause(_ seconds: Double) {
            pauses.append(seconds)
            time += seconds
        }
    }

    static func element(_ type: Int, id: String = "", label: String = "", frame: ScreenRect, enabled: Bool = true,
                        pid: Int32 = appPid, _ children: [ScreenElement] = []) -> ScreenElement {
        ScreenElement(node: SnapshotNode(elementType: type, identifier: id, label: label, value: nil, placeholder: nil,
                                         frame: frame, enabled: enabled, selected: false, children: [],
                                         focused: false),
                      pid: pid, children: children)
    }

    static let goButton = goButton(atY: 700)

    /// The Go button, its top `y` points down the screen.
    static func goButton(atY y: Double) -> ScreenElement {
        element(9, id: "go", label: "Go", frame: ScreenRect(x: 24, y: y, w: 354, h: 50))
    }

    /// The app in front, its window holding `content`.
    static func appRead(_ content: [ScreenElement] = [goButton], interface: DeviceOrientation = .portrait)
        -> ScreenRead {
        ScreenRead(root: element(2, label: "SampleApp", frame: screen, [element(4, frame: screen, content)]),
                   frontIsSystem: false, scale: 3, interfaceOrientation: interface)
    }

    /// The app in front with nothing under its root yet.
    static let emptyApp = ScreenRead(root: element(2, label: "SampleApp", frame: screen), frontIsSystem: false,
                                     scale: 3, interfaceOrientation: .portrait)

    /// SpringBoard in front: the Home Screen, or a system alert over the app.
    static func systemRead(alert: Bool) -> ScreenRead {
        let allow = element(9, id: "allow", label: "Allow", frame: ScreenRect(x: 57, y: 600, w: 288, h: 48),
                            pid: springBoardPid)
        let sheet = element(7, label: "Allow access?", frame: ScreenRect(x: 41, y: 300, w: 320, h: 400),
                            pid: springBoardPid, [allow])
        let icons = element(1, label: "Home Screen", frame: screen, pid: springBoardPid)
        let window = element(4, frame: screen, pid: springBoardPid, alert ? [sheet] : [icons])
        return ScreenRead(root: element(2, label: " ", frame: screen, pid: springBoardPid, [window]),
                          frontIsSystem: true, scale: 3, interfaceOrientation: .portrait)
    }

    /// The application root that stands in for a tree the driver cannot read.
    static let standIn = SnapshotNode(elementType: 2, identifier: "", label: "", value: nil, placeholder: nil,
                                      frame: screen, enabled: true, selected: false, children: [], focused: false)

    func backend(_ reads: [ScreenRead], capabilities: BackendCapabilities = idb) -> FakeBackend {
        let fake = FakeBackend(capabilities: capabilities)
        fake.reads = reads
        fake.pids = [Self.bundle: Self.appPid]
        return fake
    }

    func make(_ backend: FakeBackend, memory: DriverMemory = .empty, clock: Clock = Clock(),
              alive: @escaping (Int32) -> Bool = { _ in true }) -> SimulatorDriver {
        SimulatorDriver(backend: backend, memory: memory, now: clock.now, pause: clock.pause, alive: alive)
    }

    // MARK: The app's state

    @Test func appStateFromFrontAndPid() {
        struct Case {
            let read: ScreenRead
            let state: AppRunState
            var notes: [String] = []
        }
        let otherApp = ScreenRead(root: Self.element(2, label: "Maps", frame: Self.screen, pid: 777),
                                  frontIsSystem: false, scale: 3, interfaceOrientation: .portrait)
        let cases = [
            Case(read: Self.appRead(), state: .foreground),
            Case(read: Self.systemRead(alert: false), state: .background),
            Case(read: Self.systemRead(alert: true), state: .foreground, notes: [SimulatorDriver.behindAlertNote]),
            Case(read: otherApp, state: .background),
        ]
        for each in cases {
            let driver = make(backend([each.read]))
            #expect(driver.appState(Self.bundle) == each.state, "\(each.read.root.node.label)")
            #expect(driver.notes == each.notes)
        }
        // No process: not running, and nothing is read.
        let fake = backend([Self.appRead()])
        fake.pids = [:]
        #expect(make(fake).appState(Self.bundle) == .notRunning)
        #expect(fake.calls[.read] == nil)
    }

    @Test func aCachedPidIsReusedWhileAlive() {
        var living = true
        let fake = backend([Self.appRead()])
        let driver = make(fake, alive: { _ in living })
        for _ in 0..<3 { _ = driver.appState(Self.bundle) }
        #expect(fake.calls[.appList] == 1 && driver.memory.appPids == [Self.bundle: Self.appPid])

        living = false
        fake.pids = [Self.bundle: 777]
        _ = driver.appState(Self.bundle)
        #expect(fake.calls[.appList] == 2 && driver.memory.appPids == [Self.bundle: 777])

        // A pid saved by an earlier command is used while its process lives.
        let saved = backend([Self.appRead()])
        let next = make(saved, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid]))
        #expect(next.appState(Self.bundle) == .foreground && saved.calls[.appList] == nil)
    }

    /// `appState` reads the whole screen; the `appSnapshot` and `systemAlert` after it use that read until input is
    /// sent.
    @Test func aStateReadIsReusedUntilInputIsSent() throws {
        let clock = Clock()
        let fake = backend([Self.appRead()])
        let driver = make(fake, clock: clock)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(try driver.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
        #expect(driver.systemAlert() == nil)
        #expect(fake.lookups == [true])

        // A read from before a tap is not the screen after it.
        _ = driver.appState(Self.bundle)
        try driver.tap(x: 1, y: 2)
        clock.time += 5
        #expect(driver.systemAlert() == nil)
        #expect(try driver.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
        #expect(fake.lookups == [true, true, true])
    }

    // MARK: Settling after a gesture

    @Test func aReadInANewProcessWithinASecondOfASwipeSettles() throws {
        let moving = Self.appRead([Self.goButton(atY: 650)])
        let fake = backend([moving, Self.appRead(), Self.appRead()])
        let driver = make(fake, memory: DriverMemory(lastGesture: 9.5, appPids: [:]), clock: Clock(at: 10))
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(try driver.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
        #expect(fake.lookups.count == 3 && driver.memory.lastGesture == nil && driver.notes.isEmpty)
        _ = driver.appState(Self.bundle)
        #expect(fake.lookups.count == 4)
    }

    /// The age of the last gesture, and how many reads the next tree takes: two that agree within `[0, 1)` s.
    @Test(arguments: [(0.0, 2), (0.999, 2), (1.0, 1), (-0.5, 1)])
    func onlyAReadWithinASecondAfterAGestureSettles(age: Double, reads: Int) {
        let fake = backend([Self.appRead()])
        let driver = make(fake, memory: DriverMemory(lastGesture: 10 - age, appPids: [:]), clock: Clock(at: 10))
        _ = driver.appState(Self.bundle)
        #expect(fake.lookups.count == reads)
    }

    @Test func aSettleThatRunsOutIsNoted() throws {
        let moving = (0..<30).map { step in Self.appRead([Self.goButton(atY: 100 + Double(step) * 10)]) }
        let fake = backend(moving)
        let driver = make(fake, memory: DriverMemory(lastGesture: 10, appPids: [:]), clock: Clock(at: 10, step: 0.1))
        #expect(driver.appState(Self.bundle) == .foreground)
        let tree = try driver.appSnapshot(Self.bundle)
        #expect((3...12).contains(fake.lookups.count), "\(fake.lookups.count) reads")
        #expect(tree == moving[fake.lookups.count - 1].root.snapshot)
        #expect(driver.notes == [SimulatorDriver.settleNote])
    }

    // MARK: An app whose tree is not up yet

    @Test func anEmptyRootIsRetriedForFiveSecondsThenExplained() throws {
        let clock = Clock()
        let fake = backend([Self.emptyApp])
        let driver = make(fake, clock: clock)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(throws: RunnerFailure(code: RunnerFailure.Code.internal, message: SimulatorDriver.emptyTree)) {
            try driver.appSnapshot(Self.bundle)
        }
        #expect(fake.calls[.read] == 21 && clock.pauses == Array(repeating: 0.25, count: 20) && clock.time == 5)

        // A tree that comes within the window is the answer.
        let later = Clock()
        let growing = backend([Self.emptyApp, Self.emptyApp, Self.appRead()])
        let patient = make(growing, clock: later)
        _ = patient.appState(Self.bundle)
        #expect(try patient.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
        #expect(later.pauses == [0.25, 0.25])
    }

    @Test func nothingInFrontIsRetriedLikeAnEmptyRoot() throws {
        let nothing = BackendError(kind: .nothingInFront, step: "read", message: "named no frontmost application")
        let clock = Clock()
        let fake = backend([Self.appRead()])
        for _ in 0..<3 { fake.fail(.read, with: nothing) }
        let driver = make(fake, clock: clock)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(try driver.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
        #expect(fake.calls[.read] == 4 && clock.pauses == [0.25, 0.25, 0.25])

        let never = backend([Self.appRead()])
        for _ in 0..<30 { never.fail(.read, with: nothing) }
        let stuck = make(never)
        #expect(stuck.appState(Self.bundle) == .foreground)
        #expect(throws: RunnerFailure(code: RunnerFailure.Code.internal, message: SimulatorDriver.emptyTree)) {
            try stuck.appSnapshot(Self.bundle)
        }
        #expect(never.calls[.read] == 21)
    }

    // MARK: The system's tree and the screen

    @Test func theSystemTreeWithAnAppInFrontIsOnlyTheRootAndANote() throws {
        let driver = make(backend([Self.appRead()]))
        #expect(try driver.systemSnapshot() == Self.standIn)
        #expect(driver.notes == [SimulatorDriver.systemOnlyNote])

        let home = make(backend([Self.systemRead(alert: false)]))
        #expect(try home.systemSnapshot() == Self.systemRead(alert: false).root.snapshot)
        #expect(home.notes.isEmpty)
    }

    @Test func theTreesOrientationIsTheInterfaces() {
        let fake = backend([Self.appRead(interface: .portrait)])
        fake.orientations = [.landscapeLeft]
        let driver = make(fake)
        #expect(driver.orientation == "portrait" && driver.scale == 3)
        #expect(fake.lookups == [true] && fake.calls[.orientation] == nil)

        let turned = backend([Self.appRead(interface: .landscapeLeft)])
        let reader = make(turned)
        _ = reader.appState(Self.bundle)
        #expect(reader.orientation == "landscape-left" && turned.lookups == [true])
    }

    /// `element` as the engine's flat node.
    static func flatNode(_ element: ScreenElement) -> FlatNode {
        var nodes: [FlatNode] = []
        TreeBuilder.flatten(element.snapshot, source: .app, into: &nodes)
        return nodes[0]
    }
}

/// Backend calls that fail: a lost connection, a missed deadline, and a process that could not be looked up.
extension SimulatorDriverTests {
    @Test func aLostConnectionStopsEveryLaterCall() throws {
        let lost = BackendError(kind: .unreachable, step: "read", message: "the companion closed the connection")
        let fake = backend([Self.appRead()])
        fake.fail(.read, with: lost)
        let driver = make(fake)
        // Nothing more can be read, so a wait for the app to leave the front ends at once.
        #expect(driver.appState(Self.bundle) == .background)
        #expect(driver.connectionLost && driver.unreachable && driver.lastError == lost)

        let seen = fake.calls
        let failure = RunnerFailure(code: RunnerFailure.Code.internal, message: lost.description,
                                    issues: [lost.message])
        #expect(throws: failure) { try driver.appSnapshot(Self.bundle) }
        #expect(throws: failure) { try driver.systemSnapshot() }
        #expect(throws: failure) { try driver.tap(x: 1, y: 2) }
        #expect(throws: failure) { try driver.typeText("hi") }
        #expect(!driver.stillThere(Self.flatNode(Self.goButton)))
        #expect(fake.calls == seen && fake.sent.isEmpty && !driver.inputSent)
    }

    /// A backend's other errors reach the engine as its own failure, carrying the tool's words.
    @Test func aBackendErrorIsAnInternalFailure() {
        let late = BackendError(kind: .deadline, step: "read", message: "the call missed its deadline")
        let fake = backend([Self.appRead()])
        fake.fail(.read, with: late)
        let driver = make(fake)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(throws: RunnerFailure(code: RunnerFailure.Code.internal, message: "read: the call missed its deadline",
                                      issues: ["the call missed its deadline"])) {
            try driver.appSnapshot(Self.bundle)
        }
        #expect(driver.lastError == late && !driver.unreachable && fake.calls[.read] == 1)
    }

    /// A companion that missed one deadline is not asked again in the same request: each later call throws that
    /// error at once, so a hung companion costs one deadline, not one per look.
    @Test func aMissedDeadlineStopsEveryLaterCall() {
        let late = BackendError(kind: .deadline, step: "read", message: "the call missed its deadline")
        let failure = RunnerFailure(code: RunnerFailure.Code.internal, message: late.description,
                                    issues: [late.message])
        let fake = backend([Self.appRead()])
        fake.fail(.read, with: late)
        let driver = make(fake, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid]))
        _ = driver.appState(Self.bundle)
        #expect(throws: failure) { try driver.systemSnapshot() }
        #expect(throws: failure) { try driver.tap(x: 1, y: 2) }
        #expect(!driver.stillThere(Self.flatNode(Self.goButton)))
        #expect(fake.log == [.read] && fake.sent.isEmpty)
        // The engine is told the driver has stopped; the session is not told the connection was lost, so it neither
        // restarts the companion nor sends the request again.
        #expect(driver.lastError == late && driver.connectionLost && !driver.unreachable)
    }

    /// A wait on a companion that missed a deadline ends at once: it makes no more calls, so looking again until the
    /// timeout, up to two minutes, would only wait.
    @Test func aMissedDeadlineEndsAWaitAtOnce() {
        let late = BackendError(kind: .deadline, step: "read", message: "the call missed its deadline")
        let fake = backend([Self.appRead()])
        fake.fail(.read, with: late)
        let clock = Clock()
        let driver = make(fake, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid]),
                          clock: clock)
        let request = TargetRequest(bundleId: Self.bundle, system: false, target: .id("go"), role: nil, index: nil,
                                    timeout: 120, gone: false)
        guard case .failure = RunnerEngine(device: driver).wait(request) else {
            Issue.record("a wait on a hung companion was met")
            return
        }
        #expect(clock.pauses.isEmpty, "the wait paused \(clock.pauses.count) times, for \(clock.time) s")
        #expect(fake.log == [.read])
    }

    /// The app's process could not be looked up: that is no answer, so the tree read next reports the failure, as a
    /// failed read does; with the connection lost, a wait for the app to leave ends at once.
    @Test func aFailedProcessLookupIsNotNotRunning() {
        let late = BackendError(kind: .deadline, step: "app list", message: "the call missed its deadline")
        let fake = backend([Self.appRead()])
        fake.fail(.appList, with: late)
        let driver = make(fake)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(throws: RunnerFailure(code: RunnerFailure.Code.internal, message: late.description,
                                      issues: [late.message])) {
            try driver.appSnapshot(Self.bundle)
        }
        #expect(fake.log == [.appList])

        let lost = backend([Self.appRead()])
        lost.fail(.appList, with: BackendError(kind: .unreachable, step: "app list", message: "gone"))
        #expect(make(lost).appState(Self.bundle) == .background)
    }
}
