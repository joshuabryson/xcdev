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

    /// Everything a failed expectation needs to be understood.
    var said: String {
        "\(command): exit \(exitCode), \(String(format: "%.2f", seconds)) s\n"
            + "\(String(decoding: stdout.prefix(1500), as: UTF8.self))\n\(stderr.suffix(1500))"
    }

    /// The tree a `ui tree` or `ui tap --tree` printed.
    func tree() throws -> AgentTree {
        try JSONDecoder().decode(AgentEnvelope.self, from: stdout).data.tree
    }
}

/// The part of a `ui tree --json` envelope the suite reads.
struct AgentEnvelope: Decodable {
    struct Body: Decodable {
        let udid: String?
        let tree: AgentTree
    }
    let data: Body
}

struct AgentTree: Decodable {
    let state: String
    let keyboard: Bool?
    let orientation: String?
    let elements: [TreeElement]

    func element(id identifier: String) -> TreeElement? { elements.first { $0.identifier == identifier } }
    func element(label: String) -> TreeElement? { elements.first { $0.label == label } }
}

/// The five tab buttons of the fixture's tab bar.
let probeTabs = ["Sample", "Controls", "Touch", "Web", "Lists"]

extension SimDriverIntegrationTests {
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
        let took = ContinuousClock.now - started
        let seconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
        return XcdRun(command: "xcd " + arguments.joined(separator: " "), exitCode: out.exitCode, seconds: seconds,
                      stdout: out.stdout, stderr: out.stderrString)
    }

    /// `xcd`, and a failed expectation when the command did not end ok.
    @discardableResult
    func xcdOK(_ command: [String], _ project: TempProject, worktree: String? = nil, launchArguments: [String] = [],
               timeout: Duration = .seconds(180)) async throws -> XcdRun {
        let run = try await xcd(command, project, worktree: worktree, launchArguments: launchArguments,
                                timeout: timeout)
        try #require(run.ok, "\(run.said)")
        return run
    }

    func tree(_ project: TempProject, all: Bool = false, system: Bool = false,
              worktree: String? = nil) async throws -> (run: XcdRun, tree: AgentTree) {
        var command = ["ui", "tree"]
        if all { command.append("--all") }
        if system { command.append("--system") }
        let run = try await xcdOK(command, project, worktree: worktree)
        return (run, try run.tree())
    }

    /// Shows a tab and waits for an element of it.
    func showTab(_ name: String, waitFor target: String, _ project: TempProject) async throws {
        try await xcdOK(["ui", "tap", "label:\(name)", "--role", "button"], project)
        try await xcdOK(["ui", "wait", target, "--timeout", "30s"], project)
    }

    /// Builds the fixture and starts it with `-probeScreens` on a new clone, runs `body`, then always stops the
    /// agent and the runner and deletes the clone and the project.
    func withApp(_ body: (TempProject) async throws -> Void) async throws {
        let project = try await project()
        try await withCleanup(project) { _ in
            do {
                try await xcdOK(["run"], project, launchArguments: ["-probeScreens"], timeout: .seconds(1800))
                try await xcdOK(["ui", "wait", "id:gearButton", "--timeout", "60s"], project)
                try await body(project)
            } catch {
                _ = try? await xcd(["ui", "stop"], project)
                throw error
            }
            _ = try? await xcd(["ui", "stop"], project)
        }
    }

    func project() async throws -> TempProject {
        try TempProject.make(config: """
        version: 1
        project: SampleApp.xcodeproj
        schemes: { app: SampleApp, test: SampleApp }
        defaultDevice: iphone
        devices:
          iphone: { type: "iPhone 18 Pro", runtime: "iOS 27.2" }
        deeplinks:
          routes:
            item:
              description: "Show one item"
              url: "sampleapp://sample/item?id={id}"
              expect: "label~item?id={id}"
              params:
                id: { description: "The item's id" }
        """, name: "Driver App \(UUID().uuidString.prefix(6))",
             fixture: repoRoot + "/Fixtures/SampleApp", parent: testsHome)
    }

    /// The agent's files for a clone.
    func agentFiles(_ udid: String, _ project: TempProject) -> DeviceFiles {
        DeviceFiles(udid: udid, globalPaths: GlobalPaths(base: project.home))
    }

    /// The agent's pid, if its record names a live process.
    func livePid(_ files: DeviceFiles) -> Int32? {
        guard let record = SimAgents.record(files), kill(record.pid, 0) == 0 else { return nil }
        return record.pid
    }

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

    func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// Writes a measurement to the test output as a `MEASURED` line, easy to find in a long run.
    func measured(_ text: String) {
        print("MEASURED \(text)")
        FileHandle.standardError.write(Data("MEASURED \(text)\n".utf8))
    }
}
