import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

private let enabled = ProcessInfo.processInfo.environment["XCD_INTEGRATION"] == "1"

/// The simulator driver, end to end: `xcd ui` and `xcd open` on a real iPhone 18 Pro clone on iOS 27.2, driven by the
/// sim agent (the default there), through the xcd built in `.build/debug/xcd`, as a person would run it. Run
/// `swift build` first, and run the suite alone, only between 23:00 and 05:00 with the Mac left alone and its screen
/// kept awake: the agent sends its touches and keys to the simulator, so anything done on the Mac meanwhile can
/// break a step. Each test builds the sample app on a new clone of its own and deletes it afterwards. The rotation
/// steps use `--driver runner` (the agent refuses rotation), which builds the XCUITest runner on first use, so those
/// tests are slow.
///
/// Measured times go to the test output as `MEASURED …` lines.
@Suite(.enabled(if: enabled, "set XCD_INTEGRATION=1 to run (needs Xcode 27 + an iOS 27.2 simulator runtime)"),
       .serialized)
struct SimDriverIntegrationTests {
    let runner = SystemProcessRunner()
    let xcdPath = repoRoot + "/.build/debug/xcd"

    // MARK: Trees

    /// Reads the tree of the screen as it is and compares it with the runner's saved one. The pause lets the last
    /// animation end, as the recording script's does; a mismatch is read again up to three times, since a screen can
    /// still be settling. Returns the last tree read.
    @discardableResult
    func compare(_ name: String, _ bar: SimDriverTreeComparison.Bar, _ project: TempProject, system: Bool = false,
                 keepTabIdentifiers: Bool = false) async throws -> AgentTree {
        let saved = try SimDriverTreeComparison.saved(name)
        var found: [String] = []
        var last: AgentTree?
        for _ in 1...4 {
            try await Task.sleep(for: .seconds(1))
            let read = try await tree(project, all: true, system: system)
            last = read.tree
            found = SimDriverTreeComparison.differences(saved: saved, actual: read.tree.elements, udid: read.run.udid,
                                                        bar: bar, keepTabIdentifiers: keepTabIdentifiers)
            if found.isEmpty { break }
        }
        #expect(found.isEmpty, "\(name) differs from the runner's tree:\n\(found.joined(separator: "\n"))")
        return try #require(last)
    }

    @Test(.timeLimit(.minutes(90))) func theTreesMatchTheSavedRunnerTrees() async throws {
        try await withApp { project in
            try await compare("sample", .exact, project, keepTabIdentifiers: true)

            try await showTab("Controls", waitFor: "id:nameField", project)
            try await compare("controls-top", .exact, project)
            // One swipe reaches the end of the form; the second makes sure, as the recording script does.
            try await xcdOK(["ui", "swipe", "up"], project)
            try await xcdOK(["ui", "swipe", "up"], project)
            try await xcdOK(["ui", "wait", "id:lastAction", "--timeout", "30s"], project)
            var bars: [String] = []
            let unsettled = try await eventually(within: .seconds(5)) {
                let read = try await tree(project, all: true).tree.elements.filter { $0.label.contains("scroll bar") }
                bars = read.map { "\($0.label) \($0.value ?? "nil")" }
                return read.contains { $0.value == "100%" } ? nil : "no scroll bar reads 100%"
            }
            #expect(unsettled == nil, "the form's scroll bars: \(bars)")
            try await compare("controls-presented", .exact, project)

            try await showTab("Touch", waitFor: "id:touchCanvas", project)
            try await compare("touch", .exact, project)
            try await showTab("Web", waitFor: "label:Web button", project)
            try await compare("web", .loose(ignoring: SimDriverTreeComparison.scrollBar), project)
            try await showTab("Lists", waitFor: "id:bigList", project)
            try await compare("lists", .exact, project)

            try await showTab("Touch", waitFor: "id:touchCanvas", project)
            try await xcdOK(["ui", "rotate", "landscape-left", "--driver", "runner"], project, timeout: .seconds(1800))
            let landscape = try await compare("touch-landscape-left", .exact, project)
            #expect(landscape.orientation == "landscape-left", "the header says \(landscape.orientation ?? "nothing")")
            try await xcdOK(["ui", "rotate", "portrait", "--driver", "runner"], project)

            try await showTab("Sample", waitFor: "id:askPhotos", project)
            try await xcdOK(["ui", "tap", "id:askPhotos"], project)
            try await waitForThePhotosAlert(project)
            try await compare("photos-alert", .loose(ignoring: SimDriverTreeComparison.photosAlertExtras), project)
            try await xcdOK(["ui", "tap", "id:kTCCServicePhotos-deny-button"], project)

            try await xcdOK(["ui", "button", "home"], project)
            try await compare("home", .loose(ignoring: SimDriverTreeComparison.scrollBar), project, system: true)
        }
    }

    // MARK: Taps

    /// Waits for the fixture's counter to read `taps: <count>`.
    func expectCount(_ count: Int, _ project: TempProject) async throws {
        var label = ""
        let complaint = try await eventually(within: .seconds(5)) {
            label = try await tree(project).tree.element(id: "tapCount")?.label ?? "no counter"
            return label == "taps: \(count)" ? nil : label
        }
        #expect(complaint == nil, "the counter reads \"\(label)\", not \"taps: \(count)\"")
    }

