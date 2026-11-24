import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// A screen with a saved runner tree, and how many of idb's elements pair with the runner's.
struct PairedScreen: Sendable, CustomTestStringConvertible {
    let name: String
    let pairs: Int

    var testDescription: String { name }
}

/// One of idb's translated elements, flattened, and the runner's element it pairs with.
struct IdbPair {
    let nodes: [FlatNode]
    let index: Int
    let runner: TreeElement

    var ours: FlatNode { nodes[index] }
}

/// Where a translated element differs from the runner's saved one on purpose.
enum IdbKnownDifference: CaseIterable {
    case tabButtonIdentifier, datePicker, pageIndicator, emptyFieldValue

    enum Field { case role, identifier, value }

    var reason: String {
        switch self {
        case .tabButtonIdentifier:
            "idb gives a tab bar button its SF Symbol name as identifier; the runner's saved trees have none"
        case .datePicker:
            "idb reads SwiftUI's compact date picker as a plain group around its button; nothing in it says date picker"
        case .pageIndicator:
            "idb types SpringBoard's page dots Slider, with no children, as it types a slider control"
        case .emptyFieldValue:
            "idb gives an empty text field's placeholder as its value, which TreeBuilder blanks to \"\"; the runner's "
                + "saved trees have no value there"
        }
    }

    var field: Field {
        switch self {
        case .tabButtonIdentifier: .identifier
        case .datePicker, .pageIndicator: .role
        case .emptyFieldValue: .value
        }
    }

    func covers(_ pair: IdbPair) -> Bool {
        switch self {
        case .tabButtonIdentifier:
            pair.runner.identifier.isEmpty && pair.ours.role == "button"
                && TreeBuilder.hasAncestor(pair.index, in: pair.nodes) { $0.role == "tabBar" }
        case .datePicker:
            pair.runner.role == "datePicker" && pair.ours.role == "other"
        case .pageIndicator:
            pair.runner.role == "pageIndicator" && pair.ours.role == "slider"
        case .emptyFieldValue:
            pair.runner.value == nil && pair.ours.value == "" && pair.ours.placeholder != nil
                && ["textField", "secureTextField"].contains(pair.ours.role)
        }
    }

    /// Whether `pair` differs in this difference's field.
    func differs(_ pair: IdbPair) -> Bool {
        switch field {
        case .role: pair.ours.role != pair.runner.role
        case .identifier: pair.ours.identifier != pair.runner.identifier
        case .value: !IdbTranslationTests.sameValue(pair.runner.value, pair.ours.value)
        }
    }

    /// Whether a known difference explains `pair`'s difference in `field`.
    static func explains(_ field: Field, _ pair: IdbPair) -> Bool {
        allCases.contains { $0.field == field && $0.covers(pair) }
    }
}

/// idb's recorded reads (`Fixtures/Idb/<screen>/complete.ax.json`), translated, and checked against the XCUITest
/// runner's saved trees of the same screens (`Tests/IntegrationTests/RunnerTrees`).
@Suite struct IdbTranslationTests {
    /// Every screen with a runner tree. idb's elements pair with the runner's in order, by label, identifier, and
    /// frame. Every element idb read is paired, except on the Photos alert, where the runner's tree holds only the
    /// alert out of SpringBoard's tree.
    static let screens = [
        PairedScreen(name: "sample", pairs: 169), PairedScreen(name: "controls-top", pairs: 171),
        PairedScreen(name: "controls-presented", pairs: 200), PairedScreen(name: "touch", pairs: 51),
        PairedScreen(name: "touch-landscape-left", pairs: 51), PairedScreen(name: "lists", pairs: 202),
        PairedScreen(name: "web", pairs: 63), PairedScreen(name: "home", pairs: 212),
        PairedScreen(name: "photos-alert", pairs: 49),
    ]

    /// Every recorded screen.
    static let recorded = screens.map(\.name) + ["keyboard", "duo-closed", "duo-open"]

    // MARK: Roles

    @Test(arguments: screens)
    func everyRecordedElementGetsTheRunnersRole(_ screen: PairedScreen) throws {
        let pairs = try Self.pairs(screen.name)
        #expect(pairs.count == screen.pairs)
        for pair in pairs where pair.ours.role != pair.runner.role {
            #expect(IdbKnownDifference.explains(.role, pair), "\(Self.describe(pair))")
        }
    }

