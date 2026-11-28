import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A quick ref tap: the element at the ref's centre, from one point read, must be the one the ref named, of the app in
/// front, and enabled; anything else leaves the tap to a full read.
extension SimulatorDriverTests {
    /// A backend with the app in front and `answer` at every point, and a driver that knows the app's process.
    func refDriver(front: FrontApp? = FrontApp(pid: SimulatorDriverTests.appPid, isSystem: false),
                   answer: ScreenElement? = SimulatorDriverTests.goButton,
                   clock: Clock = Clock(), lastGesture: Double? = nil) -> (SimulatorDriver, FakeBackend) {
        let fake = backend([Self.appRead()])
        fake.fronts = [front]
        fake.elements = [answer]
        let memory = DriverMemory(lastGesture: lastGesture, appPids: [Self.bundle: Self.appPid])
        return (make(fake, memory: memory, clock: clock), fake)
    }

    @Test func stillThereWhenTheSameElementAnswers() {
        let (driver, fake) = refDriver()
        #expect(driver.stillThere(Self.flatNode(Self.goButton)))
        #expect(fake.calls == [.front: 1, .pointRead: 1])
    }

    @Test(arguments: [
        element(48, id: "go", label: "Go", frame: goButton.node.frame),
        element(9, id: "stop", label: "Go", frame: goButton.node.frame),
        element(9, id: "go", label: "Stop", frame: goButton.node.frame),
    ])
    func notStillThereWhenAnotherElementAnswers(_ other: ScreenElement) {
        let (driver, _) = refDriver(answer: other)
        #expect(!driver.stillThere(Self.flatNode(Self.goButton)))
        let (empty, _) = refDriver(answer: nil)
        #expect(!empty.stillThere(Self.flatNode(Self.goButton)))
    }

    @Test func notStillThereWhenTheAppIsNotInFront() {
        let fronts: [FrontApp?] = [
            FrontApp(pid: Self.springBoardPid, isSystem: true), FrontApp(pid: 777, isSystem: false), nil,
        ]
        for front in fronts {
            let (driver, fake) = refDriver(front: front)
            #expect(!driver.stillThere(Self.flatNode(Self.goButton)), "\(String(describing: front))")
            #expect(fake.calls[.pointRead] == nil)
        }
        // SpringBoard in front is never the app, even when its process was looked up.
        let springBoard = Self.element(9, id: "go", label: "Go", frame: Self.goButton.node.frame,
                                       pid: Self.springBoardPid)
        let (system, systemFake) = refDriver(front: FrontApp(pid: Self.springBoardPid, isSystem: true),
                                             answer: springBoard)
        systemFake.pids["com.apple.springboard"] = Self.springBoardPid
        _ = system.appState("com.apple.springboard")
        #expect(system.memory.appPids["com.apple.springboard"] == Self.springBoardPid)
        #expect(!system.stillThere(Self.flatNode(Self.goButton)))
        // An app process that no command has seen yet is not known to be the app.
        let fresh = backend([Self.appRead()])
        fresh.fronts = [FrontApp(pid: Self.appPid, isSystem: false)]
        fresh.elements = [Self.goButton]
        #expect(!make(fresh).stillThere(Self.flatNode(Self.goButton)))
        // A front that cannot be read is no answer.
        let (failing, fake) = refDriver()
        fake.fail(.front, with: BackendError(kind: .deadline, step: "front", message: "late"))
        #expect(!failing.stillThere(Self.flatNode(Self.goButton)))
        #expect(failing.lastError?.kind == .deadline)
    }

    @Test func notStillThereWhenDisabled() {
        let disabled = Self.element(9, id: "go", label: "Go", frame: Self.goButton.node.frame, enabled: false)
        let (driver, _) = refDriver(answer: disabled)
        #expect(!driver.stillThere(Self.flatNode(Self.goButton)))
    }

    /// A web page's elements are WebKit's, not the app's: a ref tap there takes the full read.
    @Test func notStillThereWhenThePidDiffers() {
        let webKit = Self.element(9, id: "go", label: "Go", frame: Self.goButton.node.frame, pid: 888)
        let (driver, _) = refDriver(answer: webKit)
        #expect(!driver.stillThere(Self.flatNode(Self.goButton)))
        // A failed point read is no answer either.
        let (failing, fake) = refDriver()
        fake.fail(.pointRead, with: BackendError(kind: .failed, step: "point read", message: "odd reply"))
        #expect(!failing.stillThere(Self.flatNode(Self.goButton)))
    }
}

