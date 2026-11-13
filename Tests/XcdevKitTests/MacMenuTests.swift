import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The menu bar as paths, and a press by path.
@Suite struct MacMenuTests {
    static func item(_ title: String, enabled: Bool = true, children: [FakeNode] = []) -> FakeNode {
        let menu = FakeNode(role: "AXMenu", frame: ScreenRect(x: 0, y: 0, w: 100, h: 60), children: children)
        return FakeNode(role: "AXMenuItem", title: title, frame: ScreenRect(x: 0, y: 0, w: 100, h: 20),
                        enabled: enabled, actions: ["AXPress"], children: children.isEmpty ? [] : [menu])
    }
    static func bar(_ title: String, _ items: [FakeNode]) -> FakeNode {
        FakeNode(role: "AXMenuBarItem", title: title, frame: ScreenRect(x: 0, y: 0, w: 60, h: 22), actions: ["AXPress"],
                 children: [FakeNode(role: "AXMenu", frame: ScreenRect(x: 0, y: 0, w: 100, h: 100), children: items)])
    }
    static let menuBar = [
        bar("Apple", [item("Sleep")]),
        bar("File", [
            item("New"), item("Save...", enabled: false), item("Export", children: [item("PDF"), item("PNG")]),
        ]),
        bar("Probe", [item("Bump by ten"), item("Services", children: [item("Open man Page")])]),
    ]

    @Test func theBarIsListedAsPathsWithDisabledMarkedAndServicesLeftOut() throws {
        let api = FakeAccessibility(app: FakeApp(windows: [], menuBar: Self.menuBar))
        let items = try MacMenu(api: api, app: api.application(pid: 7)).items()
        #expect(items.map(\.path) == [
            "Apple > Sleep", "File > New", "File > Save…", "File > Export > PDF", "File > Export > PNG",
            "Probe > Bump by ten",
        ])
        #expect(items.map(\.enabled) == [true, true, false, true, true, true])
    }

    /// The Apple menu's items sleep, lock, or restart the Mac, or put a sheet or another app on the person's screen, so
    /// a path into the bar's first item is refused before any walk or press; it is still listed.
    @Test func theAppleMenuIsNeverPressed() throws {
        let api = FakeAccessibility(app: FakeApp(windows: [], menuBar: Self.menuBar))
        let refused = #expect(throws: XcdError.self) {
            try MacMenu(api: api, app: api.application(pid: 7)).press(path: "Apple > Sleep")
        }
        #expect(refused?.code == .platformUnsupported
                && refused?.message == "the Apple menu is the person's; xcd never presses it")
        #expect(refused?.next == "use the app's own menus (`xcd ui menu` lists them after the Apple menu)")
        #expect(!api.events.contains { $0.hasPrefix("AXPress") })
    }

    /// macOS gives a window to menu commands only in the app in front, so in an app xcd started hidden an item that
    /// acts on a window stays disabled whatever the app's state (a SwiftUI app's Go menu, measured 2026-11-13). The
    /// refusal says so, and the ways that need no focus; in an app in front it says what it always said.
    @Test func aDisabledItemInABackgroundAppSaysWindowCommandsWaitForTheFront() throws {
        var app = FakeApp(windows: [], menuBar: Self.menuBar)
        for frontmost in [false, true] {
            app.frontmost = frontmost
            let api = FakeAccessibility(app: app)
            let disabled = #expect(throws: XcdError.self) {
                try MacMenu(api: api, app: api.application(pid: 7)).press(path: "File > Save...")
            }
            #expect(disabled?.code == .elementNotHittable && disabled?.message == "File > Save… is disabled")
            #expect(disabled?.next == (frontmost ? "do what enables it first" : MacMenu.backgroundNext))
            #expect(disabled?.next?.contains("--show") == false && !api.events.contains { $0.hasPrefix("AXPress") })
        }
        #expect(MacMenu.backgroundNext == "if it acts on a window, it stays disabled while the app is in the "
            + "background: use the window's own control (`xcd ui tree`) or a link (`xcd open <route>`); "
            + "otherwise do what enables it first")
    }

    /// What opens a window in an app that has none, while it stays hidden: its enabled "New Window" item, in whichever
    /// menu.
    @Test func theNewWindowItemIsFoundInAnyMenuAndOnlyWhenEnabled() throws {
        func newWindow(_ bar: [FakeNode]) throws -> String? {
            let api = FakeAccessibility(app: FakeApp(windows: [], menuBar: bar))
            return try MacMenu(api: api, app: api.application(pid: 7)).newWindowItem()
        }
        #expect(try newWindow([Self.bar("Window", [Self.item("Zoom"), Self.item("New Window")])])
                == "Window > New Window")
        #expect(try newWindow([Self.bar("File", [Self.item("New Window", enabled: false)])]) == nil)
        #expect(try newWindow(Self.menuBar) == nil)
    }

    @Test func aPressByPathFiresTheItemAndTreatsThreeDotsAsAnEllipsis() throws {
        let api = FakeAccessibility(app: FakeApp(windows: [], menuBar: Self.menuBar))
        let menu = MacMenu(api: api, app: api.application(pid: 7))
        #expect(try menu.press(path: "Probe > Bump by ten").path == "Probe > Bump by ten"
                && api.events == ["AXPress Bump by ten"])
        #expect(try menu.press(path: "File > Export > PNG").path == "File > Export > PNG")
        let missing = #expect(throws: XcdError.self) { try menu.press(path: "File > Print") }
        #expect(missing?.code == .elementNotFound && missing?.message == "no menu item File > Print")
        #expect(missing?.next == "run `xcd ui menu` to list the menu bar"
                && missing?.details.contains("File > New") == true)
        let single = #expect(throws: XcdError.self) { try menu.press(path: "File") }
        #expect(single?.code == .usage && single?.message == "'File' is not a menu path")
        #expect(single?.next == "write it as \"<Menu> > <Item>\", e.g. \"File > Save…\"")
    }

    /// The bar item's menu is level 1 and two submenus nest below it: four segments are listed, five are not.
    @Test func submenusAreListedToThreeLevelsAndNoDeeper() throws {
        let deep = Self.item("A", children: [Self.item("B", children: [Self.item("C", children: [Self.item("D")])])])
        let api = FakeAccessibility(app: FakeApp(windows: [], menuBar: [Self.bar("M", [deep])]))
        let paths = try MacMenu(api: api, app: api.application(pid: 7)).items().map(\.path)
        #expect(paths == ["M > A > B > C"])
    }

    /// A press on a submenu's parent could open the submenu on screen, so it is refused and nothing is performed.
    @Test func aSubmenuIsNotPressed() throws {
        let api = FakeAccessibility(app: FakeApp(windows: [], menuBar: Self.menuBar))
        let refused = #expect(throws: XcdError.self) {
            try MacMenu(api: api, app: api.application(pid: 7)).press(path: "File > Export")
        }
        #expect(refused?.code == .elementNotHittable && refused?.message == "'File > Export' is a submenu, not an item")
        #expect(refused?.next == "name an item inside it, from `xcd ui menu`" && api.events.isEmpty)
    }
}
