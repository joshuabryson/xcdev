import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension CompanionSupervisorTests {
    @Test func leftoverAgentsAndRunnersAreStoppedAtAStart() async throws {
        let fake = setup(processList: " 777 /opt/xcd/bin/xcd\n 778 /opt/xcd/bin/xcd\n 779 /usr/bin/vim\n")
        defer { remove(fake) }
        fake.detached.adopt(ProcessIdentity(pid: 777, startTime: 5, arguments: ["xcd", "_sim-agent", Self.udid]))
        fake.detached.adopt(ProcessIdentity(pid: 778, startTime: 5, arguments: ["xcd", "_sim-agent", Self.other]))
        try Disk.makeFolder(fake.files().folder)
        FileManager.default.createFile(atPath: fake.files().driverSocket, contents: Data())
        FileManager.default.createFile(atPath: fake.files().driverRecord, contents: Data())
        // A UI runner of this device in the worktree.
        let paths = WorktreePaths(root: fake.root + "/wt")
        let runnerProcess = ProcessIdentity(pid: 888, startTime: 6, arguments: ["xcodebuild", "test-without-building"])
        fake.detached.adopt(runnerProcess)
        try Runners.save(RunnerRecord(device: "iphone", udid: Self.udid, process: runnerProcess, token: "t", port: 1,
                                      runnerKey: "k", log: "l", readyFile: fake.root + "/ready.json",
                                      startedAt: Self.started, restarts: [], failed: false),
                         to: paths.runnerFile(device: "iphone"))

        _ = try await fake.supervisor.companion(for: fake.target())

        let stopped = fake.detached.stops.map(\.pid)
        #expect(stopped.contains(777))
        #expect(stopped.contains(888))
        #expect(!stopped.contains(778))                                       // another clone's agent
        #expect(fake.detached.inspector.identity(of: 778) != nil)
        #expect(!FileManager.default.fileExists(atPath: fake.files().driverSocket))
        #expect(!FileManager.default.fileExists(atPath: fake.files().driverRecord))
        #expect(!FileManager.default.fileExists(atPath: paths.runnerFile(device: "iphone")))
    }

    @Test func aRecordThatCannotBeWrittenStopsTheCompanionAndFails() async throws {
        let fake = setup()
        defer { remove(fake) }
        // A folder where the record file belongs: the move into place fails.
        try Disk.makeFolder(fake.files().companionRecord)
        let error = await #expect(throws: XcdError.self) { try await fake.supervisor.companion(for: fake.target()) }
        #expect(error?.code == .runnerFailed)
        #expect(error?.next == "run `xcd ui stop`, then retry")
        #expect(error?.message.contains("could not be recorded") == true)
        let started = try #require(fake.detached.starts.first)
        #expect(fake.detached.stops.contains(.init(pid: started.identity.pid, signal: SIGTERM)))
        #expect(fake.detached.inspector.identity(of: started.identity.pid) == nil)
    }

    @Test func onlyARealLeftoverAgentOfThisCloneIsReaped() async {
        let fake = setup(processList: " 1 /x/xcd\n 2 /x/xcd\n 3 /x/xcd\n 4 /x/xcd\n")
        defer { remove(fake) }
        fake.detached.adopt(ProcessIdentity(pid: 1, startTime: 5, arguments: ["xcd", "_sim-agent", Self.udid]))
        // The marker is not right after the executable, or the udid is only part of an argument.
        fake.detached.adopt(ProcessIdentity(pid: 2, startTime: 5, arguments: ["xcd", "run", "_sim-agent", Self.udid]))
        fake.detached.adopt(ProcessIdentity(pid: 3, startTime: 5, arguments: ["xcd", "_sim-agent", "x\(Self.udid)y"]))
        fake.detached.adopt(ProcessIdentity(pid: 4, startTime: 5, arguments: ["xcd", "_sim-agent-x", Self.udid]))
        let notes = await fake.supervisor.reapLeftoverAgents(udid: Self.udid)
        #expect(notes == ["stopped a leftover sim agent"])
        #expect(fake.detached.stops.map(\.pid) == [1])
    }
}