/// What an action reads: a whole read where the engine looks at the tree, and only the front application around the
/// action itself, where no whole read would be reused.
extension SimulatorDriverTests {
    func target(_ target: TargetSpec, timeout: Double = 1) -> TargetRequest {
        TargetRequest(bundleId: Self.bundle, system: false, target: target, role: nil, index: nil, timeout: timeout,
                      gone: false)
    }

    /// A new command's engine, with the ref table the command before saved: `e1` is the Go button.
    func engineWithSavedRef(_ driver: SimulatorDriver) -> RunnerEngine {
        let goNode = Self.flatNode(Self.goButton)
        return RunnerEngine(device: driver, refs: ["e1": goNode.signature], lastRef: 1, refNodes: ["e1": goNode],
                            refScreen: Self.screen)
    }

    /// The front and one point read, then the tap. Whether the app still runs after it comes from its process, which
    /// the driver knows, so nothing more is read.
    @Test func aQuickRefTapMakesNoScreenRead() throws {
        let (driver, fake) = refDriver()
        _ = try engineWithSavedRef(driver).tap(target(.ref("e1"))).get()
        #expect(fake.log == [.front, .pointRead, .touch])
        #expect(fake.sent == [.touch(.tap(ScreenPoint(x: 201, y: 725)))])
    }

    @Test func anOrdinaryTapMakesOneScreenRead() throws {
        let (driver, fake) = refDriver()
        _ = try RunnerEngine(device: driver).tap(target(.id("go"))).get()
        #expect(fake.log == [.read, .touch])
    }

    /// A point needs no read at all: before and after the tap, whether the app runs comes from its process. With no
    /// process known yet, the backend is asked once for it.
    @Test func aPointTapMakesNoRead() throws {
        let (driver, fake) = refDriver()
        let tapped = try RunnerEngine(device: driver).tap(target(.point(x: 201, y: 725))).get()
        #expect(fake.log == [.touch] && tapped.x == 201 && tapped.y == 725)

        let fresh = backend([Self.appRead()])
        _ = try RunnerEngine(device: make(fresh)).tap(target(.point(x: 201, y: 725))).get()
        #expect(fresh.log == [.appList, .touch])
    }

    /// The first look after a tap reads the front, then the screen until it settles; each later look is one read,
    /// which the tree and the alert both use.
    @Test func aWaitAfterATapReadsTheFrontThenTheSettledScreen() throws {
        let clock = Clock()
        let (driver, fake) = refDriver(clock: clock)
        try driver.tap(x: 1, y: 2)
        let waited = RunnerEngine(device: driver).wait(target(.id("missing"), timeout: 0.3))
        #expect(throws: RunnerFailure.self) { try waited.get() }
        let laterLooks = clock.pauses.count
        let expected: [FakeBackend.Member] = [.touch, .front, .read, .read] + Array(repeating: .read, count: laterLooks)
        #expect(laterLooks >= 2 && fake.log == expected)
    }

    /// SpringBoard in front after a tap may mean an alert, which only a whole read shows.
    @Test func aSystemFrontAfterATapIsReadWholeForAnAlert() throws {
        let (driver, fake) = refDriver(front: FrontApp(pid: Self.springBoardPid, isSystem: true))
        fake.reads = [Self.systemRead(alert: true)]
        try driver.tap(x: 1, y: 2)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(driver.notes == [SimulatorDriver.behindAlertNote])
        // The read settles after the tap; the tree and the alert then use it.
        #expect(fake.log == [.touch, .front, .read, .read])
        #expect(try driver.appSnapshot(Self.bundle) == Self.standIn && driver.systemAlert() != nil)
        #expect(fake.log.count == 4)
    }

    /// Another application in front, with its own window.
    static let mapsRead = ScreenRead(root: element(2, label: "Maps", frame: screen, pid: 777,
                                                   [element(4, frame: screen, pid: 777)]),
                                     frontIsSystem: false, scale: 3, interfaceOrientation: .portrait)

    /// The front showed the app, and the settled read after a tap shows another app (a link opened Safari): the
    /// tree says at once that the app is not in front, with no wait for its tree.
    @Test func anotherAppInFrontAfterATapEndsTheTreeReadAtOnce() throws {
        let clock = Clock()
        let (driver, fake) = refDriver(clock: clock)
        fake.reads = [Self.mapsRead]
        try driver.tap(x: 1, y: 2)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(throws: RunnerFailure(code: RunnerFailure.Code.appNotForeground,
                                      message: "the app is in the background")) {
            try driver.appSnapshot(Self.bundle)
        }
        #expect(fake.log == [.touch, .front, .read, .read] && clock.pauses.isEmpty)
    }

