import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What any simulator tool must give xcd, through the real engine and the real driver over a fake backend that
/// answers with a saved read of each screen. The tests name no tool: another tool's backend, loaded with its own
/// reads of the same screens, meets the same bars.
@Suite struct SimulatorContractTests {
    static let bundle = "dev.xcdev.SampleApp"
    static let appPid: Int32 = 90036
    static let capabilities = BackendCapabilities(buttons: [.home], rotates: true, readsAppBehindAlerts: false,
                                                  imagePasteboard: false)

    static func read(_ screen: String) throws -> ScreenRead {
        try JSONDecoder().decode(ScreenRead.self, from: Data(Fixture.string("Screens/\(screen).json").utf8))
    }

    /// The app's pid in `screen`'s recording: the presented screens were recorded in a later launch than the others.
    static func appPid(_ screen: String) -> Int32 {
        IdbRecording.presented.contains(screen) ? 33980 : appPid
    }

    struct Rig {
        let engine: RunnerEngine
        let fake: FakeBackend
        let driver: SimulatorDriver
    }

    /// An engine over a driver over a fake backend that answers `screen`, and the fake and the driver.
    static func engine(_ screen: String) throws -> Rig {
        let clock = SimulatorDriverTests.Clock()
        let fake = FakeBackend(capabilities: capabilities)
        fake.reads = [try read(screen)]
        fake.pids = [bundle: appPid(screen)]
        let driver = SimulatorDriver(backend: fake, memory: .empty, now: clock.now, pause: clock.pause,
                                     alive: { _ in true })
        return Rig(engine: RunnerEngine(device: driver), fake: fake, driver: driver)
    }

    /// The engine's tree of `screen`.
    static func tree(_ screen: String, system: Bool = false) throws -> TreeResult {
        let request = TreeRequest(bundleId: system ? nil : bundle, system: system, all: true)
        return try Self.engine(screen).engine.tree(request).get()
    }

    struct Screen: Sendable, CustomTestStringConvertible {
        let name: String
        let exact: Bool
        var system = false
        var ignoring: @Sendable (TreeElement) -> Bool = RunnerTreeComparison.scrollBar

        var testDescription: String { name }
    }

    static let screens = [
        Screen(name: "sample", exact: true), Screen(name: "controls-top", exact: true),
        Screen(name: "controls-presented", exact: true), Screen(name: "lists", exact: true),
        Screen(name: "touch", exact: true), Screen(name: "touch-landscape-left", exact: true),
        Screen(name: "web", exact: false),
        Screen(name: "photos-alert", exact: false,
               ignoring: { RunnerTreeComparison.photosAlertExtras($0) || $0.source == .app }),
        Screen(name: "home", exact: false, system: true, ignoring: { $0.label == "<clock>" }),
    ]

    @Test(arguments: screens)
    func eachScreensTreeMatchesTheRunners(_ screen: Screen) throws {
        let saved = try RunnerTreeComparison.runnerTree(screen.name)
        let actual = RunnerTreeComparison.toolTree(try Self.tree(screen.name, system: screen.system).elements)
        let bar: RunnerTreeComparison.Bar = screen.exact ? .exact : .loose(ignoring: screen.ignoring)
        #expect(RunnerTreeComparison.differences(saved: saved, actual: actual, udid: "", bar: bar) == [])
    }

    /// A clone without the runner, as every clone is now, has neither the runner's Home Screen icon nor its
    /// `inputView`s, which the runner's saved tree has because the runner was running when it was saved (night run of
    /// 2026-11-27). The saved read has them, so they are cut from it, each with what lies inside it.
    @Test func theHomeScreenOfACloneWithoutTheRunnerMatches() throws {
        let read = try Self.tree("home", system: true).elements
        var cutDepth: Int?
        let withoutRunner = read.filter { element in
            if let depth = cutDepth, element.depth > depth { return false }
            cutDepth = ["XcdRunner-Runner", "inputView"].contains(element.identifier) ? element.depth : nil
            return cutDepth == nil
        }
        #expect(read.count - withoutRunner.count > 4, "the saved read has the runner's own elements")
        let saved = try RunnerTreeComparison.runnerTree("home")
        let actual = RunnerTreeComparison.toolTree(withoutRunner)
        let bar = RunnerTreeComparison.Bar.loose(ignoring: { $0.label == "<clock>" })
        #expect(RunnerTreeComparison.differences(saved: saved, actual: actual, udid: "", bar: bar) == [])
    }

