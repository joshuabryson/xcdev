import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd test` on a phone: devicectl says whether it is locked first, and the steps that need a clone are skipped.
extension TestServiceTests {
    /// What `testOnThePhone` saw: the report or the error, the xcodebuild runs, the leases, and the companion.
    struct PhoneTestRun {
        let report: TestReport?
        let error: XcdError?
        let xcodebuild: FakeXcodebuild
        let leases: DeviceLeases
        let companion: CompanionSupervisorTests.Setup
    }

    /// Runs `xcd test --device phone` with devicectl answering `lockState` from the fixture, through a provisioner
    /// with idle sessions and beside an idb companion recorded for the phone's UDID, so a lease or a stop would show.
    func testOnThePhone(lockState fixture: String) async throws -> PhoneTestRun {
        let udid = DeviceProvisionerPhoneTests.udid
        fake.stub(["xcrun", "devicectl", "device", "info", "lockState"], stdout: Fixture.string(fixture))
        let xcodebuild = FakeXcodebuild(runner: fake)
        xcodebuild.onRun(.init(testSummary: Self.passingSummary))
        let leases = DeviceLeases(globalPaths: GlobalPaths(base: worktree.root + "/home"), holds: LeaseHolds())
        let idle = IdleSessions(leases: leases, detached: FakeDetachedProcesses(), executable: "/xcd")
        let provisioner = DeviceProvisioner(runner: fake, globalPaths: leases.globalPaths, sessions: idle,
                                            devicesDirectory: worktree.root + "/sims")
        let rig = CompanionSupervisorTests()
        let companion = rig.setup()
        try rig.place(companion, pid: 4242, arguments: ["/opt/test/bin/idb_companion", "--udid", udid], udid: udid)
        var ctx = try worktree.context(DeviceProvisionerPhoneTests.withPhone(BuildServiceTests.config),
                                       container: "App.xcodeproj")
        let builds = BuildService(runner: fake, provisioner: provisioner,
                                  now: { Date(timeIntervalSince1970: 1_790_040_000) })
        let service = TestService(builds: builds, companions: companion.supervisor)
        do {
            let report = try await service.test(TestOptions(device: "phone"), in: &ctx)
            return PhoneTestRun(report: report, error: nil, xcodebuild: xcodebuild, leases: leases,
                                companion: companion)
        } catch let error as XcdError {
            return PhoneTestRun(report: nil, error: error, xcodebuild: xcodebuild, leases: leases,
                                companion: companion)
        }
    }

    @Test func aLockedPhoneIsRefusedBeforeTheTestsRun() async throws {
        defer { worktree.remove() }
        let run = try await testOnThePhone(lockState: "devicectl-lockstate-locked.json")
        defer { CompanionSupervisorTests().remove(run.companion) }
        #expect(run.error?.code == .deviceUnavailable)
        #expect(run.error?.message == "phone 'phone' is locked")
        #expect(run.error?.next == "unlock the phone, then run `xcd test --device phone` again")
        #expect(run.xcodebuild.runs.isEmpty)
        #expect(!fake.calls.contains { $0.arguments.starts(with: ["xcodebuild", "test"]) })
    }

    /// The unlocked fixture is synthesized from the locked one; it is checked against a real phone in the run's
    /// by-hand step.
    @Test func anUnlockedPhoneRunsTheTestsWithNoLeaseAndNoCompanion() async throws {
        defer { worktree.remove() }
        let udid = DeviceProvisionerPhoneTests.udid
        let run = try await testOnThePhone(lockState: "devicectl-lockstate-unlocked.json")
        defer { CompanionSupervisorTests().remove(run.companion) }
        let report = try #require(run.report, "\(run.error.map { "\($0)" } ?? "")")
        #expect(report.outcome == .passed)
        #expect(report.targetSummary == "phone (phone \(udid))")
        let args = try #require(run.xcodebuild.runs.first).arguments
        #expect(args.starts(with: ["xcodebuild", "test"]))
        #expect(args.contains("-destination") && args.contains("id=\(udid)"))
        #expect(args.contains("-allowProvisioningUpdates"))
        #expect(fake.calls.contains { $0.argv.starts(with: ["xcrun", "devicectl", "device", "info", "lockState"]) })
        #expect(!fake.calls.contains { $0.argv.contains("simctl") })
        #expect(run.leases.load(udid) == nil)
        #expect(!Disk.exists(run.leases.globalPaths.devicesDirectory))
        #expect(run.companion.detached.stops.isEmpty)
        #expect(!report.notes.contains { $0.contains("stopped idb's companion") })
    }
}
