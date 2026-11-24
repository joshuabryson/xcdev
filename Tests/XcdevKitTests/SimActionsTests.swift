import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct SimActionsTests {
    let worktree = FakeWorktree(prefix: "xcd-simact")
    var fake: FakeProcessRunner { worktree.runner }
    var dir: String { worktree.root }

    func context(_ yaml: String = """
    version: 1
    project: App.xcodeproj
    defaultDevice: iphone
    devices:
      iphone: { type: "iPhone 18 Pro" }
      old: { type: "iPhone 16", runtime: "iOS 26.5" }
    """) throws -> WorktreeContext {
        try worktree.context(yaml)
    }

    var provisioner: DeviceProvisioner {
        DeviceProvisioner(runner: fake, globalPaths: GlobalPaths(base: dir + "/home"))
    }

    @Test func shutdownAndEraseOnNeverClonedDeviceAreNoOps() async throws {
        let ctx = try context()
        let shutdown = try await provisioner.shutdownReport(nil, in: ctx)
        #expect(shutdown.action == "not cloned" && shutdown.udid == nil && shutdown.device == "iphone")
        let erase = try await provisioner.eraseReport("old", in: ctx)
        #expect(erase.action == "not cloned" && erase.udid == nil && erase.device == "old")
        #expect(fake.calls.isEmpty)
    }

    /// `shutdown` and `erase` refuse a Mac device as every other `sim` state command does.
    @Test func shutdownAndEraseRefuseAMacDeviceBeforeAnythingElse() async throws {
        let ctx = try context("""
        version: 1
        project: App.xcodeproj
        defaultDevice: iphone
        devices:
          iphone: { type: "iPhone 18 Pro" }
          mac: { platform: macOS }
        """)
        let expected = DeviceResolver.macHasNoSimulator("mac")
        for run in [
            { try await provisioner.shutdownReport("mac", in: ctx) },
            { try await provisioner.eraseReport("mac", in: ctx) },
        ] {
            let error = await #expect(throws: XcdError.self) { _ = try await run() }
            #expect(error?.code == .platformUnsupported && error?.message == expected.message
                    && error?.next == expected.next)
        }
        #expect(fake.calls.isEmpty)
    }

    @Test func eraseShutsDownThenErasesOnlyThatClone() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let sims = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        var ctx = try context()
        let phone = try await provisioner.boot("iphone", in: &ctx)
        _ = try await provisioner.boot("old", in: &ctx)
        let before = fake.calls.count
        let report = try await provisioner.eraseReport("iphone", in: ctx)
        #expect(report.action == "erased" && report.udid == phone.device.udid)
        let lines = fake.commandLines.dropFirst(before).filter { $0.contains("simctl") }
        #expect(lines.count == 2)
        #expect(lines.first?.hasSuffix("simctl shutdown \(phone.device.udid)") == true)
        #expect(lines.last?.hasSuffix("simctl erase \(phone.device.udid)") == true)
        #expect(sims.device(named: "xcd · App · feat · iphone")?.state == "Shutdown")
    }

    @Test func shutdownReportsShutDown() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        var ctx = try context()
        let phone = try await provisioner.boot("iphone", in: &ctx)
        let report = try await provisioner.shutdownReport(nil, in: ctx)
        #expect(report.action == "shut down" && report.udid == phone.device.udid)
    }

    /// A booted `iphone` with a lease and a live watchdog, and what holds them.
    struct WatchedClone {
        let ctx: WorktreeContext
        let detached: FakeDetachedProcesses
        let holds: LeaseHolds
        let leases: DeviceLeases
        let watchdogs: Watchdogs
        let udid: String
    }

    /// Boots `iphone` and gives it a lease and a live watchdog.
    func bootWithWatchdog() async throws -> WatchedClone {
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        let detached = FakeDetachedProcesses()
        let holds = LeaseHolds()
        var ctx = try context()
        let udid = try await provisioner.boot("iphone", in: &ctx).device.udid
        let leases = DeviceLeases(globalPaths: GlobalPaths(base: dir + "/home"), holds: holds)
        try leases.save(.sample(udid: udid))
        let watchdogs = Watchdogs(leases: leases, detached: detached)
        try await watchdogs.start(udid, developerDir: nil, log: "/l", executable: "/xcd")
        return WatchedClone(ctx: ctx, detached: detached, holds: holds, leases: leases, watchdogs: watchdogs,
                            udid: udid)
    }

    /// Boots `iphone`, gives it a lease and a live watchdog, runs `action`, and checks the watchdog was stopped and
    /// the lease is gone.
    func endsTheWatchdog(_ action: (WorktreeContext, FakeDetachedProcesses) async throws -> Void) async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let clone = try await bootWithWatchdog()
        let pid = try #require(clone.detached.starts.first).identity.pid
        try await action(clone.ctx, clone.detached)
        #expect(clone.detached.stops.contains { $0.pid == pid && $0.signal == SIGTERM })
        #expect(clone.leases.load(clone.udid) == nil)
        clone.holds.release(clone.udid)
    }

    @Test func shuttingDownOneDeviceEndsItsWatchdog() async throws {
        try await endsTheWatchdog { ctx, detached in
            _ = try await provisioner.shutdownReport("iphone", in: ctx, detached: detached)
        }
    }

    @Test func erasingEndsTheWatchdog() async throws {
        try await endsTheWatchdog { ctx, detached in
            _ = try await provisioner.eraseReport("iphone", in: ctx, detached: detached)
        }
    }

    /// The watchdog is ended only after simctl shut the clone down: a shutdown that fails leaves the clone booted with
    /// its watchdog and lease, so the failsafe stays.
    @Test(arguments: ["shutdown", "erase"])
    func aFailedShutdownLeavesTheWatchdogAndLease(_ command: String) async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let clone = try await bootWithWatchdog()
        let (ctx, detached, udid) = (clone.ctx, clone.detached, clone.udid)
        defer { clone.holds.release(udid); LeaseHolds.shared.release(udid) }
        fake.stub(["xcrun", "simctl", "shutdown", udid], exitCode: 1, stderr: "boom")
        await #expect(throws: XcdError.self) {
            _ = command == "shutdown" ? try await provisioner.shutdownReport("iphone", in: ctx, detached: detached)
                                      : try await provisioner.eraseReport("iphone", in: ctx, detached: detached)
        }
        #expect(detached.stops.isEmpty)
        #expect(clone.watchdogs.isLive(udid) && clone.watchdogs.record(udid) != nil)
        #expect(clone.leases.load(udid) != nil)
        #expect(!fake.commandLines.contains { $0.contains("simctl erase") })
    }

    /// Xcode 27 has no Simulator.app. Its Device Hub is told which simulator to show by a URL, and the report says
    /// what quitting it does: every other worktree's clone goes down with it.
    @Test func openBootsThenShowsTheCloneInDeviceHub() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let sims = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        var ctx = try context()
        let report = try await provisioner.openReport(nil, in: &ctx)
        let udid = try #require(report.udid)
        #expect(report.action == "opened")
        #expect(sims.devices.first { $0.udid == udid }?.state == "Booted")
        #expect(fake.calls.last?.executable == "/usr/bin/open")
        #expect(fake.calls.last?.arguments == [
            "-a", "/Applications/Xcode.app/Contents/Applications/DeviceHub.app", "devices://manage/select?id=\(udid)",
        ])
        #expect(report.notes == [
            "quitting Device Hub shuts down every booted simulator on this Mac, other worktrees' clones included",
        ])
    }

    @Test func openShowsTheCloneInSimulatorAppBeforeXcode27() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        fake.stub(["xcrun", "xcodebuild", "-showsdks", "-json"],
                  stdout: #"[{"platform":"iphonesimulator","sdkVersion":"26.5"}]"#)
        var ctx = try context()
        ctx.state.xcode = XcodeInstall(path: "/Applications/Xcode-26.5.app", version: "26.5", build: "26F1")
        let report = try await provisioner.openReport("old", in: &ctx)
        let udid = try #require(report.udid)
        #expect(fake.calls.last?.executable == "/usr/bin/open")
        #expect(fake.calls.last?.arguments == ["-a", "Simulator", "--args", "-CurrentDeviceUDID", udid])
        #expect(report.notes.isEmpty)
    }

    @Test func bootReportsBooted() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        var ctx = try context()
        let report = try await provisioner.bootReport(nil, in: &ctx)
        #expect(report.action == "booted" && report.device == "iphone" && report.worktree == "feat")
    }

    @Test func bootReportCarriesTheIdleThreshold() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        let holds = LeaseHolds()
        let home = GlobalPaths(base: dir + "/home")
        let sessions = IdleSessions(leases: DeviceLeases(globalPaths: home, holds: holds),
                                    detached: FakeDetachedProcesses(), executable: "/xcd", now: { Date() })
        let provisioner = DeviceProvisioner(runner: fake, globalPaths: home, sessions: sessions)
        var ctx = try context()
        let first = try await provisioner.bootReport(nil, in: &ctx)
        defer { if let udid = first.udid { holds.release(udid) } }
        #expect(first.idle == 600)
        ctx.idleOverride = 0
        #expect(try await provisioner.bootReport(nil, in: &ctx).idle == 0)
    }

    @Test func contextDeviceFallback() throws {
        let ctx = try context()
        let error = #expect(throws: XcdError.self) {
            try ContextInfo.resolve(ctx: ctx, requestedDevice: "ipad", provisioner: provisioner)
        }
        #expect(error?.code == .deviceUnknown)
        #expect(try ContextInfo.resolve(ctx: ctx, requestedDevice: nil, provisioner: provisioner).device == "iphone")
        #expect(try ContextInfo.resolve(ctx: ctx, requestedDevice: "old", provisioner: provisioner).device == "old")

        let noDefault = try context("""
        version: 1
        project: App.xcodeproj
        devices:
          iphone: { type: "iPhone 18 Pro" }
          old: { type: "iPhone 16" }
        """)
        #expect(try ContextInfo.resolve(ctx: noDefault, requestedDevice: nil, provisioner: provisioner).device == nil)
    }

    @Test func shutdownStopsThatDevicesRecordingFirst() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let sims = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        var ctx = try context()
        let phone = try await provisioner.boot("iphone", in: &ctx)
        let id = ProcessIdentity(pid: 4242, startTime: 1, arguments: ["simctl", "io", "recordVideo"])
        let detached = FakeDetachedProcesses(onStop: { _ in
            // Still up while it stops.
            #expect(sims.devices.first { $0.udid == phone.device.udid }?.state == "Booted")
        })
        detached.adopt(id)
        try Recordings.save(RecordingRecord(device: "iphone", udid: phone.device.udid, path: dir + "/r.mp4",
                                            log: dir + "/r.log", process: id, startedAt: Date()),
                            to: ctx.paths.recordingFile(device: "iphone"))
        let report = try await provisioner.shutdownReport(nil, in: ctx, detached: detached)
        #expect(detached.stops == [.init(pid: 4242, signal: SIGINT)])
        #expect(report.notes.count == 1 && report.text.contains("\nstopped the iphone recording after"))
    }

    /// A runner of the booted `iphone` clone, recorded as an earlier xcd would have, and the processes it runs among.
    func bootedWithARunner() async throws -> (WorktreeContext, FakeDetachedProcesses) {
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        var ctx = try context()
        let phone = try await provisioner.boot("iphone", in: &ctx)
        let id = ProcessIdentity(pid: 5151, startTime: 1, arguments: ["xcodebuild", "test-without-building"])
        let detached = FakeDetachedProcesses()
        detached.adopt(id)
        try Runners.save(RunnerRecord(device: "iphone", udid: phone.device.udid, process: id, token: "t", port: 1,
                                      runnerKey: "k", log: dir + "/l", readyFile: dir + "/r", startedAt: Date(),
                                      restarts: [], failed: false),
                         to: ctx.paths.runnerFile(device: "iphone"))
        return (ctx, detached)
    }

    @Test func shutdownNoLongerStopsRunners() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let (ctx, detached) = try await bootedWithARunner()
        let report = try await provisioner.shutdownReport(nil, in: ctx, detached: detached)
        #expect(detached.stops.isEmpty && report.notes.isEmpty && !report.text.contains("UI runner"))
        #expect(ctx.paths.runnerFiles.count == 1)
    }

    @Test func eraseNoLongerStopsRunners() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let (ctx, detached) = try await bootedWithARunner()
        let report = try await provisioner.eraseReport("iphone", in: ctx, detached: detached)
        #expect(detached.stops.isEmpty && report.notes.isEmpty && !report.text.contains("UI runner"))
        #expect(ctx.paths.runnerFiles.count == 1)
    }
}
