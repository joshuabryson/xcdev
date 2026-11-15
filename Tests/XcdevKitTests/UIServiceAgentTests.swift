import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Which driver a `ui` command uses, and that no device ever has both running: choosing one stops the other, `ui stop`
/// and UI tests stop both.
@Suite struct UIServiceAgentTests {
    let agentTests = AgentSupervisorTests()
    let uiTests = UIServiceTests()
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

    // MARK: - Choosing

    @Test func choosingTheAgentStopsTheDevicesRunner() async throws {
        defer { agentTests.worktree.remove() }
        let agentTransport = FakeRunnerTransport(AgentSupervisorTests.tree)
        var fake = try agentTests.setup(transport: agentTransport)
        fake.ctx.state.devices["iphone"] = AgentSupervisorTests.clone
        let socket = try agentTests.placeAgent(Self.udid, fingerprint: AgentSupervisorTests.current(), in: fake)
        defer { close(socket) }
        try placeRunner(paths: fake.ctx.paths, detached: fake.detached)
        let runnerTransport = FakeRunnerTransport()
        // No `--driver`: an iOS 27 iPhone gets the agent.
        let report = try await agentTests.service(fake, runnerTransport: runnerTransport, requested: nil)
            .tree(all: false, AgentSupervisorTests.options, in: &fake.ctx)
        #expect(report.udid == Self.udid && agentTransport.calls == ["/tree"] && runnerTransport.calls.isEmpty)
        #expect(fake.detached.stops == [.init(pid: Self.runnerPid, signal: SIGTERM)])
        #expect(fake.ctx.paths.runnerFiles.isEmpty)
    }

    @Test func choosingTheRunnerStopsTheAgent() async throws {
        defer { uiTests.worktree.remove() }
        let fake = try uiTests.setup { _, _ in
            FakeRunnerTransport.reply(Result<TreeResult, RunnerFailure>.success(UIServiceTests.tree))
        }
        var ctx = fake.ctx
        let paths = fake.service.supervisor.globalPaths
        // The first command makes the clone; the agent is there for the second.
        _ = try await fake.service.tree(all: false, uiTests.options, in: &ctx)
        let udid = try #require(ctx.state.devices["iphone"]?.udid)
        try placeRecord(udid: udid, globalPaths: paths, detached: fake.detached)
        let stopsBefore = fake.detached.stops
        _ = try await fake.service.tree(all: false, uiTests.options, in: &ctx)
        #expect(Array(fake.detached.stops.dropFirst(stopsBefore.count)) == [.init(pid: Self.agentPid, signal: SIGTERM)])
        let files = DeviceFiles(udid: udid, globalPaths: paths)
        #expect(SimAgents.record(files) == nil)
        // A stop on purpose: the agent's start is no failure for the crash-loop rule.
        #expect(try SimAgents.withStarts(in: files) { $0 }.map(\.clean) == [true])
    }

    @Test func askingForTheAgentOnAnOlderRuntimeStartsNothing() async throws {
        defer { agentTests.worktree.remove() }
        // `--driver agent` on a device it cannot drive is refused before anything starts.
        var fake = try agentTests.setup()
        fake.ctx.state.devices["iphone"] = ProvisionedDevice(
            udid: Self.udid, deviceType: "iPhone 17", deviceTypeIdentifier: "x", runtime: "iOS 26.2",
            runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-2")
        let service = try agentTests.service(fake, runnerTransport: FakeRunnerTransport(), requested: .agent)
        let error = await #expect(throws: XcdError.self) {
            _ = try await service.tree(all: false, AgentSupervisorTests.options, in: &fake.ctx)
        }
        #expect(error?.code == .platformUnsupported && error?.next == "use `--driver runner`")
        #expect(fake.detached.starts.isEmpty)
    }

    // MARK: - Stopping

    @Test func uiStopStopsBoth() async throws {
        defer { agentTests.worktree.remove() }
        var fake = try agentTests.setup()
        fake.ctx.state.devices["iphone"] = AgentSupervisorTests.clone
        let files = fake.files(Self.udid)
        let service = try agentTests.service(fake, runnerTransport: FakeRunnerTransport(), requested: nil)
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

    // MARK: - What stays with the runner

    @Test func thePasteboardImageStillGoesThroughTheRunner() async throws {
        defer { uiTests.worktree.remove() }
        let fake = try uiTests.setup { _, _ in
            FakeRunnerTransport.reply(Result<PasteboardResult, RunnerFailure>.success(
                PasteboardResult(hasImages: true)))
        }
        let agentTransport = FakeRunnerTransport()
        let supervisor = fake.service.supervisor
        let service = UIService(supervisor: supervisor, client: supervisor.client,
                                agentClient: RunnerClient(transport: agentTransport), requestedDriver: .agent)
        let file = uiTests.worktree.root + "/logo.png"
        try Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]).write(to: URL(fileURLWithPath: file))
        var ctx = fake.ctx
        _ = try await service.setPasteboardImage(file: file, device: nil, in: &ctx)
        #expect(fake.transport.calls.last == "/pasteboard" && agentTransport.calls.isEmpty)
    }

    @Test func theArrivalCheckUsesTheChosenDriver() {
        var services = Services(runner: FakeProcessRunner(), globalPaths: GlobalPaths(base: "/h"),
                                currentDirectory: "/", environment: [:])
        #expect(services.ui.requestedDriver == nil)
        services.driver = .agent
        #expect(services.ui.requestedDriver == .agent)
        #expect((services.routes.arrival as? UIService)?.requestedDriver == .agent)
        services.driver = .runner
        #expect((services.routes.arrival as? UIService)?.requestedDriver == .runner)
    }
}
