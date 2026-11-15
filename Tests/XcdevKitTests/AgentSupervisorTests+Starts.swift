import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The starts log: the crash-loop rule counts only agents that ended uncleanly, and a new agent after an earlier one
/// is a restart, whose refs start empty.
extension AgentSupervisorTests {
    /// An agent that fails is started again once; a second failure within a minute gives up.
    @Test func aSecondUncleanEndWithinAMinuteGivesUp() async throws {
        defer { worktree.remove() }
        var fake = try setup()
        let first = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        fake.elapsed.set(.seconds(10))
        let second = try await fake.agents.session(device: nil, in: &fake.ctx, restart: true)
        #expect(second.restarted && fake.detached.starts.count == 2)
        fake.elapsed.set(.seconds(20))
        let error = await #expect(throws: XcdError.self) {
            _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: true)
        }
        #expect(error?.code == .runnerFailed && error?.message.contains("keeps stopping") == true)
        #expect(error?.next == "run `xcd ui stop`, then `xcd doctor`")
        #expect(error?.details == ["log: \(fake.files(first.udid).driverLog)"])
        #expect(fake.detached.starts.count == 2)
        // The first was started over a minute ago, so one failure is left in the minute.
        fake.elapsed.set(.seconds(65))
        _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: true)
        #expect(fake.detached.starts.count == 3)
    }

    /// The clone was shut down and booted again: its agent ended cleanly, so a failure of the next one is the first.
    @Test func aCloneRebootWithinAMinuteIsNoCrashLoop() async throws {
        defer { worktree.remove() }
        var fake = try setup()
        let first = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        // What the agent does when its clone is not booted.
        SimAgents.markClean(try #require(fake.detached.starts.first).identity, in: fake.files(first.udid))
        fake.elapsed.set(.seconds(10))
        let second = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        #expect(second.restarted)               // a new agent: the first one's refs are gone
        fake.elapsed.set(.seconds(20))
        _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: true)
        #expect(fake.detached.starts.count == 3)
    }

    /// The agent of an xcd since rebuilt is retired cleanly, so a failure of the next one is the first.
    @Test func aRebuiltXcdWithinAMinuteIsNoCrashLoop() async throws {
        defer { worktree.remove() }
        var fake = try setup()
        let udid = try await fake.agents.provisioner.ensure("iphone", in: &fake.ctx).udid
        let files = fake.files(udid)
        let socket = try placeAgent(udid, fingerprint: "an xcd since rebuilt", in: fake)
        defer { close(socket) }
        try SimAgents.withStarts(in: files) {
            $0.append(AgentStart(pid: 4_242, startTime: 7, startedAt: Self.started, clean: false))
        }
        fake.elapsed.set(.seconds(10))
        let second = try await fake.agents.session(device: nil, in: &fake.ctx, restart: false)
        let retired = try SimAgents.withStarts(in: files) { $0 }.first
        #expect(second.restarted && retired?.clean == true)
        fake.elapsed.set(.seconds(20))
        _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: true)
        #expect(fake.detached.starts.count == 2)
    }

    /// Writes the record of the agent `detached` started last, as an agent does once its socket listens.
    static func recordLastAgent(in files: DeviceFiles, _ detached: FakeDetachedProcesses) throws {
        guard let start = detached.starts.last(where: { $0.invocation.arguments.first == SimAgents.marker }) else {
            return
        }
        try SimAgents.save(SimAgentRecord(pid: start.identity.pid, startTime: start.identity.startTime,
                                          fingerprint: current(), developerDir: developerDir), in: files)
    }

    /// Choosing the runner stops the agent on purpose, so going back and forth between the drivers twice within a
    /// minute is no crash loop.
    @Test func aDeliberateStopIsNotAFailure() async throws {
        defer { worktree.remove() }
        let files = Shared<DeviceFiles?>(nil)
        let detached = FakeDetachedProcesses(onStart: { invocation, log in
            guard invocation.environment["TEST_RUNNER_XCD_READY_FILE"] != nil else { return }
            try RunnerSupervisorTests.writesReady(invocation, log)
        })
        let agentTransport = FakeRunnerTransport { path, body in
            if path == RunnerProtocol.healthPath, let files = files.value {
                try Self.recordLastAgent(in: files, detached)
            }
            return try Self.tree(path, body)
        }
        var fake = try setup(transport: agentTransport, detached: detached)
        RunnerSupervisorTests.stubRunnerBuild(worktree.runner)
        files.set(fake.files(try await fake.agents.provisioner.ensure("iphone", in: &fake.ctx).udid))
        let runnerTransport = FakeRunnerTransport(Self.tree)
        let agent = try service(fake, runnerTransport: runnerTransport, requested: .agent)
        let runner = try service(fake, runnerTransport: runnerTransport, requested: .runner)
        for second in [0, 10, 20] {
            fake.elapsed.set(.seconds(second))
            _ = try await agent.tree(all: false, Self.options, in: &fake.ctx)
            fake.elapsed.set(.seconds(second + 5))
            _ = try await runner.tree(all: false, Self.options, in: &fake.ctx)
        }
        let agents = fake.detached.starts.filter { $0.invocation.arguments.first == SimAgents.marker }
        #expect(agents.count == 3)
        let starts = try SimAgents.withStarts(in: try #require(files.value)) { $0 }
        #expect(starts.count == 3 && starts.allSatisfy(\.clean))
    }

    /// A restart after a failure is no deliberate stop: the agent it replaces keeps counting, record and all.
    @Test func aRestartAfterAFailureStillCounts() async throws {
        defer { worktree.remove() }
        var fake = try setup()
        for (second, restart) in [(0, false), (10, true)] {
            fake.elapsed.set(.seconds(second))
            let session = try await fake.agents.session(device: nil, in: &fake.ctx, restart: restart)
            try Self.recordLastAgent(in: fake.files(session.udid), fake.detached)
        }
        fake.elapsed.set(.seconds(20))
        let error = await #expect(throws: XcdError.self) {
            _ = try await fake.agents.session(device: nil, in: &fake.ctx, restart: true)
        }
        #expect(error?.message.contains("keeps stopping") == true)
        #expect(fake.detached.stops.map(\.signal) == [SIGTERM, SIGTERM])
    }

    /// An agent that ends during a command removes its own record and socket before the command restarts it; the
    /// report still says it was restarted.
    @Test func anAgentThatEndedDuringACommandIsReportedRestarted() async throws {
        defer { worktree.remove() }
        let files = Shared<DeviceFiles?>(nil)
        let reads = Counter()
        let agentTransport = FakeRunnerTransport { path, body in
            if path == RunnerProtocol.treePath, reads.increment() == 1, let files = files.value {
                unlink(files.driverRecord)
                unlink(files.driverSocket)
                throw RunnerUnreachable(reason: "the sim agent closed its socket without a reply")
            }
            return try Self.tree(path, body)
        }
        var fake = try setup(transport: agentTransport)
        let udid = try await fake.agents.provisioner.ensure("iphone", in: &fake.ctx).udid
        files.set(fake.files(udid))
        let socket = try placeAgent(udid, fingerprint: Self.current(), in: fake)
        defer { close(socket) }
        let report = try await service(fake, runnerTransport: FakeRunnerTransport()).tree(all: false, Self.options,
                                                                                          in: &fake.ctx)
        #expect(report.restarted && report.text.hasSuffix(UIText.restartNote))
        #expect(agentTransport.calls == ["/tree", "/health", "/tree"] && fake.detached.stops.isEmpty)
    }
}