    /// Each known difference is still there, so the list says what idb does now.
    @Test func everyKnownDifferenceIsSeen() throws {
        let pairs = try Self.screens.flatMap { try Self.pairs($0.name) }
        for difference in IdbKnownDifference.allCases {
            #expect(pairs.contains { difference.covers($0) && difference.differs($0) }, "\(difference)")
        }
    }

    @Test func zeroSizeElementsAreKept() throws {
        let keyboard = Self.flat(try Self.read("keyboard"))
        #expect(keyboard.filter { $0.label.hasPrefix("Padding-") && $0.frame.isEmpty }.count == 6)
        let home = Self.flat(try Self.read("home"))
        #expect(home.filter { $0.role == "icon" && $0.frame.isEmpty }.map(\.label).contains("Settings"))
    }

    @Test func tabButtonsSitInATabBar() throws {
        let nodes = Self.flat(try Self.read("sample"))
        let tabs = nodes.indices.filter { Self.tabs.contains(nodes[$0].label) && nodes[$0].role == "button" }
        #expect(tabs.count == 5)
        for tab in tabs {
            // The nearest named element above: two plain groups sit between, in the runner's tree too.
            var current = nodes[tab].parent
            while let index = current, nodes[index].label.isEmpty { current = nodes[index].parent }
            let bar = try #require(current)
            #expect(nodes[bar].role == "tabBar" && nodes[bar].frame == ScreenRect(x: 0, y: 791, w: 402, h: 83))
        }
    }

    @Test func theKeyboardContainerIsFound() throws {
        let root = try Self.read("keyboard")
        let nodes = Self.flat(root)
        #expect(nodes.filter { $0.role == "keyboard" }.map(\.frame) == [ScreenRect(x: 0, y: 590, w: 402, h: 226)])
        let container = try #require(TreeBuilder.keyboardContainer(in: nodes, screen: root.node.frame))
        let keys = nodes.filter { $0.role == "key" }
        #expect(keys.count == 35)
        for key in keys {
            #expect(Self.holds(nodes[container].frame, key.frame), "\(key.label) at \(key.frame.text)")
        }
        let buttons = nodes.filter { ["shift", "return", "Emoji", "Dictate"].contains($0.label) }
        #expect(buttons.map(\.role) == ["button", "button", "button", "button", "button"])
    }

    // MARK: Values

