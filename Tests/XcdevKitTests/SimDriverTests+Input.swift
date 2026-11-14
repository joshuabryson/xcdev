import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// Gestures, typing, keys, buttons, and rotation through the simulator driver, and the hit test that lets a ref tap
/// skip its read.
extension SimDriverTests {
    @Test func textOutsideTheKeyTableIsRefusedBeforeAnyKey() throws {
        let driver = makeDriver()
        let refusal = RunnerFailure(
            code: RunnerFailure.Code.unsupported,
            message: "this text has characters xcd cannot type yet: é 日; use `--driver runner` for it")
        #expect(throws: refusal) { try driver.typeText("Hi é, 日 é") }
        #expect(sender.events.isEmpty)
        try driver.typeText("Hi")
        #expect(sender.events == ["key 225 down", "key 11 down", "key 11 up", "key 225 up", "key 12 down", "key 12 up"])
    }

    @Test func keysComeFromTheKeyTable() throws {
        let driver = makeDriver()
        try driver.pressKey("a", command: true)
        #expect(sender.events == ["key 227 down", "key 4 down", "key 4 up", "key 227 up"])
        let refused = #expect(throws: RunnerFailure.self) { try driver.pressKey("é", command: false) }
        #expect(refused?.code == RunnerFailure.Code.unsupported && sender.events.count == 4)
    }

    @Test func homeIsTheButtonUsage() throws {
        let driver = makeDriver()
        #expect(try driver.pressButton(.home))
        #expect(sender.events == ["button 64 down", "pause 0.1", "button 64 up"])
        for button in [HardwareButton.action, .camera] {
            let refusal = RunnerFailure(
                code: RunnerFailure.Code.unsupported,
                message: "the \(button) button goes through the runner for now; use `--driver runner`")
            #expect(throws: refusal) { try driver.pressButton(button) }
        }
        #expect(sender.events.count == 3)
    }

    @Test func rotationIsRefusedWithTheRunnerAsTheWayOut() {
        let driver = makeDriver()
        let refusal = RunnerFailure(code: RunnerFailure.Code.unsupported,
                                    message: "rotation goes through the runner for now; use `--driver runner`")
        #expect(throws: refusal) { try driver.rotate(to: .landscapeLeft) }
        #expect(sender.events.isEmpty && driver.orientation == "portrait")
    }

    @Test func thePasteboardIsNeverWritten() {
        let driver = makeDriver()
        driver.setPasteboard(text: "hi")
        #expect(!driver.setPasteboard(image: Data([0x89, 0x50])) && sender.events.isEmpty)
        #expect(driver.keyboardAppears && driver.scale == 3)
    }

    @Test func pressesAndDragsGoThroughTheGeometry() throws {
        let driver = makeDriver()
        try driver.press(x: 201, y: 437, duration: 1)
        try driver.drag(from: ScreenPoint(x: 0, y: 0), to: ScreenPoint(x: 0, y: 10), duration: 0.1)
        #expect(Array(sender.events.prefix(3)) == ["touch began 0.5,0.5", "pause 1.0", "touch ended 0.5,0.5"])
        #expect(sender.events.filter { $0.hasPrefix("touch") }.last == "touch ended 0.0,\(10.0 / 874.0)")
    }

    /// Every node, the grid's alert too, says whether it has focus. With none focused and no keyboard up there is
    /// nowhere to type, as the runner says, rather than a paste of whatever the pasteboard holds.
    @Test func typingUnderAGridAlertWithNoKeyboardIsNothingFocused() {
        channel.frontmostElement = Self.app()
        channel.hits = { _, _ in Self.node(9, "Allow", Self.phone, pid: 40) }
        let engine = RunnerEngine(device: makeDriver())
        let scope = ActionScope(bundleId: "app", system: false, timeout: 1, tree: false)
        let typed = engine.enterText(TypeRequest(scope: scope, text: "hi", into: nil, clear: false, submit: false))
        #expect(throws: RunnerEngine.nothingFocused) { try typed.get() }
        #expect(sender.events.allSatisfy { $0.hasPrefix("pause") })
    }

    // MARK: - Ref taps without a read

    @Test func stillThereComparesTheHitWithTheRef() throws {
        let root = Self.app()
        channel.frontmostElement = root
        let driver = makeDriver()
        let goButton = try goNode(readBy: driver)
        let button = root.children[0].children[0]
        // The button's centre, (201, 366), is the same point on an upright panel.
        channel.hits = { x, y in x == 201 && y == 366 ? button : nil }
        #expect(driver.stillThere(goButton))

        // Something else is there: another label, identifier, role, or process; or nothing.
        let frame = NSValue(rect: Self.goFrame)
        let others = [
            FakeAXElement(pid: 10, values: [61: 9, 25: "Go", 33: "Stop", 21: frame]),
            FakeAXElement(pid: 10, values: [61: 9, 25: "go", 33: "Go", 21: frame]),
            Self.node(48, "Go", Self.goFrame),
            Self.node(9, "Go", Self.goFrame, pid: 5),
        ]
        for other in others {
            channel.hits = { _, _ in other }
            #expect(!driver.stillThere(goButton))
        }
        channel.hits = { _, _ in nil }
        #expect(!driver.stillThere(goButton))

        // After a request went unanswered, the next read probes the service first, so no hit is trusted before it.
        channel.hits = { _, _ in button }
        channel.abandoned = 1
        #expect(!driver.stillThere(goButton))
    }

    /// An alert puts SpringBoard in front (R15), and a hit outside the alert's box can still name the app's element.
    @Test func aRefUnderAnAlertIsNotStillThere() throws {
        let root = Self.app()
        channel.frontmostElement = root
        let driver = makeDriver()
        let goButton = try goNode(readBy: driver)
        channel.hits = { _, _ in root.children[0].children[0] }
        #expect(driver.stillThere(goButton))
        channel.frontmostElement = Self.springBoard()
        #expect(!driver.stillThere(goButton))
    }

    @Test func nothingIsStillThereBeforeTheAppIsRead() throws {
        channel.frontmostElement = Self.app()
        let goButton = try goNode(readBy: makeDriver())
        channel.hits = { _, _ in Self.node(9, "Go", Self.goFrame) }
        #expect(!makeDriver().stillThere(goButton))
    }

    /// The Go button as the engine holds it, from a tree `driver` reads.
    func goNode(readBy driver: SimDriver) throws -> FlatNode {
        var nodes: [FlatNode] = []
        TreeBuilder.flatten(try driver.appSnapshot("app"), source: .app, into: &nodes)
        return try #require(nodes.first { $0.identifier == "Go" })
    }
}
