import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// How the agent's stops are counted end to end: a stop on purpose is never a crash, and an agent killed twice within
/// a minute is a crash loop that a command reports instead of starting a third.
extension SimDriverIntegrationTests {
    /// Choosing the runner stops the agent on purpose, so going back and forth between the drivers twice within a
    /// minute is no crash loop.
    @Test(.timeLimit(.minutes(60))) func switchingDriversTwiceWithinAMinuteIsNoCrashLoop() async throws {
        try await withApp { project in
            // The runner's first use builds it, which can take minutes; the switches after it are what is timed.
            try await xcdOK(["ui", "tree", "--driver", "runner"], project, timeout: .seconds(1800))
            let started = ContinuousClock.now
            for _ in 1...2 {
                try await xcdOK(["ui", "tree"], project)
                try await xcdOK(["ui", "tree", "--driver", "runner"], project)
            }
            let agent = try await xcd(["ui", "tree"], project)
            let took = ContinuousClock.now - started
            measured("two switches to the runner and back, then an agent command: \(took)")
            #expect(agent.ok, "\(agent.said)")
            #expect(!agent.errorMessage.contains("keeps stopping"), "\(agent.said)")
            // The crash-loop rule counts only a minute, which two runner starts can outlast; the starts log shows the
            // stops for what they were however long they took: every agent but the running one ended clean.
            let files = agentFiles(agent.udid, project)
            let running = livePid(files)
            let starts = try SimAgents.withStarts(in: files) { $0 }
            let unclean = starts.filter { !$0.clean && $0.pid != running }
            // At least the three agents the switches started, besides the one the app's first wait may have.
            #expect(starts.count >= 3 && unclean.isEmpty, "starts: \(starts)")
        }
    }

    /// Kills the agent `files` names with SIGKILL, as a crash would end it, and waits until its process is gone.
    func killAgent(_ files: DeviceFiles) async throws -> Int32 {
        let pid = try #require(livePid(files), "no agent is running")
        kill(pid, SIGKILL)
        let complaint = await eventually(within: .seconds(5)) { kill(pid, 0) == 0 ? "agent \(pid) still runs" : nil }
        try #require(complaint == nil, "\(complaint ?? "")")
        return pid
    }

    /// A killed agent leaves its start unclean: the next command starts a fresh one and says it was restarted. A second
    /// kill within a minute is a crash loop, which the command after it reports.
    @Test(.timeLimit(.minutes(30))) func aKilledAgentIsReplacedOnceThenTheCrashLoopIsReported() async throws {
        try await withApp { project in
            let files = agentFiles(try await tree(project).run.udid, project)
            let first = try await killAgent(files)
            let fresh = try await tree(project)
            #expect(fresh.run.data["restarted"] as? Bool == true, "\(fresh.run.said)")
            #expect(livePid(files).map { $0 != first } == true, "no fresh agent runs after the kill")

            _ = try await killAgent(files)
            let refused = try await xcd(["ui", "tree"], project)
            #expect(!refused.ok && refused.errorCode == "runner_failed", "\(refused.said)")
            #expect(refused.errorMessage.contains("keeps stopping"), "\(refused.said)")
            #expect(refused.errorNext.hasPrefix("run `xcd ui stop`"), "next: \(refused.errorNext)")
        }
    }
}
