import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What `xcd doctor --fix` does about a booted clone. Shares the fakes and helpers of `BootedSimulatorsCheckTests`.
extension BootedSimulatorsCheckTests {
    @Test func fixStartsAWatchdogForThisProjectsCloneOnly() async throws {
        let made = try await setup()
        var (project, sims, worktrees, ctx) = (made.project, made.sims, made.worktrees, made.main)
        defer { project.remove() }
        ctx.state.xcode = XcodeInstall(path: "/Applications/Xcode-27.app", version: "27.0", build: "27A1")
        let mine = try bootedClone(sims, in: &ctx)
        let other = try TempProject.make(config: WorktreeServiceTests.config, name: "Other")
        defer { other.remove() }
        var otherCtx = try await worktrees.open(from: other.root)
        _ = try bootedClone(sims, in: &otherCtx)
        let report = await doctor(project).run(fix: true, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(detached.starts.map(\.invocation.arguments)
                == [["_watch-device", mine, "--developer-dir", Self.developerDir]])
        #expect(detached.starts.first?.invocation.executable == Self.xcd)
        #expect(report.here.first?.fixed == true)
        #expect(report.elsewhere.first?.fixed == false)
        let summary = report.checks[0].summary
        #expect(summary?.contains("Sample App/main iphone 0s (used 0s ago, idle 10m, watchdog running)") == true)
    }

    @Test func fixWritesALeaseWhenNoneExists() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let mine = try bootedClone(sims, in: &ctx)
        _ = await doctor(project).run(fix: true, checks: [BootedSimulatorsCheck()], from: project.root)
        let lease = try #require(DeviceLeases(globalPaths: GlobalPaths(base: project.home)).load(mine))
        #expect(lease.renewedAt == now && lease.idle == 600)
        #expect(lease.bootedAt == now && lease.worktreeRoot == ctx.paths.root && lease.device == "iphone")
    }

