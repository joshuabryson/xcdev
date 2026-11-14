import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The sim agents' supervisor over fake simulators and fake detached processes. A live agent is a record, a process
/// the fake runs with the marker, and a real socket in a temporary folder that takes connections. The clock moves only
/// when the supervisor sleeps, or when a test moves it.
@Suite struct AgentSupervisorTests {
    let worktree = FakeWorktree(prefix: "xcd agents")
    static let started = Date(timeIntervalSince1970: 1_791_100_000)
    static let developerDir = "/Applications/Xcode.app/Contents/Developer"
    static let executable = "/opt/xcd/bin/xcd"
    static let yaml = RunnerSupervisorTests.yaml
    /// A clone this worktree already has, for the fast path, which never asks simctl.
    static let clone = ProvisionedDevice(udid: "0F6D1A52-9C3B-4E7A-8D21-5B4C3A2E1F90", deviceType: "iPhone 18 Pro",
                                         deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
                                         runtime: "iOS 27.0",
                                         runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0")

    /// A supervisor, the worktree it serves, and what a test reads back.
    struct Setup {
        let agents: AgentSupervisor
        var ctx: WorktreeContext
        let detached: FakeDetachedProcesses
        let paths: GlobalPaths
        /// How far the clock has moved since `started`.
        let elapsed: Shared<Duration>
        /// Each sleep, in order.
        let sleeps: Shared<[Duration]>

        func files(_ udid: String) -> DeviceFiles { DeviceFiles(udid: udid, globalPaths: paths) }
        var now: Date { AgentSupervisorTests.started.addingTimeInterval(DurationText.seconds(elapsed.value)) }
    }

    func setup(transport: any RunnerTransport = FakeRunnerTransport(), executable: String = executable,
               detached: FakeDetachedProcesses = FakeDetachedProcesses()) throws -> Setup {
        _ = try FakeSimulators(runner: worktree.runner, catalogJSON: Fixture.string("simctl-list.json"),
                               devicesDirectory: worktree.root + "/sims")
        let paths = GlobalPaths(base: worktree.root + "/home")
        let (elapsed, sleeps) = (Shared(Duration.zero), Shared<[Duration]>([]))
        let agents = AgentSupervisor(
            provisioner: DeviceProvisioner(runner: worktree.runner, globalPaths: paths), detached: detached,
            client: RunnerClient(transport: transport), globalPaths: paths, executable: executable,
            now: { Self.started.addingTimeInterval(DurationText.seconds(elapsed.value)) },
            sleep: { duration in
                sleeps.change { $0.append(duration) }
                elapsed.change { $0 += duration }
            })
        return Setup(agents: agents, ctx: try worktree.context(Self.yaml), detached: detached, paths: paths,
                     elapsed: elapsed, sleeps: sleeps)
    }

    /// Makes the clone's agent live for `fingerprint`: its record, its process, and a socket that takes connections.
    /// Returns the socket, for the test to close.
    func placeAgent(_ udid: String, fingerprint: String, pid: Int32 = 4_242, in fake: Setup) throws -> Int32 {
        let files = fake.files(udid)
        let arguments = [Self.executable, SimAgents.marker, udid]
        fake.detached.adopt(ProcessIdentity(pid: pid, startTime: 7, arguments: arguments))
        try SimAgents.save(SimAgentRecord(pid: pid, startTime: 7, fingerprint: fingerprint,
                                          developerDir: Self.developerDir), in: files)
        return try AgentSocket.listen(at: files.driverSocket)
    }

    static func current(_ executable: String = executable) -> String {
        SimAgents.fingerprint(executable: executable, developerDir: developerDir)
    }

    // MARK: - The fast path

    @Test func aLiveAgentIsUsedWithoutSimctl() throws {
        defer { worktree.remove() }
        var fake = try setup()
        #expect(try fake.agents.fastSession(device: nil, in: fake.ctx) == nil)      // no clone yet
        fake.ctx.state.devices["iphone"] = Self.clone
        #expect(try fake.agents.fastSession(device: nil, in: fake.ctx) == nil)      // no agent yet
        let socket = try placeAgent(Self.clone.udid, fingerprint: Self.current(), in: fake)
        defer { close(socket) }
        let session = try #require(try fake.agents.fastSession(device: nil, in: fake.ctx))
        let files = fake.files(Self.clone.udid)
        #expect(files.driverSocket.utf8.count > 104)
        #expect(session == RunnerSession(device: "iphone", udid: Self.clone.udid, port: 0, token: "",
                                         restarted: false, socket: files.driverSocket))
        #expect(session.endpoint == RunnerEndpoint(socket: files.driverSocket))
        #expect(!worktree.runner.commandLines.contains { $0.contains("simctl") })
        #expect(fake.detached.starts.isEmpty && fake.detached.stops.isEmpty)
        // Another Xcode's agent is not this command's.
        fake.ctx.xcodeOverride = XcodeInstall(path: "/Applications/Xcode-beta.app", version: "27.1", build: "27B5")
        #expect(try fake.agents.fastSession(device: nil, in: fake.ctx) == nil)
    }

    /// The installed xcd is a link to the built one. Its agent finds its own executable by the resolved path, and the
    /// command that started it must still know its record.
    @Test func aStarterGivenALinkKnowsTheAgentsRecord() throws {
        defer { worktree.remove() }
        let built = worktree.root + "/build/xcd"
        let link = worktree.root + "/bin/xcd"
        try Disk.makeFolder(worktree.root + "/build")
        try Disk.makeFolder(worktree.root + "/bin")
        try Data("xcd".utf8).write(to: URL(fileURLWithPath: built))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: built)
        var fake = try setup(executable: link)
        fake.ctx.state.devices["iphone"] = Self.clone
        let socket = try placeAgent(Self.clone.udid, fingerprint: Self.current(built), in: fake)
        defer { close(socket) }
        #expect(try fake.agents.fastSession(device: nil, in: fake.ctx) != nil)
    }

    // MARK: - Starting

    @Test func theAgentIsStartedWithItsMarkerUdidAndDeveloperDir() async throws {
        defer { worktree.remove() }
        var fake = try setup()
        let session = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        let files = fake.files(session.udid)
        let start = try #require(fake.detached.starts.first)
        #expect(fake.detached.starts.count == 1)
        #expect(start.invocation.executable == Self.executable)
        #expect(start.invocation.arguments == ["_sim-agent", session.udid, "--developer-dir", Self.developerDir])
        #expect(start.invocation.environment == ["XCDEV_HOME": fake.paths.base])
        #expect(start.invocation.workingDirectory == "/")
        #expect(start.log == files.driverLog)
        #expect(session == RunnerSession(device: "iphone", udid: session.udid, port: 0, token: "", restarted: false,
                                         socket: files.driverSocket))
    }

    @Test func aLiveAgentIsAttachedUnderTheStartLock() async throws {
        defer { worktree.remove() }
        var fake = try setup()
        let udid = try await fake.agents.provisioner.ensure("iphone", in: &fake.ctx).udid
        let socket = try placeAgent(udid, fingerprint: Self.current(), in: fake)
        defer { close(socket) }
        let session = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        #expect(!session.restarted && session.socket == fake.files(udid).driverSocket)
        #expect(fake.detached.starts.isEmpty && fake.detached.stops.isEmpty)
    }

    /// Another command holds the clone's start lock while it starts an agent: this one waits, then attaches to it.
    @Test func aCommandWaitsForTheStartLockThenAttaches() async throws {
        defer { worktree.remove() }
        var fake = try setup()
        let udid = try await fake.agents.provisioner.ensure("iphone", in: &fake.ctx).udid
        let lock = fake.files(udid).driverStartLock
        let held = try await FileLock.hold(at: lock)
        let (agents, ctx) = (fake.agents, fake.ctx)
        let waiting = Task {
            var ctx = ctx
            return try await agents.session(device: nil, in: &ctx, restart: false)
        }
        // Bounded generously: the waiting task may wait for a thread while the other tests run.
        for _ in 0..<5_000 where !FileLock.isAwaited(at: lock) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(FileLock.isAwaited(at: lock))
        let socket = try placeAgent(udid, fingerprint: Self.current(), in: fake)
        defer { close(socket) }
        FileLock.release(held)
        let session = try await waiting.value
        #expect(!session.restarted && fake.detached.starts.isEmpty && fake.detached.stops.isEmpty)
    }

    /// The old agent has ended, and its files are gone, before the new one is started to take the socket.
    @Test func aStaleRecordIsReplacedNotUsed() async throws {
        defer { worktree.remove() }
        let order = Shared<[String]>([])
        let detached = FakeDetachedProcesses(onStart: { _, _ in order.change { $0.append("start") } },
                                             onStop: { _ in order.change { $0.append("stop") } })
        var fake = try setup(detached: detached)
        let udid = try await fake.agents.provisioner.ensure("iphone", in: &fake.ctx).udid
        let socket = try placeAgent(udid, fingerprint: "an xcd since rebuilt", in: fake)
        defer { close(socket) }
        let session = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        #expect(fake.detached.stops == [FakeDetachedProcesses.Stop(pid: 4_242, signal: SIGTERM)])
        #expect(order.value == ["stop", "start"] && session.restarted)
        #expect(SimAgents.record(fake.files(udid)) == nil && !Disk.exists(fake.files(udid).driverSocket))
    }

    @Test func aSecondStartWithinAMinuteGivesUp() async throws {
        defer { worktree.remove() }
        var fake = try setup()
        let first = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        fake.elapsed.set(.seconds(59))
        let error = await #expect(throws: XcdError.self) {
            _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: true)
        }
        #expect(error?.code == .runnerFailed && error?.message.contains("keeps stopping") == true)
        #expect(error?.next == "run `xcd ui stop`, then `xcd doctor`")
        #expect(error?.details == ["log: \(fake.files(first.udid).driverLog)"])
        #expect(fake.detached.starts.count == 1)
        fake.elapsed.set(.seconds(61))
        _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: true)
        #expect(fake.detached.starts.count == 2)
    }

    @Test func anAgentThatNeverOpensItsSocketFailsAfterTenSeconds() async throws {
        defer { worktree.remove() }
        var fake = try setup(transport: AgentTransport())
        let error = await #expect(throws: XcdError.self) {
            _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        }
        let udid = try #require(fake.ctx.state.devices["iphone"]?.udid)
        #expect(error?.code == .runnerFailed && error?.message == "the iphone sim agent did not start within 10.0s")
        #expect(error?.next == "run `xcd ui stop`, then `xcd doctor`")
        #expect(error?.details == ["log: \(fake.files(udid).driverLog)"])
        #expect(fake.elapsed.value == .seconds(10))
        #expect(fake.sleeps.value.count == 200 && Set(fake.sleeps.value) == [.milliseconds(50)])
        let started = try #require(fake.detached.starts.first)
        #expect(fake.detached.stops == [FakeDetachedProcesses.Stop(pid: started.identity.pid, signal: SIGTERM)])
    }

    @Test func anAgentThatEndsBeforeItIsReadyFailsAtOnce() async throws {
        defer { worktree.remove() }
        let detached = Shared<FakeDetachedProcesses?>(nil)
        let transport = FakeRunnerTransport { _, _ in
            if let fake = detached.value, let started = fake.starts.last { fake.exit(pid: started.identity.pid) }
            throw RunnerUnreachable(reason: "refused")
        }
        var fake = try setup(transport: transport)
        detached.set(fake.detached)
        let error = await #expect(throws: XcdError.self) {
            _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        }
        #expect(error?.code == .runnerFailed && error?.message == "the iphone sim agent stopped before it was ready")
        #expect(error?.next == "run `xcd ui stop`, then `xcd doctor`")
        #expect(fake.sleeps.value.isEmpty)
    }
}

