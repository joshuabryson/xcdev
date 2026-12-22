import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd journey run` over `JourneyRig`: a Mac device and invalid journeys touch nothing, the app is built once, each
/// runnable journey runs from a fresh app in name order, one journey's failure never stops the next, and the run's
/// result follows the precedence: a failed journey, then anything waiting for the user, then a pass.
@Suite struct JourneyRunTests {
    static let passing = "tap id:gearButton\nexpect id:tapCount\n"
    static let failing = "expect id:rememberMe value \"1\" --timeout 300ms\n"
    static let keychain = "keychain items survive a fresh start: the simulator keeps them when an app is removed"

    @Test func aFullRunOfPassingJourneysPasses() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.journey("b", Self.passing)
        let report = try await rig.run()
        #expect(report.failure == nil)
        #expect(report.results.map(\.name) == ["a", "b"])
        #expect(report.results.map(\.result) == [.passed, .passed] && report.results.allSatisfy { $0.status == .new })
        #expect(rig.xcodebuild.runs.count == 1)
        let start = ["terminate", "uninstall", "install", "launch"]
        #expect(rig.simctlVerbs.filter(start.contains) == start + start)
        #expect(report.partial == nil && report.text.contains("\nbuild: built now"))
        #expect(report.text.hasPrefix("journeys on iphone: 2 passed, 0 failed, 0 not run ("))
    }

    @Test func aFailingCheckFailsTheRunAndTheNextJourneyStillRuns() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.failing)
        try rig.journey("b", Self.passing)
        let report = try await rig.run()
        let failure = try #require(report.failure)
        #expect(failure.code == .journeyFailed && failure.message == "1 of 2 journeys failed")
        #expect(failure.next == "fix what each failure shows (xcd guide journeys says what each kind means); a "
                    + "committed journey or path changes only with the user's approval")
        #expect(report.results.map(\.result) == [.failed, .passed])
        let stopped = try #require(report.results.first?.failure)
        #expect(stopped.kind == .checkFailed && stopped.tree != nil && stopped.screenshot != nil)
        #expect(report.text.contains("\n  failed  a  new  ") && report.text.contains("\n  passed  b  new  "))
        #expect(report.text.contains("\n    failed (check_failed): "))
    }

    /// One journey's error that is not the environment's never stops the others: the first journey's post-launch hook
    /// fails (exit 1), and the second still runs. (An install that fails is the environment's: see
    /// `anEnvironmentErrorAtTheFreshStartStopsTheRun`.)
    @Test func aFreshStartThatThrowsFailsOnlyItsJourney() async throws {
        let rig = try JourneyRig(yaml: StepRunnerRig.yaml + "\nhooks:\n  post-launch: ./settle.sh\n")
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.journey("b", Self.passing)
        let hooks = Counter()
        rig.fake.stub(["sh", "-c", "./settle.sh"]) { _ in
            hooks.increment() == 1 ? ProcessOutput(exitCode: 1, stderr: "settle failed\n") : ProcessOutput()
        }
        let report = try await rig.run()
        #expect(report.failure?.code == .journeyFailed && report.failure?.message == "1 of 2 journeys failed")
        #expect(report.results.map(\.result) == [.failed, .passed])
        let stopped = try #require(report.results.first?.failure)
        #expect(stopped.kind == .startFailed && stopped.line == nil && stopped.file == nil)
        #expect(stopped.error.code == .hookFailed && report.results.first?.source == "the fresh start")
        #expect(report.text.contains("\n      ✗ the fresh start\n    failed (start_failed): "))
    }

    /// An app that crashes in the fresh start's crash watch fails its journey there, with the crash, and no step runs.
    @Test func aCrashAtTheFreshStartFailsItsJourney() async throws {
        let rig = try JourneyRig(probe: FakeProbe(runningChecks: 0))
        defer { rig.remove() }
        let crash = try rig.steps.writeCrashReport()
        try rig.journey("a", Self.passing)
        let report = try await rig.run()
        #expect(report.failure?.code == .journeyFailed && report.results.map(\.result) == [.failed])
        let stopped = try #require(report.results.first?.failure)
        #expect(stopped.kind == .startFailed && stopped.line == nil && stopped.error.code == .appCrashed)
        #expect(stopped.error.details.contains("report: \(crash)"))
        #expect(stopped.error.next == "fix the crash (its report: \(crash)), then run the steps again")
        #expect(rig.companion.hidStreams.isEmpty)
    }

    /// Journeys a and b, with a approved and then edited, so a waits for the user's approval.
    func editedAfterApproval() async throws -> JourneyRig {
        let rig = try JourneyRig()
        try rig.journey("a", Self.passing)
        try rig.journey("b", Self.passing)
        try await rig.approve(journey: "a")
        try rig.journey("a", "# edited\n" + Self.passing)
        return rig
    }

    @Test func aChangedJourneyIsNotRunAndTheRunWaitsForApproval() async throws {
        let rig = try await editedAfterApproval()
        defer { rig.remove() }
        let report = try await rig.run()
        let failure = try #require(report.failure)
        #expect(failure.code == .approvalNeeded && failure.message == "1 waiting for the user's approval: journey a")
        #expect(failure.next == "ask the user to run `xcd journey approve journey:a` in their own terminal")
        #expect(report.results.map(\.result) == [.notRun, .passed])
        #expect(report.results.map(\.status) == [.changed, .new])
        #expect(report.waiting.map(\.name) == ["a"])
        #expect(report.text.contains("\n  not run  a  changed: waiting for the user's approval\n"))
        #expect(rig.simctlVerbs.filter { $0 == "uninstall" }.count == 1)
    }

    @Test func aNamedRunIsPartialAndIgnoresOthersWaiting() async throws {
        let rig = try await editedAfterApproval()
        defer { rig.remove() }
        let report = try await rig.run(["b"])
        #expect(report.failure == nil && report.waiting.isEmpty)
        #expect(report.results.map(\.name) == ["b"] && report.results.first?.result == .passed)
        #expect(report.partial?.ran == 1 && report.partial?.of == 2)
        #expect(report.text.contains("\npartial: 1 of 2 journeys\n"))
    }

    /// A hand-written `approved` line reads `approved`, so the flag is what stops even a named run.
    @Test func aFlaggedLockFailsEvenANamedRun() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.journey("b", Self.passing)
        try rig.lock(try rig.entry(journey: "a"))
        let report = try await rig.run(["a"])
        #expect(report.results.map(\.status) == [.approved] && report.results.first?.result == .passed)
        let failure = try #require(report.failure)
        #expect(failure.code == .approvalNeeded)
        #expect(failure.message == "xcdev/journeys.lock has entries xcd did not write")
        #expect(failure.next == "ask the user to run `xcd journey approve --all` in their own terminal")
        let flag = "xcdev/journeys.lock has journey a as approved, and the user never approved that on this Mac"
        #expect(report.flagged == [flag] && report.text.contains("\nflagged: \(flag)\n"))
    }

    @Test func anOverriddenPresetNamesTheOverride() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", "preset seeded\n" + Self.passing)
        try rig.journey("b", Self.passing)
        // The context's config is the merged one, as `.xcdev.local.yml` makes it; `.xcdev.yml` alone is on disk.
        let merged = try ConfigLoader.parse(main: StepRunnerRig.yaml, local: "presets:\n  seeded: { args: [-other] }\n")
        rig.ctx = WorktreeContext(location: rig.ctx.location, config: merged, state: rig.ctx.state)
        let report = try await rig.run()
        let failure = try #require(report.failure)
        #expect(failure.code == .approvalNeeded)
        #expect(failure.message
                    == "preset seeded is redefined in .xcdev.local.yml, so the journeys that use it can't run")
        #expect(failure.next == "remove the override from .xcdev.local.yml, or ask the user")
        #expect(report.results.map(\.status) == [.overridden, .new])
        #expect(report.results.map(\.result) == [.notRun, .passed])
        #expect(report.text.contains("\n  not run  a  overridden: preset seeded (overridden)\n"))
    }

    @Test func noBuildSaysWhichBuildRan() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        let report = try await rig.run(noBuild: true)
        #expect(report.failure == nil && report.results.first?.result == .passed)
        #expect(report.text.contains("\nbuild: the build of "))
        #expect(report.text.contains(" (--no-build)"))
        #expect(rig.xcodebuild.runs.isEmpty)
    }

    @Test func aFailedBuildRunsNoJourney() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        rig.xcodebuild.onRun(.init(exitCode: 65, log: "** BUILD FAILED **\n",
                                   buildResults: Fixture.string("build-results-failed.json")))
        let report = try await rig.run()
        #expect(report.failure?.code == .buildFailed)
        #expect(report.failure?.message == "build failed with 2 errors")
        #expect(report.failure?.next == "fix the errors and re-run `xcd journey run`")
        #expect(report.results.map(\.result) == [.notRun])
        #expect(!rig.simctlVerbs.contains("uninstall"))
        #expect(report.text.contains("\nbuild failed  scheme=App "))
    }

    @Test func invalidJourneysTouchNothing() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", "tap @1,2\nexpect id:tapCount\n")
        let point = "'@1,2' is a point, which taps whatever is there: name an element with id:, label:, or label~"
        let issue = StepIssue(file: "xcdev/journeys/a.steps", line: 1, message: point)
        await #expect(throws: StepFileReader.invalid([issue])) { try await rig.run() }
        #expect(!rig.fake.commandLines.contains { $0.contains("xcodebuild") || $0.contains("simctl") })
        #expect(!FileManager.default.fileExists(atPath: rig.root + "/" + JourneyLock.file))
        #expect(!FileManager.default.fileExists(atPath: rig.log.file))
    }

    @Test func noJourneysIsNotConfigured() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        await #expect(throws: XcdError(.notConfigured, "there are no journeys in xcdev/journeys",
                                       next: "write one for what you built: `xcd guide journeys`")) {
            try await rig.run()
        }
        #expect(rig.xcodebuild.runs.isEmpty)
    }

    @Test func anUnknownNameIsAUsageError() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("cart", Self.passing)
        try rig.journey("settings", Self.passing)
        await #expect(throws: XcdError(.usage, "no journey named 'nope'", next: "use one of: cart, settings")) {
            try await rig.run(["nope"])
        }
        await #expect(throws: XcdError(.usage, "no journey named 'cartt'", next: "did you mean 'cart'?")) {
            try await rig.run(["cart", "cartt"])
        }
        #expect(rig.xcodebuild.runs.isEmpty)
    }

    @Test func aBadFileNameIsAStepsIssue() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.journey("Cart Badge", Self.passing)
        let issue = StepIssue(file: "xcdev/journeys/Cart Badge.steps", line: nil,
                              message: "'Cart Badge' is not a step file name: use lower case letters, digits, and -, "
                                  + "with / between folders")
        await #expect(throws: StepFileReader.invalid([issue])) { try await rig.run() }
        #expect(rig.xcodebuild.runs.isEmpty)
        // A named run that doesn't use it runs.
        #expect(try await rig.run(["a"]).failure == nil)
    }

    @Test func aMacDeviceIsRefusedBeforeTheBuild() async throws {
        let yaml = StepRunnerRig.yaml.replacingOccurrences(of: "devices:\n",
                                                           with: "devices:\n  mac: { platform: macOS }\n")
        let rig = try JourneyRig(yaml: yaml)
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        await #expect(throws: XcdError(.platformUnsupported, "step files run on iOS simulators only for now",
                                       next: "use a simulator device: --device <name>")) {
            try await rig.run(device: "mac")
        }
        #expect(rig.xcodebuild.runs.isEmpty && rig.simctlVerbs.isEmpty)
    }

    @Test func aJourneyThatRotatedIsTurnedBack() async throws {
        // The device reports the orientation it was last turned to.
        let turned = Shared(false)
        let companion = try ScriptedCompanion { call in
            switch call {
            case .setOrientation(let orientation):
                turned.set(orientation == .landscapeLeft)
                return nil
            case .getOrientation: return .orientation(turned.value ? .landscapeLeft : .portrait)
            default: return nil
            }
        }
        let rig = try JourneyRig(companion: companion)
        defer { rig.remove() }
        try rig.journey("a", "rotate landscape-left\nexpect id:tapCount\n")
        let report = try await rig.run()
        #expect(report.failure == nil)
        let turns = rig.companion.calls.filter { if case .setOrientation = $0 { true } else { false } }
        #expect(turns == [.setOrientation(.landscapeLeft), .setOrientation(.portrait)])
    }

    @Test func aRestartingFirstOpenLaunchesOnce() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", "open fresh\nexpect id:tapCount\n")
        let report = try await rig.run()
        #expect(report.failure == nil && report.results.first?.result == .passed)
        #expect(rig.steps.launches.count == 1 && rig.steps.launches.first?.hasSuffix(" -seed") == true)
    }

    @Test func theKeychainNoteIsOnEveryReport() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        let passed = try await rig.run()
        #expect(passed.notes.contains(Self.keychain) && passed.text.contains("\nnote: \(Self.keychain)"))
        rig.xcodebuild.onRun(.init(exitCode: 65, log: "** BUILD FAILED **\n",
                                   buildResults: Fixture.string("build-results-failed.json")))
        #expect(try await rig.run().notes.contains(Self.keychain))
    }
}

/// The lock-ignored note on a run.
extension JourneyRunTests {
    @Test func aRunCarriesTheNoteBeforeTheKeychainNoteWhenGitIgnoresTheLock() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        let before = try await rig.run().notes
        #expect(before.last == Self.keychain && !before.contains { $0.hasPrefix("git ignores") })
        try rig.write(".gitignore", "xcdev/\n")
        let note = "git ignores the xcdev folder (.gitignore:1: xcdev/), so xcdev/journeys.lock and the approvals in "
            + "it are not committed, and a file in an ignored folder can't be re-included: ignore the folder's "
            + "contents instead (xcdev/*), then add !xcdev/journeys.lock after that"
        let after = try await rig.run().notes
        #expect(after.suffix(2) == [note, Self.keychain], "\(after)")
    }
}
