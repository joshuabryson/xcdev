import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// One run of the xcd under test: what it printed, how it ended, and how long the whole command took, process start
/// included.
struct XcdRun: Sendable {
    let command: String
    let exitCode: Int32
    let seconds: Double
    let stdout: Data
    let stderr: String

    var object: [String: Any] { (try? JSONSerialization.jsonObject(with: stdout)) as? [String: Any] ?? [:] }
    var data: [String: Any] { object["data"] as? [String: Any] ?? [:] }
    var error: [String: Any] { object["error"] as? [String: Any] ?? [:] }
    var ok: Bool { object["ok"] as? Bool == true && exitCode == 0 }
    var errorCode: String? { error["code"] as? String }
    var errorMessage: String { error["message"] as? String ?? "" }
    var errorNext: String { error["next"] as? String ?? "" }
    var udid: String { data["udid"] as? String ?? "" }
    var milliseconds: Double { seconds * 1000 }

    /// Everything a failed expectation needs to be understood.
    var said: String {
        "\(command): exit \(exitCode), \(String(format: "%.2f", seconds)) s\n"
            + "\(String(decoding: stdout.prefix(1500), as: UTF8.self))\n\(stderr.suffix(1500))"
    }

    /// A field of the report's data, for the fold's checks.
    func string(_ key: String) -> String? { data[key] as? String }
    func text(_ key: String) -> String { string(key) ?? "nil" }
    func bool(_ key: String) -> Bool { data[key] as? Bool ?? false }
    var verified: Bool { bool("verified") }
    var angle: Double? { data["angle"] as? Double }

    /// Whether the reported hinge angle is within the fold's tolerance of `target`.
    func near(_ target: Double) -> Bool { angle.map { abs($0 - target) <= Posture.angleTolerance } == true }

    /// The tree a `ui tree` printed.
    func tree() throws -> TreeResult { try body(TreeBody.self).tree }

    /// What an action or a wait reported.
    func report() throws -> ReportBody { try body(ReportBody.self) }

    private func body<Body: Decodable>(_: Body.Type) throws -> Body {
        try JSONDecoder().decode(ReportEnvelope<Body>.self, from: stdout).data
    }
}

private struct ReportEnvelope<Body: Decodable>: Decodable { let data: Body }

private struct TreeBody: Decodable { let tree: TreeResult }

/// The part of an action's or a wait's report the suite reads. The driver's notes are on `tree`, when `--tree` asked
/// for one.
struct ReportBody: Decodable {
    let element: TreeElement?
    let x: Double?
    let y: Double?
    let toX: Double?
    let toY: Double?
    let ms: Int
    let method: String?
    let tree: TreeResult?
    let restarted: Bool
}

extension TreeResult {
    func element(id identifier: String) -> TreeElement? { elements.first { $0.identifier == identifier } }
    func element(label: String) -> TreeElement? { elements.first { $0.label == label } }

    /// What is on screen, for a failure message: each element's role and label or identifier.
    var names: [String] {
        elements.prefix(80).map { "\($0.role) \($0.label.isEmpty ? $0.identifier : $0.label)" }
    }
}

/// The simulators the suite drives, each as its `.xcdev.yml` entry. `duo` runs on iOS 27.1, which Task 1 of plan 13a
/// measured it on; `duoLatest` is the Duo on iOS 27.2, where mid angles rest short of their target; the iPhone and the
/// iPad run on iOS 27.2.
enum TestDevice: String {
    case iphone, ipad, duo, duoLatest

    var type: String {
        switch self {
        case .iphone: "iPhone 18 Pro"
        case .ipad: "iPad Pro 11-inch (M5)"
        case .duo, .duoLatest: "iPhone Duo"
        }
    }

    var runtime: String { self == .duo ? "iOS 27.1" : "iOS 27.2" }
}

extension IdbIntegrationTests {
    // MARK: Running xcd

