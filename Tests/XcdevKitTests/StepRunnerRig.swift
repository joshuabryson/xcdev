import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A step runner over `SimulatorUIRig`: its UI service drives the `iphone` clone through one scripted companion on the
/// sample screen, and its launches, links, and screenshots go through stubbed simctl calls. The config adds the step
/// library tests' presets and routes, each route expecting an element of the sample screen but `item`, whose link
/// brings up the sample app's touch screen and which expects its canvas, and `lost`, a route that restarts the app and
/// expects an element that is not there. The app runs from its first launch, or from `appRunning.set(true)`, until a
/// test stops it: `ps` and the crash watch both see that. A class, so a test can pass `&rig.ctx` while it calls
/// `rig.runner`.
final class StepRunnerRig {
    static let yaml = SimulatorUIRig.yaml + "\n" + """
    presets:
      seeded: { args: [-seed] }
      empty: { env: { EMPTY: "1" } }
    deeplinks:
      routes:
        item: { description: Item, url: "app://item/{id}", params: { id: {} }, expect: "id:touchCanvas" }
        fresh: { description: Fresh, url: "app://home", preset: seeded, expect: "id:tapCount" }
        login: { description: Login, launch: { args: [-login] }, expect: "id:tapCount" }
        reset: { description: Reset, run: ./reset.sh }
        lost: { description: Lost, url: "app://lost", preset: seeded, expect: "id:missing" }
    """
    /// The launches' clock: every launch is at this time, so a crash report dated then is the launch's.
    static let launchedAt = Date(timeIntervalSince1970: 1_791_100_000)
    /// The pid `simctl launch` gives the app.
    static let pid: Int32 = 4242

    let base: SimulatorUIRig
    let companion: ScriptedCompanion
    let runner: StepRunner
    /// Whether the app is running, as `ps` and (unless a test gives its own probe) the crash watch see it.
    let appRunning: Shared<Bool>
    /// Every `pause` the runner made, in order, unless a test gives its own.
    let pauses = Shared<[Duration]>([])

    var ctx: WorktreeContext {
        get { base.ctx }
        set { base.ctx = newValue }
    }

    /// Where the launches' crash watch looks for crash reports.
    let crashDir: String

    /// The record each request's client was made for, in order.
    var made: Shared<[CompanionRecord]> { base.made }
    var worktree: FakeWorktree { base.worktree }
    /// The companions started, in order.
    var detached: FakeDetachedProcesses { base.detached }

    /// The `simctl launch` command lines, in order.
    var launches: [String] { worktree.runner.commandLines.filter { $0.contains("simctl launch ") } }

    /// `probe` answers each crash watch: by default it sees `appRunning`. `yaml` replaces the config, and `companion`
    /// the sample screen's. `pause` stands in for the runner's pauses, which by default are recorded in `pauses` and
    /// take no time.
    init(yaml: String = StepRunnerRig.yaml, probe: FakeProbe? = nil, companion: ScriptedCompanion? = nil,
         pause: (@Sendable (Duration) async throws -> Void)? = nil) throws {
        let companion = try companion ?? ScriptedCompanion()
        let base = try SimulatorUIRig([companion], yaml: yaml)
        let worktree = base.worktree
        // A launch finds the project before it starts the app.
        try FileManager.default.createDirectory(atPath: worktree.root + "/App.xcodeproj",
                                                withIntermediateDirectories: true)
        let appRunning = Shared(false)
        Self.stubSimctl(worktree.runner, companion: companion, running: appRunning)
        let provisioner = base.service.provisioner
        // A config with a post-launch hook runs it through the fake runner after each launch.
        let builds = BuildService(runner: worktree.runner, provisioner: provisioner, now: { Self.launchedAt },
                                  hooks: HookRunner(runner: worktree.runner))
        let crashDir = worktree.root + "/DiagnosticReports"
        let watcher = CrashWatcher(probe: probe ?? RunningProbe(running: appRunning),
                                   locator: CrashReportLocator(directory: crashDir), sleep: Instant.sleep)
        let apps = RunService(builds: builds, watcher: watcher, sleep: Instant.sleep)
        let media = MediaService(provisioner: provisioner, detached: base.detached, currentDirectory: worktree.root,
                                 sleep: Instant.sleep)
        self.base = base
        self.companion = companion
        self.appRunning = appRunning
        self.crashDir = crashDir
        let pauses = self.pauses
        runner = StepRunner(ui: base.service, apps: apps, routes: { RouteService(apps: apps, arrival: $0) },
                            media: media, pause: pause ?? { duration in pauses.change { $0.append(duration) } })
    }

