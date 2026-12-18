import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct DoctorTests: DoctorFixture {
    let fake = FakeProcessRunner()

    @Test func aHealthyMachineHasNoProblems() async throws {
        let project = try await setup().project
        defer { project.remove() }
        let report = await doctor(project).run(fix: false, from: nil)
        #expect(report.problems.isEmpty && report.failure == nil)
        // No project check outside a project.
        #expect(report.checks.map(\.id) == [
            "coresimulator", "booted-simulators", "missing-worktrees", "incomplete-worktrees", "orphaned-clones",
            "stuck-clones", "templates", "recordings", "results", "idb", "init-scratch", "package-caches",
        ])
        #expect(report.text.hasPrefix("doctor: 0 problems\nok       coresimulator\n"))
    }

    @Test func diskUsageIncludesTheMediaFolder() async throws {
        let project = try await setup().project
        defer { project.remove() }
        try FileManager.default.createDirectory(atPath: project.root + "/.xcdev-media/main/main",
                                                withIntermediateDirectories: true)
        try Data(count: 300_000).write(to: URL(fileURLWithPath: project.root + "/.xcdev-media/main/main/a.png"))
        let service = DoctorService(runner: RoutingRunner(fake: fake, realExecutables: ["git", "cp", "mv", "du"]),
                                    globalPaths: GlobalPaths(base: project.home),
                                    discovery: XcodeDiscovery(runner: fake, applicationsDirectories: []))
        let disk = try #require(await service.run(fix: false, from: nil).disk)
        #expect(disk.mediaBytes >= 300_000)
        #expect(disk.text.contains(", media "))
    }

    @Test func reportText() {
        var fixed = DoctorProblem(check: "orphaned-clones",
                                  message: "xcd · A · x · iphone (U1) is orphaned: its worktree no longer exists",
                                  action: .deleteSimulator, fix: "shut it down and delete it", subject: "U1")
        fixed.fixed = true
        var failed = DoctorProblem(check: "incomplete-worktrees", message: "A/half at /w/half was left half-created",
                                   action: .discardWorktree, fix: "remove it")
        failed.fixError = "'half' has changes; inspect it"
        let manual = DoctorProblem(check: "project", message: "Xcode 26.4 is not installed (xcode_missing)",
                                   next: "set `xcode:` in .xcdev.yml to an installed version, e.g. \"27.0\"")
        let report = DoctorReport(fixMode: true, checks: [
            .init(id: "coresimulator", problems: []), .init(id: "incomplete-worktrees", problems: [failed]),
            .init(id: "orphaned-clones", problems: [fixed]), .init(id: "project", problems: [manual]),
        ], disk: DiskSummary(worktrees: [.init(project: "A", name: "main", bytes: 1_288_490_189)],
                             clonesBytes: 3 * 1_073_741_824, templatesBytes: 36_675_584))
        #expect(Renderer.report(report, command: "doctor", format: .text) == """
        doctor: 3 problems, 1 fixed
        ok       coresimulator
        failed   incomplete-worktrees  A/half at /w/half was left half-created  \
        (fix failed: 'half' has changes; inspect it)
        fixed    orphaned-clones  xcd · A · x · iphone (U1) is orphaned: its worktree no longer exists
        problem  project  Xcode 26.4 is not installed (xcode_missing)  \
        next: set `xcode:` in .xcdev.yml to an installed version, e.g. "27.0"
        disk: worktrees 1.2GB (A/main 1.2GB), clones 3.0GB, templates 35.0MB  (APFS clones are counted in full)
        next: set `xcode:` in .xcdev.yml to an installed version, e.g. "27.0"
        """)
        #expect(report.failure?.code == .doctorProblems && report.failure?.code.exitCode == 3)
    }

    @Test func aWorktreeDeletedByHandLeavesNothingBehindAfterFix() async throws {
        let made = try await setup()
        let (project, sims, worktrees) = (made.project, made.sims, made.worktrees)
        defer { project.remove() }
        let (feat, clone) = try await featWithIphone(made)
        try FileManager.default.removeItem(atPath: feat.path)

        let report = await doctor(project).run(fix: true, checks: DoctorService.pruneChecks, from: project.root)
        #expect(report.problems.map(\.check) == ["missing-worktrees", "orphaned-clones"])
        #expect(report.problems.allSatisfy { $0.fixed })
        #expect(try worktrees.list(projectRoot: project.root).map(\.name) == ["main"])
        #expect(!sims.devices.contains { $0.udid == clone })
        #expect(await doctor(project).run(fix: false, from: nil).problems.isEmpty)
    }

    /// A checkout is gone only when lstat says so and nothing stands in the way of looking.
    @Test func aCheckoutIsMissingOnlyWhenItIsReallyGone() throws {
        let project = try TempProject.make(config: WorktreeServiceTests.config)
        defer { project.remove() }
        #expect(CheckoutPresence.of(project.root) == .present)
        #expect(CheckoutPresence.of(project.base + "/gone/feat") == .missing)  // ENOENT, readable ancestor
        #expect(CheckoutPresence.of("/Volumes/xcd-unmounted-\(UUID().uuidString)/App.worktrees/feat") == .unreachable)
        // A folder that can be searched but not read, and one that can't be searched at all.
        let locked = project.base + "/locked"
        try FileManager.default.createDirectory(atPath: locked + "/inner", withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        try FileManager.default.setAttributes([.posixPermissions: 0o100], ofItemAtPath: locked)
        #expect(CheckoutPresence.of(locked + "/feat") == .unreachable)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        #expect(CheckoutPresence.of(locked + "/inner") == .unreachable)
    }

    /// A worktree on a volume that isn't mounted is reported, never dropped, and its clones are spared.
    @Test func aWorktreeOnAnUnmountedVolumeIsOnlyReported() async throws {
        let made = try await setup()
        let (project, sims, worktrees) = (made.project, made.sims, made.worktrees)
        defer { project.remove() }
        let path = "/Volumes/xcd-unmounted-\(UUID().uuidString)/Sample App.worktrees/feat"
        let state = WorktreeState(id: "feat-id", name: "feat", project: "Sample App", projectRoot: project.root,
                                  path: path, branch: "feat", xcode: nil, devices: [:], status: .ready,
                                  createdAt: Date())
        try await Registry(paths: GlobalPaths(base: project.home)).upsert(RegistryEntry(state))
        let clone = sims.add(name: "xcd · Sample App · feat · iphone",
                             dataPath: try agedDevice(project.base + "/old-device", seconds: 3600))

        let report = await doctor(project).run(fix: true, checks: DoctorService.pruneChecks, from: nil,
                                               includeDisk: false)
        let problem = try #require(report.problems.first)
        #expect(report.problems.count == 1 && problem.check == "missing-worktrees")
        #expect(problem.message == "Sample App/feat: \(path) can't be reached")
        #expect(problem.next == "it may be on a volume that isn't mounted, or in a folder xcd may not look into; "
            + "ask the user to mount it or fix its permissions, then run `xcd doctor` again")
        #expect(problem.action == nil && !problem.fixed)
        #expect(try worktrees.list(projectRoot: project.root).map(\.name) == ["feat", "main"])
        #expect(sims.devices.contains { $0.udid == clone })
    }

    /// Dropping a missing worktree re-checks it under its locks and prunes git's record of it.
    @Test func droppingAMissingWorktreeRechecksItUnderItsLocks() async throws {
        let made = try await setup()
        let (project, worktrees, main) = (made.project, made.worktrees, made.main)
        defer { project.remove() }
        let (feat, _) = try await worktrees.create(name: "feat", in: main)
        let (back, _) = try await worktrees.create(name: "back", in: main)
        try FileManager.default.removeItem(atPath: feat.path)
        let metadata = project.root + "/.git/worktrees/feat"                // git's record of the checkout
        #expect(FileManager.default.fileExists(atPath: metadata))

        try await worktrees.dropMissing(id: feat.id)
        #expect(try worktrees.list(projectRoot: project.root).map(\.name) == ["back", "main"])
        #expect(!FileManager.default.fileExists(atPath: metadata))

        try await worktrees.dropMissing(id: back.id)                     // its checkout is there: kept
        #expect(try worktrees.list(projectRoot: project.root).map(\.name) == ["back", "main"])

        try FileManager.default.removeItem(atPath: back.path)
        let holder = try await holdLock(worktrees.lockPath(projectRoot: project.root, worktree: "back"))
        await #expect(throws: DoctorLeftAlone.self) { try await worktrees.dropMissing(id: back.id) }
        await holder.letGo()
        #expect(try worktrees.list(projectRoot: project.root).map(\.name) == ["back", "main"])
    }

    @Test func aWorktreeLeftHalfCreatedIsRemoved() async throws {
        let made = try await setup()
        let (project, worktrees) = (made.project, made.worktrees)
        defer { project.remove() }
        let path = try await halfCreated("half", in: project)

        let report = await doctor(project).run(fix: true, from: project.root)
        let problem = try #require(report.problems.first { $0.check == "incomplete-worktrees" })
        #expect(problem.fixed)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(try worktrees.list(projectRoot: project.root).map(\.name) == ["main"])
    }

    /// `wt create` runs post-worktree-create (up to 30 minutes) holding only the worktree's lock, not the project's.
    @Test func aWorktreeStillBeingCreatedIsLeftAlone() async throws {
        let made = try await setup()
        let (project, worktrees) = (made.project, made.worktrees)
        defer { project.remove() }
        let path = try await halfCreated("busy", in: project)
        let note = "Sample App/busy is being created or removed by another xcd; left alone"

        let holder = try await holdLock(worktrees.lockPath(projectRoot: project.root, worktree: "busy"))
        let report = await doctor(project).run(fix: true, checks: [IncompleteWorktreesCheck()], from: project.root)
        await holder.letGo()
        #expect(report.problems.isEmpty && report.failure == nil)
        #expect(report.checks.first { $0.id == "incomplete-worktrees" }?.inProgress == [note])
        #expect(report.text.contains("\nbusy     incomplete-worktrees  \(note)\n"))
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(try worktrees.list(projectRoot: project.root).map(\.name) == ["busy", "main"])

        // Once that create is gone (killed), the same entry is a half-created worktree.
        let later = await doctor(project).run(fix: true, checks: [IncompleteWorktreesCheck()], from: project.root)
        #expect(later.problems.first { $0.check == "incomplete-worktrees" }?.fixed == true)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func aWorktreeBeingRemovedIsLeftToItsRemove() async throws {
        let made = try await setup()
        let (project, worktrees, main) = (made.project, made.worktrees, made.main)
        defer { project.remove() }
        let (feat, _) = try await worktrees.create(name: "feat", in: main)
        try FileManager.default.removeItem(atPath: feat.path)
        // `wt remove feat` after deleting the checkout, before dropping the entry: it holds the worktree's lock.
        let holder = try await holdLock(worktrees.lockPath(projectRoot: main.location.projectRoot, worktree: "feat"))
        let report = await doctor(project).run(fix: true, checks: DoctorService.pruneChecks, from: project.root,
                                               includeDisk: false)
        await holder.letGo()
        #expect(report.problems.isEmpty)
        #expect(report.checks.first?.inProgress
            == ["Sample App/feat is being created or removed by another xcd; left alone"])
        #expect(try worktrees.list(projectRoot: project.root).map(\.name) == ["feat", "main"])
    }

    /// The lock is probed once per snapshot, so detect and inProgress always agree, even if
    /// the lock is released between them.
    @Test func theBusyProbeIsTakenOncePerSnapshot() async throws {
        let made = try await setup()
        let (project, worktrees) = (made.project, made.worktrees)
        defer { project.remove() }
        _ = try await halfCreated("busy", in: project)
        let holder = try await holdLock(worktrees.lockPath(projectRoot: project.root, worktree: "busy"))
        let env = await doctor(project).environment(from: nil)
        await holder.letGo()
        #expect(env.busy == ["busy-id"])
        #expect(await IncompleteWorktreesCheck().detect(env).isEmpty)
        #expect(IncompleteWorktreesCheck().inProgress(env)
            == ["Sample App/busy is being created or removed by another xcd; left alone"])
    }

    /// Doctor never waits for a worktree's lock.
    @Test func withLockIfFreeNeverWaits() async throws {
        let project = try TempProject.make(config: WorktreeServiceTests.config)
        defer { project.remove() }
        let path = project.home + "/locks/probe.lock"
        #expect(!FileLock.isHeld(at: path))
        #expect(!FileManager.default.fileExists(atPath: path))                // probing never creates the file
        #expect(try await FileLock.withLockIfFree(at: path) { 7 } == 7)
        let holder = try await holdLock(path)
        #expect(FileLock.isHeld(at: path))
        #expect(try await FileLock.withLockIfFree(at: path) { 7 } == nil)
        await holder.letGo()
        #expect(!FileLock.isHeld(at: path))
    }

    @Test func pruneLooksOnlyForOrphansAndOldResults() async throws {
        let made = try await setup()
        let (project, sims) = (made.project, made.sims)
        defer { project.remove() }
        sims.add(name: "xcd-template · iPhone 18 Pro · iOS 27.0", state: "Booted")
        let orphan = sims.add(name: "xcd · Sample App · gone · iphone")
        let report = await doctor(project).run(fix: true, checks: DoctorService.pruneChecks, from: project.root,
                                               includeDisk: false)
        #expect(report.checks.map(\.id) == ["missing-worktrees", "orphaned-clones", "results"])
        #expect(report.problems.count == 1 && report.problems[0].subject == orphan && report.problems[0].fixed)
        #expect(report.disk == nil)
    }
}
