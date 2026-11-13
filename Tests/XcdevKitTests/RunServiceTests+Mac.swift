import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunServiceTests {
    /// Records a Mac build of `macProduct` so `launch`/`install` need no xcodebuild.
    func recordMacBuild(_ ctx: WorktreeContext) throws {
        let record = BuildRecord(scheme: "App", configuration: nil, product: Self.macProduct, finishedAt: Date())
        try AppStateStore.save(AppState(builds: ["mac": record]), ctx.paths)
    }

    @Test func macAppsLaunchFromDerivedDataWithNothingToInstall() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        try recordMacBuild(ctx)
        let polls = Counter()
        // Poll 1: stop a running copy (none). Poll 2: pids before `open`. Poll 3: the new process.
        fake.stub(["ps"]) { _ in
            ProcessOutput(stdout: polls.increment() > 2 ? "  77 /dd/Mac.app/Contents/MacOS/Mac\n" : "")
        }
        fake.stub(["open"])
        let install = try await service().install(device: "mac", in: &ctx)
        #expect(install.action == "nothing to install")
        let report = try await service().launch(device: "mac", options: LaunchOptions(), in: &ctx)
        #expect(report.pid == 77 && report.targetSummary == "mac (macOS)")
        #expect(report.note == "every worktree's build of this app has the bundle id dev.x.Mac, so they share its data "
                    + "on this Mac: its UserDefaults, its container (~/Library/Containers/dev.x.Mac) if it is "
                    + "sandboxed or its Application Support and Caches folders if not, its app group containers, "
                    + "and its keychain items; what a run in one worktree changes, a run in another sees")
        #expect(report.text.hasSuffix("\nnote: " + (report.note ?? "")))
        #expect(!fake.calls.contains { $0.argv[0] == "kill" })
    }

    /// Every ref is stale after a relaunch, so a Mac launch deletes the saved ones.
    @Test func aMacLaunchForgetsTheSavedRefs() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        try recordMacBuild(ctx)
        let file = MacRefStore.file(ctx.paths, device: "mac")
        try MacRefStore.save(MacRefs(refs: [:], lastRef: 3), to: file)
        let polls = Counter()
        fake.stub(["ps"]) { _ in
            ProcessOutput(stdout: polls.increment() > 2 ? "  77 /dd/Mac.app/Contents/MacOS/Mac\n" : "")
        }
        fake.stub(["open"])
        let svc = service()
        let app = try await svc.prepare("mac", boot: true, in: &ctx)
        _ = try await svc.begin(app, LaunchPlan(), in: &ctx)
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test func macRunStopsTheRunningCopyBeforeLaunching() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        try recordMacBuild(ctx)
        let exe = Self.macProduct.executablePath
        let killed = Counter()
        fake.stub(["kill"]) { _ in killed.increment(); return ProcessOutput() }
        fake.stub(["ps"]) { _ in
            // The old copy (50) runs until it is sent SIGTERM; then `open` starts 77.
            var out = killed.value == 0 ? "  50 \(exe)\n" : ""
            if fake.calls.contains(where: { $0.argv[0] == "open" }) { out += "  77 \(exe)\n" }
            return ProcessOutput(stdout: out)
        }
        fake.stub(["open"])
        let report = try await service().launch(device: "mac", options: LaunchOptions(), in: &ctx)
        #expect(report.pid == 77)
        let kill = try #require(fake.calls.firstIndex { $0.argv[0] == "kill" })
        let open = try #require(fake.calls.firstIndex { $0.argv[0] == "open" })
        #expect(fake.calls[kill].arguments == ["-TERM", "50"])
        #expect(kill < open)
    }

    @Test func aMacAppThatCrashesBeforeItIsSeenIsACrash() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        try recordMacBuild(ctx)
        fake.stub(["ps"])                                        // the app dies before `ps` sees it
        fake.stub(["open"]) { inv in
            try "Mac/MacApp.swift:9: Fatal error: crashed in init\n"
                .write(toFile: inv.arguments[4], atomically: true, encoding: .utf8)
            try FileManager.default.createDirectory(atPath: crashDir, withIntermediateDirectories: true)
            try Fixture.crashReport(in: nil)
                .write(toFile: crashDir + "/Mac-2026-09-30-195619.ips", atomically: true, encoding: .utf8)
            return ProcessOutput()
        }
        let report = try await service().launch(device: "mac", options: LaunchOptions(), in: &ctx)
        #expect(report.status == .crashed)
        #expect(report.failure?.code == .appCrashed)
        #expect(report.pid == 46606 && report.crash?.path == crashDir + "/Mac-2026-09-30-195619.ips")
        #expect(report.appOutput == ["Mac/MacApp.swift:9: Fatal error: crashed in init"])
        #expect(try AppStateStore.load(ctx.paths).lastLaunch?.pid == 46606)
    }

    /// A simulator's copy of the app can crash under the same name at the same moment. That is not this start's
    /// crash.
    @Test func aSimulatorsCrashIsNotTakenForTheMacAppsCrash() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        try recordMacBuild(ctx)
        fake.stub(["ps"])
        fake.stub(["open"]) { _ in
            try FileManager.default.createDirectory(atPath: crashDir, withIntermediateDirectories: true)
            try Fixture.string("crash-sim.ips")
                .write(toFile: crashDir + "/Mac-2026-09-30-195619.ips", atomically: true, encoding: .utf8)
            return ProcessOutput()
        }
        let error = await #expect(throws: XcdError.self) {
            try await service().launch(device: "mac", options: LaunchOptions(), in: &ctx)
        }
        #expect(error?.code == .subprocessFailed && error?.message == "Mac did not start within 5s")
    }

    @Test func aMacAppThatNeverStartsWithoutACrashReportFails() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        try recordMacBuild(ctx)
        fake.stub(["ps"])
        fake.stub(["open"])
        let error = await #expect(throws: XcdError.self) {
            try await service().launch(device: "mac", options: LaunchOptions(), in: &ctx)
        }
        #expect(error?.code == .subprocessFailed)
        #expect(error?.message == "Mac did not start within 5s")
        #expect(error?.next?.hasPrefix("read the app log: \(ctx.paths.logs)/") == true)
    }
}
