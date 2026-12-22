import Foundation
import Testing
@testable import XcdevKit

/// The covered rule: which app elements an overlay (a sheet, dialog, popover or the app's own alert) sits over.
@Suite struct CoverRuleTests {
    static let screen = TreeBuilderTests.screen

    static func node(_ type: Int, id: String = "", label: String = "", _ frame: ScreenRect = screen,
                     _ children: [SnapshotNode] = []) -> SnapshotNode {
        TreeBuilderTests.node(type, id: id, label: label, frame: frame, children)
    }

    static func flat(_ root: SnapshotNode, source: ElementSource = .app, into nodes: [FlatNode] = []) -> [FlatNode] {
        var nodes = nodes
        TreeBuilder.flatten(root, source: source, into: &nodes)
        return nodes
    }

    static func region(_ frame: ScreenRect) -> SnapshotNode {
        node(1, id: CoverRule.dismissRegion, frame)
    }

    /// The probe's order: a full-screen dismiss region, the content below, a second region, the sheet.
    static let sheet = node(2, label: "App", screen, [
        node(4, screen, [
            node(1, screen, [
                region(ScreenRect(x: -402, y: -874, w: 1206, h: 2622)),
                node(9, id: "showSheet", label: "Show sheet", ScreenRect(x: 24, y: 300, w: 354, h: 44)),
                node(9, id: "tab", label: "Tab", ScreenRect(x: 24, y: 800, w: 100, h: 44)),
            ]),
            node(1, screen, [
                region(ScreenRect(x: 0, y: 0, w: 402, h: 874)),
                node(48, id: "sheetTitle", label: "Sheet", ScreenRect(x: 24, y: 100, w: 200, h: 40)),
                node(9, id: "closeSheet", label: "Close", ScreenRect(x: 24, y: 200, w: 100, h: 44)),
            ]),
        ]),
    ])

    static func index(_ id: String, in nodes: [FlatNode]) -> Int {
        nodes.firstIndex { $0.identifier == id }!
    }

    @Test func noMarkerCoversNothing() {
        #expect(CoverRule.cover(in: Self.flat(TreeBuilderTests.app), screen: Self.screen) == nil)
    }