    @Test(arguments: screens)
    func controlValuesMatchTheRunnersFormats(_ screen: PairedScreen) throws {
        let pairs = try Self.pairs(screen.name)
        for pair in pairs where !Self.sameValue(pair.runner.value, pair.ours.value) {
            #expect(IdbKnownDifference.explains(.value, pair), "\(Self.describe(pair))")
        }
        for row in try ValueFormatRow.rows(on: screen.name) {
            // The row's control, as the runner's saved tree names it, with the value the row measured.
            let candidates = pairs.filter {
                ($0.runner.identifier == row.control || $0.runner.label == row.control) && $0.runner.role == row.role
            }.map { pair in
                var runner = pair.runner
                runner.value = row.runnerValue
                runner.placeholder = row.runnerPlaceholder
                return IdbPair(nodes: pair.nodes, index: pair.index, runner: runner)
            }
            #expect(!candidates.isEmpty, "\(row.control)")
            #expect(candidates.contains { pair in
                pair.ours.placeholder == pair.runner.placeholder
                    && (Self.sameValue(pair.runner.value, pair.ours.value) || IdbKnownDifference.explains(.value, pair))
            }, "\(row.control): \(candidates.map(Self.describe))")
        }
    }

    @Test func aSlidersValueIsAPercentageWhenItCanBeOne() throws {
        func value(_ number: String) throws -> String? {
            try IdbTranslation.root(fromJSON: #"{"elements": [{"type": "Slider", "value": \#(number)}]}"#).node.value
        }
        #expect(try value("0.27062222361564636") == "27%" && value("0.33728888630867004") == "34%")
        #expect(try value("1e300") == nil)
    }

    @Test func anEmptyFieldsValueIsItsPlaceholder() throws {
        let root = try Self.read("sample")
        let field = try #require(Self.element("emailField", in: root))
        #expect(field.node.value == "Email" && field.node.placeholder == "Email")
        #expect(Self.flat(root).first { $0.identifier == "emailField" }?.value == "")
    }

    // MARK: Other fields

    @Test func focusAndSelectionComeFromTraits() throws {
        let keyboard = Self.flat(try Self.read("keyboard"))
        #expect(keyboard.filter { $0.focused == true }.map(\.identifier) == ["nameField"])
        #expect(keyboard.allSatisfy { $0.focused != nil })
        let sample = Self.flat(try Self.read("sample"))
        #expect(sample.filter(\.selected).map(\.label) == ["Sample"])
    }

    /// The open Duo's root reads 669×951 while its screen and every element are 951×669 points.
    @Test func theOpenDuosRootTakesTheScreenSize() throws {
        let json = Fixture.string("Idb/duo-open/complete.ax.json")
        let recorded = try #require(try Self.recordedRoot(json)?["frame"] as? [String: Double])
        #expect(recorded["width"] == 669 && recorded["height"] == 951)
        let root = try IdbTranslation.root(fromJSON: json)
        #expect(root.node.frame == ScreenRect(x: 0, y: 0, w: 951, h: 669))
        #expect(root.children.first?.node.frame == ScreenRect(x: 0, y: 0, w: 951, h: 669))
    }

    /// An element that names no process belongs to its parent's.
    @Test func missingFieldsTakeTheirDefaults() throws {
        let root = try IdbTranslation.root(fromJSON: #"{"elements": [{"pid": 7, "children": [{"label": null}]}]}"#)
        let child = try #require(root.children.first)
        #expect(child.pid == 7 && child.children.isEmpty)
        #expect(child.node == SnapshotNode(elementType: 1, identifier: "", label: "", value: nil, placeholder: nil,
                                           frame: ScreenRect(x: 0, y: 0, w: 0, h: 0), enabled: true, selected: false,
                                           children: [], focused: nil))
    }

    @Test(arguments: recorded)
    func pidsAreKept(_ screen: String) throws {
        let json = Fixture.string("Idb/\(screen)/complete.ax.json")
        let recorded = try #require(try Self.recordedRoot(json))
        #expect(Self.pids(of: try IdbTranslation.root(fromJSON: json)) == Self.pids(of: recorded))
    }

    // MARK: Point reads and failures

    @Test func aPointReadIsTranslatedTheSameWay() throws {
        let field = try #require(try IdbTranslation.element(fromJSON: Fixture.string("Idb/sample/point-1.ax.json")))
        #expect(field.node.elementType == 49 && field.node.identifier == "emailField" && field.pid == 90036)
        #expect(field.node.value == "Email" && field.node.placeholder == "Email" && field.node.enabled)
        let link = try #require(try IdbTranslation.element(fromJSON: Fixture.string("Idb/web/web-point-5.ax.json")))
        #expect(link.node.elementType == 42 && link.node.label == "A web link" && link.pid == 90631)
        // Only an application's child is a window: this group, read alone, is the list of the rows inside it.
        let list = try #require(try IdbTranslation.element(fromJSON: Fixture.string("Idb/duo-open/point-9.ax.json")))
        #expect(list.node.elementType == 32 && list.children.count == 24)
    }

    @Test func aPointReadOfNothingIsNil() throws {
        #expect(try IdbTranslation.element(fromJSON: #"{"elements": []}"#) == nil)
    }

    @Test func aReplyXcdCannotReadFails() {
        let replies = [Fixture.string("Idb/sample/full.ax.json"), "not JSON", #"{"elements": []}"#, #"{"screen": {}}"#]
        for reply in replies {
            let error = #expect(throws: BackendError.self) { try IdbTranslation.root(fromJSON: reply) }
            #expect(error?.kind == .failed && error?.step == "read", "\(reply.prefix(30))")
        }
        let error = #expect(throws: BackendError.self) { try IdbTranslation.element(fromJSON: "[]") }
        #expect(error?.kind == .failed && error?.step == "point read")
    }
}

// MARK: - Helpers

extension IdbTranslationTests {
    /// The sample app's tab buttons.
    static let tabs = ["Sample", "Controls", "Touch", "Web", "Lists"]

    static func read(_ screen: String) throws -> ScreenElement {
        try IdbTranslation.root(fromJSON: Fixture.string("Idb/\(screen)/complete.ax.json"))
    }

    static func flat(_ root: ScreenElement) -> [FlatNode] {
        var nodes: [FlatNode] = []
        TreeBuilder.flatten(root.snapshot, source: .app, into: &nodes)
        return nodes
    }

    static func element(_ identifier: String, in root: ScreenElement) -> ScreenElement? {
        if root.node.identifier == identifier { return root }
        return root.children.lazy.compactMap { element(identifier, in: $0) }.first
    }

