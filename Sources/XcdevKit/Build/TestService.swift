import Foundation

public struct TestOptions: Sendable {
    public var device: String?
    public var scheme: String?
    public var configuration: String?
    /// `-only-testing` identifiers, e.g. "AppTests/LoginTests/testValid" or "AppTests/works()".
    public var only: [String]
    public var skip: [String]
    public var timeout: Duration
    /// List every warning xcd knows, not only those in the files the change touched.
    public var showWarnings: Bool

    public init(device: String? = nil, scheme: String? = nil, configuration: String? = nil, only: [String] = [],
                skip: [String] = [], timeout: Duration = .seconds(3600), showWarnings: Bool = false) {
        self.device = device
        self.scheme = scheme
        self.configuration = configuration
        self.only = only
        self.skip = skip
        self.timeout = timeout
        self.showWarnings = showWarnings
    }
}

public struct TestService: Sendable {
    public let builds: BuildService
    /// Stops the companion that the project's own UI tests would fight over the device. Nil never stops one.
    let companions: CompanionSupervisor?

    init(builds: BuildService, companions: CompanionSupervisor? = nil) {
        self.builds = builds
        self.companions = companions
    }

    public func test(_ options: TestOptions, in ctx: inout WorktreeContext) async throws -> TestReport {
        try await builds.runPreBuild(device: options.device, in: &ctx)
        let plan = try await builds.plan(device: options.device, scheme: options.scheme, role: .test, in: &ctx)
        try await refuseALockedPhone(plan)
        let stopped = await stopCompanion(for: plan, options, in: ctx)
        let run = try await runTests(plan, options, in: ctx)
        let results = await testResults(bundle: run.bundle, xcode: plan.xcode, root: ctx.location.worktreeRoot)
        let verdict = Self.verdict(run, results)
        var report = TestReport(outcome: verdict.outcome, scheme: plan.scheme, target: plan.target.name,
                                targetSummary: plan.target.summary,
                                seconds: builds.now().timeIntervalSince(run.started),
                                counts: results?.counts
                                    ?? TestCounts(total: 0, passed: 0, failed: 0, skipped: 0, expectedFailures: 0),
                                failures: results?.failures ?? [], buildErrors: verdict.buildErrors,
                                filtered: !options.only.isEmpty || !options.skip.isEmpty,
                                exampleFilter: options.only.first, resultBundle: run.resultBundle, log: run.log,
                                logTail: verdict.logTail, worktree: ctx.state.name)
        report.xcodebuildCrashed = verdict.crashed ? true : nil
        report.notes = stopped.map {
            "\($0) first: these tests may drive the UI themselves; the next `xcd ui` command starts it again"
        } + SetupNotes.build(in: ctx.location.worktreeRoot)
        let known = await WarningKeeper(runner: builds.runner).keep(run, of: plan,
                                                                    configuration: options.configuration,
                                                                    byBuild: false, in: ctx)
        report.show(known, all: options.showWarnings)
        return report
    }

    /// A locked phone can't run tests, and xcodebuild would wait a long time to say so. A phone devicectl can't find
    /// is refused here too.
    func refuseALockedPhone(_ plan: BuildPlan) async throws {
        guard let udid = plan.target.phoneUDID else { return }
        let devicectl = DevicectlClient(runner: builds.runner, developerDir: plan.xcode.developerDir)
        guard try await devicectl.isLocked(udid: udid) else { return }
        let name = plan.target.name
        throw XcdError(.deviceUnavailable, "phone '\(name)' is locked",
                       next: "unlock the phone, then run `xcd test --device \(name)` again")
    }