    /// Each known difference is still there in the saved reads, so the list says what the tool does now.
    @Test func everyKnownDifferenceIsSeen() throws {
        let runner = try Self.screens.map { ($0.name, try RunnerTreeComparison.saved($0.name)) }
        let tool = try Self.screens.map { ($0.name, try Self.tree($0.name, system: $0.system).elements) }
        func saw(_ difference: RunnerTreeComparison.KnownDifference) -> Bool {
            switch difference {
            case .tabButtonIdentifier:
                tool.contains { screen in
                    screen.1 != RunnerTreeComparison.toolTree(screen.1)
                        && screen.1.contains { RunnerTreeComparison.tabs.contains($0.label) }
                }
            case .datePicker: runner.contains { $0.1.contains { $0.role == "datePicker" } }
            case .pageIndicator: runner.contains { $0.1.contains { $0.role == "pageIndicator" } }
            case .scrollBars: runner.contains { $0.1.contains(where: RunnerTreeComparison.scrollBar) }
            case .appBehindAlert:
                runner.contains { $0.0 == "photos-alert" && $0.1.filter { $0.source == .app }.count > 1 }
                    && tool.contains { $0.0 == "photos-alert" && $0.1.filter { $0.source == .app }.count == 1 }
            case .statusBarClock: runner.contains { $0.1.contains { $0.label == "<clock>" } }
            case .runnerIcon: runner.contains { $0.1.contains { $0.identifier == RunnerTreeComparison.runnerIcon } }
            case .runnerInputView: runner.contains { $0.0 == "home" && $0.1.contains { $0.identifier == "inputView" } }
            }
        }
        for difference in RunnerTreeComparison.KnownDifference.allCases {
            #expect(saw(difference), "\(difference): \(difference.reason)")
        }
    }

    /// An `id:` or `label:` target that names an element in the runner's tree names the elements with the same frames
    /// in the tool's.
    @Test(arguments: ["sample", "controls-top"])
    func targetsResolveAsTheRunnersDo(_ screen: String) throws {
        let saved = try RunnerTreeComparison.runnerTree(screen)
        let actual = RunnerTreeComparison.toolTree(try Self.tree(screen).elements)
        func frames(_ elements: [TreeElement], where match: (TreeElement) -> Bool) -> [String] {
            elements.filter { $0.role != "application" && match($0) }
                .map { "\($0.role) \($0.frame.x),\($0.frame.y) \($0.frame.w)x\($0.frame.h)" }.sorted()
        }
        let ids = Set(saved.map(\.identifier).filter { !$0.isEmpty })
        let labels = Set(saved.map(\.label).filter { !$0.isEmpty })
        #expect(ids.count > 5 && labels.count > 5)
        for id in ids {
            #expect(frames(actual) { $0.identifier == id } == frames(saved) { $0.identifier == id }, "id:\(id)")
        }
        for label in labels {
            #expect(frames(actual) { $0.label == label } == frames(saved) { $0.label == label }, "label:\(label)")
        }
    }

