import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// xcodebuild crashing itself during `xcd test`: a fault in Xcode, told apart from failing tests and build errors.
extension TestServiceTests {
    /// xcodebuild aborting itself (128 + SIGABRT) once the tests had run, as Xcode 27.2 did on a package with two test
    /// targets. Pieced together from the lines its log was quoted with; the log itself wasn't kept.
    static let abortedLog = "Testing started\nResolve Package Graph\n"
        + "xcodebuild[4242:1234] [MT] DVTAssertions: ASSERTION FAILURE in DVTInvalidation.swift:37\n"
        + "Details:  Message sent to invalidated object: IDESwiftPackageTestBundleProductBuildable\n"
    static let splitByTarget = "; if it crashes again, run one test target at a time with "
        + "`xcd test --only <TestTarget>`"

    @Test func xcodebuildCrashingAfterTheTestsRanSaysItIsXcodesFault() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 134, log: Self.abortedLog, buildResults: Self.succeededBuild,
                                              testSummary: Self.passingSummary))
        #expect(report.outcome == .failed && report.xcodebuildCrashed == true)
        #expect(report.failure?.code == .testFailed)
        #expect(report.failure?.message == "xcodebuild crashed (exit 134) during the test run")
        #expect(report.failure?.next
                == "this is a fault in Xcode, not in the tests that ran; re-run `xcd test`" + Self.splitByTarget)
        #expect(report.buildErrors.map(\.message)
                == ["xcodebuild crashed (exit 134) without reporting an error; the log's last lines follow"])
        #expect(report.logTail?.last
                == "Details:  Message sent to invalidated object: IDESwiftPackageTestBundleProductBuildable")
        #expect(report.text.hasPrefix("tests did not finish: xcodebuild crashed  scheme=AppTests"))
        #expect(report.text.contains("\npassed=3 failed=0 skipped=0\n"))
        #expect(Renderer.report(report, command: "test", format: .json).contains(#""xcodebuildCrashed":true"#))
    }

    /// Without results, xcd can't tell whether a test failed before the crash, so it doesn't say none did.
    @Test func xcodebuildCrashingBeforeItsResultsWereWrittenSendsTheReaderToTheLog() async throws {
        defer { worktree.remove() }
        let log = "Test Case '-[AppTests.LoginTests testValid]' failed (0.001 seconds).\n" + Self.abortedLog
        let (report, _) = try await run(.init(exitCode: 134, log: log))
        #expect(report.outcome == .failed && report.xcodebuildCrashed == true)
        #expect(report.failure?.message == "xcodebuild crashed (exit 134) during the test run")
        #expect(report.failure?.next
                == "xcd couldn't read which tests ran, so check the log for failures; re-run `xcd test`"
                    + Self.splitByTarget)
        #expect(!report.text.contains("passed="))
    }

    @Test func aCrashedRunThatWasAlreadyNarrowedIsOnlyRunAgain() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 134, log: Self.abortedLog, buildResults: Self.succeededBuild,
                                              testSummary: Self.passingSummary), TestOptions(only: ["AppTests"]))
        #expect(report.failure?.next == "this is a fault in Xcode, not in the tests that ran; re-run `xcd test`")
    }

    @Test func aRealTestFailureOutranksTheCrashAfterIt() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 134, log: Self.abortedLog,
                                              buildResults: Self.succeededBuild,
                                              testSummary: Fixture.string("test-results-summary-failed.json")))
        #expect(report.outcome == .failed && report.xcodebuildCrashed == nil)
        #expect(report.failure?.message == "1 test failed" && report.buildErrors.isEmpty)
        #expect(!Renderer.report(report, command: "test", format: .json).contains("xcodebuildCrashed"))
    }

    @Test func buildErrorsOutrankTheCrashAfterThem() async throws {
        defer { worktree.remove() }
        let (report, _) = try await run(.init(exitCode: 134, log: Self.abortedLog,
                                              buildResults: Fixture.string("build-results-failed.json")))
        #expect(report.outcome == .buildFailed && report.xcodebuildCrashed == nil)
        #expect(report.buildErrors.count == 2)
    }
}