    /// Runs xcodebuild. It boots the clone itself, so the clone's idle session begins first: the lease is written and
    /// held for the whole run, and the watchdog started, so a run that is interrupted, times out, or is killed still
    /// leaves the clone watched. Until xcodebuild boots it, the watchdog waits while this command holds the lease.
    func runTests(_ plan: BuildPlan, _ options: TestOptions,
                  in ctx: WorktreeContext) async throws -> BuildService.ResultBundleRun {
        if let name = plan.target.configDevice, let device = plan.target.device {
            await builds.provisioner.leased(name, device, in: ctx)
        }
        let paths = ctx.paths
        let step = BuildStep(kind: "test", progress: "testing \(plan.scheme) on \(plan.target.summary)",
                             timeout: options.timeout)
        return try await builds.runWithResultBundle(plan, step, paths: paths) { bundle in
            XcodebuildRequest(actions: [.test], container: plan.container, scheme: plan.scheme,
                              destination: plan.target.destination, configuration: options.configuration,
                              paths: paths, resultBundle: bundle, onlyTesting: options.only, skipTesting: options.skip)
        }
    }

    /// Stops this device's idb companion when the run includes UI tests, or xcd can't tell: the project's UI tests and
    /// the companion would both drive the device. A run of unit tests leaves it alone. Leftover runners and agents are
    /// not this command's: the next companion start and `ui stop` retire them.
    func stopCompanion(for plan: BuildPlan, _ options: TestOptions, in ctx: WorktreeContext) async -> [String] {
        guard let companions, let device = plan.target.configDevice, let udid = plan.target.device?.udid,
              UITestBundles.included(scheme: plan.scheme, container: plan.container, only: options.only,
                                     skip: options.skip) != false,
              await companions.stop(udid: udid) == CompanionSupervisor.stoppedNote
        else { return [] }
        return ["stopped idb's companion for \(device)"]
    }

    /// What a finished xcodebuild run amounts to.
    struct Verdict {
        var outcome: TestReport.Outcome
        var buildErrors: [Diagnostic] = []
        /// The log's last lines, when xcodebuild failed without reporting an error.
        var logTail: [String]?
        /// xcodebuild itself crashed, and no test had failed.
        var crashed = false
    }

    static func verdict(_ run: BuildService.ResultBundleRun, _ results: TestResults?) -> Verdict {
        let buildErrors = run.buildResults?.errors ?? []
        if !buildErrors.isEmpty { return Verdict(outcome: .buildFailed, buildErrors: buildErrors) }
        let crashed = run.output.exitCode == BuildService.abortedExitCode
        if let results, results.counts.total > 0 {
            guard !run.output.succeeded, results.counts.failed == 0, results.failures.isEmpty else {
                return Verdict(outcome: results.counts.failed > 0 || !run.output.succeeded ? .failed : .passed)
            }
            // The tests ran and none failed, yet xcodebuild failed (e.g. the test host crashed): say why.
            let (errors, tail) = BuildService.fallbackErrors(logFile: run.log, exitCode: run.output.exitCode)
            return Verdict(outcome: .failed, buildErrors: errors, logTail: tail, crashed: crashed)
        }
        guard !run.output.succeeded else { return Verdict(outcome: .noTests) }
        // The build succeeded yet no test ran (e.g. the test host crashed at launch): not a build failure. Nor is
        // xcodebuild crashing before it wrote its results.
        let (errors, tail) = BuildService.fallbackErrors(logFile: run.log, exitCode: run.output.exitCode)
        let built = crashed || run.buildResults?.succeeded == true
        return Verdict(outcome: built ? .failed : .buildFailed, buildErrors: errors, logTail: tail, crashed: crashed)
    }

    /// nil when the bundle is missing or has no readable summary. A failure Xcode names by its file alone is looked
    /// up among the files git knows under `root`.
    private func testResults(bundle: String, xcode: XcodeInstall, root: String) async -> TestResults? {
        guard FileManager.default.fileExists(atPath: bundle) else { return nil }
        func get(_ kind: String) async -> Data? {
            let invocation = Invocation.xcrun(["xcresulttool", "get", "test-results", kind, "--path", bundle],
                                              developerDir: xcode.developerDir)
            guard let out = try? await builds.runner.run(invocation), out.succeeded else { return nil }
            return out.stdout
        }
        guard let summary = await get("summary"),
              let results = try? TestResults.parse(summary: summary, tests: await get("tests")) else { return nil }
        guard results.needsPlacing,
              let files = try? await ChangeFinder(runner: builds.runner).knownPaths(in: root) else { return results }
        return results.placing(files, under: root)
    }
}