    @Test func aRefTapSkipsTheReadWhenTheElementIsStillThere() throws {
        let rig = try Self.engine("controls-top")
        let (engine, fake) = (rig.engine, rig.fake)
        let tree = try engine.tree(TreeRequest(bundleId: Self.bundle, system: false, all: true)).get()
        let button = try #require(tree.elements.first {
            $0.ref != nil && $0.role == "button" && $0.enabled && !$0.offscreen && !$0.identifier.isEmpty
                && $0.frame.w > 0 && $0.frame.h > 0
        })
        let there = try #require(Self.element(in: Self.read("controls-top").root, matching: button))
        fake.fronts = [FrontApp(pid: Self.appPid, isSystem: false)]
        fake.elements = [there]
        let readsBefore = fake.calls[.read] ?? 0
        let request = TargetRequest(bundleId: Self.bundle, system: false, target: .ref(try #require(button.ref)),
                                    role: nil, index: nil, timeout: 1, gone: false)
        _ = try engine.tap(request).get()
        #expect(fake.calls[.pointRead] == 1)
        #expect(fake.calls[.read] == readsBefore)
        #expect(fake.sent == [
            .touch(.tap(ScreenPoint(x: button.frame.x + button.frame.w / 2,
                                    y: button.frame.y + button.frame.h / 2))),
        ])
    }

    /// The backend's element that the tree's `row` was read from.
    static func element(in root: ScreenElement, matching row: TreeElement) -> ScreenElement? {
        if root.node.identifier == row.identifier, root.node.label == row.label, root.node.frame == row.frame,
           ElementRole.name(for: root.node.elementType) == row.role {
            return root
        }
        for child in root.children {
            if let found = element(in: child, matching: row) { return found }
        }
        return nil
    }

    @Test func theAlertScreenGivesTheAppRootAndTheAlert() throws {
        let rig = try Self.engine("photos-alert")
        let (engine, driver) = (rig.engine, rig.driver)
        let tree = try engine.tree(TreeRequest(bundleId: Self.bundle, system: false, all: true)).get()
        #expect(tree.state == "foreground" && driver.notes == [SimulatorDriver.behindAlertNote])
        let elements = tree.elements
        #expect(elements.first?.role == "application" && elements.first?.source == .app)
        let alert = try #require(elements.first { $0.source == .system && $0.role == "alert" })
        #expect(alert.label == "Allow “SampleApp” to access your photo library?")
        let buttons = elements.filter { $0.source == .system && $0.role == "button" }.map(\.label)
        #expect(buttons == ["Select Photos", "Allow Full Access", "Don’t Allow"])
    }

    /// The app's tree of a presented screen, and what covers it: the cover's marker and clause, as the engine finds
    /// them.
    struct Presented {
        let elements: [TreeElement]
        let nodes: [FlatNode]
        let cover: CoverRule.Cover
        let clause: String

        /// The one row with this identifier, or else this label.
        func row(id: String = "", label: String = "") throws -> TreeElement {
            let rows = elements.filter { id.isEmpty ? $0.label == label : $0.identifier == id }
            try #require(rows.count == 1, "\(id)\(label): \(rows.count) rows")
            return rows[0]
        }

        /// The tab bar's buttons.
        var tabs: [TreeElement] {
            elements.filter { $0.role == "button" && RunnerTreeComparison.tabs.contains($0.label) }
        }
    }

    static func presented(_ screen: String) throws -> Presented {
        let engine = try Self.engine(screen).engine
        let elements = try engine.tree(TreeRequest(bundleId: bundle, system: false, all: true)).get().elements
        let scene = try engine.readScene(bundleId: bundle, system: false)
        let cover = try #require(scene.cover, "\(screen) has no cover")
        return Presented(elements: elements, nodes: scene.nodes, cover: cover,
                         clause: CoverRule.clause(cover, in: scene.nodes))
    }

    /// iOS lists a sheet's dismiss region twice: a full-screen one first, inside the screen the sheet covers, and
    /// another after it, before the sheet's own elements. The rule cuts at the later one; cutting at the first would
    /// leave the buttons behind the sheet reachable.
    @Test func theSheetCutsOffAtItsLaterDismissRegion() throws {
        let sheet = try Self.presented("controls-sheet")
        for id in ["showSheet", "showAlert", "lastAction"] { #expect(try sheet.row(id: id).covered, "\(id)") }
        #expect(sheet.tabs.count == 5 && sheet.tabs.allSatisfy(\.covered))
        for id in ["sheetTitle", "closeSheet"] { #expect(try !sheet.row(id: id).covered, "\(id)") }

        let regions = sheet.nodes.indices.filter { sheet.nodes[$0].identifier == CoverRule.dismissRegion }
        try #require(regions.count == 2)
        #expect(sheet.nodes[regions[0]].frame == ScreenRect(x: -402, y: -874, w: 1206, h: 2622))
        #expect(sheet.cover.marker == regions[1])
        let showSheet = try #require(sheet.nodes.firstIndex { $0.identifier == "showSheet" })
        #expect(regions[0] < showSheet && showSheet < sheet.cover.marker)
        #expect(sheet.clause == CoverRule.sheetClause)
    }

    @Test func theAlertCoversTheScreenButNotItsButtons() throws {
        let alert = try Self.presented("controls-alert")
        for id in ["showSheet", "showAlert", "lastAction"] { #expect(try alert.row(id: id).covered, "\(id)") }
        #expect(alert.tabs.count == 5 && alert.tabs.allSatisfy(\.covered))
        let box = try #require(alert.elements.first { $0.role == "alert" })
        #expect(box.label == "Probe alert" && !box.covered)
        for label in ["An app alert", "OK", "Cancel"] { #expect(try !alert.row(label: label).covered, "\(label)") }
        #expect(alert.nodes[alert.cover.marker].role == "alert")
        #expect(alert.clause == "behind the app's alert \"Probe alert\"")
    }

    @Test func theDialogCoversTheScreenButNotItsButtons() throws {
        let dialog = try Self.presented("controls-dialog")
        for id in ["showDialog", "showSheet", "lastAction"] { #expect(try dialog.row(id: id).covered, "\(id)") }
        #expect(dialog.tabs.count == 5 && dialog.tabs.allSatisfy(\.covered))
        for label in ["Keep", "Discard"] { #expect(try !dialog.row(label: label).covered, "\(label)") }
        #expect(dialog.nodes[dialog.cover.marker].identifier == CoverRule.dismissRegion)
        #expect(dialog.clause == CoverRule.sheetClause)
    }

    @Test func refusalsAreTheContracts() throws {
        let rig = try Self.engine("sample")
        let (engine, fake) = (rig.engine, rig.fake)
        let scope = ActionScope(bundleId: Self.bundle, system: false, timeout: 1, tree: false)
        guard case .failure(let refused) = engine.button(DeviceRequest(scope: scope, name: "action")) else {
            Issue.record("the action button was pressed")
            return
        }
        #expect(refused.code == RunnerFailure.Code.unsupported)

        let text = TypeRequest(scope: scope, text: "日本", into: nil, clear: false, submit: false)
        guard case .failure(let untypeable) = engine.enterText(text) else {
            Issue.record("the text was typed")
            return
        }
        #expect(untypeable.code == RunnerFailure.Code.unsupported)
        #expect(fake.sent.isEmpty)

        guard case .failure(let noImage) = engine.pasteboard(PasteboardRequest(image: Data([1, 2, 3]))) else {
            Issue.record("the image was pasted")
            return
        }
        #expect(noImage.message == PasteboardRequest.notAnImage)
    }
}

/// A covered element through the real driver.
extension SimulatorContractTests {
    /// A ref taken before a sheet opened, tapped while it is up: the point read at the element's centre answers the
    /// sheet's dismiss region, as the recording did, so the tap takes the full read, which refuses the element.
    @Test func aRefToACoveredElementIsRefused() async throws {
        let screen = "controls-sheet"
        let rig = try Self.engine(screen)
        let (engine, fake) = (rig.engine, rig.fake)
        let tree = try engine.tree(TreeRequest(bundleId: Self.bundle, system: false, all: true)).get()
        let showSheet = try #require(tree.elements.first { $0.identifier == "showSheet" })
        let centre = ScreenPoint(x: showSheet.frame.x + showSheet.frame.w / 2,
                                 y: showSheet.frame.y + showSheet.frame.h / 2)
        try #require(IdbRecording.points(screen).contains { $0.point == centre })
        let calls = try IdbRecording.calls(screen)
        let recorded = try await IdbRecording.run(calls, springBoardPid: IdbRecording.springBoardPid(screen)) {
            try $0.element(at: centre)
        }.get()
        let region = try #require(recorded)
        #expect(region.node.identifier == CoverRule.dismissRegion)
        fake.fronts = [FrontApp(pid: Self.appPid(screen), isSystem: false)]
        fake.elements = [region]
        let readsBefore = fake.calls[.read] ?? 0
        let request = TargetRequest(bundleId: Self.bundle, system: false, target: .ref(try #require(showSheet.ref)),
                                    role: nil, index: nil, timeout: 1, gone: false)
        guard case .failure(let refused) = engine.tap(request) else {
            Issue.record("the covered element was tapped")
            return
        }
        #expect(refused.code == RunnerFailure.Code.notHittable
                && refused.message == "the element is \(CoverRule.sheetClause)")
        #expect(fake.calls[.pointRead] == 1)
        #expect((fake.calls[.read] ?? 0) > readsBefore)
        #expect(fake.sent.isEmpty)
    }

    /// A wait on the recorded sheet and alert: their own elements are there, and what they cover is not.
    @Test func aWaitForTheSheetsOwnElementPasses() throws {
        func wait(_ target: TargetSpec, on screen: String) throws -> Result<ActionResult, RunnerFailure> {
            try Self.engine(screen).engine.wait(TargetRequest(bundleId: Self.bundle, system: false, target: target,
                                                              role: nil, index: nil, timeout: 0.3, gone: false))
        }
        #expect(try wait(.id("closeSheet"), on: "controls-sheet").get().element?.identifier == "closeSheet")
        #expect(try wait(.label("OK"), on: "controls-alert").get().element?.label == "OK")
        let behind = [
            ("controls-sheet", "it is " + CoverRule.sheetClause),
            ("controls-alert", "it is behind the app's alert \"Probe alert\""),
        ]
        for (screen, reason) in behind {
            guard case .failure(let covered) = try wait(.id("showSheet"), on: screen) else {
                Issue.record("\(screen): met"); continue
            }
            #expect(covered.code == RunnerFailure.Code.waitTimeout && covered.reason == reason, "\(screen)")
        }
    }
}
