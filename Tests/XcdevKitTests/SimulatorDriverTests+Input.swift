import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Touches, keys, buttons, turns, and the pasteboard, as the driver sends them to its backend.
extension SimulatorDriverTests {
    @Test func aTapSendsATouchAndMarksTheGesture() throws {
        let clock = Clock(at: 42)
        let fake = backend([Self.appRead()])
        let driver = make(fake, clock: clock)
        #expect(!driver.inputSent && driver.memory.lastGesture == nil)
        try driver.tap(x: 10, y: 20)
        #expect(fake.sent == [.touch(.tap(ScreenPoint(x: 10, y: 20)))])
        #expect(driver.inputSent && driver.memory.lastGesture == 42)

        clock.time = 50
        let goNode = Self.flatNode(Self.goButton)
        let centre = ScreenPoint(x: 201, y: 725)
        try driver.press(x: 1, y: 2, duration: 1.5)
        try driver.drag(from: ScreenPoint(x: 5, y: 6), to: ScreenPoint(x: 7, y: 8), duration: 0.3)
        try driver.tap(node: goNode)
        try driver.press(node: goNode, duration: 2)
        try driver.focus(node: goNode)
        #expect(Array(fake.sent.dropFirst()) == [
            .touch(.hold(ScreenPoint(x: 1, y: 2), seconds: 1.5)),
            .touch(.drag(from: ScreenPoint(x: 5, y: 6), to: ScreenPoint(x: 7, y: 8), seconds: 0.3)),
            .touch(.tap(centre)), .touch(.hold(centre, seconds: 2)), .touch(.tap(centre)),
        ])
        #expect(driver.memory.lastGesture == 50)
    }

    @Test func aStoppingDragSendsTheTouchAndMarksTheGesture() throws {
        let clock = Clock(at: 42)
        let fake = backend([Self.appRead()])
        let driver = make(fake, clock: clock)
        try driver.stoppingDrag(from: ScreenPoint(x: 5, y: 6), to: ScreenPoint(x: 7, y: 80), duration: 0.3)
        #expect(fake.sent == [
            .touch(.stoppingDrag(from: ScreenPoint(x: 5, y: 6), to: ScreenPoint(x: 7, y: 80), seconds: 0.3)),
        ])
        #expect(driver.inputSent && driver.memory.lastGesture == 42)
    }

    /// A touch whose call failed may still have happened: it counts as sent, so it is never sent again.
    @Test func aFailedTouchStillCountsAsSent() {
        let late = BackendError(kind: .deadline, step: "tap", message: "the call missed its deadline")
        let fake = backend([Self.appRead()])
        fake.fail(.touch, with: late)
        let driver = make(fake, clock: Clock(at: 7))
        #expect(throws: RunnerFailure(code: RunnerFailure.Code.internal, message: late.description,
                                      issues: [late.message])) {
            try driver.tap(x: 1, y: 2)
        }
        #expect(driver.inputSent && driver.memory.lastGesture == 7 && driver.lastError == late)
    }

    @Test func typingSendsKeyTableStrokes() throws {
        let fake = backend([Self.appRead()])
        let driver = make(fake)
        try driver.typeText("Hi!\n")
        try driver.pressKey("a", command: true)
        let strokes = try KeyTable.strokes(for: "Hi!\n").get()
        #expect(fake.sent == [.keys(strokes), .keys([try #require(KeyTable.named("a", command: true))])])
        // Keys are input, but no gesture: the read after them does not wait for the screen to settle.
        #expect(driver.inputSent && driver.memory.lastGesture == nil)
    }

    @Test func textOutsideTheTableIsRefusedNamingTheFirstCharacter() throws {
        let fake = backend([Self.appRead()])
        let driver = make(fake)
        let refusal = try #require(driver.refusal(forText: "café über"))
        #expect(refusal == RunnerFailure(code: RunnerFailure.Code.unsupported,
                                         message: "\(SimulatorDriver.untypeable); it cannot type: é"))
        #expect(driver.refusal(forText: "cafe uber") == nil)
        #expect(throws: refusal) { try driver.typeText("café") }
        #expect(fake.sent.isEmpty && !driver.inputSent)
    }

    @Test func homeIsPressedAndActionIsAbsent() throws {
        let fake = backend([Self.appRead()])
        let driver = make(fake)
        #expect(try driver.pressButton(.home))
        #expect(try !driver.pressButton(.action))
        #expect(try !driver.pressButton(.camera))
        #expect(fake.sent == [.button(.home)] && fake.calls[.button] == 1)
    }

    /// The device's orientation is read before the turn, then until it reports the turn; the interface goes on turning
    /// after that, and UIKit drops touches while it does, so the turn returns 0.6 s later.
    @Test func rotateConfirmsWithThePhysicalOrientation() throws {
        let clock = Clock()
        let fake = backend([Self.appRead()])
        fake.orientations = [.portrait, .portrait, nil, .landscapeLeft]
        let driver = make(fake, clock: clock)
        try driver.rotate(to: .landscapeLeft)
        #expect(fake.sent == [.orientation(.landscapeLeft)] && driver.inputSent)
        #expect(fake.log == [.orientation, .setOrientation, .orientation, .orientation, .orientation])
        #expect(clock.pauses == [0.1, 0.1, 0.6] && driver.notes.isEmpty)

        // A backend that cannot turn the device is refused before anything is sent.
        let fixed = FakeBackend(capabilities: BackendCapabilities(buttons: [.home], rotates: false,
                                                                  readsAppBehindAlerts: false, imagePasteboard: false))
        let refusing = make(fixed)
        #expect(throws: RunnerFailure.self) { try refusing.rotate(to: .landscapeLeft) }
        #expect(fixed.sent.isEmpty && !refusing.inputSent)
    }

    /// An app that supports only portrait stays portrait while the device turns; the device's own turn shows within
    /// 2 s, and when it does not, that is said, not failed.
    @Test func rotateThatNeverShowsIsANoteNotAFailure() throws {
        let clock = Clock()
        let fake = backend([Self.appRead()])
        fake.orientations = [.portrait]
        let driver = make(fake, clock: clock)
        try driver.rotate(to: .landscapeRight)
        #expect(driver.notes == ["the device did not report the turn within 2 s"])
        #expect(clock.time > 1.8 && clock.time <= 2, "waited \(clock.time) s")
        #expect(clock.pauses.allSatisfy { $0 == 0.1 })
    }

    /// The turn was sent and is never sent again, so a look at the device's orientation that fails is said, not
    /// failed; a lost connection still ends the request.
    @Test func aTurnWhoseCheckFailsIsANote() throws {
        let fake = backend([Self.appRead()])
        fake.orientations = [.portrait]
        fake.pass(.orientation)
        fake.fail(.orientation, with: BackendError(kind: .failed, step: "orientation", message: "odd reply"))
        let driver = make(fake)
        try driver.rotate(to: .landscapeLeft)
        #expect(fake.sent == [.orientation(.landscapeLeft)])
        #expect(fake.log == [.orientation, .setOrientation, .orientation])
        #expect(driver.notes == ["the device did not report the turn within 2 s"])

        let lost = backend([Self.appRead()])
        lost.orientations = [.portrait]
        lost.pass(.orientation)
        lost.fail(.orientation, with: BackendError(kind: .unreachable, step: "orientation", message: "gone"))
        let cut = make(lost)
        #expect(throws: RunnerFailure.self) { try cut.rotate(to: .landscapeLeft) }
        #expect(cut.connectionLost && cut.notes.isEmpty)
    }

    /// A turn to the orientation the device already has sends nothing and waits for nothing.
    @Test func aTurnToTheCurrentOrientationSendsNothing() throws {
        let clock = Clock()
        let fake = backend([Self.appRead()])
        fake.orientations = [.landscapeLeft]
        let driver = make(fake, clock: clock)
        try driver.rotate(to: .landscapeLeft)
        #expect(fake.sent.isEmpty && !driver.inputSent && fake.log == [.orientation])
        #expect(clock.pauses.isEmpty && driver.notes.isEmpty)
    }

    /// The read before the turn only spares a turn: one that fails, even past its deadline, leaves the orientation
    /// unknown, so the turn is sent, and nothing about that read fails the request.
    @Test func aFailedReadBeforeATurnStillTurns() throws {
        for kind in [BackendError.Kind.deadline, .failed] {
            let clock = Clock()
            let fake = backend([Self.appRead()])
            fake.fail(.orientation, with: BackendError(kind: kind, step: "orientation", message: "no answer"))
            fake.orientations = [.landscapeLeft]
            let driver = make(fake, clock: clock)
            try driver.rotate(to: .landscapeLeft)
            #expect(fake.sent == [.orientation(.landscapeLeft)], "\(kind)")
            #expect(fake.log == [.orientation, .setOrientation, .orientation], "\(kind)")
            #expect(clock.pauses == [0.6] && driver.notes.isEmpty, "\(kind)")
            #expect(driver.lastError == nil && !driver.connectionLost, "\(kind)")
        }
    }

    /// A connection lost before the turn ends the request with nothing sent, so the session may send it again on a
    /// new companion.
    @Test func aConnectionLostBeforeATurnSendsNothing() {
        let fake = backend([Self.appRead()])
        fake.fail(.orientation, with: BackendError(kind: .unreachable, step: "orientation", message: "gone"))
        let driver = make(fake)
        #expect(throws: RunnerFailure.self) { try driver.rotate(to: .landscapeLeft) }
        #expect(fake.sent.isEmpty && !driver.inputSent && driver.connectionLost && fake.log == [.orientation])
    }

    @Test func theImagePasteboardIsRefused() {
        let fake = backend([Self.appRead()])
        let driver = make(fake)
        #expect(!driver.setPasteboard(image: Data([0x89, 0x50, 0x4E, 0x47])))
        #expect(fake.sent.isEmpty && fake.calls.isEmpty && !driver.inputSent)
    }

    /// The engine pastes only when the device cannot say what has keyboard focus, and idb says it for every element:
    /// typing into a focused field with no keyboard up goes in as keys. A paste would put the text on the pasteboard
    /// and then press Command-V, which the backend would receive.
    @Test func textSetPasteboardIsNeverReached() throws {
        let field = ScreenElement(
            node: SnapshotNode(elementType: 49, identifier: "name", label: "", value: nil, placeholder: "Name",
                               frame: ScreenRect(x: 24, y: 300, w: 354, h: 44), enabled: true, selected: false,
                               children: [], focused: true),
            pid: Self.appPid, children: [])
        let fake = backend([Self.appRead([field])])
        let engine = RunnerEngine(device: make(fake))
        let scope = ActionScope(bundleId: Self.bundle, system: false, timeout: 1, tree: false)
        let typed = engine.enterText(TypeRequest(scope: scope, text: "hello", into: nil, clear: false, submit: false))
        #expect(try typed.get().method == "keyboard")
        #expect(fake.sent == [.keys(try KeyTable.strokes(for: "hello").get())])
    }

    /// A reply whose elements carry no traits says nothing has keyboard focus, so typing with no keyboard up is
    /// refused: it never takes the paste path, whose pasteboard step does nothing on this driver, and then reports
    /// the text pasted.
    @Test func aReadWithoutTraitsNeverPastes() throws {
        let json = #"""
        {"elements": [{"type": "Application", "label": "SampleApp", "pid": 501,
          "frame": {"x": 0, "y": 0, "width": 402, "height": 874}, "children": [
          {"type": "Window", "frame": {"x": 0, "y": 0, "width": 402, "height": 874}, "children": [
            {"type": "TextField", "identifier": "name", "placeholder": "Name",
             "frame": {"x": 24, "y": 300, "width": 354, "height": 44}}]}]}]}
        """#
        let root = try IdbTranslation.root(fromJSON: json)
        let fake = backend([ScreenRead(root: root, frontIsSystem: false, scale: 3, interfaceOrientation: .portrait)])
        let engine = RunnerEngine(device: make(fake))
        let scope = ActionScope(bundleId: Self.bundle, system: false, timeout: 1, tree: false)
        let typed = engine.enterText(TypeRequest(scope: scope, text: "hello", into: nil, clear: false, submit: false))
        guard case .failure(let failure) = typed else {
            Issue.record("typed with nothing focused, by \(String(describing: try? typed.get().method))")
            return
        }
        #expect(failure.code == RunnerFailure.Code.nothingFocused)
        #expect(fake.sent.isEmpty)
    }
}
