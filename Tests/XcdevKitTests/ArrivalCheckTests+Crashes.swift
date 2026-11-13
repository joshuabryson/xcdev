import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A route's `expect` when the app crashes or ends around the check. Shares the helpers of `ArrivalCheckTests`.
extension ArrivalCheckTests {
    /// The watch runs for its whole window whatever the check saw. A process that ends is a crash.
    @Test func aCrashWinsOverWhatTheCheckSaw() async throws {
        defer { base.worktree.remove() }
        var ctx = try context(pids: [46606])
        let ips = try base.writeCrashReport()
        let seen = looker(.success(Self.missing), .success(.found(seconds: 0.3)))
        let appeared = try await base.service(FakeProbe(runningChecks: 2), arrival: seen)
            .open(checked, OpenOptions(), in: &ctx)
        #expect(appeared.failure?.code == .appCrashed && appeared.crash?.path == ips)
        #expect(appeared.check?.outcome == .appeared)                       // it did show, and then the app died
        // the watch saw it end, so the watch's time stands
        #expect(appeared.exitedAfter == 0.5)
        let unseen = try await base.service(FakeProbe(runningChecks: 2), arrival: looker(.success(Self.missing)))
            .open(checked, OpenOptions(), in: &ctx)
        #expect(unseen.failure?.code == .appCrashed && unseen.check?.outcome == .missing)
    }

    /// The watch's window is over after 2 s, and the look goes on to 10 s. An app that dies in between, after a fetch
    /// say, died while xcd was still there with its pid: that is a crash with its report, not an element that did not
    /// appear. The probe sees the app alive at each of the watch's 9 checks, and gone at the one after the look.
    @Test func anAppThatDiesDuringTheLookAfterTheWatchIsACrash() async throws {
        defer { base.worktree.remove() }
        var ctx = try context(pids: [46606])
        let ips = try base.writeCrashReport()
        let gone = ArrivalSight.missing(onScreen: [], away: "the app is not running")
        let arrival = timedLooker(.success(Self.missing), .success(gone))
        let report = try await base.service(FakeProbe(runningChecks: 9), arrival: arrival)
            .open(checked, OpenOptions(), in: &ctx)
        #expect(report.failure?.code == .appCrashed && report.failure?.code.exitCode == 1)
        #expect(report.failure?.message == "the link was sent, and the app crashed 10.0s later")
        #expect(report.failure?.next == "fix the crash (see the frames and report above), then run `xcd open` again")
        #expect(report.crash?.path == ips && report.exitedAfter == 10)
        // The check stays as the look answered it.
        #expect(report.check == OpenReport.Check(target: "label~Milk", outcome: .missing, seconds: 10,
                                                 reason: "the app is not running"))
        #expect(report.text.contains("\ncheck: label~Milk did not appear within 10.0s (the app is not running)\n"
                                         + "app crashed 10.0s later\n"))
        #expect(base.steps == ["spawn", "openurl"])                         // the link went out once
    }

    /// The same for an app xcd started, whose window is 5 s (21 checks). It left no crash report, so the result
    /// shows what it printed.
    @Test func aStartedAppThatExitsDuringTheLookShowsItsLastWords() async throws {
        defer { base.worktree.remove() }
        var ctx = try context()
        let gone = ArrivalSight.missing(onScreen: [], away: "the app is not running")
        let report = try await base.service(FakeProbe(runningChecks: 21), arrival: timedLooker(.success(gone)))
            .open(.route(name: "tour", values: [:]), OpenOptions(), in: &ctx)
        #expect(report.failure?.code == .appCrashed && report.exitedAfter == 10)
        #expect(report.failure?.message == "the app was started with the route's arguments, "
                    + "and the app exited 10.0s later without a crash report")
        #expect(report.appOutput == ["SampleApp launched"] && report.crash == nil && report.check?.outcome == .missing)
    }

    /// Whatever the look answered, a process that is gone when both are done is the failure: the element can show
    /// and the app die after it, and a look that could not be made says nothing about the app.
    @Test func anAppThatIsGoneWhenTheLookIsDoneIsACrashWhateverTheLookSaw() async throws {
        defer { base.worktree.remove() }
        var ctx = try context()
        // xcd starts the app each time: one check before the link is sent, then the 21 of the 5 s watch.
        let appeared = try await base.service(FakeProbe(runningChecks: 22), arrival: looker())
            .open(checked, OpenOptions(), in: &ctx)
        #expect(appeared.failure?.code == .appCrashed && appeared.check?.outcome == .appeared)
        let failed = try await base.service(FakeProbe(runningChecks: 22), arrival: looker(.failure(Self.noRunner)))
            .open(checked, OpenOptions(preset: "fresh"), in: &ctx)
        #expect(failed.failure?.code == .appCrashed && failed.check?.outcome == .failed)
    }

    /// With no look, the watch's window is all that xcd watches: the process is not asked
    /// for again, so an app that ends after the window is not this command's to report.
    @Test func anAppIsNotAskedForAgainWhenNoLookWasMade() async throws {
        defer { base.worktree.remove() }
        var ctx = try context(pids: [500])
        let plain = try await base.service(FakeProbe(runningChecks: 9))
            .open(.route(name: "item", values: ["id": "1"]), OpenOptions(), in: &ctx)
        #expect(plain.failure == nil && plain.exitedAfter == nil)           // the route has no `expect`
        let seen = looker(.success(.found(seconds: 0)))
        let vague = try await base.service(FakeProbe(runningChecks: 9), arrival: seen)
            .open(checked, OpenOptions(), in: &ctx)
        // on screen before the link: no look after it
        #expect(vague.check?.outcome == .inconclusive && seen.looks.count == 1)
        #expect(vague.failure?.code == .arrivalUnproven && vague.exitedAfter == nil)
    }

    /// An app that was gone before its link could be sent has nothing to check.
    @Test func nothingIsLookedForWhenTheLinkWasNotSent() async throws {
        defer { base.worktree.remove() }
        var ctx = try context()
        let arrival = looker()
        let report = try await base.service(FakeProbe(runningChecks: 0), arrival: arrival)
            .open(checked, OpenOptions(), in: &ctx)
        #expect(arrival.looks.isEmpty && report.check == nil && report.linkSent == false
                && report.failure?.code == .appCrashed)
    }

    /// An app that crashed as the link started it is gone before anything could be looked for. The crash is the
    /// result, and a look would only start the runner and wait 10 s for an app that is not there.
    @Test func nothingIsLookedForWhenTheAppCrashedAsItStarted() async throws {
        defer { base.worktree.remove() }
        var ctx = try context()
        let udid = try await base.clone(&ctx)
        let test = base
        fake.stub(["xcrun", "simctl", "openurl"]) { _ in
            // the app dies as soon as the link starts it
            _ = try test.writeCrashReport(udid: udid)
            return ProcessOutput()
        }
        let arrival = looker()
        let report = try await base.service(arrival: arrival).open(checked, OpenOptions(cold: true), in: &ctx)
        #expect(arrival.looks.isEmpty && report.check == nil && report.linkSent == true)
        #expect(report.failure?.code == .appCrashed
                && report.failure?.message == "the link was sent, and the app crashed 0.0s later")
    }
}
