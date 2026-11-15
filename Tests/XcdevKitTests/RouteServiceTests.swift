import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd open` against a fake simulator: which simctl commands run, in which order, and what is reported.
@Suite struct RouteServiceTests {
    let worktree = FakeWorktree(prefix: "xcd open")
    var fake: FakeProcessRunner { worktree.runner }
    var crashDir: String { worktree.root + "/DiagnosticReports" }
    /// The pids `ps` lists for the installed app.
    let running = Shared<[Int32]>([])
    /// The service's clock. It stands still unless a test moves it.
    let clock = Shared(Date(timeIntervalSince1970: 1_790_040_000))
    static let container = "/sims/U1/data/Containers/Bundle/Application/AB12/SampleApp.app"
    static let config = """
    version: 1
    project: App.xcodeproj
    defaultDevice: iphone
    devices:
      iphone: { type: "iPhone 18 Pro" }
      mac: { platform: macOS }
    presets:
      fresh: { args: ["-reset"], env: { MODE: fresh } }
      other: { args: ["-other"] }
    deeplinks:
      vars:
        base: "sampleapp://sample"
      routes:
        item:
          description: "Show one item"
          url: "{base}/item?id={id}"
          params: { id: {} }
        checked:
          description: "Show one item and check it"
          url: "{base}/item?id={id}"
          expect: "label~{id}"
          params: { id: {} }
        welcome:
          description: "The welcome screen of a fresh install"
          url: "{base}/welcome"
          preset: fresh
        web:
          description: "A web link"
          url: "https://example.com/item"
        article:
          description: "A web link with a check"
          url: "https://example.com/article"
          expect: "id:article"
        tour:
          description: "Start the tour"
          launch: { args: ["-tour"] }
          expect: "id:tour"
        start:
          description: "Start at a step"
          launch: { args: ["-startRoute", "onboarding/{step}"], env: { STEP: "{step}" } }
          preset: fresh
          params: { step: { default: 1 } }
        seeded:
          description: "Seed and open"
          run: ./seed.sh
    """

    func context(hooks: String = "") throws -> WorktreeContext {
        try worktree.context(Self.config + hooks, container: "App.xcodeproj")
    }

    /// A service on the fake simulator. `arrival` answers the looks a route's `expect` asks for: by default the
    /// element is found.
    func service(_ probe: FakeProbe = FakeProbe(), hooks: HookRunner? = nil, arrival: FakeArrival = FakeArrival(),
                 progress: @escaping @Sendable (String) -> Void = { _ in /* progress is not looked at */ })
        -> RouteService {
        let builds = BuildService(runner: fake, provisioner: worktree.provisioner, progress: progress,
                                  now: { [clock] in clock.value }, hooks: hooks)
        let watcher = CrashWatcher(probe: probe, locator: CrashReportLocator(directory: crashDir), sleep: Instant.sleep)
        return RouteService(apps: RunService(builds: builds, watcher: watcher, sleep: Instant.sleep), arrival: arrival)
    }

    /// A built, installed app on a fake simulator. `pids` are its running processes; a launch replaces them with
    /// 4242.
    func setUp(_ ctx: WorktreeContext, pids: [Int32] = [], product: AppProduct? = nil) throws {
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        let app = product ?? AppProduct(path: "/dd/SampleApp.app", bundleId: "dev.xcdev.SampleApp",
                                        executableName: "SampleApp", platform: "iphonesimulator")
        let record = BuildRecord(scheme: "App", configuration: nil, product: app, finishedAt: Date())
        try AppStateStore.save(AppState(builds: ["iphone": record]), ctx.paths)
        running.set(pids)
        fake.stub(["xcrun", "simctl", "get_app_container"], stdout: Self.container + "\n")
        fake.stub(["ps"]) { [running] _ in
            ProcessOutput(stdout: running.value.map { "  \($0) \(Self.container)/SampleApp\n" }.joined())
        }
        fake.stub(["xcrun", "simctl", "spawn"])
        fake.stub(["xcrun", "simctl", "openurl"])
        fake.stub(["xcrun", "simctl", "terminate"]) { [running] _ in
            running.set([])
            return ProcessOutput()
        }
        fake.stub(["xcrun", "simctl", "launch"]) { [running] inv in
            try "SampleApp launched\n".write(toFile: String(inv.arguments[3].dropFirst("--stdout=".count)),
                                             atomically: true, encoding: .utf8)
            running.set([4242])
            return ProcessOutput(stdout: "dev.xcdev.SampleApp: 4242\n")
        }
    }

    /// The simctl subcommands that changed the app, in order. Booting the clone, looking for the app, and turning
    /// on accessibility are left out.
    var steps: [String] {
        fake.calls.filter { $0.argv.starts(with: ["xcrun", "simctl"]) }
            .filter { !$0.arguments.contains("com.apple.Accessibility") }.map { $0.arguments[1] }
            .filter { ["launch", "terminate", "spawn", "openurl", "install"].contains($0) }
    }

    /// The simulator the recorded crash report came from: none of these tests' own.
    static let otherSimulator = "C268DCFB-3E56-4C43-8947-B25ED3833F7E"

    /// Writes a crash report for SampleApp, dated at the service's clock, and returns its path. It is the recorded
    /// report of process `pid` on simulator `udid`; a later `stamp` makes it the newer file.
    func writeCrashReport(pid: Int32 = 46606, udid: String = otherSimulator,
                          stamp: String = "2026-09-30-195619") throws -> String {
        try FileManager.default.createDirectory(atPath: crashDir, withIntermediateDirectories: true)
        let ips = crashDir + "/SampleApp-\(stamp).ips"
        let text = Fixture.string("crash-sim.ips").replacingOccurrences(of: Self.otherSimulator, with: udid)
            .replacingOccurrences(of: "\"pid\" : 46606,", with: "\"pid\" : \(pid),")
        try text.write(toFile: ips, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_790_040_000)],
                                              ofItemAtPath: ips)
        return ips
    }

    /// The UDID of this worktree's simulator, cloned now instead of by the first command.
    func clone(_ ctx: inout WorktreeContext) async throws -> String {
        try await worktree.provisioner.ensure("iphone", in: &ctx).udid
    }

    func call(_ subcommand: String) -> Invocation? { fake.calls.last { $0.arguments.dropFirst().first == subcommand } }

    func item(_ id: String = "42") -> OpenRequest { .route(name: "item", values: ["id": id]) }

    @Test func aLinkGoesToTheAppThatIsAlreadyRunning() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [500])
        let said = Shared<[String]>([])
        let report = try await service(progress: { line in said.change { $0.append(line) } })
            .open(item(), OpenOptions(), in: &ctx)
        #expect(steps == ["spawn", "openurl"])                              // approved, then sent; never relaunched
        #expect(call("spawn")?.arguments.suffix(3)
                == ["com.apple.CoreSimulator.CoreSimulatorBridge-->sampleapp", "-string", "dev.xcdev.SampleApp"])
        #expect(call("openurl")?.arguments.last == "sampleapp://sample/item?id=42")
        #expect(report.app == OpenReport.App(state: .running, pid: 500, bundleId: "dev.xcdev.SampleApp", log: nil))
        #expect(report.failure == nil && report.check == nil)
        #expect(report.text == "opened item  device=iphone (iPhone 18 Pro, iOS 27.0)  app=running  pid=500\n"
                + "url: sampleapp://sample/item?id=42")
        #expect(report.device == "iphone" && report.deviceSummary == "iphone (iPhone 18 Pro, iOS 27.0)")
        #expect(said.value == ["delivered to dev.xcdev.SampleApp (pid 500); watching 2.0s for a crash"])
        #expect(try AppStateStore.load(ctx.paths).lastLaunch == nil)  // xcd did not start it, so nothing is recorded
        #expect(report.linkSent == true)
    }

    /// The copy xcd started can be gone before its link goes out. A link would then start the app a second time,
    /// and its crash would be reported as one that followed the link.
    @Test func anAppThatDiesWhileStartingIsNotSentTheLink() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let report = try await service(FakeProbe(runningChecks: 0)).open(item(), OpenOptions(), in: &ctx)
        #expect(steps == ["launch"])                                        // no approval, and no link
        #expect(report.linkSent == false && report.app?.state == .started && report.app?.pid == 4242)
        #expect(report.failure?.code == .appCrashed)
        #expect(report.failure?.message
                == "xcd started the app, and it exited 0.0s later without a crash report, before the link was sent")
        #expect(report.appOutput == ["SampleApp launched"])
    }

    /// A failure after xcd started the app says so: the device changed, and the link did not go out.
    @Test func aFailedSendSaysTheAppWasStartedFirst() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        fake.stub(["xcrun", "simctl", "openurl"], exitCode: 1, stderr: "Simulator device failed to open the URL.")
        let svc = service()
        let error = await #expect(throws: XcdError.self) { _ = try await svc.open(item(), OpenOptions(), in: &ctx) }
        #expect(error?.code == .simulatorFailed
                && error?.message == "the simulator could not open sampleapp://sample/item?id=42")
        #expect(error?.details.last
                == "xcd had started the app (pid 4242) before this failed, and the link was not sent")
        #expect(steps == ["launch", "spawn", "openurl"])
    }

    /// The copy xcd started earlier has a log; a link sent to it names that log.
    @Test func aLinkToTheCopyXcdStartedNamesItsLog() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let svc = service()
        let first = try await svc.open(item("1"), OpenOptions(), in: &ctx)
        let second = try await svc.open(item("2"), OpenOptions(), in: &ctx)
        #expect(first.app?.state == .started && second.app?.state == .running && second.app?.pid == 4242)
        #expect(second.app?.log == first.app?.log && second.app?.log != nil)
    }

    @Test func anAppThatIsNotRunningIsStartedThenSentTheLink() async throws {
        defer { worktree.remove() }
        var ctx = try context(hooks: "\nhooks:\n  post-launch: ./grant.sh\n")
        try setUp(ctx)
        fake.stub(["sh"])
        let said = Shared<[String]>([])
        let report = try await service(hooks: HookRunner(runner: fake),
                                       progress: { line in said.change { $0.append(line) } })
            .open(item(), OpenOptions(), in: &ctx)
        #expect(steps == ["launch", "spawn", "openurl"])
        let launch = try #require(fake.calls.firstIndex { $0.arguments.starts(with: ["simctl", "launch"]) })
        let hook = try #require(fake.calls.firstIndex { $0.argv == ["sh", "-c", "./grant.sh"] })
        let link = try #require(fake.calls.firstIndex { $0.arguments.starts(with: ["simctl", "openurl"]) })
        #expect(launch < hook && hook < link)                               // launch, hook, link
        #expect(Array(try #require(call("launch")).arguments.suffix(2))
                == [try #require(ctx.state.devices["iphone"]?.udid), "dev.xcdev.SampleApp"])
        #expect(report.app?.state == .started && report.app?.pid == 4242)
        let log = try #require(report.app?.log)
        #expect(log.hasPrefix(ctx.paths.logs + "/") && log.hasSuffix("-app.log"))
        #expect(said.value.last == "delivered to dev.xcdev.SampleApp (pid 4242); watching 5.0s for a crash")
        let record = try #require(try AppStateStore.load(ctx.paths).lastLaunch)
        #expect(record.pid == 4242 && record.appLog == log && record.target == "iphone")
    }

    @Test func aCrashAfterTheLinkIsAFailureWithTheReport() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [46606])
        let ips = try writeCrashReport()
        let report = try await service(FakeProbe(runningChecks: 2)).open(item(), OpenOptions(), in: &ctx)
        #expect(report.failure?.code == .appCrashed)
        #expect(report.failure?.message == "the link was sent, and the app crashed 0.5s later")
        #expect(report.crash?.path == ips && report.exitedAfter == 0.5 && report.appOutput == nil)
        #expect(report.text.contains("\napp crashed 0.5s later\ncrash: EXC_BREAKPOINT (SIGTRAP), Trace/BPT trap: 5\n"))
        #expect(Renderer.report(report, command: "open", format: .text)
                    .hasSuffix("\nnext: fix the crash (see the frames and report above), then run `xcd open` again"))
    }

    @Test func theListComesFromTheConfig() throws {
        defer { worktree.remove() }
        let report = service().list(in: try context())
        #expect(report.routes.map(\.name)
                == ["article", "checked", "item", "seeded", "start", "tour", "web", "welcome"])
        #expect(report.worktree == "feat")
    }
}
