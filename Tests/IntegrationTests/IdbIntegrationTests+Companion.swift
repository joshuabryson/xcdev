import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The companion's life: it leaves with its clone, `ui stop` stops it, the next command starts a new one, and two
/// clones each have their own.
extension IdbIntegrationTests {
    /// Spec §11: the companion leaves by itself within 0.5 s of its clone shutting down (`--terminate-offline`); the
    /// bar here is 2 s after `xcd sim shutdown` returns. The next command boots the clone again and starts a companion
    /// for the new boot.
    @Test(.timeLimit(.minutes(30))) func theCompanionExitsAfterSimShutdown() async throws {
        try await withApp { project in
            let udid = try await tree(project).run.udid
            let supervisor = companions(project)
            let record = try #require(supervisor.live(udid: udid), "no live companion is recorded for \(udid)")
            let shutdown = try await xcdOK(["sim", "shutdown"], project)
            let returned = ContinuousClock.now
            let complaint = await eventually(within: .seconds(2)) {
                supervisor.isCompanion(record, udid: udid) ? "idb_companion \(record.pid) is still running" : nil
            }
            let took = ContinuousClock.now - returned
            measured("companion gone \(milliseconds(took)) ms after `xcd sim shutdown` returned (the command took "
                + "\(number(shutdown.milliseconds)) ms)")
            #expect(complaint == nil, "\(complaint ?? ""), \(milliseconds(took)) ms after the shutdown returned")
            let files = DeviceFiles(udid: udid, globalPaths: GlobalPaths(base: project.home))
            seen("after the companion left with its clone: its socket is "
                + "\(FileManager.default.fileExists(atPath: record.socket) ? "still there" : "gone"), its record "
                + "\(FileManager.default.fileExists(atPath: files.companionRecord) ? "still there" : "gone")")

            var again: XcdRun?
            let booted = try await eventually(within: .seconds(60)) {
                again = try await xcd(["ui", "tree", "--system"], project, timeout: .seconds(300))
                return again?.ok == true ? nil : "not read"
            }
            try #require(booted == nil, "no ui command worked after the shutdown: \(again?.said ?? "no run")")
            let fresh = try #require(supervisor.live(udid: udid), "no companion runs for \(udid) after the reboot")
            let said = "the companion after the reboot: pid \(fresh.pid) for the boot at \(fresh.bootedAt); before, "
                + "pid \(record.pid) for the boot at \(record.bootedAt)"
            #expect(fresh.pid != record.pid && fresh.bootedAt != record.bootedAt, "\(said)")
        }
    }

