import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Parity with the XCUITest runner's saved trees (`RunnerTrees/`) by spec §1's bar, read live through idb's companion.
extension IdbIntegrationTests {
    /// Where idb's tree differs from the runner's saved one on purpose, each with its reason: the contract suite's
    /// list (`SimulatorContractTests.KnownDifference`), which this suite cannot import.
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
            case .scrollBars:
                "how many scroll bars there are, and what they say, varies with how far content has loaded"
            case .appBehindAlert:
                "the runner read the app under a system alert; idb reads only what is in front, a bare root for the app"
            case .statusBarClock:
                "the clock's place and width follow the time it shows"
            }
        }
    }

    /// The runner's saved tree in idb's terms: the roles idb cannot tell apart, and no scroll bars.
    static func runnerTree(_ screen: String) throws -> [TreeElement] {
        try RunnerTreeComparison.saved(screen).compactMap { element in
            guard !RunnerTreeComparison.scrollBar(element) else { return nil }               // scrollBars
            var element = element
            switch element.role {
            case "datePicker": element.role = "other"                                       // datePicker
            case "pageIndicator": element.role = "slider"                                   // pageIndicator
            default: break
            }
            return element
        }
    }

    /// idb's tree without scroll bars, and with the identifiers it gives tab bar buttons taken off.
    static func idbTree(_ elements: [TreeElement]) -> [TreeElement] {
        var tabBarDepths: [Int] = []
        return elements.compactMap { element in
            guard !RunnerTreeComparison.scrollBar(element) else { return nil }               // scrollBars
            tabBarDepths.removeAll { $0 >= element.depth }
            var element = element
            if element.role == "tabBar" { tabBarDepths.append(element.depth) }
            if element.role == "button", !tabBarDepths.isEmpty, probeTabs.contains(element.label) {
                element.identifier = ""                                                     // tabButtonIdentifier
            }
            return element
        }
    }

    /// Reads the screen as it is (`--all`) and compares it with the runner's saved tree. The pause lets the last
    /// animation end, as the recording script's does; a mismatch is read again up to three times, since a screen can
    /// still be settling. Returns the last tree read.
    @discardableResult
    func compare(_ name: String, _ bar: RunnerTreeComparison.Bar, _ project: TempProject,
                 system: Bool = false) async throws -> TreeResult {
        let saved = try Self.runnerTree(name)
        var found: [String] = []
        var last: TreeResult?
        for _ in 1...4 {
            try await Task.sleep(for: .seconds(1))
            let read = try await tree(project, all: true, system: system)
            last = read.tree
            found = RunnerTreeComparison.differences(saved: saved, actual: Self.idbTree(read.tree.elements),
                                                        udid: read.run.udid, bar: bar)
            if found.isEmpty { break }
        }
        let allowed = KnownDifference.allCases.map { "\($0)" }.joined(separator: ", ")
        let said = "\(name) differs from the runner's tree beyond the known differences (\(allowed)):\n"
            + found.joined(separator: "\n")
        #expect(found.isEmpty, "\(said)")
        return try #require(last, "\(name) was never read")
    }

    /// Every screen with a saved runner tree, walked in the recording script's order: the app's own screens exactly,
    /// the web page, the Photos alert, and the Home Screen by the looser bar.
    @Test(.timeLimit(.minutes(60))) func treesMatchTheRunnersByTheBar() async throws {
        try await withApp { project in
            try await compare("sample", .exact, project)
            try await showTab("Controls", waitFor: "id:nameField", project)
            try await compare("controls-top", .exact, project)
            // One swipe reaches the end of the form; the second makes sure, as the recording script does.
            try await xcdOK(["ui", "swipe", "up"], project)
            try await xcdOK(["ui", "swipe", "up"], project)
            try await xcdOK(["ui", "wait", "id:lastAction", "--timeout", "30s"], project)
            try await compare("controls-presented", .exact, project)
            try await showTab("Touch", waitFor: "id:touchCanvas", project)
            try await compare("touch", .exact, project)
            try await showTab("Web", waitFor: "label:Web button", project)
            try await compare("web", .loose(ignoring: RunnerTreeComparison.scrollBar), project)
            try await showTab("Lists", waitFor: "id:bigList", project)
            try await compare("lists", .exact, project)

            try await showTab("Touch", waitFor: "id:touchCanvas", project)
            try await xcdOK(["ui", "rotate", "landscape-left"], project)
            let landscape = try await compare("touch-landscape-left", .exact, project)
            #expect(landscape.orientation == "landscape-left", "the header says \(landscape.orientation)")
            try await xcdOK(["ui", "rotate", "portrait"], project)

            try await showTab("Sample", waitFor: "id:askPhotos", project)
            try await xcdOK(["ui", "tap", "id:askPhotos"], project)
            try await waitForThePhotosAlert(project)
            // appBehindAlert: the runner's app elements are left out of both.
            try await compare("photos-alert", .loose(ignoring: { element in
                RunnerTreeComparison.photosAlertExtras(element) || element.source == .app
            }), project)
            try await xcdOK(["ui", "tap", "--system", "id:kTCCServicePhotos-deny-button"], project)

            try await xcdOK(["ui", "button", "home"], project)
            // statusBarClock
            try await compare("home", .loose(ignoring: { $0.label == "<clock>" }), project, system: true)
        }
    }
}
