import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What an earlier xcd's sim agent leaves for UI tests to stop.
@Suite struct UIServiceAgentTests {
    static let udid = AgentSupervisorTests.clone.udid
    static let agentPid: Int32 = 4_242

    // MARK: - Setting the scene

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
