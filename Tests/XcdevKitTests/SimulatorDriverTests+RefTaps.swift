import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A quick ref tap: the element at the ref's centre, from one point read, must be the one the ref named, of the app in
/// front, and enabled; anything else leaves the tap to a full read.
extension SimulatorDriverTests {
    /// A backend with the app in front and `answer` at every point, and a driver that knows the app's process.
    func refDriver(front: FrontApp? = FrontApp(pid: SimulatorDriverTests.appPid, isSystem: false),
                   answer: ScreenElement? = SimulatorDriverTests.goButton) -> (SimulatorDriver, FakeBackend) {
        let fake = backend([Self.appRead()])
        fake.fronts = [front]
        fake.elements = [answer]
        return (make(fake, memory: DriverMemory(lastGesture: nil, appPids: [Self.bundle: Self.appPid])), fake)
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
