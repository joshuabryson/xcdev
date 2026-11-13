import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RouteServiceTests {
    /// `--cold`: the running copy is stopped and the link itself starts the app. xcd never launches it.
    @Test func aColdLinkStartsTheApp() async throws {
        defer { worktree.remove() }
        var ctx = try context(hooks: "\nhooks:\n  post-launch: ./grant.sh\n")
        try setUp(ctx, pids: [500])
        fake.stub(["sh"])
        let looks = Counter()
        // The stopped copy is still listed for one look after the link; then the system's new process appears.
        fake.stub(["xcrun", "simctl", "terminate"])
        fake.stub(["ps"]) { _ in
            ProcessOutput(stdout: "  \(looks.increment() <= 2 ? 500 : 600) \(Self.container)/SampleApp\n")
        }
        let report = try await service(hooks: HookRunner(runner: fake)).open(item(), OpenOptions(cold: true), in: &ctx)
        #expect(steps == ["terminate", "spawn", "openurl"])
        #expect(report.app
                == OpenReport.App(state: .startedByLink, pid: 600, bundleId: "dev.xcdev.SampleApp", log: nil))
        #expect(report.failure == nil)
        let record = try #require(try AppStateStore.load(ctx.paths).lastLaunch)
        #expect(record.pid == 600 && record.launchedAt == Date(timeIntervalSince1970: 1_790_040_000))
        // The system started this run, so its app log holds a note instead of an older run's output.
        #expect(try String(contentsOfFile: record.appLog, encoding: .utf8)
                    .contains("started by a link (`xcd open --cold`)"))
        let link = try #require(fake.calls.firstIndex { $0.arguments.starts(with: ["simctl", "openurl"]) })
        let hook = try #require(fake.calls.firstIndex { $0.argv == ["sh", "-c", "./grant.sh"] })
        #expect(link < hook)                                // the post-launch hook runs once the app is up
    }

    @Test func aColdLinkToAnAppThatIsNotRunningStopsNothing() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        fake.stub(["xcrun", "simctl", "openurl"]) { [running] _ in
            running.set([700])
            return ProcessOutput()
        }
        let report = try await service().open(item(), OpenOptions(cold: true), in: &ctx)
        #expect(steps == ["spawn", "openurl"] && report.app?.pid == 700 && report.app?.state == .startedByLink)
    }

    @Test func aColdLinkThatStartsNothingIsRouteFailed() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let svc = service()
        let error = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(cold: true), in: &ctx)
        }
        #expect(error?.code == .routeFailed && error?.code.exitCode == 1)
        #expect(error?.message == "the link was sent, but it did not start dev.xcdev.SampleApp within 30s")
        #expect(error?.next
                == "check that the app handles the link when it is not running, and read its log with `xcd logs`")
        #expect(fake.calls.filter { $0.argv[0] == "ps" }.count == 61)       // one look before the link, then 60
        #expect(try AppStateStore.load(ctx.paths).lastLaunch == nil)
        let web = await #expect(throws: XcdError.self) {
            _ = try await svc.open(.route(name: "web", values: [:]), OpenOptions(cold: true), in: &ctx)
        }
        #expect(web?.next?.contains("opens in Safari") == true)
    }

    /// The cold path is where link bugs live. An app that dies on the link before xcd ever sees its process did
    /// start: that is a crash, not a link that started nothing.
    @Test func aColdLinkTheAppDiesOnAtOnceIsACrash() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let udid = try await clone(&ctx)
        let ips = crashDir + "/SampleApp-2026-09-30-195619.ips"
        let test = self
        fake.stub(["xcrun", "simctl", "openurl"]) { _ in
            _ = try test.writeCrashReport(udid: udid)                       // the app dies as soon as the link arrives
            return ProcessOutput()
        }
        let report = try await service().open(item(), OpenOptions(cold: true), in: &ctx)
        #expect(report.failure?.code == .appCrashed
                && report.failure?.message == "the link was sent, and the app crashed 0.0s later")
        #expect(report.app?.state == .startedByLink && report.app?.pid == 46606 && report.crash?.path == ips)
        #expect(fake.calls.filter { $0.argv[0] == "ps" }.count == 2)        // found on the first look after the link
    }

    /// A crash report that was already there when the link was sent belongs to an earlier run.
    @Test func anEarlierCrashReportIsNotTakenForThisStart() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let udid = try await clone(&ctx)
        _ = try writeCrashReport(udid: udid)
        let svc = service()
        let error = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(cold: true), in: &ctx)
        }
        #expect(error?.code == .routeFailed)
        fake.stub(["xcrun", "simctl", "openurl"]) { [running] _ in
            running.set([700])
            return ProcessOutput()
        }
        let report = try await svc.open(item(), OpenOptions(cold: true), in: &ctx)
        #expect(report.failure == nil && report.app?.pid == 700)
    }

    /// The reports folder is shared by every simulator: another worktree's copy of the app can crash during the
    /// wait.
    @Test func anotherSimulatorsCrashIsNotThisLinksStart() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let test = self
        fake.stub(["xcrun", "simctl", "openurl"]) { _ in
            _ = try test.writeCrashReport()                                 // a copy of SampleApp on another simulator
            return ProcessOutput()
        }
        let svc = service()
        let error = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(cold: true), in: &ctx)
        }
        #expect(error?.code == .routeFailed
                && error?.message == "the link was sent, but it did not start dev.xcdev.SampleApp within 30s")
        #expect(try AppStateStore.load(ctx.paths).lastLaunch == nil)
    }

    @Test func anotherSimulatorsCrashDoesNotHideThisLinksStart() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let test = self
        fake.stub(["xcrun", "simctl", "openurl"]) { _ in
            _ = try test.writeCrashReport()
            return ProcessOutput()
        }
        let looks = Counter()
        fake.stub(["ps"]) { _ in                                            // this simulator's process: the fourth look
            ProcessOutput(stdout: looks.increment() <= 3 ? "" : "  700 \(Self.container)/SampleApp\n")
        }
        let report = try await service().open(item(), OpenOptions(cold: true), in: &ctx)
        #expect(report.app
                == OpenReport.App(state: .startedByLink, pid: 700, bundleId: "dev.xcdev.SampleApp", log: nil))
        #expect(report.failure == nil && report.crash == nil)
    }

    /// Both reports are new: this simulator's is taken, whichever file is newer.
    @Test func thisSimulatorsCrashIsTakenEvenWhenAnotherSimulatorsIsNewer() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let udid = try await clone(&ctx)
        let test = self
        fake.stub(["xcrun", "simctl", "openurl"]) { _ in
            _ = try test.writeCrashReport(pid: 777, udid: udid)
            _ = try test.writeCrashReport(pid: 888, stamp: "2026-09-30-195700")
            return ProcessOutput()
        }
        let report = try await service().open(item(), OpenOptions(cold: true), in: &ctx)
        #expect(report.failure?.code == .appCrashed && report.app?.pid == 777 && report.crash?.pid == 777)
        #expect(report.crash?.path == crashDir + "/SampleApp-2026-09-30-195619.ips")
    }

    /// The report that was already there is this simulator's newest, not another simulator's newer one.
    @Test func anEarlierReportIsThisSimulatorsEvenWhenAnotherSimulatorsIsNewer() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let udid = try await clone(&ctx)
        _ = try writeCrashReport(pid: 777, udid: udid)
        _ = try writeCrashReport(pid: 888, stamp: "2026-09-30-195700")
        let svc = service()
        let error = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(cold: true), in: &ctx)
        }
        #expect(error?.code == .routeFailed)
    }
}
