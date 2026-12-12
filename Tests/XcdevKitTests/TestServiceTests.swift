import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct TestServiceTests {
    let worktree = FakeWorktree(prefix: "xcd test")
    var fake: FakeProcessRunner { worktree.runner }
    static let passingSummary = #"{"result":"Passed","totalTestCount":3,"passedTests":3,"failedTests":0,"#
        + #""skippedTests":0,"expectedFailures":0,"testFailures":[]}"#
    static let succeededBuild = #"{"status":"succeeded","errors":[],"warnings":[]}"#
    static let runnerExitedLog = "Testing started\n"
        + "xcodebuild: error: The test runner exited with code -1 before finishing.\n** TEST FAILED **\n"

    func run(_ outcome: FakeXcodebuild.Outcome, _ options: TestOptions = TestOptions(),
             config: String = BuildServiceTests.config) async throws -> (TestReport, FakeXcodebuild) {
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        let xcodebuild = FakeXcodebuild(runner: fake)
        xcodebuild.onRun(outcome)
        var ctx = try worktree.context(config, container: "App.xcodeproj")
        let builds = BuildService(runner: fake, provisioner: worktree.provisioner,
                                  now: { Date(timeIntervalSince1970: 1_790_040_000) })
        return (try await TestService(builds: builds).test(options, in: &ctx), xcodebuild)
    }

    @Test func failingTestsAreReportedWithARerunCommand() async throws {
        defer { worktree.remove() }
        let (report, xcodebuild) = try await run(.init(exitCode: 65, log: "** TEST FAILED **\n",
                                                       buildResults: Self.succeededBuild,
                                                       testSummary: Fixture.string("test-results-summary-failed.json"),
                                                       testTree: Fixture.string("test-results-tests-failed.json")))
        #expect(report.outcome == .failed)
        #expect(report.counts.failed == 1 && report.counts.passed == 2 && report.counts.skipped == 1)
        #expect(report.failure?.code == .testFailed)
        #expect(report.failure?.message == "1 test failed")
        #expect(report.failure?.next
                == "fix the failing tests, then re-run them with `xcd test --only 'SampleAppTests/failsOnPurpose()'`")
        let args = try #require(xcodebuild.runs.first).arguments
        #expect(args.starts(with: ["xcodebuild", "test"]))
        #expect(args.contains("AppTests"))                         // schemes.test
        #expect(report.text.hasPrefix("tests failed  scheme=AppTests device=iphone (iPhone 18 Pro, iOS 27.0)  0.0s\n"
                                      + "passed=2 failed=1 skipped=1\n"
                                      + "/Users/dev/My Apps/SampleApp/SampleAppTests/SampleAppTests.swift:9: error: "
                                      + "SampleAppTests/failsOnPurpose(): Expectation failed"))
        #expect(!fake.commandLines.contains { $0.contains("ls-files") })    // every failure had its path already
    }

    /// Xcode 26.2's results, as GitHub's runner printed them: the failure names its file without the folder.
    @Test func aFailureNamedByItsFileAloneIsPlacedInTheWorktree() async throws {
        defer { worktree.remove() }
        fake.stub(["git", "-C", worktree.root, "ls-files"],
                  stdout: "SampleApp/App.swift\0SampleAppTests/SampleAppTests.swift\0"
                      + "SampleAppTests/LegacyTests.swift\0")
        let (report, _) = try await run(.init(exitCode: 65, log: "** TEST FAILED **\n",
                                              buildResults: Self.succeededBuild,
                                              testSummary: Fixture.string("test-results-summary-failed.json"),
                                              testTree: Fixture.string("test-results-tests-failed-xcode26.json")))
        #expect(report.failures == [
            TestFailure(test: "SampleAppTests/failsOnPurpose()",
                        message: "Expectation failed: (1 + 1 → 2) == 3: failing on purpose",
                        file: worktree.root + "/SampleAppTests/SampleAppTests.swift", line: 9),
        ])
    }

    /// Where git can't list the files, the failure keeps the name Xcode gave it.
    @Test func aFailureKeepsItsBareFileNameWhenGitCantListTheFiles() async throws {
        defer { worktree.remove() }
        fake.stub(["git", "-C", worktree.root, "ls-files"], exitCode: 128, stderr: "fatal: not a git repository")
        let (report, _) = try await run(.init(exitCode: 65, log: "** TEST FAILED **\n",
                                              buildResults: Self.succeededBuild,
                                              testSummary: Fixture.string("test-results-summary-failed.json"),
                                              testTree: Fixture.string("test-results-tests-failed-xcode26.json")))
        #expect(report.failures.map(\.file) == ["SampleAppTests.swift"] && report.failures.map(\.line) == [9])
    }

    @Test func filtersArePassedAndAPassingRunSucceeds() async throws {
        defer { worktree.remove() }
        let (report, xcodebuild) = try await run(.init(testSummary: Self.passingSummary),
                                                 TestOptions(only: ["AppTests/works()"], skip: ["AppTests/Slow"]))
        #expect(report.outcome == .passed && report.failure == nil)
        let args = try #require(xcodebuild.runs.first).arguments
        #expect(args.contains("-only-testing:AppTests/works()") && args.contains("-skip-testing:AppTests/Slow"))
        #expect(report.text.contains("\npassed=3 failed=0 skipped=0\n"))
    }

    @Test func aFilterThatMatchesNothingIsNotAPass() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(log: "** TEST SUCCEEDED **\n",
                                              testSummary: Fixture.string("test-results-summary-empty.json")),
                                        TestOptions(only: ["AppTests/works"]))
        #expect(report.outcome == .noTests)
        #expect(report.failure?.code == .testFailed)
        #expect(report.failure?.message == "no tests ran")
        #expect(report.failure?.next == "check the --only/--skip identifiers; "
                + "Swift Testing names need parentheses, e.g. `AppTests/works()`")
        #expect(report.text.hasPrefix("no tests ran  scheme=AppTests"))
    }

    @Test func compileErrorsInTestsAreBuildFailures() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 65, buildResults: Fixture.string("build-results-failed.json"),
                                              testSummary: Fixture.string("test-results-summary-empty.json")))
        #expect(report.outcome == .buildFailed)
        #expect(report.buildErrors.count == 2)
        #expect(report.failure?.code == .buildFailed)
        #expect(report.failure?.next == "fix the errors and re-run `xcd test`")
    }

    @Test func aTestRunSkipsMacroValidationWhenTheConfigSaysSo() async throws {
        defer { worktree.remove() }
        let (_, xcodebuild) = try await run(.init(testSummary: Self.passingSummary),
                                            config: BuildServiceTests.config + "\nbuild: { skipMacroValidation: true }")
        #expect(try #require(xcodebuild.runs.first).arguments.contains("-skipMacroValidation"))
    }

    @Test func aMacroAwaitingApprovalStopsTheTestsWithTheApprovalAdvice() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 65,
                                              buildResults: Fixture.string("build-results-macro-unapproved.json"),
                                              testSummary: Fixture.string("test-results-summary-empty.json")))
        #expect(report.outcome == .buildFailed)
        #expect(report.failure?.next == Diagnostic.next(after: report.buildErrors, rerun: "xcd test"))
        #expect(report.failure?.next?.contains("`build: { skipMacroValidation: true }`") == true)
    }

    @Test func unknownTestTargetPassesTheXcodebuildErrorThrough() async throws {
        defer { worktree.remove() }
        let log = "xcodebuild: error: Failed to build project App with scheme AppTests.: Tests in the target “Nope” "
            + "can’t be run because “Nope” isn’t a member of the specified test plan or scheme.\n"
        let (report, _) = try await run(.init(exitCode: 70, log: log), TestOptions(only: ["Nope"]))
        #expect(report.outcome == .buildFailed)
        #expect(report.buildErrors.first?.message
                .hasPrefix("Failed to build project App with scheme AppTests.: Tests in the target “Nope”") == true)
    }

    @Test func aFailedRunWithoutFailingTestsShowsXcodebuildsErrors() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 65, log: Self.runnerExitedLog,
                                              buildResults: Self.succeededBuild,
                                              testSummary: Self.passingSummary))
        #expect(report.outcome == .failed)
        #expect(report.failure?.code == .testFailed)
        #expect(report.failure?.message == "the test run failed without a failing test")
        #expect(report.failure?.next == "read the errors above and the log, then re-run `xcd test`")
        #expect(report.buildErrors.map(\.message) == ["The test runner exited with code -1 before finishing."])
        #expect(report.logTail == nil)
        #expect(report.text.contains("\npassed=3 failed=0 skipped=0\n"
                                     + "error: The test runner exited with code -1 before finishing.\n"))
    }

    @Test func aBuiltRunThatRanNoTestsIsATestFailureNotABuildFailure() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 65, log: Self.runnerExitedLog,
                                              buildResults: Self.succeededBuild,
                                              testSummary: Fixture.string("test-results-summary-empty.json")))
        #expect(report.outcome == .failed)
        #expect(report.failure?.code == .testFailed)
        #expect(report.failure?.message == "the test run failed without a failing test")
        #expect(report.buildErrors.map(\.message) == ["The test runner exited with code -1 before finishing."])
    }

    @Test func aFailedRunWithoutFailingTestsOrErrorsShowsTheLogTail() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 65,
                                              log: "Testing started\nRestarting after unexpected exit\n"
                                                  + "** TEST FAILED **\n",
                                              testSummary: Self.passingSummary))
        #expect(report.outcome == .failed)
        #expect(report.failure?.message == "the test run failed without a failing test")
        #expect(report.buildErrors.first?.message
                == "xcodebuild failed (exit 65) without reporting an error; the log's last lines follow")
        #expect(report.logTail == ["Testing started", "Restarting after unexpected exit", "** TEST FAILED **"])
    }

    /// What `runBesideACompanion` saw: the report, the processes it could stop, and the companion's files after.
    struct CompanionRun {
        let report: TestReport
        let fake: CompanionSupervisorTests.Setup
        let udid: String
    }

    /// Runs a passing `xcd test` with an idb companion recorded for `iphone`'s clone, or only its record when the
    /// companion has `gone`. Returns what it did to it.
    func runBesideACompanion(yaml: String, container: String, gone: Bool = false,
                             _ options: TestOptions = TestOptions()) async throws -> CompanionRun {
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        FakeXcodebuild(runner: fake).onRun(.init(testSummary: Self.passingSummary))
        var ctx = try worktree.context(yaml, container: container)
        let udid = try await worktree.provisioner.ensure("iphone", in: &ctx).udid
        let rig = CompanionSupervisorTests()
        let companion = rig.setup()
        try rig.place(companion, pid: 4242, arguments: ["/opt/test/bin/idb_companion", "--udid", udid], udid: udid)
        if gone { companion.detached.exit(pid: 4242) }
        let builds = BuildService(runner: fake, provisioner: worktree.provisioner,
                                  now: { Date(timeIntervalSince1970: 1_790_040_000) })
        let report = try await TestService(builds: builds, companions: companion.supervisor).test(options, in: &ctx)
        return CompanionRun(report: report, fake: companion, udid: udid)
    }

    static let phoneConfig = """
    version: 1
    project: Phone.xcodeproj
    schemes: { app: Phone, test: Phone }
    defaultDevice: iphone
    devices:
      iphone: { type: "iPhone 18 Pro" }
    """

    @Test func uiTestsStopTheCompanionFirst() async throws {
        defer { worktree.remove() }
        // App.xcodeproj is an empty folder here, so xcd can't tell what the scheme tests.
        let run = try await runBesideACompanion(yaml: BuildServiceTests.config, container: "App.xcodeproj")
        defer { CompanionSupervisorTests().remove(run.fake) }
        #expect(run.report.outcome == .passed && run.fake.detached.stops == [.init(pid: 4242, signal: SIGTERM)])
        #expect(!Disk.exists(run.fake.files(run.udid).companionRecord))
        #expect(run.report.notes.first == "stopped idb's companion for iphone first: "
                + "these tests may drive the UI themselves; the next `xcd ui` command starts it again")
        #expect(run.report.text.contains(
            "\nnote: stopped idb's companion for iphone first: these tests may drive the UI themselves;"))
    }

    /// A companion that had already gone leaves only its record, which is removed; nothing was stopped, so nothing
    /// is noted.
    @Test func aCompanionThatHadGoneIsNotNoted() async throws {
        defer { worktree.remove() }
        let run = try await runBesideACompanion(yaml: BuildServiceTests.config, container: "App.xcodeproj", gone: true)
        defer { CompanionSupervisorTests().remove(run.fake) }
        #expect(run.report.outcome == .passed && run.fake.detached.stops.isEmpty)
        #expect(!Disk.exists(run.fake.files(run.udid).companionRecord))
        #expect(!run.report.notes.contains { $0.contains("companion") })
    }

    @Test func unitTestsLeaveItAlone() async throws {
        defer { worktree.remove() }
        try Fixture.copy("ProjectFiles/Phone", to: worktree.root)  // its scheme tests PhoneTests, a unit-test bundle
        let run = try await runBesideACompanion(yaml: Self.phoneConfig, container: "Phone.xcodeproj")
        defer { CompanionSupervisorTests().remove(run.fake) }
        #expect(run.report.outcome == .passed && run.fake.detached.stops.isEmpty)
        #expect(Disk.exists(run.fake.files(run.udid).companionRecord))
        #expect(!run.report.notes.contains { $0.contains("companion") })
    }

    @Test func withoutACompanionNothingIsStoppedOrNoted() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(testSummary: Self.passingSummary))
        #expect(!report.notes.contains { $0.contains("companion") || $0.contains("runner") })
    }
}