    /// Ten taps with `target`; the seconds each whole command took.
    func tapTen(_ target: String, _ project: TempProject) async throws -> [Double] {
        var times: [Double] = []
        for _ in 1...10 { times.append(try await xcdOK(["ui", "tap", target], project).seconds) }
        return times
    }

    @Test(.timeLimit(.minutes(30))) func tapsByIdRefAndPointLandAndAreQuick() async throws {
        try await withApp { project in
            let byId = try await tapTen("id:gearButton", project)
            let first = try await tree(project).tree
            try await expectCount(10, project)
            let gear = try #require(first.element(id: "gearButton"))
            let ref = try #require(gear.ref)

            let byRef = try await tapTen("ref:\(ref)", project)
            try await expectCount(20, project)
            let byPoint = try await tapTen("@\(gear.frame.midX),\(gear.frame.midY)", project)
            try await expectCount(30, project)

            var reads: [Double] = []
            for _ in 1...10 { reads.append(try await tree(project).run.seconds) }

            let medians = (id: median(byId), ref: median(byRef), point: median(byPoint), tree: median(reads))
            measured("tap id: median \(medians.id) s, all \(byId)")
            measured("tap ref: median \(medians.ref) s, all \(byRef)")
            measured("tap @x,y: median \(medians.point) s, all \(byPoint)")
            measured("ui tree: median \(medians.tree) s, all \(reads)")
            #expect(medians.point < 0.2, "@x,y median \(medians.point) s")
            #expect(medians.ref < 0.2, "ref median \(medians.ref) s")
            #expect(medians.id < 0.4, "id: median \(medians.id) s")
            #expect(medians.tree < 0.3, "ui tree median \(medians.tree) s")
        }
    }

    // MARK: Landscape

    /// The window point a touch report names: "ended n=1 local 10,20 window 30,40 orient=4 …".
    func windowPoint(_ report: String) -> (x: Double, y: Double)? {
        let pattern = #"window (-?\d+),(-?\d+)"#
        guard let range = report.range(of: pattern, options: .regularExpression) else { return nil }
        let numbers = report[range].dropFirst("window ".count).split(separator: ",").compactMap { Double($0) }
        return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
    }

    @Test(.timeLimit(.minutes(60))) func landscapeTapsLandWhereAimed() async throws {
        try await withApp { project in
            try await showTab("Touch", waitFor: "id:touchCanvas", project)
            try await xcdOK(["ui", "rotate", "landscape-left", "--driver", "runner"], project, timeout: .seconds(1800))
            let canvas = try #require(try await tree(project).tree.element(id: "touchCanvas"))
            for (across, down) in [(0.25, 0.3), (0.75, 0.7)] {
                let aimed = (x: (canvas.frame.x + canvas.frame.w * across).rounded(),
                             y: (canvas.frame.y + canvas.frame.h * down).rounded())
                try await xcdOK(["ui", "tap", "@\(aimed.x),\(aimed.y)"], project)
                var landed: (x: Double, y: Double)?
                _ = try await eventually(within: .seconds(5)) {
                    let report = try await tree(project).tree.element(id: "touchReport")?.label ?? ""
                    landed = windowPoint(report)
                    return landed.map { abs($0.x - aimed.x) <= 1 && abs($0.y - aimed.y) <= 1 } == true
                        ? nil : "the report reads \(report)"
                }
                let point = try #require(landed, "no touch was reported")
                #expect(abs(point.x - aimed.x) <= 1 && abs(point.y - aimed.y) <= 1,
                        "aimed at \(aimed), landed at \(point) in landscape-left")
            }
            try await xcdOK(["ui", "rotate", "portrait", "--driver", "runner"], project)
        }
    }

    // MARK: The Photos alert

    /// Waits for the Photos prompt. On a new clone its first appearance waits for the photo library to be set up,
    /// which can take longer than a default wait.
    func waitForThePhotosAlert(_ project: TempProject) async throws {
        var run: XcdRun?
        for _ in 1...3 {
            run = try await xcd(["ui", "wait", "id:kTCCServicePhotos-deny-button", "--timeout", "120s"], project,
                                timeout: .seconds(200))
            if run?.ok == true { return }
        }
        // Thrown, so nothing after it compares a screen without the alert.
        try #require(Bool(false), "the Photos alert never appeared: \(run?.said ?? "no run")")
    }

    @Test(.timeLimit(.minutes(30))) func thePhotosAlertIsReadAndTapped() async throws {
        try await withApp { project in
            try await xcdOK(["ui", "tap", "id:askPhotos"], project)
            try await waitForThePhotosAlert(project)
            let read = try await tree(project).tree
            for button in ["allow", "limited", "deny"] {
                let found = read.element(id: "kTCCServicePhotos-\(button)-button")
                let system = read.elements.filter { $0.source == .system }.map(\.label)
                let said = "\(button) is \(found.map(SimDriverTreeComparison.describe) ?? "missing"); "
                    + "the system elements are \(system)"
                #expect(found?.source == .system && found?.role == "button", "\(said)")
            }
            try await xcdOK(["ui", "tap", "id:kTCCServicePhotos-deny-button"], project)
            let gone = try await xcd(["ui", "wait", "id:kTCCServicePhotos-deny-button", "--gone", "--timeout", "20s"],
                                     project)
            #expect(gone.ok, "the alert is still up: \(gone.said)")
        }
    }
}
