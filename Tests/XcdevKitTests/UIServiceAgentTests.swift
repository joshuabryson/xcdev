import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What an earlier xcd's runner and sim agent leave for `ui stop` and UI tests to stop: `ui stop` stops both, and UI
/// tests stop the agent.
@Suite struct UIServiceAgentTests {
    let agentTests = AgentSupervisorTests()
    static let udid = AgentSupervisorTests.clone.udid
    static let runnerPid: Int32 = 11
    static let agentPid: Int32 = 4_242

    // MARK: - Setting the scene

    /// A runner record for `iphone`, whose process runs.
    func placeRunner(udid: String = udid, paths: WorktreePaths, detached: FakeDetachedProcesses) throws {
        let process = ProcessIdentity(pid: Self.runnerPid, startTime: 1,
                                      arguments: ["xcodebuild", "test-without-building"])
        detached.adopt(process)
        try Runners.save(RunnerRecord(device: "iphone", udid: udid, process: process, token: "t", port: 1,
                                      runnerKey: "k", log: "/l", readyFile: "/r", startedAt: Date(), restarts: [],
                                      failed: false),
                         to: paths.runnerFile(device: "iphone"))
    }

    /// An agent record for the clone, whose process runs, and one start in its log.
    func placeRecord(udid: String = udid, globalPaths: GlobalPaths, detached: FakeDetachedProcesses) throws {
        let files = DeviceFiles(udid: udid, globalPaths: globalPaths)
        detached.adopt(ProcessIdentity(pid: Self.agentPid, startTime: 7,
                                       arguments: ["xcd", SimAgents.marker, udid]))
        try SimAgents.save(SimAgentRecord(pid: Self.agentPid, startTime: 7, fingerprint: "fp",
                                          developerDir: AgentSupervisorTests.developerDir), in: files)
        try SimAgents.withStarts(in: files) {
            $0 = [AgentStart(pid: Self.agentPid, startTime: 7, startedAt: Date(), clean: false)]
        }
    }

    // MARK: - Stopping

    @Test func uiStopStopsBoth() async throws {
        defer { agentTests.worktree.remove() }
        var fake = try agentTests.setup()
        fake.ctx.state.devices["iphone"] = AgentSupervisorTests.clone
        let files = fake.files(Self.udid)
        let service = try agentTests.service(fake, runnerTransport: FakeRunnerTransport())
        func place() throws {
            try placeRunner(paths: fake.ctx.paths, detached: fake.detached)
            try placeRecord(globalPaths: fake.paths, detached: fake.detached)
        }

        try place()
        let both = try await service.stop(device: nil, rebuild: false, in: &fake.ctx)
        #expect(both.stopped == ["stopped the iphone UI runner", "stopped the sim agent"])
        #expect(fake.ctx.paths.runnerFiles.isEmpty && SimAgents.record(files) == nil)
        // The agent's recent starts are forgotten, so the next command is not a retry after a crash loop.
        #expect(!Disk.exists(files.driverStarts))

        try place()
        let runnerOnly = try await service.stop(device: nil, driver: .runner, rebuild: false, in: &fake.ctx)
        #expect(runnerOnly.stopped == ["stopped the iphone UI runner"])
        #expect(SimAgents.record(files) != nil && Disk.exists(files.driverStarts))

        try place()
        let agentOnly = try await service.stop(device: nil, driver: .agent, rebuild: false, in: &fake.ctx)
        #expect(agentOnly.stopped == ["stopped the sim agent"])
        #expect(fake.ctx.paths.runnerFiles == [fake.ctx.paths.runnerFile(device: "iphone")])
        #expect(SimAgents.record(files) == nil && !Disk.exists(files.driverStarts))
    }

    @Test func uiTestsStopTheAgent() async throws {
        let tests = TestServiceTests()
        defer { tests.worktree.remove() }
        _ = try FakeSimulators(runner: tests.fake, catalogJSON: Fixture.string("simctl-list.json"))
        FakeXcodebuild(runner: tests.fake).onRun(.init(testSummary: TestServiceTests.passingSummary))
        var ctx = try tests.worktree.context(BuildServiceTests.config, container: "App.xcodeproj")
        let provisioner = tests.worktree.provisioner
        let udid = try await provisioner.ensure("iphone", in: &ctx).udid
        let detached = FakeDetachedProcesses()
        try placeRecord(udid: udid, globalPaths: provisioner.globalPaths, detached: detached)
        let builds = BuildService(runner: tests.fake, provisioner: provisioner,
                                  now: { Date(timeIntervalSince1970: 1_790_040_000) })
        let report = try await TestService(builds: builds, detached: detached).test(TestOptions(), in: &ctx)
        #expect(report.outcome == .passed && detached.stops == [.init(pid: Self.agentPid, signal: SIGTERM)])
        let files = DeviceFiles(udid: udid, globalPaths: provisioner.globalPaths)
        #expect(SimAgents.record(files) == nil)
        #expect(try SimAgents.withStarts(in: files) { $0 }.map(\.clean) == [true])
        #expect(report.notes.first == "stopped the sim agent first: "
                + "these tests may drive the UI themselves; the next `xcd ui` command starts it again")
    }
}
