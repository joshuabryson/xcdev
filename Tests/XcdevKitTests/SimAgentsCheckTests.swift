import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct SimAgentsCheckTests {
    let fake = FakeProcessRunner()
    static let live = "0F6D1A52-9C3B-4E7A-8D21-5B4C3A2E1F90"
    static let gone = "7B1E2C3D-4F5A-4B6C-8D7E-9F0A1B2C3D4E"

    func record(_ udid: String, pid: Int32, in paths: GlobalPaths) throws -> DeviceFiles {
        let files = DeviceFiles(udid: udid, globalPaths: paths)
        try SimAgents.save(SimAgentRecord(pid: pid, startTime: 7, fingerprint: "fp", developerDir: "/X"), in: files)
        try Data().write(to: URL(fileURLWithPath: files.driverSocket))
        return files
    }

    @Test func aStaleAgentRecordIsADoctorProblemWithAFix() async throws {
        let (project, _) = try await fake.doctorProject()
        defer { project.remove() }
        let paths = GlobalPaths(base: project.home)
        let detached = FakeDetachedProcesses()
        detached.adopt(ProcessIdentity(pid: 31, startTime: 7, arguments: ["xcd", SimAgents.marker, Self.live]))
        let running = try record(Self.live, pid: 31, in: paths)
        let stale = try record(Self.gone, pid: 32, in: paths)                   // its process is gone
        let service = DoctorService(runner: RoutingRunner(fake: fake), globalPaths: paths,
                                    discovery: XcodeDiscovery(runner: fake, applicationsDirectories: []),
                                    detached: detached)

        let report = await service.run(fix: false, from: nil)
        let check = try #require(report.checks.first { $0.id == "sim-agents" })
        #expect(check.problems.map(\.action) == [.forgetSimAgent])
        #expect(check.problems.first?.message.hasPrefix("a stale sim agent record") == true)
        #expect(check.problems.first?.subject == stale.driverRecord && check.problems.first?.scope == .xcd)
        #expect(Disk.exists(stale.driverRecord))

        let fixed = await service.run(fix: true, from: project.root)
        #expect(fixed.checks.first { $0.id == "sim-agents" }?.problems.allSatisfy(\.fixed) == true)
        #expect(!Disk.exists(stale.driverRecord) && !Disk.exists(stale.driverSocket))
        // A running agent is not touched.
        #expect(Disk.exists(running.driverRecord) && Disk.exists(running.driverSocket))
        #expect(detached.stops.isEmpty)
    }
}
