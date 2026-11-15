import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct RunnerSupervisorTests {
    let worktree = FakeWorktree(prefix: "xcd supervisor")
    static let now = Date(timeIntervalSince1970: 1_791_100_000)
    static let yaml = """
    version: 1
    project: App.xcodeproj
    defaultDevice: iphone
    devices:
      iphone: { type: "iPhone 18 Pro" }
    """

    /// Writes the ready file as the real runner would, taking the path from the invocation's environment. It makes
    /// no folder for it: the supervisor must have created that before the launch.
    static let writesReady: @Sendable (Invocation, String) throws -> Void = { invocation, log in
        try FileManager.default.createDirectory(atPath: (log as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        let ready = invocation.environment["TEST_RUNNER_XCD_READY_FILE"]!
        try #"{"port": 51234}"#.write(toFile: ready, atomically: true, encoding: .utf8)
    }

    func setup(detached: FakeDetachedProcesses = FakeDetachedProcesses(onStart: writesReady),
               transport: FakeRunnerTransport = FakeRunnerTransport(), now: Date = now,
               sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in _ = duration },
               sessions: IdleSessions? = nil) throws -> (RunnerSupervisor, WorktreeContext) {
        _ = try FakeSimulators(runner: worktree.runner, catalogJSON: Fixture.string("simctl-list.json"),
                               devicesDirectory: worktree.root + "/sims")
        Self.stubRunnerBuild(worktree.runner)
        let paths = GlobalPaths(base: worktree.root + "/home")
        let provisioner = DeviceProvisioner(runner: worktree.runner, globalPaths: paths, sessions: sessions)
        let builder = RunnerBuilder(runner: worktree.runner, globalPaths: paths)
        let supervisor = RunnerSupervisor(provisioner: provisioner, builder: builder, detached: detached,
                                          client: RunnerClient(transport: transport), globalPaths: paths,
                                          now: { now }, sleep: sleep)
        return (supervisor, try worktree.context(Self.yaml))
    }

    /// Answers the runner's build with an xctestrun file, as xcodebuild leaves one.
    static func stubRunnerBuild(_ runner: FakeProcessRunner) {
        runner.stub(["xcrun", "xcodebuild", "build-for-testing"]) { invocation in
            let derived = invocation.arguments[invocation.arguments.firstIndex(of: "-derivedDataPath")! + 1]
            try FileManager.default.createDirectory(atPath: derived + "/Build/Products",
                                                    withIntermediateDirectories: true)
            let plist: [String: Any] = ["TestConfigurations": [["TestTargets": [["TestTimeoutsEnabled": false]]]]]
            let xctestrun = derived + "/Build/Products/XcdRunner_XcdRunner_iphonesimulator27.0-arm64-x86_64.xctestrun"
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: xctestrun))
            return ProcessOutput()
        }
    }

    @Test func startsARunnerAndRecordsIt() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        var (supervisor, ctx) = try setup(detached: detached)
        let session = try await supervisor.session(device: nil, in: &ctx)
        #expect(session.port == 51234 && session.device == "iphone" && !session.restarted && !session.token.isEmpty)
        let start = try #require(detached.starts.first)
        #expect(start.invocation.commandLine.contains("xcodebuild test-without-building -xctestrun"))
        #expect(start.invocation.arguments.contains("id=\(session.udid)"))
        #expect(start.invocation.environment["TEST_RUNNER_XCD_TOKEN"] == session.token)
        #expect(start.invocation.environment["DEVELOPER_DIR"] == "/Applications/Xcode.app/Contents/Developer")
        #expect(start.log == ctx.paths.logs + "/ui-runner-iphone.log")
        // The simulator writes the ready file, so it lives in xcd's cache, never in the worktree (which may be under
        // Documents).
        let ready = worktree.root + "/home/cache/ui-runner/ready/\(session.udid).json"
        #expect(start.invocation.environment["TEST_RUNNER_XCD_READY_FILE"] == ready
                && FileManager.default.fileExists(atPath: ready))
        let record = try #require(Runners.load(ctx.paths.runnerFile(device: "iphone")))
        #expect(record.port == 51234 && record.process == start.identity && record.udid == session.udid
                && !record.failed)
        #expect(record.runnerKey == "27A266a-" + RunnerSource.hash && record.readyFile == ready)
        #expect(try FileManager.default.contentsOfDirectory(atPath: ctx.paths.stateDirectory)
                    .filter { $0.contains("ready") }.isEmpty)
    }

    /// The runner boots the clone itself, so its idle session begins here too.
    @Test func theUIRunnerLeasesTheCloneItBoots() async throws {
        defer { worktree.remove() }
        let holds = LeaseHolds()
        let leases = DeviceLeases(globalPaths: GlobalPaths(base: worktree.root + "/home"), holds: holds)
        let watchdogs = FakeDetachedProcesses()
        var (supervisor, ctx) = try setup(sessions: IdleSessions(leases: leases, detached: watchdogs,
                                                                 executable: "/xcd"))
        let session = try await supervisor.session(device: nil, in: &ctx)
        #expect(leases.load(session.udid) != nil)
        #expect(watchdogs.starts.map(\.invocation.arguments)
                == [["_watch-device", session.udid, "--developer-dir", "/Applications/Xcode.app/Contents/Developer"]])
        holds.release(session.udid)
    }

    @Test func attachesToAHealthyRunner() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        var (supervisor, ctx) = try setup(detached: detached)
        let first = try await supervisor.session(device: nil, in: &ctx)
        let second = try await supervisor.session(device: nil, in: &ctx)
        #expect(detached.starts.count == 1 && detached.stops.isEmpty)
        #expect(second.port == first.port && second.token == first.token && !second.restarted)
    }

    @Test func aLingeringXcodebuildWithADeadRunnerIsRestarted() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        let transport = FakeRunnerTransport()
        var (supervisor, ctx) = try setup(detached: detached, transport: transport)
        let first = try await supervisor.session(device: nil, in: &ctx)
        let answers = Counter()
        transport.setHandler { path, body in        // the old runner is dead; the new one answers
            if answers.increment() == 1 { throw RunnerUnreachable(reason: "refused") }
            return try FakeRunnerTransport.healthy(path, body)
        }
        let second = try await supervisor.session(device: nil, in: &ctx)
        #expect(second.restarted && second.token != first.token)
        #expect(detached.stops.map(\.signal) == [SIGTERM] && detached.starts.count == 2)
        #expect(Runners.load(ctx.paths.runnerFile(device: "iphone"))?.restarts.count == 1)
    }

    /// Saves the iphone's record of an old runner, token "old", whose process was `recorded`.
    func saveOldRecord(_ recorded: ProcessIdentity, in ctx: WorktreeContext) throws {
        let stale = RunnerRecord(device: "iphone", udid: "OLD", process: recorded, token: "old", port: 40000,
                                 runnerKey: "old", log: "/l", readyFile: "/r",
                                 startedAt: Date(timeIntervalSince1970: 0), restarts: [], failed: false)
        try Runners.save(stale, to: ctx.paths.runnerFile(device: "iphone"))
    }

    @Test func aRecordWhosePidWasReusedIsNeverSignalled() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        var (supervisor, ctx) = try setup(detached: detached)
        let recorded = ProcessIdentity(pid: 777, startTime: 100, arguments: ["xcodebuild", "test-without-building"])
        try saveOldRecord(recorded, in: ctx)
        detached.adopt(ProcessIdentity(pid: 777, startTime: 999, arguments: ["vim"]))  // pid 777 is someone else now
        let session = try await supervisor.session(device: nil, in: &ctx)
        #expect(detached.stops.isEmpty && detached.starts.count == 1 && session.token != "old")
    }

    @Test func aRecordWhoseProcessNowRunsAnotherProgramIsNeverSignalled() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        var (supervisor, ctx) = try setup(detached: detached)
        let recorded = ProcessIdentity(pid: 778, startTime: 100, arguments: ["xcodebuild", "test-without-building"])
        try saveOldRecord(recorded, in: ctx)
        // The same pid and start time, another program.
        detached.adopt(ProcessIdentity(pid: 778, startTime: 100, arguments: ["vim"]))
        let session = try await supervisor.session(device: nil, in: &ctx)
        #expect(detached.stops.isEmpty && detached.starts.count == 1 && session.token != "old")
    }

    @Test func aRunnerBuiltByAnotherXcodeIsReplaced() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        var (supervisor, ctx) = try setup(detached: detached)
        _ = try await supervisor.session(device: nil, in: &ctx)
        var record = try #require(Runners.load(ctx.paths.runnerFile(device: "iphone")))
        record.runnerKey = "26F100-oldhash"
        try Runners.save(record, to: ctx.paths.runnerFile(device: "iphone"))
        let session = try await supervisor.session(device: nil, in: &ctx)
        #expect(session.restarted && detached.starts.count == 2 && detached.stops.count == 1)
    }

    @Test func twoRestartsWithinAMinuteMarkItFailedUntilStopped() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        var (supervisor, ctx) = try setup(detached: detached)
        _ = try await supervisor.session(device: nil, in: &ctx)
        _ = try await supervisor.session(device: nil, in: &ctx, restart: true)
        let error = await #expect(throws: XcdError.self) {
            _ = try await supervisor.session(device: nil, in: &ctx, restart: true)
        }
        #expect(error?.code == .runnerFailed && error?.message.contains("keeps stopping") == true)
        #expect(error?.next == "run `xcd ui stop`, then `xcd doctor`")
        let again = await #expect(throws: XcdError.self) {
            _ = try await supervisor.session(device: nil, in: &ctx)
        }
        #expect(again?.code == .runnerFailed)
        #expect(try await supervisor.stop(device: nil, in: ctx).count == 1)
        #expect(try await supervisor.session(device: nil, in: &ctx).port == 51234)
    }

    @Test func aStartThatNeverBecomesReadyIsStoppedAndReported() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: { _, log in
            try FileManager.default.createDirectory(atPath: (log as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try "Testing started\n".write(toFile: log, atomically: true, encoding: .utf8)
        })
        var (supervisor, ctx) = try setup(detached: detached)
        let error = await #expect(throws: XcdError.self) {
            _ = try await supervisor.session(device: nil, in: &ctx)
        }
        #expect(error?.code == .runnerFailed && error?.message.contains("did not start within") == true)
        // A clone this command booted: the first boot's allowance.
        #expect(error?.message.contains("did not start within 10m00s") == true)
        #expect(error?.details.contains("Testing started") == true)
        #expect(detached.stops.map(\.signal) == [SIGTERM])
        #expect(Runners.load(ctx.paths.runnerFile(device: "iphone")) == nil)
    }

    @Test func anEarlyDeviceNotFoundExitIsRetriedOnce() async throws {
        defer { worktree.remove() }
        let attempts = Counter()
        let detached = FakeDetachedProcesses(onStart: { invocation, log in
            try FileManager.default.createDirectory(atPath: (log as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            if attempts.increment() == 1 {
                try "xcodebuild: error: Unable to find a device matching the provided destination specifier\n"
                    .write(toFile: log, atomically: true, encoding: .utf8)
            } else {
                try Self.writesReady(invocation, log)
            }
        })
        // The first xcodebuild exits at once: the supervisor's first sleep finds it gone.
        var (supervisor, ctx) = try setup(detached: detached, sleep: { _ in
            if attempts.value == 1, let pid = detached.starts.first?.identity.pid { detached.exit(pid: pid) }
        })
        let session = try await supervisor.session(device: nil, in: &ctx)
        #expect(session.port == 51234 && detached.starts.count == 2)
    }

    @Test func concurrentSessionsStartOneRunner() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        let (supervisor, ctx) = try setup(detached: detached)
        var booted = ctx
        _ = try await worktree.provisioner.boot("iphone", in: &booted)             // both tasks see the same clone
        let state = booted
        @Sendable func one() async throws -> RunnerSession {
            var copy = state
            return try await supervisor.session(device: nil, in: &copy)
        }
        async let firstSession = one()
        async let secondSession = one()
        let (first, second) = try await (firstSession, secondSession)
        #expect(detached.starts.count == 1 && first.token == second.token)
    }
}