    /// The app's container, where `ps` lists its process while it runs.
    static let container = "/sims/U1/data/Containers/Bundle/Application/AB12/SampleApp.app"

    /// The crash watch's view of the app: alive while `running` says so.
    private struct RunningProbe: ProcessProbing {
        let running: Shared<Bool>
        func isRunning(_ pid: Int32) -> Bool { running.value }
    }

    private static func stubSimctl(_ fake: FakeProcessRunner, companion: ScriptedCompanion, running: Shared<Bool>) {
        fake.stub(["xcrun", "simctl", "get_app_container"], stdout: container + "\n")
        fake.stub(["ps"]) { _ in ProcessOutput(stdout: running.value ? "  \(pid) \(container)/SampleApp\n" : "") }
        fake.stub(["xcrun", "simctl", "openurl"]) { inv in
            if inv.arguments.last?.hasPrefix("app://item/") == true { try companion.show("touch") }
            return ProcessOutput()
        }
        fake.stub(["xcrun", "simctl", "terminate"])
        fake.stub(["xcrun", "simctl", "launch"]) { inv in
            try "SampleApp launched\n".write(toFile: String(inv.arguments[3].dropFirst("--stdout=".count)),
                                             atomically: true, encoding: .utf8)
            running.set(true)
            return ProcessOutput(stdout: "dev.xcdev.SampleApp: \(pid)\n")
        }
        fake.stub(["xcrun", "simctl", "io"]) { inv in
            let png: [UInt8] = [
                0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
                0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0x04, 0xB6, 0, 0, 0x0A, 0x3E,
            ]
            FileManager.default.createFile(atPath: inv.arguments.last!, contents: Data(png))
            return ProcessOutput(stderr: "Wrote screenshot to: \(inv.arguments.last!)\n")
        }
    }

    /// Every screenshot fails, as `simctl io` does on a simulator that went away.
    func failScreenshots() {
        worktree.runner.stub(["xcrun", "simctl", "io"], exitCode: 1, stderr: "Invalid device: shut down\n")
    }

    /// Writes the recorded crash report of SampleApp as the launched process's, dated at the launches' clock, and
    /// returns its path.
    @discardableResult
    func writeCrashReport() throws -> String {
        try FileManager.default.createDirectory(atPath: crashDir, withIntermediateDirectories: true)
        let ips = crashDir + "/SampleApp-2026-09-30-195619.ips"
        let text = Fixture.string("crash-sim.ips").replacingOccurrences(of: "\"pid\" : 46606,",
                                                                        with: "\"pid\" : \(Self.pid),")
        try text.write(toFile: ips, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Self.launchedAt], ofItemAtPath: ips)
        return ips
    }

    /// The app log of the last launch, as the launch recorded it.
    func lastAppLog() throws -> String { try #require(try AppStateStore.load(ctx.paths).lastLaunch?.appLog) }

    /// Writes `files` (paths under the worktree) and resolves `text` as a step file of `kind` through the library.
    func plan(_ text: String, kind: StepFileKind = .scratch,
              files: [String: String] = [:]) async throws -> StepPlan {
        let root = ctx.location.worktreeRoot
        for (path, content) in files {
            let full = root + "/" + path
            try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try content.write(toFile: full, atomically: true, encoding: .utf8)
        }
        let file = kind == .scratch ? "<stdin>" : "xcdev/journeys/j.steps"
        let (read, issues) = await StepFileReader.read(text, file: file, name: "j", kind: kind,
                                                       parse: StepTestParser.parse)
        #expect(issues.isEmpty)
        let library = StepLibrary(worktreeRoot: root, parse: StepTestParser.parse)
        return try await library.plan(read, config: ctx.config).get()
    }

    func remove() { base.remove() }
}
