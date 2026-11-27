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
