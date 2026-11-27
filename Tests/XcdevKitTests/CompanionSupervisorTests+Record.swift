import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension CompanionSupervisorTests {
    // MARK: - SpringBoard and the checked flag

    @Test func springBoardsPidIsRecordedAtAStart() async throws {
        let fake = setup()
        defer { remove(fake) }
        let record = try await fake.supervisor.companion(for: fake.target())
        #expect(record.springBoardPid == 612)
        // The first spawn that is not one of the start's accessibility steps.
        let spawn = try #require(fake.runner.calls.first {
            $0.arguments.starts(with: ["simctl", "spawn"]) && !$0.turnsOnAccessibility
        })
        #expect(spawn.arguments == ["simctl", "spawn", Self.udid, "launchctl", "list"])
        #expect(spawn.environment == ["DEVELOPER_DIR": Self.developerDir])
    }

    /// `ps -ww -axo pid=,ppid=,command=` with a `launchd_sim` and its SpringBoard for each clone in `clones`, each
    /// with another child, as the host lists a booted simulator's processes.
    static func hostProcesses(_ clones: [(udid: String, launchd: Int32)]) -> String {
        let runtime = "/Library/Developer/CoreSimulator/Volumes/iOS_23C5027f/Library/Developer/CoreSimulator/Profiles/"
            + "Runtimes/iOS 27.2.simruntime/Contents/Resources/RuntimeRoot"
        let devices = "/Users/me/Library/Developer/CoreSimulator/Devices"
        return "    1     0 /sbin/launchd\n" + clones.map { clone in
            "\(clone.launchd)     1 \(runtime)/sbin/launchd_sim "
                + "\(devices)/\(clone.udid)/data/var/run/launchd_bootstrap.plist\n"
                + "\(clone.launchd + 2) \(clone.launchd) \(runtime)/usr/libexec/backboardd\n"
                + "\(clone.launchd + 3) \(clone.launchd) "
                + "\(runtime)/System/Library/CoreServices/SpringBoard.app/SpringBoard\n"
        }.joined()
    }

    /// SpringBoard is the child of the clone's own `launchd_sim` in the host's process list, one `ps` instead of a
    /// `simctl spawn`; at a start and at a refresh alike.
    @Test func springBoardIsFoundInTheHostsProcessList() async throws {
        let fake = setup()
        defer { remove(fake) }
        fake.runner.stub(["ps", "-ww"], stdout: Self.hostProcesses([(Self.other, 700), (Self.udid, 65_117)]))
        let record = try await fake.supervisor.companion(for: fake.target())
        #expect(record.springBoardPid == 65_120)
        #expect(await fake.supervisor.refreshSpringBoard(udid: Self.udid) == 65_120)
        #expect(!fake.runner.commandLines.contains { $0.contains("launchctl list") })
    }

    /// Another clone's SpringBoard is never taken; with none of this clone's, or no list, the clone's `launchctl list`
    /// is asked, as before.
    @Test(arguments: [(list: hostProcesses([(other, 700)]), exitCode: Int32(0)), (list: "", exitCode: Int32(1))])
    func withoutTheClonesSpringBoardInTheListLaunchctlIsAsked(list: String, exitCode: Int32) async throws {
        let fake = setup()
        defer { remove(fake) }
        fake.runner.stub(["ps", "-ww"], exitCode: exitCode, stdout: list)
        let record = try await fake.supervisor.companion(for: fake.target())
        #expect(record.springBoardPid == 612)
        #expect(fake.runner.commandLines.filter { $0.contains("launchctl list") }.count == 1)
    }

    @Test func aFailedSpringBoardLookupStillStarts() async throws {
        let fake = setup()
        defer { remove(fake) }
        fake.runner.stub(["xcrun", "simctl", "spawn"], exitCode: 1, stderr: "boom")
        let failed = try await fake.supervisor.companion(for: fake.target())
        #expect(failed.springBoardPid == nil)
        fake.runner.stub(["xcrun", "simctl", "spawn"], stdout: "-\t0\tcom.apple.SpringBoard\n")
        _ = await fake.supervisor.stop(udid: Self.udid)
        let dash = try await fake.supervisor.companion(for: fake.target())
        #expect(dash.springBoardPid == nil)
    }

    @Test func refreshRewritesTheRecord() async throws {
        let fake = setup()
        defer { remove(fake) }
        fake.runner.stub(["xcrun", "simctl", "spawn"], stdout: "")
        let first = try await fake.supervisor.companion(for: fake.target())
        #expect(first.springBoardPid == nil)
        fake.runner.stub(["xcrun", "simctl", "spawn"], stdout: Self.launchctl)
        #expect(await fake.supervisor.refreshSpringBoard(udid: Self.udid) == 612)
        let saved = try #require(fake.supervisor.live(udid: Self.udid))
        #expect(saved.springBoardPid == 612)
        #expect(saved.pid == first.pid)
        #expect(await fake.supervisor.refreshSpringBoard(udid: Self.other) == nil)      // no record
    }

    @Test func refreshUsesTheRecordedXcode() async throws {
        let fake = setup()
        defer { remove(fake) }
        let record = try await fake.supervisor.companion(for: fake.target())
        #expect(record.developerDir == Self.developerDir)
        #expect(await fake.supervisor.refreshSpringBoard(udid: Self.udid) == 612)
        let spawns = fake.runner.calls.filter {
            $0.arguments.starts(with: ["simctl", "spawn"]) && !$0.turnsOnAccessibility
        }
        #expect(spawns.count == 2)
        #expect(spawns.last?.environment == ["DEVELOPER_DIR": Self.developerDir])
    }

    @Test func markCheckedKeepsTheRestOfTheRecord() async throws {
        let fake = setup()
        defer { remove(fake) }
        let first = try await fake.supervisor.companion(for: fake.target())
        try fake.supervisor.markChecked(udid: Self.udid)
        var expected = first
        expected.replyChecked = true
        #expect(fake.supervisor.live(udid: Self.udid) == expected)
        try fake.supervisor.markChecked(udid: Self.other)                        // no record: nothing happens
    }

    @Test func theRecordIsPrivate() async throws {
        let fake = setup()
        defer { remove(fake) }
        _ = try await fake.supervisor.companion(for: fake.target())
        let attributes = try FileManager.default.attributesOfItem(atPath: fake.files().companionRecord)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    // MARK: - Restarting

    @Test func theFirstRestartOfAFreshCompanionIsAllowed() async throws {
        let fake = setup()
        defer { remove(fake) }
        let first = try await fake.supervisor.companion(for: fake.target())
        fake.advance(5)
        let second = try await fake.supervisor.restart(for: fake.target())
        #expect(second.pid != first.pid)
        #expect(second.restarted == true)
        #expect(first.restarted == false)
        #expect(fake.detached.stops.contains(.init(pid: first.pid, signal: SIGTERM)))
    }

    @Test func aSecondRestartWithinAMinuteIsRunnerFailed() async throws {
        let fake = setup()
        defer { remove(fake) }
        _ = try await fake.supervisor.companion(for: fake.target())
        fake.advance(5)
        _ = try await fake.supervisor.restart(for: fake.target())
        fake.advance(30)
        let error = await #expect(throws: XcdError.self) { try await fake.supervisor.restart(for: fake.target()) }
        #expect(error?.code == .runnerFailed)
        #expect(error?.message == "idb's companion for iphone stopped twice within a minute")
        #expect(error?.next == "run `xcd ui stop`, then retry")
        #expect(error?.details == ["log: \(fake.files().companionLog)"])
        #expect(fake.detached.starts.count == 2)
        fake.advance(31)                                                       // 61 s after the restart
        _ = try await fake.supervisor.restart(for: fake.target())
        #expect(fake.detached.starts.count == 3)
    }
}