    /// The xcd under test, run in `project` with its own XCDEV_HOME. `--json` goes after the subcommand and before
    /// `launchArguments`, which follow `--`.
    func xcd(_ command: [String], _ project: TempProject, worktree: String? = nil, launchArguments: [String] = [],
             timeout: Duration = .seconds(180)) async throws -> XcdRun {
        var arguments = command + ["--json"]
        if let worktree { arguments += ["--worktree", worktree] }
        if !launchArguments.isEmpty { arguments += ["--"] + launchArguments }
        let started = ContinuousClock.now
        let out = try await runner.run(Invocation(xcdPath, arguments, environment: ["XCDEV_HOME": project.home],
                                                  workingDirectory: project.root, timeout: timeout))
        return XcdRun(command: "xcd " + arguments.joined(separator: " "), exitCode: out.exitCode,
                      seconds: DurationText.seconds(ContinuousClock.now - started), stdout: out.stdout,
                      stderr: out.stderrString)
    }

    /// `xcd`, required to end ok.
    @discardableResult
    func xcdOK(_ command: [String], _ project: TempProject, worktree: String? = nil, launchArguments: [String] = [],
               timeout: Duration = .seconds(180)) async throws -> XcdRun {
        let run = try await xcd(command, project, worktree: worktree, launchArguments: launchArguments,
                                timeout: timeout)
        try #require(run.ok, "\(run.said)")
        return run
    }

    func tree(_ project: TempProject, all: Bool = false, system: Bool = false,
              worktree: String? = nil) async throws -> (run: XcdRun, tree: TreeResult) {
        var command = ["ui", "tree"]
        if all { command.append("--all") }
        if system { command.append("--system") }
        let run = try await xcdOK(command, project, worktree: worktree)
        return (run, try run.tree())
    }

    /// Shows a tab and waits for an element of it.
    func showTab(_ name: String, waitFor target: String, _ project: TempProject,
                 worktree: String? = nil) async throws {
        try await xcdOK(["ui", "tap", "label:\(name)", "--role", "button"], project, worktree: worktree)
        try await xcdOK(["ui", "wait", target, "--timeout", "30s"], project, worktree: worktree)
    }

    // MARK: The app on a clone of its own

    /// Builds the fixture and starts it on a new clone of `device`, with `-probeScreens` unless told otherwise, waits
    /// for its gear button, and runs `body`. Afterwards, even when `body` fails or the test's time runs out, every
    /// companion the project's XCDEV_HOME recorded is stopped and every clone of the project deleted.
    func withApp(_ device: TestDevice = .iphone, launchArguments: [String] = ["-probeScreens"],
                 _ body: (TempProject) async throws -> Void) async throws {
        let project = try Self.project(device)
        var failure: (any Error)?
        do {
            try await xcdOK(["run"], project, launchArguments: launchArguments, timeout: .seconds(1800))
            try await xcdOK(["ui", "wait", "id:gearButton", "--timeout", "60s"], project)
            try await body(project)
        } catch {
            failure = error
        }
        // A time limit cancels the test's task, and a cancelled task's processes are stopped at once: the clean-up
        // runs outside it.
        await Task.detached { await Self.cleanUp(project) }.value
        if let failure { throw failure }
    }

    static func cleanUp(_ project: TempProject) async {
        await stopCompanions(project)
        try? await withCleanup(project) { _ in }
    }