// MARK: - Through the UI service

extension AgentSupervisorTests {
    static let options = UIOptions(device: nil, bundle: nil, system: false, role: nil, index: nil,
                                   timeout: .seconds(2))

    /// A UI service that drives through the agent, with the build record a `ui` command takes its app from. The
    /// runner's requests go to `runnerTransport`.
    func service(_ fake: Setup, runnerTransport: FakeRunnerTransport) throws -> UIService {
        var state = AppState()
        let product = AppProduct(path: "/A.app", bundleId: "dev.xcdev.App", executableName: "App",
                                 platform: "iphonesimulator")
        state.builds["iphone"] = BuildRecord(scheme: "App", configuration: nil, product: product, finishedAt: Date())
        try AppStateStore.save(state, fake.ctx.paths)
        let runners = RunnerSupervisor(provisioner: fake.agents.provisioner,
                                       builder: RunnerBuilder(runner: worktree.runner, globalPaths: fake.paths),
                                       detached: fake.detached, client: RunnerClient(transport: runnerTransport),
                                       globalPaths: fake.paths, sleep: Instant.sleep)
        return UIService(supervisor: runners, client: runners.client, agents: fake.agents,
                         agentClient: fake.agents.client, requestedDriver: .agent)
    }

    static func tree(_ path: String, _ body: Data?) throws -> (status: Int, body: Data) {
        guard path == RunnerProtocol.treePath else { return try FakeRunnerTransport.healthy(path, body) }
        return FakeRunnerTransport.reply(Result<TreeResult, RunnerFailure>.success(UIServiceTests.tree))
    }

