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

    /// Where a tool's tree differs from the runner's saved one on purpose, each with its reason.
    enum KnownDifference: CaseIterable {
        case tabButtonIdentifier, datePicker, pageIndicator, scrollBars, appBehindAlert, statusBarClock

        var reason: String {
            switch self {
            case .tabButtonIdentifier:
                "a tab bar button carries its SF Symbol name as identifier; the runner's saved trees have none"
            case .datePicker:
                "the compact date picker reads as a plain group around its button; nothing in it says date picker"
            case .pageIndicator:
                "SpringBoard's page dots read as a slider with no children, as a slider control does"
            case .appBehindAlert:
                "the runner read the app under a system alert; a tool that reads only what is in front gives a bare "
                    + "root for the app"
            case .statusBarClock:
                "the clock's place and width follow the time it shows"
            case .scrollBars:
                "how many scroll bars there are, and what they say, varies with how far content has loaded"
            }
        }
    }

    static let tabs: Set = ["Sample", "Controls", "Touch", "Web", "Lists"]

    /// The runner's saved tree in the terms of the tool's: the roles it cannot tell apart, and no scroll bars.
    static func runnerTree(_ screen: String) throws -> [TreeElement] {
        try RunnerTreeComparison.saved(screen).compactMap { element in
            guard !RunnerTreeComparison.scrollBar(element) else { return nil }
            var element = element
            switch element.role {
            case "datePicker": element.role = "other"
            case "pageIndicator": element.role = "slider"
            default: break
            }
            return element
        }
    }

    /// The tool's tree without scroll bars, and with the identifiers it gives tab bar buttons taken off.
    static func toolTree(_ elements: [TreeElement]) -> [TreeElement] {
        var tabBarDepths: [Int] = []
        return elements.compactMap { element in
            guard !RunnerTreeComparison.scrollBar(element) else { return nil }
            tabBarDepths.removeAll { $0 >= element.depth }
            var element = element
            if element.role == "tabBar" { tabBarDepths.append(element.depth) }
            if element.role == "button", !tabBarDepths.isEmpty, tabs.contains(element.label) {
                element.identifier = ""
            }
            return element
        }
    }

    static func read(_ screen: String) throws -> ScreenRead {
        try JSONDecoder().decode(ScreenRead.self, from: Data(Fixture.string("Screens/\(screen).json").utf8))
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
        fake.pids = [bundle: appPid]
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
        let saved = try Self.runnerTree(screen.name)
        let actual = Self.toolTree(try Self.tree(screen.name, system: screen.system).elements)
        let bar: RunnerTreeComparison.Bar = screen.exact ? .exact : .loose(ignoring: screen.ignoring)
        #expect(RunnerTreeComparison.differences(saved: saved, actual: actual, udid: "", bar: bar) == [])
    }

    /// Each known difference is still there in the saved reads, so the list says what the tool does now.
    @Test func everyKnownDifferenceIsSeen() throws {
        let runner = try Self.screens.map { ($0.name, try RunnerTreeComparison.saved($0.name)) }
        let tool = try Self.screens.map { ($0.name, try Self.tree($0.name, system: $0.system).elements) }
        func saw(_ difference: KnownDifference) -> Bool {
            switch difference {
            case .tabButtonIdentifier:
                tool.contains { $0.1 != Self.toolTree($0.1) && $0.1.contains { Self.tabs.contains($0.label) } }
            case .datePicker: runner.contains { $0.1.contains { $0.role == "datePicker" } }
            case .pageIndicator: runner.contains { $0.1.contains { $0.role == "pageIndicator" } }
            case .scrollBars: runner.contains { $0.1.contains(where: RunnerTreeComparison.scrollBar) }
            case .appBehindAlert:
                runner.contains { $0.0 == "photos-alert" && $0.1.filter { $0.source == .app }.count > 1 }
                    && tool.contains { $0.0 == "photos-alert" && $0.1.filter { $0.source == .app }.count == 1 }
            case .statusBarClock: runner.contains { $0.1.contains { $0.label == "<clock>" } }
            }
        }
        for difference in KnownDifference.allCases {
            #expect(saw(difference), "\(difference): \(difference.reason)")
        }
    }

    /// An `id:` or `label:` target that names an element in the runner's tree names the elements with the same frames
    /// in the tool's.
    @Test(arguments: ["sample", "controls-top"])
    func targetsResolveAsTheRunnersDo(_ screen: String) throws {
        let saved = try Self.runnerTree(screen)
        let actual = Self.toolTree(try Self.tree(screen).elements)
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