    /// Stops the companion of every clone the project's XCDEV_HOME has a folder for, the second worktree's included.
    static func stopCompanions(_ project: TempProject) async {
        let supervisor = services(project).companions
        let folder = GlobalPaths(base: project.home).devicesDirectory
        for udid in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
            _ = await supervisor.stop(udid: udid)
        }
    }

    /// A copy of the sample app whose default device is `device`, with one deep link route for the arrival check.
    static func project(_ device: TestDevice) throws -> TempProject {
        try TempProject.make(config: """
        version: 1
        project: SampleApp.xcodeproj
        schemes: { app: SampleApp, test: SampleApp }
        defaultDevice: \(device.rawValue)
        devices:
          \(device.rawValue): { type: "\(device.type)", runtime: "\(device.runtime)" }\(Self.phoneEntry(device))
        deeplinks:
          routes:
            item:
              description: "Show one item"
              url: "sampleapp://sample/item?id={id}"
              expect: "label~item?id={id}"
              params:
                id: { description: "The item's id" }
        """, name: "Idb App \(UUID().uuidString.prefix(6))",
             fixture: repoRoot + "/Fixtures/SampleApp", parent: testsHome)
    }

    /// The refusal check of `theFoldGoesThroughIdb` needs a device without a hinge beside the Duo.
    static func phoneEntry(_ device: TestDevice) -> String {
        device == .duoLatest ? "\n  iphone: { type: \"iPhone 18 Pro\", runtime: \"iOS 27.2\" }" : ""
    }

    // MARK: Companions

    /// The supervisor over the project's XCDEV_HOME, which reads and stops the companions the xcd under test started.
    func companions(_ project: TempProject) -> CompanionSupervisor { services(project).companions }

    /// The clone's recorded companion while it runs and takes connections; nil otherwise.
    func liveCompanion(_ udid: String, _ project: TempProject) -> CompanionRecord? {
        companions(project).live(udid: udid)
    }

    /// The project's main worktree, opened as a command would open it.
    func worktree(_ project: TempProject) async throws -> WorktreeContext {
        try await services(project).open(worktree: nil, runsPendingHook: false, renewsLeases: false)
    }

    // MARK: Waiting and measuring

    /// Calls `check` every 0.2 s until it returns nil or `limit` has passed; returns the last complaint. A bound on
    /// a wait that a fixed sleep would only guess at.
    func eventually(within limit: Duration, _ check: () async throws -> String?) async rethrows -> String? {
        let deadline = ContinuousClock.now + limit
        var complaint = try await check()
        while complaint != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            complaint = try await check()
        }
        return complaint
    }

    /// Waits for the fixture's counter to read `taps: <count>`.
    func expectCount(_ count: Int, _ project: TempProject, worktree: String? = nil) async throws {
        var label = ""
        let complaint = try await eventually(within: .seconds(5)) {
            label = try await tree(project, worktree: worktree).tree.element(id: "tapCount")?.label ?? "no counter"
            return label == "taps: \(count)" ? nil : label
        }
        #expect(complaint == nil, "the counter reads \"\(label)\", not \"taps: \(count)\"")
    }

    /// Waits for the Photos prompt, read as SpringBoard's. On a new clone its first appearance waits for the photo
    /// library to be set up, which can take longer than a default wait.
    func waitForThePhotosAlert(_ project: TempProject) async throws {
        var run: XcdRun?
        for _ in 1...3 {
            run = try await xcd(["ui", "wait", "--system", "id:kTCCServicePhotos-deny-button", "--timeout", "120s"],
                                project, timeout: .seconds(200))
            if run?.ok == true { return }
        }
        // Thrown, so nothing after it looks at a screen without the alert.
        try #require(Bool(false), "the Photos alert never appeared: \(run?.said ?? "no run")")
    }

    /// The window point a touch report names: "ended n=1 local 10,20 window 30,40 orient=4 …".
    func windowPoint(_ report: String) -> (x: Double, y: Double)? {
        guard let range = report.range(of: #"window (-?\d+),(-?\d+)"#, options: .regularExpression) else { return nil }
        let numbers = report[range].dropFirst("window ".count).split(separator: ",").compactMap { Double($0) }
        return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
    }

    /// Taps `aimed` on the touch canvas and waits for its report to name a window point within 1 pt of it.
    func tapLands(at aimed: (x: Double, y: Double), _ what: String, _ project: TempProject) async throws {
        try await xcdOK(["ui", "tap", "@\(number(aimed.x)),\(number(aimed.y))"], project)
        var report = ""
        let complaint = try await eventually(within: .seconds(5)) {
            report = try await tree(project).tree.element(id: "touchReport")?.label ?? "no touch report"
            let landed = windowPoint(report)
            return landed.map { abs($0.x - aimed.x) <= 1 && abs($0.y - aimed.y) <= 1 } == true ? nil : report
        }
        #expect(complaint == nil, "aimed at \(aimed) in \(what); the canvas reports: \(report)")
    }

    func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// A point or a time as the suite prints it: at most one decimal.
    func number(_ value: Double) -> String { ScreenRect.number((value * 10).rounded() / 10) }

    func milliseconds(_ duration: Duration) -> String { number(DurationText.seconds(duration) * 1000) }

    /// Writes a measurement to the test output as a `MEASURED` line, easy to find in a long run.
    func measured(_ text: String) { say("MEASURED " + text) }

    /// Writes what a provisional check saw as a `SEEN` line, for the execution record.
    func seen(_ text: String) { say("SEEN " + text) }

    private func say(_ line: String) {
        print(line)
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }
}