    /// idb's elements on `screen`, each paired with the first runner element after the last pair's that has its
    /// label, identifier, and frame.
    static func pairs(_ screen: String) throws -> [IdbPair] {
        let nodes = flat(try read(screen))
        let saved = comparable(try RunnerTreeComparison.saved(screen), photosAlert: screen == "photos-alert")
        var pairs: [IdbPair] = []
        var next = 0
        for index in nodes.indices {
            let match = saved[next...].firstIndex { same(IdbPair(nodes: nodes, index: index, runner: $0)) }
            guard let match else { continue }
            pairs.append(IdbPair(nodes: nodes, index: index, runner: saved[match]))
            next = match + 1
        }
        return pairs
    }

    /// The runner's elements that idb's read holds too. idb reads the front application only, which during the
    /// Photos alert is SpringBoard, of whose tree the runner kept only the alert. idb's read stops at a web view, so
    /// nothing below the innermost web view (the page) is in it.
    static func comparable(_ saved: [TreeElement], photosAlert: Bool) -> [TreeElement] {
        var kept: [TreeElement] = []
        var page: Int?
        for (index, element) in saved.enumerated() {
            if let depth = page, element.depth > depth { continue }
            page = nil
            if photosAlert && element.source != .system { continue }
            kept.append(element)
            let below = saved[(index + 1)...].prefix { $0.depth > element.depth }
            if element.role == "webView" && !below.contains(where: { $0.role == "webView" }) { page = element.depth }
        }
        return kept
    }

    /// Whether the pair names the same element. A status bar clock's place and width follow the time it shows.
    static func same(_ pair: IdbPair) -> Bool {
        let (ours, runner) = (pair.ours, pair.runner)
        let clock = runner.label == "<clock>" && matches(ours.label, #"^\d{1,2}:\d{2}([  ][AP]M)?$"#)
        guard clock || ours.label == runner.label else { return false }
        guard ours.identifier == runner.identifier || IdbKnownDifference.tabButtonIdentifier.covers(pair) else {
            return false
        }
        let (mine, theirs) = (ours.frame, runner.frame)
        let near = [mine.y - theirs.y, mine.h - theirs.h] + (clock ? [] : [mine.x - theirs.x, mine.w - theirs.w])
        return near.allSatisfy { abs($0) <= RunnerTreeComparison.framePoints }
    }

    /// Whether a runner value and a translated one agree; the saved trees write a weekday date as `<date>`.
    static func sameValue(_ runner: String?, _ ours: String?) -> Bool {
        let days = "Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday"
        return runner == ours || runner == "<date>" && matches(ours ?? "", "^(\(days)), [A-Za-z]+ \\d{1,2}$")
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    static func holds(_ outer: ScreenRect, _ inner: ScreenRect) -> Bool {
        inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.w <= outer.x + outer.w
            && inner.y + inner.h <= outer.y + outer.h
    }

    static func describe(_ pair: IdbPair) -> String {
        "runner \(RunnerTreeComparison.describe(pair.runner)) / idb \(pair.ours.role) \"\(pair.ours.label)\" "
            + "id=\"\(pair.ours.identifier)\" value=\(pair.ours.value ?? "nil")"
    }

    static func recordedRoot(_ json: String) throws -> [String: Any]? {
        let reply = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return (reply?["elements"] as? [[String: Any]])?.first
    }

    static func pids(of element: ScreenElement) -> [Int32] {
        [element.pid] + element.children.flatMap(pids)
    }

    static func pids(of element: [String: Any]) -> [Int32] {
        let children = element["children"] as? [[String: Any]] ?? []
        return [(element["pid"] as? NSNumber)?.int32Value ?? -1] + children.flatMap(pids)
    }
}

/// A row of `value-formats.json`: a control's value as the runner reported it on a saved screen.
struct ValueFormatRow: Decodable {
    let control: String
    let role: String
    let runnerValue: String?
    let runnerPlaceholder: String?
    let traits: String
    let screen: String

    private struct File: Decodable { let rows: [ValueFormatRow] }

    /// The rows measured on `screen`. Web content's rows are left out: idb's read stops at the web view. So is the
    /// row of a switch named only by its place, which the saved tree's pairing covers.
    static func rows(on screen: String) throws -> [ValueFormatRow] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("Tests/IntegrationTests/RunnerTrees/value-formats.json")
        let webContent: UInt64 = 1 << 17
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).rows.filter { row in
            let traits = UInt64(row.traits.dropFirst(2), radix: 16) ?? 0
            return row.screen == screen && traits & webContent == 0 && !row.control.hasPrefix("(")
        }
    }
}