    /// `ui stop` stops the companion and forgets the refs, leaving no process, socket, record, or ref file; the first
    /// tap and the first Home after it land on a new companion; and a companion that was killed is replaced by the
    /// next command.
    @Test(.timeLimit(.minutes(30))) func uiStopStopsIt() async throws {
        try await withApp { project in
            let udid = try await tree(project).run.udid
            let supervisor = companions(project)
            let record = try #require(supervisor.live(udid: udid), "no live companion is recorded for \(udid)")
            let refs = SimulatorRefStore.file(try await worktree(project).paths, device: TestDevice.iphone.rawValue)
            let files = DeviceFiles(udid: udid, globalPaths: GlobalPaths(base: project.home))
            #expect(FileManager.default.fileExists(atPath: refs), "the tree saved no refs at \(refs)")

            let stop = try await xcdOK(["ui", "stop"], project)
            let stopped = stop.data["stopped"] as? [String] ?? []
            #expect(stopped.contains("stopped idb's companion") && stopped.contains("forgot the refs of iphone"),
                    "\(stop.said)")
            #expect(!supervisor.isCompanion(record, udid: udid), "idb_companion \(record.pid) still runs")
            let left = [record.socket, files.companionRecord, refs].filter(FileManager.default.fileExists(atPath:))
            #expect(left.isEmpty, "ui stop left \(left)")
            let again = try await xcdOK(["ui", "stop"], project)
            let nothing = ["nothing was running for iphone", "no refs to forget for iphone"]
            #expect(again.data["stopped"] as? [String] == nothing, "\(again.said)")

            // The first tap on a new companion lands.
            let tap = try await xcdOK(["ui", "tap", "id:gearButton"], project)
            measured("first command after ui stop (a companion start, then a tap): \(number(tap.milliseconds)) ms")
            #expect(tap.milliseconds < Self.firstCommandBar, "the first command took \(number(tap.milliseconds)) ms")
            try await expectCount(1, project)
            let started = try #require(supervisor.live(udid: udid), "the tap left no companion running")
            #expect(started.pid != record.pid, "the tap after ui stop used the stopped companion's pid \(record.pid)")

            // The first Home on a new companion goes home.
            try await xcdOK(["ui", "stop"], project)
            let home = try await xcdOK(["ui", "button", "home"], project)
            measured("first command after a second ui stop (a companion start, then Home): "
                + "\(number(home.milliseconds)) ms")
            var state = ""
            let away = try await eventually(within: .seconds(5)) {
                state = try await tree(project).tree.state
                return state == "background" ? nil : state
            }
            #expect(away == nil, "after the first Home the app reads \(state), not background")

            try await aKilledCompanionIsReplaced(udid, project)
        }
    }

    func aKilledCompanionIsReplaced(_ udid: String, _ project: TempProject) async throws {
        let supervisor = companions(project)
        let killed = try #require(supervisor.live(udid: udid), "no live companion is recorded for \(udid)")
        // A pid of 0 or 1 would signal far more than the companion.
        try #require(killed.pid > 1, "the record names pid \(killed.pid)")
        kill(killed.pid, SIGKILL)
        let dead = await eventually(within: .seconds(5)) {
            supervisor.isCompanion(killed, udid: udid) ? "idb_companion \(killed.pid) still runs" : nil
        }
        try #require(dead == nil, "\(dead ?? "")")
        let after = try await xcd(["ui", "tree", "--system"], project)
        #expect(after.ok, "the command after the companion was killed failed: \(after.said)")
        let replacement = supervisor.live(udid: udid)
        #expect(replacement.map { $0.pid != killed.pid } == true,
                "after the kill the companion is \(replacement.map { "pid \($0.pid)" } ?? "not running")")
        seen("the command after a killed companion says restarted: \(after.data["restarted"] as? Bool ?? false)")
    }

    /// Two worktrees, each with its own clone and companion, driven at the same time: each gets its own taps, and a
    /// ref of one is unknown to the other.
    @Test(.timeLimit(.minutes(60))) func twoClonesAtOnce() async throws {
        try await withApp { project in
            try await xcdOK(["worktree", "create", "second"], project)
            try await xcdOK(["run"], project, worktree: "second", launchArguments: ["-probeScreens"],
                            timeout: .seconds(1800))
            try await xcdOK(["ui", "wait", "id:gearButton", "--timeout", "60s"], project, worktree: "second")

            async let mainRead = xcd(["ui", "tree"], project)
            async let secondRead = xcd(["ui", "tree"], project, worktree: "second")
            let (main, second) = try await (mainRead, secondRead)
            try #require(main.ok && second.ok, "reads at once: \(main.said)\n\(second.said)")
            #expect(main.udid != second.udid && !second.udid.isEmpty, "both worktrees use \(main.udid)")
            let companions = (liveCompanion(main.udid, project), liveCompanion(second.udid, project))
            #expect(companions.0 != nil && companions.1 != nil && companions.0?.pid != companions.1?.pid
                        && companions.0?.socket != companions.1?.socket,
                    "the companions: \(String(describing: companions.0)) and \(String(describing: companions.1))")

            for _ in 1...3 {
                async let mainTap = xcd(["ui", "tap", "id:gearButton"], project)
                async let secondTap = xcd(["ui", "tap", "id:gearButton"], project, worktree: "second")
                let (one, two) = try await (mainTap, secondTap)
                #expect(one.ok && two.ok, "taps at once: \(one.said)\n\(two.said)")
            }
            try await expectCount(3, project)
            try await expectCount(3, project, worktree: "second")
            try await refsStayInTheirWorktree(project, second: second.udid, taps: 3)
        }
    }

    /// A worktree gives ref numbers out from e1 up and never again, so the second has given out exactly e1 to its
    /// saved last number. An element keeps its ref while each tree lists it, so refs do not grow with every read
    /// (guides/ui.md); instead the second reads only default trees, and the main worktree's `--all` read lists the rows
    /// below the fold, which the second has never been given: a main ref past the second's last number is one the
    /// second cannot hold, not even by a number's chance.
    func refsStayInTheirWorktree(_ project: TempProject, second udid: String, taps: Int) async throws {
        let secondLast = try await lastRefGivenOut(project, worktree: "second", udid: udid)
        let all = try await tree(project, all: true).tree
        let mainTop = all.elements.compactMap { $0.ref.flatMap { Int($0.dropFirst()) } }.max() ?? 0
        let refs = "the main --all read's top ref is e\(mainTop), the second's last e\(secondLast)"
        try #require(mainTop > secondLast, "\(refs)")
        let foreign = try await xcd(["ui", "tap", "ref:e\(mainTop)"], project, worktree: "second")
        #expect(!foreign.ok && foreign.errorCode == "stale_ref", "\(foreign.said)")
        try await xcdOK(["ui", "tap", "id:gearButton"], project)
        let secondCount = try await tree(project, worktree: "second").tree.element(id: "tapCount")?.label
        #expect(secondCount == "taps: \(taps)", "a tap in the main worktree reached the second: \(secondCount ?? "")")
        try await expectCount(taps + 1, project)
    }

    /// The highest ref number `worktree` has given out on clone `udid`, from its saved refs.
    func lastRefGivenOut(_ project: TempProject, worktree: String, udid: String) async throws -> Int {
        let ctx = try await services(project).open(worktree: worktree, runsPendingHook: false, renewsLeases: false)
        let record = try #require(companions(project).record(udid: udid), "no companion record for \(udid)")
        let file = SimulatorRefStore.file(ctx.paths, device: TestDevice.iphone.rawValue)
        let last = SimulatorRefStore.load(file, bootedAt: record.bootedAt).lastRef
        try #require(last > 0, "\(worktree)'s saved refs (\(file)) give out no ref for this boot")
        return last
    }
}
