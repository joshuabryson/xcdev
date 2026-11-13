import ApplicationServices
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `MacDriver` as `DeviceDriving`.
@Suite struct MacDriverTests {
    static let window = MacSnapshotTests.window([
        MacSnapshotTests.text, MacSnapshotTests.button, MacSnapshotTests.field, MacSnapshotTests.row,
    ])

    @Test func aRunningAppIsForegroundHiddenOrNotAndAGoneOneIsNotRunning() {
        let api = FakeAccessibility(app: FakeApp(windows: [Self.window], hidden: true))
        let driver = MacDriver(pid: 7, api: api)
        #expect(driver.appState("dev.x") == .foreground)
        api.setRunning(false)
        #expect(driver.appState("dev.x") == .notRunning)
    }

    @Test func theSnapshotIsTheWindowTreeAndTheScaleIsTheWindowsScreens() throws {
        let api = FakeAccessibility(app: FakeApp(windows: [Self.window], scale: 1))
        let driver = MacDriver(pid: 7, api: api)
        let root = try driver.appSnapshot("dev.x")
        #expect(root.children.first?.children.count == 4 && driver.scale == 1 && driver.orientation == "none")
        // A read acts on nothing.
        #expect(driver.lastScene?.windows.count == 1 && driver.keyboardAppears == false && api.events.isEmpty)
        var nodes: [FlatNode] = []
        TreeBuilder.flatten(root, source: .app, into: &nodes)
        let button = try #require(nodes.first { $0.identifier == "increment" })
        #expect(try api.string(kAXIdentifierAttribute, of: driver.element(of: button)) == "increment")
    }

    @Test func anAppWithNoWindowGivesAnEmptySnapshotTheEngineCanReport() throws {
        let api = FakeAccessibility(app: FakeApp(windows: []))
        let engine = RunnerEngine(device: MacDriver(pid: 7, api: api))
        let request = TreeRequest(bundleId: "dev.x", system: false, all: false)
        guard case .success(let tree) = engine.tree(request) else { Issue.record("the tree failed"); return }
        // The session sets hidden, not the engine.
        #expect(tree.elements.isEmpty && tree.state == "foreground" && tree.hidden == nil)
    }

