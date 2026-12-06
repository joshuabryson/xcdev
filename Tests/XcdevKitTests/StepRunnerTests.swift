import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `StepRunner` over the sample screen: the start outside the batch, every other step inside one batch, the stop at
/// the first failure with its kind, and the tree and screenshot that show it.
@Suite struct StepRunnerTests {
    @Test func runsEveryStepAndTimesEach() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let plan = try await rig.plan("tap id:gearButton\nexpect id:tapCount label \"taps: 0\"\n")
        let outcome = try await rig.runner.run(plan, device: nil, relaunch: false, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [1, 2])
        #expect(outcome.done.map(\.file) == ["<stdin>", "<stdin>"])
        #expect(outcome.done.map(\.text) == ["tap id:gearButton", "expect id:tapCount label \"taps: 0\""])
    }

    @Test func theFirstFailureStopsTheRunWithItsKindAndEvidence() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(
            try rig.plan("expect id:rememberMe value \"1\" --timeout 300ms\ntap id:signInButton\n"),
            device: nil, relaunch: false, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .checkFailed && failure.line == 1 && failure.error.code == .checkFailed)
        #expect(outcome.done.isEmpty && rig.companion.hidStreams.isEmpty)
        #expect(failure.tree?.contains("rememberMe") == true && failure.screenshot != nil)
        #expect(failure.file == "<stdin>" && failure.text == "expect id:rememberMe value \"1\" --timeout 300ms")
        #expect(failure.notes.isEmpty)
    }

    @Test func aFailureInsideAPathIsUnreachable() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let plan = try await rig.plan("from home\nexpect id:tapCount\n", kind: .journey,
                                files: ["xcdev/paths/home.steps": "tap id:missing --timeout 300ms\nwait id:tapCount\n"])
        let failure = try #require(try await rig.runner.run(plan, device: nil, relaunch: true, in: &rig.ctx).failure)
        #expect(failure.kind == .unreachable && failure.file == "xcdev/paths/home.steps" && failure.line == 1)
        #expect(failure.error.code == .elementNotFound)
    }

    @Test func anActionOutsideAPathIsStepFailed() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\ntap id:missing --timeout 300ms\n"),
                                               device: nil, relaunch: false, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .stepFailed && failure.line == 2 && failure.error.code == .elementNotFound)
        #expect(outcome.done.map(\.line) == [1])
    }

    /// What the error of a failure whose app crashed carries: the crash and its frames, the report, the app's last
    /// output, and its log, with a `next:` for a step run.
    func expectCrash(_ error: XcdError, report: String, log: String) {
        #expect(error.code == .appCrashed)
        #expect(error.details.first == "crash: EXC_BREAKPOINT (SIGTRAP), Trace/BPT trap: 5")
        #expect(error.details.dropFirst().first?.hasPrefix("  libswiftCore.dylib  _assertionFailure") == true)
        #expect(Array(error.details.suffix(4))
            == ["report: \(report)", "app output (last lines):", "  SampleApp launched", "app log: \(log)"])
        #expect(error.next == "fix the crash (its report: \(report)), then run the steps again")
    }

    @Test func aRelaunchFailureIsStartFailed() async throws {
        let rig = try StepRunnerRig(probe: FakeProbe(runningChecks: 0))
        defer { rig.remove() }
        let report = try rig.writeCrashReport()
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\n"), device: nil, relaunch: true,
                                               in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .startFailed && failure.file == nil && failure.line == nil && failure.text == nil)
        #expect(failure.error.message == "the app crashed 0.0s after launch")
        expectCrash(failure.error, report: report, log: try rig.lastAppLog())
        #expect(outcome.done.isEmpty && rig.companion.hidStreams.isEmpty && failure.screenshot != nil)
    }

    @Test func aRelaunchThatExitsWithoutAReportSaysWhereItsOutputIs() async throws {
        let rig = try StepRunnerRig(probe: FakeProbe(runningChecks: 0))
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\n"), device: nil, relaunch: true,
                                               in: &rig.ctx)
        let error = try #require(outcome.failure?.error)
        let log = try rig.lastAppLog()
        #expect(error.code == .appCrashed && error.message == "the app exited 0.0s after launch without a crash report")
        #expect(error.details == ["app output (last lines):", "  SampleApp launched", "app log: \(log)"])
        #expect(error.next == "check the app's output in \(log) and its logs with `xcd logs`, then run the steps again")
    }

    @Test func aPresetRelaunchesWithItsArguments() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let plan = try await rig.plan("preset seeded\ntap id:gearButton\n")
        #expect(try await rig.runner.run(plan, device: nil, relaunch: true, in: &rig.ctx).failure == nil)
        #expect(rig.launches.count == 1 && rig.launches.first?.hasSuffix(" -seed") == true)
        #expect(try await rig.runner.run(plan, device: nil, relaunch: false, in: &rig.ctx).failure == nil)
        #expect(rig.launches.count == 1)
    }

    @Test func aRestartingFirstOpenRunsBeforeTheBatch() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("open fresh\nexpect id:tapCount\n"), device: nil,
                                               relaunch: true, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [1, 2])
        #expect(rig.launches.count == 1 && rig.launches.first?.hasSuffix(" -seed") == true)
        // The route's look takes the lock on its own, so the batch that follows is a second client.
        #expect(rig.made.value.count == 2)
    }

    @Test func aRestartingOpenWhoseAppCrashesIsStartFailed() async throws {
        let rig = try StepRunnerRig(probe: FakeProbe(runningChecks: 0))
        defer { rig.remove() }
        let report = try rig.writeCrashReport()
        let outcome = try await rig.runner.run(try rig.plan("open fresh\nexpect id:tapCount\n"), device: nil,
                                               relaunch: true, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .startFailed && failure.file == "<stdin>" && failure.line == 1)
        #expect(failure.text == "open fresh")
        expectCrash(failure.error, report: report, log: try rig.lastAppLog())
        #expect(outcome.done.isEmpty)
    }

    @Test func aRestartingOpenWhoseArrivalFailsIsUnreachable() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("open lost\nexpect id:tapCount\n"), device: nil,
                                               relaunch: true, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .unreachable && failure.line == 1 && failure.error.code == .waitTimeout)
        #expect(outcome.done.isEmpty && rig.launches.count == 1)
    }

    @Test func anOpenInTheBatchWhoseAppCrashesCarriesTheCrash() async throws {
        let rig = try StepRunnerRig(probe: FakeProbe(runningChecks: 0))
        defer { rig.remove() }
        let report = try rig.writeCrashReport()
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\nopen item id=3\n"), device: nil,
                                               relaunch: false, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .unreachable && failure.line == 2 && outcome.done.map(\.line) == [1])
        expectCrash(failure.error, report: report, log: try rig.lastAppLog())
    }

    @Test func anOpenInsideTheBatchLooksThroughTheBatch() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\nopen item id=3\n"), device: nil,
                                               relaunch: false, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [1, 2])
        let links = rig.worktree.runner.commandLines.filter { $0.contains("simctl openurl ") }
        #expect(links.count == 1 && links.first?.hasSuffix(" app://item/3") == true)
        #expect(rig.made.value.count == 1)
    }

    @Test func stepsRunInOneBatch() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let plan = try await rig.plan("tap id:gearButton\nwait id:tapCount\nexpect id:rememberMe value \"0\"\n")
        let outcome = try await rig.runner.run(plan, device: nil, relaunch: false, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.count == 3)
        #expect(rig.made.value.count == 1)
    }

    @Test func theDeviceOptionReachesEveryStep() async throws {
        // The default device has no build: a step that lost the run's device would find no app to drive.
        let yaml = StepRunnerRig.yaml.replacingOccurrences(of: "defaultDevice: iphone", with: "defaultDevice: other")
            .replacingOccurrences(of: "devices:\n", with: "devices:\n  other: { type: \"iPhone 18 Pro\" }\n")
        let rig = try StepRunnerRig(yaml: yaml)
        defer { rig.remove() }
        let plan = try await rig.plan("tap id:gearButton\nwait id:tapCount\nexpect id:tapCount\n")
        let outcome = try await rig.runner.run(plan, device: "iphone", relaunch: false, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.count == 3)
        let udid = try #require(rig.ctx.state.devices["iphone"]?.udid)
        let started = rig.base.detached.starts.map(\.invocation.arguments)
        #expect(started.count == 1 && started.allSatisfy { $0.contains(udid) })
        #expect(rig.ctx.state.devices["other"] == nil)
    }

    @Test func evidenceThatCannotBeReadIsANote() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        rig.failScreenshots()
        let outcome = try await rig.runner.run(try rig.plan("expect id:rememberMe value \"1\" --timeout 300ms\n"),
                                               device: nil, relaunch: false, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .checkFailed && failure.error.code == .checkFailed)
        #expect(failure.screenshot == nil && failure.tree != nil)
        #expect(failure.notes.count == 1 && failure.notes.first?.hasPrefix("no screenshot: ") == true)
    }

    /// A foldable's capture takes the clone's `ui` lock, so the screenshot waits until the batch has let go of it.
    @Test func theScreenshotIsTakenOnceTheBatchHasLetGoOfTheLock() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        _ = try await rig.base.service.provisioner.ensure("iphone", in: &rig.ctx)
        let lock = try rig.base.files().uiLock
        let held = Shared<[Bool]>([])
        rig.worktree.runner.stub(["xcrun", "simctl", "io"]) { _ in
            held.change { $0.append(FileLock.isHeld(at: lock)) }
            return ProcessOutput(exitCode: 1, stderr: "Invalid device: shut down\n")
        }
        let plan = try await rig.plan("tap id:missing --timeout 300ms\n")
        let failure = try #require(try await rig.runner.run(plan, device: nil, relaunch: false, in: &rig.ctx).failure)
        #expect(held.value == [false] && failure.tree != nil)
    }

    @Test func aTreeThatCannotBeReadIsANote() async throws {
        let rig = try StepRunnerRig(probe: FakeProbe(runningChecks: 0))
        defer { rig.remove() }
        try rig.writeCrashReport()
        _ = try await rig.base.service.provisioner.ensure("iphone", in: &rig.ctx)
        let plan = try await rig.plan("tap id:gearButton\n")
        // Another command holds the clone's lock while the relaunch fails, so the unbatched tree read is refused.
        let outcome = try await FileLock.withLock(at: try rig.base.files().uiLock) {
            try await rig.runner.run(plan, device: nil, relaunch: true, in: &rig.ctx)
        }
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .startFailed && failure.error.code == .appCrashed)
        #expect(failure.tree == nil && failure.screenshot != nil)
        #expect(failure.notes == ["the tree could not be read: " + UIService.busy.message])
    }

    /// Review Focus 3 seen from a step run: the tap may have happened, so its error is the one `ui tap` gives.
    @Test func aConnectionLostMidBatchKeepsItsError() async throws {
        let touches = Shared(0)
        let companion = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            touches.change { $0 += 1 }
            return touches.value == 1 ? .failure(UIServiceIdbTests.gone) : nil
        }
        let rig = try StepRunnerRig(companion: companion)
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("tap id:signInButton\ntap id:gearButton\n"), device: nil,
                                               relaunch: false, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .stepFailed && failure.line == 1 && failure.error.code == .runnerFailed)
        #expect(failure.error.message
            == "the UI driver stopped answering during the tap, so it may or may not have happened")
        #expect(failure.error.next == UIServiceIdbTests.checkFirst + "; idb's companion has been restarted")
        #expect(outcome.done.isEmpty && touches.value == 1 && failure.tree != nil)
    }

    @Test func aFailedSystemStepShowsTheTreeItSearched() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("tap label:Nowhere --system --timeout 300ms\n"),
                                               device: nil, relaunch: false, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .stepFailed && failure.tree?.hasPrefix("springboard ") == true)
    }

    @Test(arguments: [
        XcdError(.checkFailed, "id:x did not appear within 1.0s", next: "look", details: ["checked for 1.0s"]),
        XcdError(.usage, "no next and no details"),
    ])
    func aFailureWritesItsErrorAsTheEnvelopeDoes(_ error: XcdError) throws {
        let failure = StepFailure(kind: .checkFailed, file: nil, line: nil, text: nil, error: error, tree: "t",
                                  screenshot: nil, notes: [])
        let data = try JSONCoding.encoder(pretty: false).encode(failure)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["kind"] as? String == "check_failed" && json["file"] == nil && json["tree"] as? String == "t")
        let envelope = Renderer.failure(error, command: "ui steps", format: .json, notes: [])
        let rendered = try #require(try JSONSerialization.jsonObject(with: Data(envelope.utf8)) as? [String: Any])
        let body = try #require(json["error"] as? NSDictionary)
        #expect(body == rendered["error"] as? NSDictionary)
        let back = try JSONCoding.decoder.decode(StepFailure.self, from: data)
        #expect(back.error == error && back.kind == .checkFailed && back.tree == "t" && back.file == nil)
    }
}