    @Test func aSheetCoversWhatIsListedBeforeItsLastDismissRegion() throws {
        let nodes = Self.flat(Self.sheet)
        let cover = try #require(CoverRule.cover(in: nodes, screen: Self.screen))
        let regions = nodes.indices.filter { nodes[$0].identifier == CoverRule.dismissRegion }
        #expect(cover.marker == regions[1])
        // The first container (index 2) is covered too: it is listed before the marker and is not its ancestor.
        #expect(cover.covered == [2, Self.index("showSheet", in: nodes), Self.index("tab", in: nodes)])
        for id in ["sheetTitle", "closeSheet"] { #expect(!cover.covered.contains(Self.index(id, in: nodes))) }
        for region in regions { #expect(!cover.covered.contains(region)) }
        #expect(!cover.covered.contains(0) && !cover.covered.contains(1))
    }

    @Test func anAppAlertCoversWhatIsListedBeforeIt() throws {
        let tree = Self.node(2, label: "App", Self.screen, [
            Self.node(4, Self.screen, [
                Self.node(9, id: "behind", label: "Behind", ScreenRect(x: 24, y: 300, w: 100, h: 44)),
                Self.node(7, label: "Probe alert", ScreenRect(x: 41, y: 325, w: 320, h: 252), [
                    Self.node(9, id: "ok", label: "OK", ScreenRect(x: 57, y: 457, w: 100, h: 48)),
                    Self.node(9, id: "cancel", label: "Cancel", ScreenRect(x: 200, y: 457, w: 100, h: 48)),
                ]),
            ]),
        ])
        let nodes = Self.flat(tree)
        let cover = try #require(CoverRule.cover(in: nodes, screen: Self.screen))
        #expect(cover.covered == [Self.index("behind", in: nodes)])
        #expect(CoverRule.clause(cover, in: nodes) == "behind the app's alert \"Probe alert\"")
    }

    @Test func keyboardElementsAreNeverCovered() throws {
        let tree = Self.node(2, label: "App", Self.screen, [
            Self.node(4, Self.screen, [
                Self.node(49, id: "field", ScreenRect(x: 24, y: 300, w: 354, h: 44)),
                Self.node(19, ScreenRect(x: 0, y: 600, w: 402, h: 274), [
                    Self.node(20, label: "q", ScreenRect(x: 4, y: 610, w: 36, h: 42)),
                ]),
                Self.region(ScreenRect(x: 0, y: 0, w: 402, h: 874)),
            ]),
        ])
        let nodes = Self.flat(tree)
        let cover = try #require(CoverRule.cover(in: nodes, screen: Self.screen))
        #expect(cover.covered.contains(Self.index("field", in: nodes)))
        let keyboard = nodes.firstIndex { $0.role == "keyboard" }!
        let key = nodes.firstIndex { $0.role == "key" }!
        #expect(!cover.covered.contains(keyboard) && !cover.covered.contains(key))
    }

    @Test func systemElementsAreNeverCovered() throws {
        let system = Self.node(7, label: "Allow Photos?", ScreenRect(x: 41, y: 325, w: 320, h: 252), [
            Self.node(9, id: "allow", label: "Allow", ScreenRect(x: 57, y: 457, w: 288, h: 48)),
        ])
        // A system alert alone is not a marker.
        let alone = Self.flat(TreeBuilderTests.app, into: Self.flat(system, source: .system))
        #expect(CoverRule.cover(in: alone, screen: Self.screen) == nil)
        // System nodes listed before a sheet's marker stay uncovered.
        let nodes = Self.flat(Self.sheet, into: Self.flat(system, source: .system))
        let cover = try #require(CoverRule.cover(in: nodes, screen: Self.screen))
        #expect(!cover.covered.contains(Self.index("allow", in: nodes)))
        #expect(cover.covered.allSatisfy { nodes[$0].source == .app })
        #expect(!cover.covered.isEmpty)
    }

    @Test func theLastMarkerNamesTheCover() throws {
        let tree = Self.node(2, label: "App", Self.screen, [
            Self.node(4, Self.screen, [
                Self.region(ScreenRect(x: 0, y: 0, w: 402, h: 874)),
                Self.node(9, id: "sheetButton", label: "In sheet", ScreenRect(x: 24, y: 300, w: 100, h: 44)),
                Self.node(7, label: "Save?", ScreenRect(x: 41, y: 325, w: 320, h: 252), [
                    Self.node(9, id: "ok", label: "OK", ScreenRect(x: 57, y: 457, w: 100, h: 48)),
                ]),
            ]),
        ])
        let nodes = Self.flat(tree)
        let cover = try #require(CoverRule.cover(in: nodes, screen: Self.screen))
        #expect(cover.covered.contains(Self.index("sheetButton", in: nodes)))
        #expect(CoverRule.clause(cover, in: nodes) == "behind the app's alert \"Save?\"")

        let sheetNodes = Self.flat(Self.sheet)
        let sheetCover = try #require(CoverRule.cover(in: sheetNodes, screen: Self.screen))
        #expect(CoverRule.clause(sheetCover, in: sheetNodes) == "behind a sheet, dialog or popover")
        #expect(CoverRule.sheetClause == "behind a sheet, dialog or popover")

        let bareWindow = Self.node(4, Self.screen, [
            Self.node(9, id: "b", ScreenRect(x: 0, y: 0, w: 10, h: 10)),
            Self.node(7, ScreenRect(x: 0, y: 0, w: 5, h: 5)),
        ])
        let bareTree = Self.node(2, Self.screen, [bareWindow])
        let bare = Self.flat(bareTree)
        let bareCover = try #require(CoverRule.cover(in: bare, screen: Self.screen))
        #expect(CoverRule.clause(bareCover, in: bare) == "behind the app's alert")
        #expect(CoverRule.alertClause("") == "behind the app's alert")
    }
}