    @Test func aFailedAttributeReadBecomesARunnerFailureNamingThePromptPossibility() {
        let api = FakeAccessibility(app: FakeApp(windows: [Self.window]))
        api.failing = ["increment"]
        let engine = RunnerEngine(device: MacDriver(pid: 7, api: api))
        let request = TreeRequest(bundleId: "dev.x", system: false, all: false)
        guard case .failure(let failure) = engine.tree(request) else { Issue.record("expected a failure"); return }
        #expect(failure.code == RunnerFailure.Code.internal && failure.message.contains("system prompt"))
        let gone = MacDriver.failure(for: .elementGone("AXRole"), during: "reading the tree")
        #expect(gone.code == RunnerFailure.Code.internal
                && gone.message == "the element is no longer there; the app may have quit or the window closed")
    }

    /// A read that loses the application's own window list (the app rebuilding its windows) is made once more; a list
    /// still gone then is the read's failure, as before.
    @Test func aReadThatLosesTheWindowListIsMadeOnceMoreThenFails() throws {
        let api = FakeAccessibility(app: FakeApp(windows: [Self.window]))
        api.loseWindowList(forReads: 1)
        let driver = MacDriver(pid: 7, api: api)
        #expect(try driver.appSnapshot("dev.x").children.first?.children.count == 4)
        api.loseWindowList(forReads: 2)
        let error = #expect(throws: RunnerFailure.self) { try driver.appSnapshot("dev.x") }
        #expect(error?.message == "the element is no longer there; the app may have quit or the window closed")
        #expect(error?.issues == ["reading the tree: elementGone(\"AXWindows\")"])
    }

    /// The engine re-reads the tree while it polls, so an element met again must keep its token, not grow the table.
    /// Creating an application element and comparing two of them are local: no app is asked anything.
    @Test func theRealTableGivesAnElementMetAgainItsFirstToken() {
        let api = SystemAccessibility()
        let first = api.application(pid: 7)
        #expect(api.application(pid: 7) == first && api.application(pid: 8) == AXElement(token: first.token + 1))
        #expect(throws: MacAXError.elementGone(kAXRoleAttribute)) {
            try api.string(kAXRoleAttribute, of: AXElement(token: 99))
        }
    }

    /// A window's top-left often sits on a screen's top edge, which the screen's frame leaves out, so the screen that
    /// counts is the one under the window's centre. The second screen's top edge is Quartz y -458 (982 - 1440).
    @Test func theScaleIsTheScreenUnderTheWindowsCentre() {
        let frames = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: 0, width: 2560, height: 1440)]
        #expect(SystemAccessibility.screenIndex(containing: ScreenRect(x: 1600, y: -458, w: 900, h: 552),
                                                frames: frames) == 1)
        #expect(SystemAccessibility.screenIndex(containing: ScreenRect(x: 0, y: 0, w: 900, h: 552),
                                                frames: frames) == 0)
        #expect(SystemAccessibility.screenIndex(containing: ScreenRect(x: 9000, y: 0, w: 10, h: 10),
                                                frames: frames) == nil)
    }

    @Test func theSystemAndAlertsAreNotAMacThing() {
        let driver = MacDriver(pid: 7, api: FakeAccessibility(app: FakeApp(windows: [Self.window])))
        #expect(driver.systemAlert() == nil)
        let refused = #expect(throws: RunnerFailure.self) { try driver.systemSnapshot() }
        #expect(refused?.code == RunnerFailure.Code.unsupported)
    }

    /// A driver over an app's fake Accessibility, and the nodes of its first tree.
    struct Driven {
        let driver: MacDriver
        let api: FakeAccessibility
        let nodes: [FlatNode]

        func node(_ id: String) throws -> FlatNode { try #require(nodes.first { $0.identifier == id }) }
    }

    func driver(_ app: FakeApp = FakeApp(windows: [Self.window])) throws -> Driven {
        let api = FakeAccessibility(app: app)
        let driver = MacDriver(pid: 7, api: api)
        var nodes: [FlatNode] = []
        TreeBuilder.flatten(try driver.appSnapshot("dev.x"), source: .app, into: &nodes)
        return Driven(driver: driver, api: api, nodes: nodes)
    }

    @Test func aTapPressesAButtonAndFocusesAField() throws {
        let mac = try driver()
        try mac.driver.tap(node: try mac.node("increment"))
        try mac.driver.tap(node: try mac.node("name"))
        #expect(mac.api.events == ["AXPress increment", "set AXFocused name bool(true)"])
    }

    @Test func aTapOnAnElementWithoutAPressActionIsNotHittable() throws {
        let mac = try driver()
        let failure = #expect(throws: RunnerFailure.self) { try mac.driver.tap(node: try mac.node("count")) }
        #expect(failure?.code == RunnerFailure.Code.notHittable && failure?.message.contains("no press action") == true)
    }

    /// A press on a pop-up or menu button opens its menu on the person's screen (measured 2026-10-20 on a menu-style
    /// `Picker`: a window at the pop-up menu level within 1 s, still there 3 s later), so the tap is refused unpressed.
    @Test func aTapOnAPopUpOrMenuButtonIsRefusedAndNothingIsPressed() throws {
        let picker = FakeNode(role: "AXPopUpButton", value: "One", identifier: "picker",
                              frame: ScreenRect(x: 2574, y: 400, w: 72, h: 24), actions: ["AXPress"])
        let menu = FakeNode(role: "AXMenuButton", title: "Actions", identifier: "actions",
                            frame: ScreenRect(x: 2674, y: 400, w: 72, h: 24), actions: ["AXPress"])
        let mac = try driver(FakeApp(windows: [MacSnapshotTests.window([picker, menu])]))
        for id in ["picker", "actions"] {
            let refused = #expect(throws: RunnerFailure.self) { try mac.driver.tap(node: try mac.node(id)) }
            #expect(refused?.code == RunnerFailure.Code.unsupported && refused?.message == MacDriver.Refusal.popUpMenu)
        }
        #expect(mac.api.events.isEmpty)
    }

    /// The real AXShowMenu answers cannotComplete though the menu opens, so the fake answers false and the driver goes
    /// on.
    @Test func aLongPressShowsTheContextMenuWhateverTheActionAnswers() throws {
        var row = MacSnapshotTests.row
        row.actions = ["AXPress", "AXShowMenu"]
        let menu = try driver(FakeApp(windows: [MacSnapshotTests.window([row])]))
        try menu.driver.press(node: try menu.node("row-35"), duration: 1)
        #expect(menu.api.events == ["AXShowMenu row-35"])
        let plain = try driver()
        let refused = #expect(throws: RunnerFailure.self) {
            try plain.driver.press(node: try plain.node("increment"), duration: 1)
        }
        #expect(refused?.code == RunnerFailure.Code.notHittable && refused?.message.contains("no context menu") == true)
    }

    @Test func typingPostsOneEventPerCharacterWithControlKeysForNewlineTabAndDelete() throws {
        let mac = try driver()
        try mac.driver.focus(node: try mac.node("name"))
        try mac.driver.typeText("\u{8}hé\t\n")
        #expect(mac.api.events.dropFirst() == ["key 51", "key \"h\"", "key \"é\"", "key 48", "key 36"])
        let field = AXElement(token: try #require(mac.api.token(of: "name")))
        #expect(try mac.api.string(kAXValueAttribute, of: field) == "vhé")
    }

    @Test func aLongTextGoesThroughWhole() throws {
        let mac = try driver()
        try mac.driver.focus(node: try mac.node("name"))
        try mac.driver.typeText(String(repeating: "x", count: 2000))
        #expect(mac.api.events.count == 2001)
        let field = AXElement(token: try #require(mac.api.token(of: "name")))
        #expect(try mac.api.string(kAXValueAttribute, of: field) == "v1" + String(repeating: "x", count: 2000))
    }

    @Test func aFieldThatWillNotFocusIsNotHittableAndClearSetsTheFocusedValueToEmpty() throws {
        let mac = try driver()
        let refused = #expect(throws: RunnerFailure.self) { try mac.driver.focus(node: try mac.node("increment")) }
        #expect(refused?.code == RunnerFailure.Code.notHittable && refused?.message.contains("keyboard focus") == true)
        try mac.driver.focus(node: try mac.node("name"))
        try mac.driver.pressKey("a", command: true)
        #expect(mac.api.events.last == "set AXValue name string(\"\")")
        let chord = #expect(throws: RunnerFailure.self) { try mac.driver.pressKey("s", command: true) }
        #expect(chord?.code == RunnerFailure.Code.unsupported && chord?.message == MacDriver.Refusal.noChord)
    }

    @Test func aFocusReadThatFailsIsReportedLikeAnyOtherAXError() throws {
        let mac = try driver()
        let field = try mac.node("name")
        mac.api.failing = ["name"]
        let failure = #expect(throws: RunnerFailure.self) { try mac.driver.focus(node: field) }
        #expect(failure?.message.contains("system prompt") == true)
    }

    @Test func aSwipeScrollsTheEnclosingScrollAreaByItsBarAndADirectionDragScrollsTheFirstOne() throws {
        let bar = FakeNode(role: "AXScrollBar", subrole: "AXVerticalScrollBar", value: "0", identifier: "vbar",
                           frame: ScreenRect(x: 2900, y: 400, w: 10, h: 200))
        let content = FakeNode(role: "AXGroup", identifier: "content",
                               frame: ScreenRect(x: 2574, y: 400, w: 300, h: 800), children: [MacSnapshotTests.row])
        let area = FakeNode(role: "AXScrollArea", identifier: "list",
                            frame: ScreenRect(x: 2574, y: 400, w: 300, h: 200), children: [content, bar])
        let mac = try driver(FakeApp(windows: [MacSnapshotTests.window([area])]))
        #expect(try mac.driver.scroll(node: try mac.node("row-35"), direction: .up) == true)
        #expect(mac.api.events.last == "set AXValue vbar number(0.25)")       // visible 200 of 800: a quarter per page
        try mac.driver.drag(from: ScreenPoint(x: 100, y: 300), to: ScreenPoint(x: 100, y: 100), duration: 0.3)
        #expect(mac.api.events.last == "set AXValue vbar number(0.5)")
        let outside = #expect(throws: RunnerFailure.self) {
            try mac.driver.scroll(node: try mac.node("list"), direction: .left)
        }
        #expect(outside?.code == RunnerFailure.Code.notHittable)              // no horizontal bar
    }

    @Test func whatABackgroundMacAppCannotDoIsRefusedWithTheReason() throws {
        let mac = try driver()
        let click = #expect(throws: RunnerFailure.self) { try mac.driver.tap(x: 10, y: 10) }
        #expect(click?.code == RunnerFailure.Code.unsupported && click?.message == MacDriver.Refusal.pointClick)
        #expect(throws: RunnerFailure.self) { try mac.driver.press(x: 10, y: 10, duration: 1) }
        let button = #expect(throws: RunnerFailure.self) { _ = try mac.driver.pressButton(.home) }
        #expect(button?.message == "a Mac has no hardware buttons; "
                + "use `xcd ui menu` for the app's commands or `xcd ui tap` on an element")
        let rotate = #expect(throws: RunnerFailure.self) { try mac.driver.rotate(to: .landscapeLeft) }
        #expect(rotate?.message == "a Mac window does not rotate; use `xcd ui rotate` on a simulator device instead")
        #expect(mac.driver.setPasteboard(image: Data([0x89, 0x50])) == false)
    }
}
