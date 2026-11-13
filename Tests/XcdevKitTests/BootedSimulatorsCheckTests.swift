import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct BootedSimulatorsCheckTests: DoctorFixture {
    let fake = FakeProcessRunner()
    /// Every watchdog doctor starts, and every process it inspects, is on this fake: never a real process.
    let detached = FakeDetachedProcesses()
    let now = Date(timeIntervalSince1970: 1_793_000_000)
    static let xcd = "/opt/xcd/bin/xcd"
    static let developerDir = "/Applications/Xcode-27.app/Contents/Developer"

    /// `ps` lists no `launchd_sim` until a test says otherwise.
    init() { psLists("") }

    /// Doctor at `now`, with the fake launcher and an xcd of its own.
    func doctor(_ project: TempProject) -> DoctorService {
        let now = self.now
        return DoctorService(runner: RoutingRunner(fake: fake), globalPaths: GlobalPaths(base: project.home),
                             discovery: XcodeDiscovery(runner: fake, applicationsDirectories: []), now: { now },
                             detached: detached, accessibility: { FakeAccessibility(app: FakeApp(windows: [])) },
                             hostApp: { "TestHost" }, xcdExecutable: Self.xcd,
                             sleep: { _ in /* doctor's pauses are skipped */ })
    }

    func psLists(_ lines: String) {
        fake.stub(["ps", "-axo", "pid=,comm="], stdout: lines)
    }

    /// A clone of `ctx`'s worktree, Booted and recorded there as `device`. Returns its udid.
    func bootedClone(_ sims: FakeSimulators, as device: String = "iphone",
                     in ctx: inout WorktreeContext) throws -> String {
        let udid = sims.add(name: SimNaming.clone(project: ctx.state.project, worktree: ctx.state.name, device: device),
                            state: "Booted")
        try record(udid, as: device, in: &ctx)
        return udid
    }

    /// Saves a lease of `udid` booted 2h 10m before `now` and renewed `quiet` seconds before it.
    func lease(_ udid: String, worktree: String = "main", quiet: TimeInterval, idle: Int = 600, root: String,
               home: String) throws {
        let lease = DeviceLease(udid: udid, device: "iphone", worktree: worktree, worktreeRoot: root,
                                project: "Sample App", developerDir: nil, bootedAt: now - 7800, renewedAt: now - quiet,
                                idle: idle)
        try DeviceLeases(globalPaths: GlobalPaths(base: home)).save(lease)
    }

    /// A watchdog record of `udid` whose process the fake launcher runs.
    func liveWatchdog(_ udid: String, home: String) throws {
        let process = ProcessIdentity(pid: 4242, startTime: 1, arguments: [Self.xcd, Watchdogs.marker, udid])
        detached.adopt(process)
        let watchdogs = Watchdogs(leases: DeviceLeases(globalPaths: GlobalPaths(base: home)), detached: detached)
        try watchdogs.save(WatchdogRecord(process: process, udid: udid, startedAt: now - 7800, log: "/l"))
    }

    /// `ps` lists pid 812 as a `launchd_sim`.
    func launchdSim() {
        psLists("  1 /sbin/launchd\n"
                    + "  812 /Library/Developer/CoreSimulator/Volumes/iOS_23A/RuntimeRoot/sbin/launchd_sim\n")
    }

    func launchdSimStarted(_ secondsAgo: TimeInterval, for udid: String) {
        let plist = "/Users/u/Library/Developer/CoreSimulator/Devices/\(udid)/data/var/run/launchd_bootstrap.plist"
        detached.adopt(ProcessIdentity(pid: 812, startTime: (now - secondsAgo).timeIntervalSince1970,
                                       arguments: ["launchd_sim", plist]))
    }

    @Test func nothingBootedSaysSo() async throws {
        let project = try await setup().project
        defer { project.remove() }
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(report.checks[0].summary == "none booted")
        #expect(report.text.contains("ok       booted-simulators  none booted"))
        // nothing booted: no process listing
        #expect(!fake.calls.contains { $0.argv.first == "ps" })
    }

    @Test func anUnknownCatalogClaimsNothing() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        _ = try bootedClone(sims, in: &ctx)
        fake.stub(["xcrun", "simctl", "list", "-j"], exitCode: 1, stderr: "Failed to initialize simulator device set.")
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(report.checks[0].summary == nil)
        #expect(!report.text.contains("none booted"))
        #expect(report.text.contains("ok       booted-simulators\n")
                || report.text.hasSuffix("ok       booted-simulators"))
        #expect(report.problems.isEmpty)
    }

    @Test func aWatchedCloneIsListedOk() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let clone = try bootedClone(sims, in: &ctx)
        try lease(clone, quiet: 180, root: ctx.paths.root, home: project.home)
        try liveWatchdog(clone, home: project.home)
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(report.checks[0].summary
                == "1 booted: Sample App/main iphone 2h 10m (used 3m ago, idle 10m, watchdog running)")
        #expect(report.problems.isEmpty)
    }

    /// A booted clone leased 25m ago with no watchdog, and the doctor's report on it (no fix).
    func reportOfAnUnwatchedClone(includeDisk: Bool = true) async throws -> (TempProject, DoctorReport) {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        let clone = try bootedClone(sims, in: &ctx)
        try lease(clone, quiet: 1500, root: ctx.paths.root, home: project.home)
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root,
                                               includeDisk: includeDisk)
        return (project, report)
    }

    @Test func aCloneWithoutAWatchdogIsThisProjectsProblem() async throws {
        let (project, report) = try await reportOfAnUnwatchedClone()
        defer { project.remove() }
        let problem = try #require(report.problems.first)
        #expect(problem.message == "Sample App/main iphone: booted 2h 10m, used 25m ago, no watchdog")
        #expect(problem.action == .startWatchdog)
        #expect(problem.next == "run `xcd doctor --fix` to start one")
        #expect(problem.scope == .project)
        #expect(report.text.contains(
            "ok       booted-simulators  1 booted: Sample App/main iphone 2h 10m (no watchdog)"))
    }

    @Test func anotherProjectsCloneIsListedElsewhere() async throws {
        let made = try await setup()
        let (project, sims, worktrees) = (made.project, made.sims, made.worktrees)
        defer { project.remove() }
        let other = try TempProject.make(config: WorktreeServiceTests.config, name: "Other")
        defer { other.remove() }
        var otherCtx = try await worktrees.open(from: other.root)
        _ = try bootedClone(sims, in: &otherCtx)
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        let otherRoot = otherCtx.state.projectRoot
        #expect(report.elsewhere.first?.next == "ask the user before running `xcd doctor --fix` in \(otherRoot)")
        #expect(report.elsewhere.first?.message == "Other/main iphone: no watchdog")
        #expect(report.here.isEmpty)
    }

    @Test func aSimulatorXcdDidNotBootIsAProblemOnlyPastADay() async throws {
        let made = try await setup()
        let (project, sims) = (made.project, made.sims)
        defer { project.remove() }
        let udid = sims.add(name: "iPhone 17 Pro", state: "Booted")
        launchdSim()
        launchdSimStarted(90_000, for: udid)
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        let problem = try #require(report.elsewhere.first)
        #expect(problem.message == "iPhone 17 Pro (not xcd's): booted 1d 1h")
        #expect(problem.action == nil)
        #expect(problem.next == "ask the user before shutting it down: `xcrun simctl shutdown \(udid)`")
        #expect(report.here.isEmpty)

        launchdSimStarted(18_000, for: udid)
        let younger = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(younger.problems.isEmpty)
        #expect(younger.checks[0].summary == "1 booted: iPhone 17 Pro 5h 0m (not xcd's)")
    }

    @Test func aSimulatorWhoseProcessCannotBeReadHasNoAge() async throws {
        let made = try await setup()
        let (project, sims) = (made.project, made.sims)
        defer { project.remove() }
        let udid = sims.add(name: "iPhone 17 Pro", state: "Booted")
        // the fake inspector knows no pid 812
        launchdSim()
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(report.checks[0].summary == "1 booted: iPhone 17 Pro (not xcd's)")
        #expect(report.problems.isEmpty)
        // once pid 812 can be read, it has an age
        launchdSimStarted(60, for: udid)
        let readable = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(readable.checks[0].summary == "1 booted: iPhone 17 Pro 1m (not xcd's)")
    }

    @Test func idleOffIsNeverAProblem() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let clone = try bootedClone(sims, in: &ctx)
        try lease(clone, quiet: 180, idle: 0, root: ctx.paths.root, home: project.home)
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(report.checks[0].summary
                == "1 booted: Sample App/main iphone 2h 10m (used 3m ago, idle off: never shuts down)")
        #expect(report.problems.isEmpty)
    }

    @Test func aLaunchdSimStartOutranksTheLease() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let mine = try bootedClone(sims, in: &ctx)
        try lease(mine, quiet: 180, root: ctx.paths.root, home: project.home)       // booted 2h 10m ago, says the lease
        try liveWatchdog(mine, home: project.home)
        launchdSim()
        launchdSimStarted(10_800, for: mine)
        let report = await doctor(project).run(fix: false, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(report.checks[0].summary
                == "1 booted: Sample App/main iphone 3h 0m (used 3m ago, idle 10m, watchdog running)")
    }

    @Test func checksWithoutASummaryKeepTheirJSONAndText() async throws {
        let project = try await setup().project
        defer { project.remove() }
        let report = await doctor(project).run(fix: false, checks: [OrphanedClonesCheck()], from: project.root)
        #expect(report.text.contains("ok       orphaned-clones\n") || report.text.hasSuffix("ok       orphaned-clones"))
        #expect(!Renderer.report(report, command: "doctor", format: .json, notes: []).contains("summary"))
    }

    @Test func aSummaryLeadsItsChecksLinesAndReachesTheJSON() async throws {
        let (project, report) = try await reportOfAnUnwatchedClone(includeDisk: false)
        defer { project.remove() }
        #expect(report.text == """
            doctor: 1 problem
            ok       booted-simulators  1 booted: Sample App/main iphone 2h 10m (no watchdog)
            problem  booted-simulators  Sample App/main iphone: booted 2h 10m, used 25m ago, no watchdog  \
            (--fix: start its idle watchdog)  next: run `xcd doctor --fix` to start one
            """)
        #expect(Renderer.report(report, command: "doctor", format: .json, notes: [])
                    .contains(#""summary":"1 booted: "#))
    }

    @Test func ageText() {
        #expect([5, 59, 60, 1500, 3599, 3600, 7800, 86_399, 86_400, 90_000, 273_600]
                    .map { BootedSimulator.duration(TimeInterval($0)) }
                == ["5s", "59s", "1m", "25m", "59m", "1h 0m", "2h 10m", "23h 59m", "1d 0h", "1d 1h", "3d 4h"])
    }

    @Test func pidsByNameMatchTheLastPathComponentExactly() async throws {
        fake.stub(["ps", "-axo", "pid=,comm="],
                  stdout: "  812 /R/sbin/launchd_sim\n  813 /R/sbin/launchd_sim_helper\n 9 launchd_sim\n"
                      + "  1 /sbin/launchd\n")
        #expect(try await ProcessLookup(runner: fake).pids(named: "launchd_sim") == [812, 9])
    }
}
