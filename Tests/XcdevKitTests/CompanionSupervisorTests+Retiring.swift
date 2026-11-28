import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension CompanionSupervisorTests {
    @Test func aLeftoverRunnerIsStoppedAtACompanionStart() async throws {
        let fake = setup(processList: " 777 /opt/xcd/bin/xcd\n 778 /opt/xcd/bin/xcd\n 779 /usr/bin/vim\n"
            + CompanionLeftoverRunnerTests.listing(888))
        defer { remove(fake) }
        fake.detached.adopt(ProcessIdentity(pid: 777, startTime: 5, arguments: ["xcd", "_sim-agent", Self.udid]))
        fake.detached.adopt(ProcessIdentity(pid: 778, startTime: 5, arguments: ["xcd", "_sim-agent", Self.other]))
        try Disk.makeFolder(fake.files().folder)
        FileManager.default.createFile(atPath: fake.files().driverSocket, contents: Data())
        FileManager.default.createFile(atPath: fake.files().driverRecord, contents: Data())
        // A UI runner a released xcd started on this clone, and its record in the target's worktree.
        fake.detached.adopt(ProcessIdentity(pid: 888, startTime: 6,
                                            arguments: CompanionLeftoverRunnerTests.runner(udid: Self.udid,
                                                                                           in: fake.paths)))
        let record = try CompanionLeftoverRunnerTests.record(in: fake.target().paths)

        _ = try await fake.supervisor.companion(for: fake.target())

        let stopped = fake.detached.stops.map(\.pid)
        #expect(stopped.contains(777))
        #expect(!stopped.contains(778))                                       // another clone's agent
        #expect(fake.detached.inspector.identity(of: 778) != nil)
        #expect(!FileManager.default.fileExists(atPath: fake.files().driverSocket))
        #expect(!FileManager.default.fileExists(atPath: fake.files().driverRecord))
        // SIGTERM, then SIGKILL after 10 s.
        #expect(fake.detached.stops.contains(.init(pid: 888, signal: SIGTERM)))
        #expect(CompanionSupervisor.runnerStopTimeout == .seconds(10))
        #expect(!FileManager.default.fileExists(atPath: record))
    }

    // MARK: Accessibility

    /// The read, then, with no switch on, the three writes and the notification.
    static let accessibilityLines = [
        "xcrun simctl spawn \(udid) defaults read com.apple.Accessibility",
        "xcrun simctl spawn \(udid) defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool true",
        "xcrun simctl spawn \(udid) defaults write com.apple.Accessibility AutomationEnabled -bool true",
        "xcrun simctl spawn \(udid) defaults write com.apple.Accessibility AccessibilityEnabled -bool true",
        "xcrun simctl spawn \(udid) notifyutil -p com.apple.accessibility.cache.ax",
    ]

    /// A clone that no launch of xcd's touched names no front app until its accessibility is on and its system side
    /// told, so a start does that before the companion runs, and so before any read; with the target's Xcode.
    @Test func aStartTurnsOnTheClonesAccessibilityBeforeTheCompanionRuns() async throws {
        let runner = Shared<FakeProcessRunner?>(nil)
        let seenAtStart = Shared<[String]>([])
        let fake = setup(onStart: { _, _ in
            seenAtStart.set(runner.value?.calls.filter(\.turnsOnAccessibility).map(\.commandLine) ?? [])
        })
        defer { remove(fake) }
        runner.set(fake.runner)
        _ = try await fake.supervisor.companion(for: fake.target())
        #expect(fake.detached.starts.count == 1)
        #expect(seenAtStart.value == Self.accessibilityLines)
        let steps = fake.runner.calls.filter(\.turnsOnAccessibility)
        #expect(steps.allSatisfy { $0.environment["DEVELOPER_DIR"] == Self.developerDir })
    }

    /// After a reboot every switch is already on, yet no read names the front app on the Home Screen until the system
    /// side is told (night 3), so a start posts the notification whatever the read found: once, after writing only
    /// the switches that are off.
    @Test(arguments: [
        (on: ["ApplicationAccessibilityEnabled", "AutomationEnabled", "AccessibilityEnabled"], lines: [0, 4]),
        (on: ["ApplicationAccessibilityEnabled", "AutomationEnabled"], lines: [0, 3, 4]),
    ])
    func aStartTellsTheSystemSideWhateverTheSwitchesAre(on: [String], lines: [Int]) async throws {
        let fake = setup()
        defer { remove(fake) }
        fake.runner.stub(["xcrun", "simctl", "spawn", Self.udid, "defaults", "read"],
                         stdout: SimctlClientTests.accessibilityDomain(on: on))
        _ = try await fake.supervisor.companion(for: fake.target())
        #expect(fake.runner.calls.filter(\.turnsOnAccessibility).map(\.commandLine)
            == lines.map { Self.accessibilityLines[$0] })
        #expect(fake.detached.starts.count == 1)
    }

    /// The accessibility step, the boot-time and SpringBoard lookups, and the leftover runners' are separate processes,
    /// so they run at once; the companion still starts only once the accessibility step has finished, however long it
    /// takes.
    @Test func theAccessibilityStepAndTheLookupsRunAtOnceBeforeTheCompanion() async throws {
        let runner = Shared<FakeProcessRunner?>(nil)
        let (lookedUpDuringTheRead, told, toldAtStart) = (Shared(false), Shared(false), Shared(false))
        let (reading, listings, aListingWaitedForNothing) = (Shared(false), Counter(), Shared(false))
        let fake = setup(onStart: { _, _ in toldAtStart.set(told.value) })
        defer { remove(fake) }
        runner.set(fake.runner)
        // Only the leftover agents are looked for before the step, with one `ps -axo pid=,comm=`. The boot time and the
        // leftover runners are a second and a third, run beside the step, so the read is held until there are three.
        // SpringBoard's lookup is `ps -ww …`.
        let lookups: @Sendable (String) -> Int = { marker in
            runner.value?.calls.filter { $0.arguments.contains(marker) }.count ?? 0
        }
        // A listing after the first is answered once the read has begun: one asked for before the step, in turn
        // instead of beside it, waits for nothing.
        fake.runner.stub(["ps", "-axo", "pid=,comm="], suspending: { _ in
            if listings.increment() > 1 {
                for _ in 0..<100 where !reading.value { try await Task.sleep(for: .milliseconds(5)) }
                if !reading.value { aListingWaitedForNothing.set(true) }
            }
            return ProcessOutput(exitCode: 0, stdout: "", stderr: "")
        })
        fake.runner.stub(["xcrun", "simctl", "spawn", Self.udid, "defaults", "read"], suspending: { _ in
            reading.set(true)
            for _ in 0..<100 where !lookedUpDuringTheRead.value {
                if lookups("pid=,comm=") >= 3 && lookups("-ww") >= 1 {
                    lookedUpDuringTheRead.set(true)
                } else {
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
            return ProcessOutput(exitCode: 0, stdout: "{\n}\n", stderr: "")
        })
        fake.runner.stub(["xcrun", "simctl", "spawn", Self.udid, "notifyutil"], suspending: { _ in
            try await Task.sleep(for: .milliseconds(50))
            told.set(true)
            return ProcessOutput(exitCode: 0, stdout: "", stderr: "")
        })
        _ = try await fake.supervisor.companion(for: fake.target())
        #expect(lookedUpDuringTheRead.value, "the boot-time and SpringBoard lookups waited for the accessibility read")
        #expect(!aListingWaitedForNothing.value, "a lookup besides the leftover agents' ran before the step")
        #expect(toldAtStart.value, "the companion started before the accessibility step had finished")
    }

    /// The fast path: a live companion is used as it is, with nothing written again.
    @Test func aLiveCompanionIsReusedWithoutTurningAccessibilityOnAgain() async throws {
        let fake = setup()
        defer { remove(fake) }
        _ = try await fake.supervisor.companion(for: fake.target())
        _ = try await fake.supervisor.companion(for: fake.target())
        #expect(fake.runner.calls.filter(\.turnsOnAccessibility).map(\.commandLine) == Self.accessibilityLines)
        #expect(fake.detached.starts.count == 1)
    }

    @Test func aFailedAccessibilityWriteDoesNotStopTheStart() async throws {
        let fake = setup()
        defer { remove(fake) }
        fake.runner.stub(["xcrun", "simctl", "spawn", Self.udid, "defaults"], exitCode: 1,
                         stderr: "Invalid device state")
        let record = try await fake.supervisor.companion(for: fake.target())
        #expect(fake.detached.starts.count == 1 && record.springBoardPid == 612)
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
