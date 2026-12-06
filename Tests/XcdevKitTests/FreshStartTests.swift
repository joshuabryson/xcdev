import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct FreshStartTests {
    let worktree = FakeWorktree(prefix: "xcd fresh")
    var fake: FakeProcessRunner { worktree.runner }
    var crashDir: String { worktree.root + "/DiagnosticReports" }
    static let hookConfig = RunServiceTests.config + "\nhooks:\n  post-launch: 'echo started > launched.txt'\n"

    /// Simulators and simctl app commands; a launch writes an empty app log. The latest build is recorded.
    func service(_ yaml: String = RunServiceTests.config, pid: Int32 = 4242, probe: FakeProbe = FakeProbe(),
                 now: @escaping @Sendable () -> Date = { Date() }) throws -> (RunService, WorktreeContext) {
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        for verb in ["install", "uninstall", "terminate"] { fake.stub(["xcrun", "simctl", verb]) }
        fake.stub(["xcrun", "simctl", "launch"]) { inv in
            let log = String(inv.arguments[3].dropFirst("--stdout=".count))
            try "".write(toFile: log, atomically: true, encoding: .utf8)
            return ProcessOutput(stdout: "dev.xcdev.SampleApp: \(pid)\n")
        }
        let ctx = try worktree.context(yaml, container: "App.xcodeproj")
        let build = BuildRecord(scheme: "App", configuration: nil, product: RunServiceTests.product,
                                finishedAt: Date())
        try AppStateStore.save(AppState(builds: ["iphone": build]), ctx.paths)
        let hooks = HookRunner(runner: RoutingRunner(fake: fake, realExecutables: ["sh"]), output: .json,
                               timeout: .seconds(60), now: { Date(timeIntervalSince1970: 1_790_040_000) })
        let builds = BuildService(runner: fake, provisioner: worktree.provisioner, now: now, hooks: hooks)
        let watcher = CrashWatcher(probe: probe, locator: CrashReportLocator(directory: crashDir), sleep: { _ in })
        return (RunService(builds: builds, watcher: watcher, sleep: { _ in }), ctx)
    }

    @Test func theFreshStartRemovesTheAppBeforeInstallingAndLaunching() async throws {
        defer { worktree.remove() }
        var (svc, ctx) = try service()
        let report = try await svc.freshStart(device: nil, preset: "onboarding", launch: true, in: &ctx)
        #expect(report?.status == .running)
        let udid = try #require(ctx.state.devices["iphone"]?.udid)
        let lines = fake.calls.map(\.arguments).filter {
            $0.first == "simctl" && ["terminate", "uninstall", "install", "launch"].contains($0.dropFirst().first)
        }
        #expect(lines.map { $0[1] } == ["terminate", "uninstall", "install", "launch"])
        #expect(lines.allSatisfy { $0.contains(udid) })
        #expect(Array(try #require(lines.last).suffix(2)) == ["-resetOnboarding", "YES"])
    }

    @Test func thePostLaunchHookRuns() async throws {
        defer { worktree.remove() }
        var (svc, ctx) = try service(Self.hookConfig)
        _ = try await svc.freshStart(device: nil, preset: nil, launch: true, in: &ctx)
        #expect(try String(contentsOfFile: worktree.root + "/launched.txt", encoding: .utf8) == "started\n")
    }

    @Test func withoutLaunchNothingIsStarted() async throws {
        defer { worktree.remove() }
        var (svc, ctx) = try service(Self.hookConfig)
        let report = try await svc.freshStart(device: nil, preset: "onboarding", launch: false, in: &ctx)
        #expect(report == nil)
        let verbs = fake.calls.map(\.arguments).filter { $0.first == "simctl" }.compactMap { $0.dropFirst().first }
        #expect(verbs.contains("install") && !verbs.contains("launch"))
        #expect(!FileManager.default.fileExists(atPath: worktree.root + "/launched.txt"))
    }

    @Test func aCrashAtLaunchIsTheReportsFailure() async throws {
        defer { worktree.remove() }
        try FileManager.default.createDirectory(atPath: crashDir, withIntermediateDirectories: true)
        let launchedAt = Date(timeIntervalSince1970: 1_790_040_000)
        let ips = crashDir + "/SampleApp-2026-09-30-195619.ips"
        try Fixture.string("crash-sim.ips").write(toFile: ips, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: launchedAt], ofItemAtPath: ips)
        var (svc, ctx) = try service(pid: 46606, probe: FakeProbe(runningChecks: 4), now: { launchedAt })
        let report = try #require(try await svc.freshStart(device: nil, preset: nil, launch: true, in: &ctx))
        #expect(report.status == .crashed)
        #expect(report.failure?.code == .appCrashed)
        #expect(report.failure?.message == "the app crashed 1.0s after launch")
    }

    @Test func aMacDeviceIsRefused() async throws {
        defer { worktree.remove() }
        var (svc, ctx) = try service()
        let error = await #expect(throws: XcdError.self) {
            try await svc.freshStart(device: "mac", preset: nil, launch: true, in: &ctx)
        }
        #expect(error?.code == .platformUnsupported)
        #expect(error?.message == "step files run on iOS simulators only for now")
        #expect(error?.next == "use a simulator device: --device <name>")
        #expect(!fake.calls.contains { $0.arguments.first == "simctl" && $0.arguments.contains("uninstall") })
    }
}
