import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunServiceTests {
    static let suffixConfig = RunServiceTests.config.replacingOccurrences(
        of: "mac: { platform: macOS }", with: "mac: { platform: macOS, isolation: suffix }")

    /// A recorded Mac build of `dev.x.Mac` in this worktree's DerivedData, and a service whose isolation copies it
    /// (the real `ditto`, a stubbed `codesign`) and sees `apps` running. `hooks` runs the configured hooks.
    func isolatedService(_ ctx: WorktreeContext, apps: FakeRunningApps = FakeRunningApps(),
                         hooks: HookRunner? = nil) throws -> (RunService, AppProduct) {
        let built = try MacIsolationServiceTests.recordBuild(ctx)
        let isolation = try MacIsolationServiceTests.copying(built.path, on: fake, apps: apps)
        return (service(isolation: isolation, hooks: hooks), built)
    }

    /// Under `isolation: suffix` the launch starts this worktree's copy, and the record of the launch names the
    /// copy's id; the build record keeps the build. The copy is made in `begin`, after the own-copy
    /// terminate has looked for a running copy and before the launch.
    @Test func aSuffixLaunchStartsTheCopyAndNotesTheIsolation() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context(Self.suffixConfig)
        let (svc, built) = try isolatedService(ctx)
        let copy = ctx.paths.macCopies + "/Mac.app"
        let polls = Counter()
        // Poll 1: stop a running copy (none). Poll 2: pids before `open`. Poll 3: the new process, from the copy.
        fake.stub(["ps"]) { _ in
            ProcessOutput(stdout: polls.increment() > 2 ? "  77 \(copy)/Contents/MacOS/Mac\n" : "")
        }
        fake.stub(["open"])
        let report = try await svc.launch(device: "mac", options: LaunchOptions(), in: &ctx)
        #expect(report.pid == 77 && report.bundleId == "dev.x.Mac.xcd-feat"
                && report.note == "isolation: dev.x.Mac.xcd-feat")
        let open = try #require(fake.calls.first { $0.argv[0] == "open" })
        #expect(open.arguments.contains(copy) && !open.arguments.contains(built.path))
        // `ditto` runs for real and is not listed; `codesign` follows it, so it shows where the copy was made.
        let order = fake.calls.map { $0.argv[0] }.filter { ["ps", "codesign", "open"].contains($0) }
        #expect(order == ["ps", "codesign", "ps", "open", "ps"])
        let state = try AppStateStore.load(ctx.paths)
        #expect(state.lastLaunch?.bundleId == "dev.x.Mac.xcd-feat" && state.lastLaunch?.processName == "Mac")
        #expect(state.builds["mac"]?.product == built)
        #expect(FileManager.default.fileExists(atPath: copy + "/Contents/MacOS/Mac"))
    }

    /// Nothing is started when another worktree's copy of the app runs under `shared`: the guard comes after this
    /// worktree's own copy is stopped (none runs here) and before the launch. `install` is no launch.
    @Test func aSharedLaunchBlockedByAnotherWorktreeIsAppInUse() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        let apps = FakeRunningApps()
        apps.set([MacRunningCopy(pid: 300, executablePath: MacIsolationServiceTests.betaCopy)], for: "dev.x.Mac")
        let (svc, _) = try isolatedService(ctx, apps: apps)
        fake.stub(["ps"])                                   // this worktree's own copy is not running
        let error = await #expect(throws: XcdError.self) {
            try await svc.launch(device: "mac", options: LaunchOptions(), in: &ctx)
        }
        #expect(error?.code == .appInUse && error?.code.exitCode == 3)
        #expect(error?.message.hasPrefix("dev.x.Mac is already running from the worktree at "
                                         + "/Users/u/App.worktrees/beta (pid 300)") == true)
        #expect(!fake.calls.contains { ["kill", "open"].contains($0.argv[0]) } && apps.queries == ["dev.x.Mac"])
        #expect(try await svc.install(device: "mac", in: &ctx).action == "nothing to install")
        #expect(apps.queries == ["dev.x.Mac"])
    }

    /// The user's copy from /Applications and Xcode's own DerivedData keep running, this worktree's own
    /// copy is stopped and relaunched as today.
    @Test func aSharedLaunchStopsItsOwnCopyAndIgnoresTheUsers() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        let apps = FakeRunningApps()
        let (svc, built) = try isolatedService(ctx, apps: apps)
        let exe = built.executablePath
        let xcode = NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData/Mac-abc/Build/Products/Debug"
            + "/Mac.app/Contents/MacOS/Mac"
        apps.set([
            MacRunningCopy(pid: 40, executablePath: "/Applications/Mac.app/Contents/MacOS/Mac"),
            MacRunningCopy(pid: 45, executablePath: xcode), MacRunningCopy(pid: 50, executablePath: exe),
        ], for: "dev.x.Mac")
        let killed = Counter()
        fake.stub(["kill"]) { _ in killed.increment(); return ProcessOutput() }
        fake.stub(["ps"]) { _ in
            // This worktree's copy (50) runs until it is sent SIGTERM; then `open` starts 77.
            var out = killed.value == 0 ? "  50 \(exe)\n" : ""
            if fake.calls.contains(where: { $0.argv[0] == "open" }) { out += "  77 \(exe)\n" }
            return ProcessOutput(stdout: out)
        }
        fake.stub(["open"])
        let report = try await svc.launch(device: "mac", options: LaunchOptions(), in: &ctx)
        #expect(report.pid == 77 && report.note == RunReport.sharedData(of: "dev.x.Mac")
                && apps.queries == ["dev.x.Mac"])
        #expect(fake.calls.filter { $0.argv[0] == "kill" }.map(\.arguments) == [["-TERM", "50"]])
    }

    /// `terminate` and `install` use the copy's identity, and neither makes the copy: only `begin` does.
    @Test func terminateTargetsTheCopyAndInstallNeverCopiesUnderSuffix() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context(Self.suffixConfig)
        let (svc, _) = try isolatedService(ctx)
        let copyExe = ctx.paths.macCopies + "/Mac.app/Contents/MacOS/Mac"
        let killed = Counter()
        fake.stub(["kill"]) { _ in killed.increment(); return ProcessOutput() }
        fake.stub(["ps"]) { _ in ProcessOutput(stdout: killed.value == 0 ? "  60 \(copyExe)\n" : "") }
        #expect(try await svc.terminate(device: "mac", in: &ctx).text == "terminated dev.x.Mac.xcd-feat  device=mac")
        #expect(fake.calls.filter { $0.argv[0] == "kill" }.map(\.arguments) == [["-TERM", "60"]])
        let install = try await svc.install(device: "mac", in: &ctx)
        #expect(install.bundleId == "dev.x.Mac.xcd-feat" && install.action == "nothing to install")
        #expect(install.note
                == "macOS apps run from this worktree (its DerivedData, or .xcdev/mac under isolation: suffix)")
        #expect(!FileManager.default.fileExists(atPath: ctx.paths.macCopies)
                && !fake.calls.contains { $0.argv[0] == "codesign" })
    }

    /// A switch from `suffix` to `shared` while the copy runs leaves its process up: a shared launch stops it with
    /// the build's, since both lie under this worktree, before it starts the build.
    @Test func aSharedLaunchAlsoStopsTheCopyLeftRunningFromSuffix() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context()
        let (svc, built) = try isolatedService(ctx)
        let copyExe = ctx.paths.macCopies + "/Mac.app/Contents/MacOS/Mac"
        let killed = Counter()
        fake.stub(["kill"]) { _ in killed.increment(); return ProcessOutput() }
        fake.stub(["ps"]) { _ in
            // The copy (60) runs until it is sent SIGTERM; then `open` starts 77 from the build.
            var out = killed.value == 0 ? "  60 \(copyExe)\n" : ""
            if fake.calls.contains(where: { $0.argv[0] == "open" }) { out += "  77 \(built.executablePath)\n" }
            return ProcessOutput(stdout: out)
        }
        fake.stub(["open"])
        let report = try await svc.launch(device: "mac", options: LaunchOptions(), in: &ctx)
        #expect(report.pid == 77 && report.bundleId == "dev.x.Mac")
        let kill = try #require(fake.calls.firstIndex { $0.argv[0] == "kill" })
        let open = try #require(fake.calls.firstIndex { $0.argv[0] == "open" })
        #expect(fake.calls[kill].arguments == ["-TERM", "60"] && kill < open
                && fake.calls[open].arguments.contains(built.path))
    }

    /// A switch from `shared` to `suffix` while the build runs leaves its process up: `terminate` stops it with the
    /// copy's, from one look at the process list, and its note names it.
    @Test func terminateUnderSuffixAlsoStopsTheBuildLeftRunningFromShared() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try context(Self.suffixConfig)
        let (svc, built) = try isolatedService(ctx)
        let copyExe = ctx.paths.macCopies + "/Mac.app/Contents/MacOS/Mac"
        let killed = Counter()
        fake.stub(["kill"]) { _ in killed.increment(); return ProcessOutput() }
        fake.stub(["ps"]) { _ in
            ProcessOutput(stdout: killed.value == 0 ? "  50 \(built.executablePath)\n  60 \(copyExe)\n" : "")
        }
        let report = try await svc.terminate(device: "mac", in: &ctx)
        #expect(report.text == "terminated dev.x.Mac.xcd-feat  device=mac\n"
                    + "note: stopped dev.x.Mac at \(built.path), started under the device's other isolation mode")
        #expect(fake.calls.filter { $0.argv[0] == "kill" }.map(\.arguments) == [["-TERM", "50"], ["-TERM", "60"]])
        #expect(fake.calls.filter { $0.argv[0] == "ps" }.count == 1)
    }

    /// The post-launch hook acts on the app xcd just started: under `isolation: suffix` this worktree's copy, so a
    /// hook that writes the app's defaults or opens it never reaches the build every shared launch runs; under
    /// `shared`, the build itself.
    @Test(arguments: ["suffix", "shared"])
    func theHookSeesTheIdentityOfTheProductThatRuns(isolation: String) async throws {
        defer { worktree.remove() }
        _ = try setUp()
        let config = isolation == "suffix" ? Self.suffixConfig : Self.config
        var ctx = try context(config + "\nhooks:\n  post-launch: ./grant.sh")
        let (svc, built) = try isolatedService(ctx, hooks: HookRunner(runner: fake))
        let (id, path) = isolation == "suffix" ? ("dev.x.Mac.xcd-feat", ctx.paths.macCopies + "/Mac.app")
                                               : ("dev.x.Mac", built.path)
        fake.stub(["ps"]) { _ in
            let opened = fake.calls.contains { $0.argv[0] == "open" }
            return ProcessOutput(stdout: opened ? "  77 \(path)/Contents/MacOS/Mac\n" : "")
        }
        fake.stub(["open"])
        fake.stub(["sh"])                                                   // the hook
        #expect(try await svc.launch(device: "mac", options: LaunchOptions(), in: &ctx).bundleId == id)
        let hook = try #require(fake.calls.last { $0.argv[0] == "sh" })
        #expect(hook.environment["XCD_HOOK"] == "post-launch")
        #expect(hook.environment["XCD_BUNDLE_ID"] == id && hook.environment["XCD_APP_PATH"] == path)
    }
}