    /// Through the engine: the tree after the tap reports the app in the background on its next look.
    @Test func theTreeAfterATapThatLeftTheAppSaysBackground() throws {
        let clock = Clock()
        let (driver, fake) = refDriver(clock: clock)
        fake.reads = [Self.appRead(), Self.mapsRead]
        var request = target(.id("go"))
        request.tree = true
        let tapped = try RunnerEngine(device: driver).tap(request).get()
        #expect(tapped.tree?.state == "background")
        #expect(clock.pauses == [0.3, 0.3] && fake.calls[.read] == 4)
    }

    /// An app still launching may have another application in front for a moment: its tree is waited for.
    @Test func aLaunchingAppIsWaitedForBehindAnotherApp() throws {
        let nothing = BackendError(kind: .nothingInFront, step: "read", message: "named no frontmost application")
        let clock = Clock()
        let (driver, fake) = refDriver(clock: clock)
        fake.fail(.read, with: nothing)
        fake.reads = [Self.mapsRead, Self.appRead()]
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(try driver.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
        #expect(clock.pauses == [0.25, 0.25])
        // Launched: the next `appState` finds the app in front, and another application after that ends the read.
        fake.reads = [Self.mapsRead]
        try driver.tap(x: 1, y: 2)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(throws: SimulatorDriver.notInFront) { try driver.appSnapshot(Self.bundle) }
        #expect(clock.pauses == [0.25, 0.25])

        // Nothing in front after input is the same: the front read says so.
        let (tapped, tappedFake) = refDriver(front: nil, clock: Clock(at: 10))
        tappedFake.reads = [Self.mapsRead, Self.mapsRead, Self.appRead()]
        try tapped.tap(x: 1, y: 2)
        #expect(tapped.appState(Self.bundle) == .foreground)
        #expect(try tapped.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
    }

    /// After input, the front alone answers: another application is background, nothing in front yet is an app
    /// still launching, and a failed call is left to the read that follows. A look past its deadline is no answer:
    /// it is not kept, and the read that follows is made.
    @Test func afterInputTheFrontAloneAnswers() throws {
        let answers: [(FrontApp?, AppRunState)] = [
            (FrontApp(pid: 777, isSystem: false), .background), (nil, .foreground),
        ]
        for (front, state) in answers {
            let (driver, fake) = refDriver(front: front)
            try driver.press(x: 1, y: 2, duration: 1)
            #expect(driver.appState(Self.bundle) == state)
            #expect(fake.log == [.touch, .front])
        }
        let (failing, fake) = refDriver()
        fake.fail(.front, with: BackendError(kind: .deadline, step: "front", message: "late"))
        try failing.typeText("a")
        #expect(failing.appState(Self.bundle) == .foreground && failing.lastError == nil && !failing.connectionLost)
        #expect(fake.log == [.keys, .front])
        #expect(try failing.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
        #expect(fake.log.prefix(3) == [.keys, .front, .read])
    }

    /// The front `stillThere` read answers only the `appState` right after it, and a whole read made before it is
    /// not used after it.
    @Test func aFrontFromStillThereAnswersOnce() throws {
        let (driver, fake) = refDriver()
        _ = driver.appState(Self.bundle)
        #expect(driver.stillThere(Self.flatNode(Self.goButton)))
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(fake.log == [.read, .front, .pointRead])
        #expect(try driver.appSnapshot(Self.bundle) == Self.appRead().root.snapshot)
        #expect(fake.log == [.read, .front, .pointRead, .read])

        // Used once: the `appState` after the next makes the whole read again.
        let (twice, twiceFake) = refDriver()
        #expect(twice.stillThere(Self.flatNode(Self.goButton)))
        _ = twice.appState(Self.bundle)
        _ = twice.appState(Self.bundle)
        #expect(twiceFake.log == [.front, .pointRead, .read])

        // Input after `stillThere` ends its answer: the next `appState` asks for the front itself.
        let (tapped, tappedFake) = refDriver()
        #expect(tapped.stillThere(Self.flatNode(Self.goButton)))
        try tapped.tap(x: 1, y: 2)
        _ = tapped.appState(Self.bundle)
        #expect(tappedFake.log == [.front, .pointRead, .touch, .front])
    }
}