    @Test func aNewLeaseIsBootedWhenItsLaunchdSimStarted() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let mine = try bootedClone(sims, in: &ctx)
        launchdSim()
        launchdSimStarted(10_800, for: mine)
        _ = await doctor(project).run(fix: true, checks: [BootedSimulatorsCheck()], from: project.root)
        let lease = try #require(DeviceLeases(globalPaths: GlobalPaths(base: project.home)).load(mine))
        #expect(lease.bootedAt == now - 10_800 && lease.renewedAt == now)
    }

    @Test func fixKeepsTheLeaseItFinds() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let mine = try bootedClone(sims, in: &ctx)
        try lease(mine, quiet: 1500, idle: 1200, root: ctx.paths.root, home: project.home)
        let report = await doctor(project).run(fix: true, checks: [BootedSimulatorsCheck()], from: project.root)
        let kept = try #require(DeviceLeases(globalPaths: GlobalPaths(base: project.home)).load(mine))
        #expect(kept.renewedAt == now - 1500 && kept.idle == 1200 && kept.bootedAt == now - 7800)
        #expect(detached.starts.count == 1)
        #expect(report.text.contains("fixed    booted-simulators  Sample App/main iphone: booted 2h 10m, "
                                         + "used 25m ago, no watchdog  (watchdog started)"))
    }

    /// Saves a lease of `udid` that names an Xcode of its own.
    func lease(_ udid: String, developerDir: String, root: String, home: String) throws {
        let lease = DeviceLease(udid: udid, device: "iphone", worktree: "main", worktreeRoot: root,
                                project: "Sample App", developerDir: developerDir, bootedAt: now - 7800,
                                renewedAt: now - 1500, idle: 600)
        try DeviceLeases(globalPaths: GlobalPaths(base: home)).save(lease)
    }

    @Test func fixStartsTheWatchdogWithTheWorktreesXcodeNotTheLeases() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        ctx.state.xcode = XcodeInstall(path: "/Applications/Xcode-27.app", version: "27.0", build: "27A1")
        let mine = try bootedClone(sims, in: &ctx)
        try lease(mine, developerDir: "/Applications/Xcode-26.app/Contents/Developer", root: ctx.paths.root,
                  home: project.home)
        _ = await doctor(project).run(fix: true, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(detached.starts.map(\.invocation.arguments)
                == [["_watch-device", mine, "--developer-dir", Self.developerDir]])
    }

    @Test func fixStartsTheWatchdogOfAnUnpinnedWorktreeWithNoXcode() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let mine = try bootedClone(sims, in: &ctx)
        try lease(mine, developerDir: "/Applications/Xcode-26.app/Contents/Developer", root: ctx.paths.root,
                  home: project.home)
        _ = await doctor(project).run(fix: true, checks: [BootedSimulatorsCheck()], from: project.root)
        // simctl runs under xcode-select's Xcode
        #expect(detached.starts.map(\.invocation.arguments) == [["_watch-device", mine]])
    }

    @Test func aCloneOfAWorktreeBeingCreatedOrRemovedIsLeftAlone() async throws {
        let made = try await setup()
        var (project, sims, worktrees, ctx) = (made.project, made.sims, made.worktrees, made.main)
        defer { project.remove() }
        let mine = try bootedClone(sims, in: &ctx)
        let env = await doctor(project).environment(from: project.root, fixing: true)
        let problem = try #require(await BootedSimulatorsCheck().detect(env).first)
        let holder = try await holdLock(worktrees.lockPath(projectRoot: ctx.state.projectRoot,
                                                           worktree: ctx.state.name))
        let note = "Sample App/main is being created or removed by another xcd; left alone"
        await #expect(throws: DoctorLeftAlone(note: note)) {
            try await BootedSimulatorsCheck().fix(problem, env)
        }
        await holder.letGo()
        #expect(detached.starts.isEmpty)
        #expect(DeviceLeases(globalPaths: GlobalPaths(base: project.home)).load(mine) == nil)
    }

    @Test func aCloneForgottenBetweenDetectAndFixGetsNoWatchdog() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let mine = try bootedClone(sims, in: &ctx)
        let env = await doctor(project).environment(from: project.root, fixing: true)
        let problem = try #require(await BootedSimulatorsCheck().detect(env).first)
        // another xcd erased the clone meanwhile
        ctx.state.devices = [:]
        try WorktreeStateStore.save(ctx.state, ctx.paths)
        let left = await #expect(throws: DoctorLeftAlone.self) { try await BootedSimulatorsCheck().fix(problem, env) }
        #expect(left?.note == "Sample App/main no longer records its iphone clone \(mine); left alone")
        #expect(detached.starts.isEmpty)
        #expect(DeviceLeases(globalPaths: GlobalPaths(base: project.home)).load(mine) == nil)
    }

    /// A fix whose doctor no longer finds a worktree recording the clone has nothing to do: it says so instead of
    /// reporting the problem fixed.
    @Test func aFixForACloneNoWorktreeRecordsAnyMoreIsLeftAlone() async throws {
        let made = try await setup()
        var (project, sims, ctx) = (made.project, made.sims, made.main)
        defer { project.remove() }
        let mine = try bootedClone(sims, in: &ctx)
        let before = await doctor(project).environment(from: project.root, fixing: true)
        let problem = try #require(await BootedSimulatorsCheck().detect(before).first)
        ctx.state.devices = [:]
        try WorktreeStateStore.save(ctx.state, ctx.paths)
        let env = await doctor(project).environment(from: project.root, fixing: true)
        let left = await #expect(throws: DoctorLeftAlone.self) { try await BootedSimulatorsCheck().fix(problem, env) }
        #expect(left?.note == "no worktree records \(mine) now; left alone")
        #expect(detached.starts.isEmpty)
    }

    @Test func aCloneNoWorktreeRecordsIsNotAdopted() async throws {
        let made = try await setup()
        let (project, sims) = (made.project, made.sims)
        defer { project.remove() }
        let clone = sims.add(name: "xcd · Sample App · gone · iphone", state: "Booted")
        try lease(clone, worktree: "gone", quiet: 60, root: project.base + "/Sample App.worktrees/gone",
                  home: project.home)
        let report = await doctor(project).run(fix: true, checks: [BootedSimulatorsCheck()], from: project.root)
        #expect(report.problems.isEmpty)
        #expect(report.checks[0].summary?.contains("(no watchdog)") == true)
        #expect(detached.starts.isEmpty)
    }
}
