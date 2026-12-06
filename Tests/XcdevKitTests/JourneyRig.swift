import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd journey run` over fakes: `StepRunnerRig`'s UI service, companion, simctl stubs, presets and routes, plus an
/// xcodebuild that succeeds until a test makes it fail, `simctl install` and `uninstall` (which ends the app), and a
/// git repository with no commits at the worktree root, whose `.xcdev.yml` holds the config the context was made from.
/// Git runs for real; everything else is the fake runner. A class, so a test can pass `&rig.ctx` while it calls
/// `rig.service`.
final class JourneyRig {
    let steps: StepRunnerRig
    let xcodebuild: FakeXcodebuild
    let service: JourneyService

    var ctx: WorktreeContext {
        get { steps.ctx }
        set { steps.ctx = newValue }
    }

    var root: String { steps.ctx.location.worktreeRoot }
    var companion: ScriptedCompanion { steps.companion }
    var fake: FakeProcessRunner { steps.worktree.runner }
    /// The user's approval log, as the service finds it.
    var log: ApprovalLog { ApprovalLog.at(globalPaths: globalPaths, projectRoot: ctx.location.projectRoot) }
    private var globalPaths: GlobalPaths { GlobalPaths(base: steps.worktree.root + "/home") }

    /// `yaml` replaces the config, `companion` the sample screen's, and `probe` the crash watch's view of the app.
    init(yaml: String = StepRunnerRig.yaml, companion: ScriptedCompanion? = nil, probe: FakeProbe? = nil) throws {
        let steps = try StepRunnerRig(yaml: yaml, probe: probe, companion: companion)
        let fake = steps.worktree.runner
        let xcodebuild = FakeXcodebuild(runner: fake)
        xcodebuild.onList(#"{"project":{"schemes":["App"]}}"#)
        xcodebuild.onRun(.init(buildResults: Fixture.string("build-results-succeeded.json")))
        xcodebuild.onBuildSettings(Fixture.string("build-settings.json"))
        let running = steps.appRunning
        fake.stub(["xcrun", "simctl", "install"])
        fake.stub(["xcrun", "simctl", "uninstall"]) { _ in
            running.set(false)
            return ProcessOutput()
        }
        let root = steps.ctx.location.worktreeRoot
        try yaml.write(toFile: root + "/" + ConfigLoader.fileName, atomically: true, encoding: .utf8)
        try TempProject.git(["init", "-q", "-b", "main"], in: root)
        let apps = steps.runner.apps
        self.steps = steps
        self.xcodebuild = xcodebuild
        service = JourneyService(builds: apps.builds, apps: apps, ui: steps.base.service, media: steps.runner.media,
                                 routes: steps.runner.routes, runner: RoutingRunner(fake: fake),
                                 globalPaths: GlobalPaths(base: steps.worktree.root + "/home"))
    }

    func run(_ names: [String] = [], noBuild: Bool = false, device: String? = nil) async throws -> JourneyRunReport {
        try await service.run(names, noBuild: noBuild, device: device, parse: StepTestParser.parse, in: &ctx)
    }

    /// Writes `xcdev/journeys/<name>.steps`.
    func journey(_ name: String, _ text: String) throws {
        try write("xcdev/journeys/\(name).steps", text)
    }

    func write(_ path: String, _ text: String) throws {
        let full = root + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }

    /// What approving a journey writes: an `approved` entry with the file's fingerprint as it is now, in the log and in
    /// the lock.
    func approve(journey name: String) async throws {
        let entry = try entry(journey: name)
        try await log.append([entry], now: Date())
        try lock(entry)
    }

    /// An `approved` entry for the journey as it is now.
    func entry(journey name: String) throws -> LockEntry {
        let data = try Data(contentsOf: URL(fileURLWithPath: root + "/xcdev/journeys/\(name).steps"))
        return LockEntry(fingerprint: Fingerprints.of(data), state: .approved, kind: .journey, name: name)
    }

    /// Writes `entry` into the lock only, as an agent editing the file would.
    func lock(_ entry: LockEntry) throws {
        var lock = try JourneyLock.load(worktreeRoot: root)
        lock[entry.kind, entry.name] = entry
        try lock.save(worktreeRoot: root)
    }

    /// The simctl verbs run so far, in order: `terminate`, `uninstall`, `install`, `launch`, and the rest.
    var simctlVerbs: [String] {
        fake.calls.map(\.arguments).filter { $0.first == "simctl" }.compactMap { $0.dropFirst().first }
    }

    func remove() { steps.remove() }
}
