import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The lease and watchdog an `xcd test` run leaves for the clone xcodebuild boots.
extension TestServiceTests {
    /// What `runLeasing` saw: the clone, where its lease is, what was on disk while xcodebuild ran, and the error
    /// `xcd test` threw, if any.
    struct LeasingRun {
        let udid: String
        let leases: DeviceLeases
        /// While xcodebuild ran: whether the lease existed, whether its lock was held, and whether a watchdog had
        /// started.
        let atRun: [Bool]
        let error: XcdError?
    }

    /// Runs a passing `xcd test` whose xcodebuild boots the clone, as a real one does, through a provisioner with idle
    /// sessions (without them when `sessions` is false). With `timesOut`, the run then throws as a timed-out
    /// xcodebuild does.
    func runLeasing(timesOut: Bool = false, sessions: Bool = true) async throws -> LeasingRun {
        let simulators = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        FakeXcodebuild(runner: fake).onRun(.init(testSummary: Self.passingSummary))
        let leases = DeviceLeases(globalPaths: GlobalPaths(base: worktree.root + "/home"), holds: LeaseHolds())
        let detached = FakeDetachedProcesses()
        let atRun = Shared<[Bool]>([])
        fake.stub(["xcrun", "xcodebuild", "test"]) { invocation in
            let udid = String((invocation.arguments.first { $0.hasPrefix("id=") } ?? "").dropFirst(3))
            atRun.set([
                leases.load(udid) != nil, FileLock.isHeld(at: leases.files(udid).lock), !detached.starts.isEmpty,
            ])
            simulators.setState("Booted", udid: udid)
            if timesOut { throw XcdError(.timeout, "xcodebuild did not finish within 1h") }
            return ProcessOutput(stdout: "** TEST SUCCEEDED **\n")
        }
        let idle = sessions ? IdleSessions(leases: leases, detached: detached, executable: "/xcd") : nil
        let provisioner = DeviceProvisioner(runner: fake, globalPaths: leases.globalPaths, sessions: idle,
                                        devicesDirectory: worktree.root + "/sims")
        var ctx = try worktree.context(BuildServiceTests.config, container: "App.xcodeproj")
        let builds = BuildService(runner: fake, provisioner: provisioner,
                                  now: { Date(timeIntervalSince1970: 1_790_040_000) })
        var thrown: XcdError?
        do {
            _ = try await TestService(builds: builds).test(TestOptions(), in: &ctx)
        } catch let error as XcdError {
            thrown = error
        }
        let udid = try #require(ctx.state.devices["iphone"]?.udid)
        #expect(simulators.devices.first { $0.udid == udid }?.state == "Booted")
        return LeasingRun(udid: udid, leases: leases, atRun: atRun.value, error: thrown)
    }

    /// The session begins before xcodebuild runs: an `xcd test` that is interrupted or killed while xcodebuild runs
    /// still leaves a lease and a watchdog for the clone xcodebuild booted.
    @Test func aTestRunBeginsTheSessionBeforeXcodebuildRuns() async throws {
        defer { worktree.remove() }
        let run = try await runLeasing()
        defer { run.leases.holds.release(run.udid) }
        #expect(run.error == nil)
        #expect(run.atRun == [true, true, true])  // the lease written, its lock held, the watchdog started
        #expect(run.leases.load(run.udid)?.device == "iphone")
    }

    /// A timed-out run, which comes after xcodebuild may have booted the clone, leaves the lease, and the timeout is
    /// still thrown.
    @Test func aTestRunThatThrowsStillLeavesTheLease() async throws {
        defer { worktree.remove() }
        let run = try await runLeasing(timesOut: true)
        defer { run.leases.holds.release(run.udid) }
        #expect(run.error?.code == .timeout && run.error?.message == "xcodebuild did not finish within 1h")
        #expect(run.leases.load(run.udid)?.device == "iphone")
    }

    @Test func aTestRunThroughAProvisionerWithoutSessionsLeasesNothing() async throws {
        defer { worktree.remove() }
        let run = try await runLeasing(sessions: false)
        #expect(run.error == nil)
        #expect(run.atRun == [false, false, false])
        #expect(run.leases.load(run.udid) == nil)
        #expect(!Disk.exists(run.leases.globalPaths.devicesDirectory))
    }
}