    @Test func aUICommandThroughALiveAgentAsksNoSimctl() async throws {
        defer { worktree.remove() }
        let agentTransport = FakeRunnerTransport(Self.tree)
        var fake = try setup(transport: agentTransport)
        fake.ctx.state.devices["iphone"] = Self.clone
        let socket = try placeAgent(Self.clone.udid, fingerprint: Self.current(), in: fake)
        defer { close(socket) }
        let runnerTransport = FakeRunnerTransport()
        let report = try await service(fake, runnerTransport: runnerTransport).tree(all: false, Self.options,
                                                                                    in: &fake.ctx)
        #expect(report.udid == Self.clone.udid && !report.restarted)
        #expect(agentTransport.calls == ["/tree"] && runnerTransport.calls.isEmpty)
        #expect(!worktree.runner.commandLines.contains { $0.contains("simctl") })
        #expect(fake.detached.starts.isEmpty)
    }

    @Test func anAgentThatStopsAnsweringIsReplacedOnceAndTheReadSentAgain() async throws {
        defer { worktree.remove() }
        let reads = Counter()
        let agentTransport = FakeRunnerTransport { path, body in
            if path == RunnerProtocol.treePath, reads.increment() == 1 { throw RunnerUnreachable(reason: "ended") }
            return try Self.tree(path, body)
        }
        var fake = try setup(transport: agentTransport)
        let udid = try await fake.agents.provisioner.ensure("iphone", in: &fake.ctx).udid
        let socket = try placeAgent(udid, fingerprint: Self.current(), in: fake)
        defer { close(socket) }
        let runnerTransport = FakeRunnerTransport()
        let report = try await service(fake, runnerTransport: runnerTransport).tree(all: false, Self.options,
                                                                                    in: &fake.ctx)
        #expect(report.restarted && agentTransport.calls == ["/tree", "/health", "/tree"])
        #expect(fake.detached.stops == [FakeDetachedProcesses.Stop(pid: 4_242, signal: SIGTERM)])
        #expect(fake.detached.starts.map(\.invocation.arguments.first) == [SimAgents.marker])
        #expect(runnerTransport.calls.isEmpty)
    }
}
