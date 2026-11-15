import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// How an agent's end is counted: a stop on purpose asks it to exit and is never a failure; a stop after a failure
/// signals it and keeps counting.
extension SimAgentTests {
    static let stopped = SimAgentRecord(pid: 4_242, startTime: 7, fingerprint: "fp", developerDir: "/X")

    /// A fake process for `stopped`, running with the marker, and its start in the log, not yet clean.
    func adoptStopped() throws -> FakeDetachedProcesses {
        let detached = FakeDetachedProcesses()
        detached.adopt(ProcessIdentity(pid: Self.stopped.pid, startTime: Self.stopped.startTime,
                                       arguments: ["xcd", SimAgents.marker, Self.udid]))
        try SimAgents.withStarts(in: files) {
            $0 = [AgentStart(pid: Self.stopped.pid, startTime: Self.stopped.startTime, startedAt: Date(), clean: false)]
        }
        return detached
    }

    @Test func aDeliberateStopAsksTheAgentToExitBeforeAnySignal() async throws {
        defer {
            booted.set(false)
            Disk.remove(home)
        }
        let detached = try adoptStopped()
        // The agent's process exits once the agent has ended.
        let agent = try start(record: Self.stopped, onEnd: { detached.exit(pid: Self.stopped.pid) })
        let said = await SimAgents.stop(udid: Self.udid, globalPaths: GlobalPaths(base: home), detached: detached,
                                        reason: .deliberate)
        #expect(said == "stopped the sim agent")
        #expect(detached.stops.isEmpty && agent.exitCode() == 0)
        #expect(try SimAgents.withStarts(in: files) { $0 }.map(\.clean) == [true])
        #expect(!Disk.exists(files.driverRecord) && !Disk.exists(files.driverSocket))
    }

    /// A clone shut down during a request breaks the agent's link too. The thread that handled the request finds the
    /// clone not booted and ends the agent cleanly, as the watch would have.
    @Test func aShutdownDuringARequestIsACleanEnd() throws {
        defer { Disk.remove(home) }
        try SimAgents.withStarts(in: files) {
            $0 = [AgentStart(pid: Self.mine.pid, startTime: Self.mine.startTime, startedAt: Date(), clean: false)]
        }
        let (booted, broken) = (booted, broken)
        // The watch looks once a minute here, so the end is the handling thread's to judge.
        let agent = try start(watchInterval: 60) { _, _ in
            booted.set(false)
            broken.set(true)
            return Data(#"{"ok":true}"#.utf8)
        }
        #expect(try send("/tap") == "")
        #expect(agent.exitCode() == 0)
        #expect(try SimAgents.withStarts(in: files) { $0 }.map(\.clean) == [true])
    }

    /// Asked to exit, an agent would mark its own start clean, so a stop after a failure signals it at once.
    @Test func aStopAfterAFailureSignalsAtOnce() async throws {
        defer {
            booted.set(false)
            Disk.remove(home)
        }
        let detached = try adoptStopped()
        let agent = try start(record: Self.stopped)
        let said = await SimAgents.stop(udid: Self.udid, globalPaths: GlobalPaths(base: home), detached: detached,
                                        reason: .failure)
        #expect(said == "stopped the sim agent")
        #expect(detached.stops == [FakeDetachedProcesses.Stop(pid: Self.stopped.pid, signal: SIGTERM)])
        // The fake signal ends nothing: the agent, never asked to exit, still runs, and its start still counts.
        #expect(agent.exitCode(within: 0.2) == nil)
        #expect(try SimAgents.withStarts(in: files) { $0 }.map(\.clean) == [false])
    }
}
