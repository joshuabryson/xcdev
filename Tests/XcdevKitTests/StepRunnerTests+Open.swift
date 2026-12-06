import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `open` lines in a step run: a leading one runs before the batch, and one that restarts the app takes the relaunch's
/// place; one inside the batch only sends to the running app.
extension StepRunnerTests {
    static let afterStartNext =
        "the app ended soon after it was started: check its crash report and `xcd logs`, fix it, then run again"
    static let afterStartDetails = [
        "a first open after the app was started sends to the running app and never starts it again",
    ]

    @Test func aRestartingFirstOpenRunsBeforeTheBatch() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("open fresh\nexpect id:tapCount\n"), device: nil,
                                               start: .relaunch, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [1, 2])
        #expect(rig.launches.count == 1 && rig.launches.first?.hasSuffix(" -seed") == true)
        // The route's look takes the lock on its own, so the batch that follows is a second client.
        #expect(rig.made.value.count == 2)
    }

    /// A launch route first, after the file's `preset`, starts the app once with both: the preset's arguments, then the
    /// route's.
    @Test func aRestartingFirstOpenKeepsTheFilesPreset() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let plan = try await rig.plan("preset seeded\nopen login\nexpect id:tapCount\n")
        #expect(plan.preset == "seeded" && plan.restartsAtStart)
        let outcome = try await rig.runner.run(plan, device: nil, start: .relaunch, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [2, 3])
        #expect(rig.launches.count == 1 && rig.launches.first?.hasSuffix(" -seed -login") == true)
    }

    /// A plain route first, after the file's `preset`: the relaunch starts the app with the preset, and the route's
    /// link goes to that app with no second start.
    @Test func aPlainFirstOpenFollowsTheRelaunch() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let plan = try await rig.plan("preset seeded\nopen item id=3\nexpect id:touchCanvas\n")
        let outcome = try await rig.runner.run(plan, device: nil, start: .relaunch, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [2, 3])
        #expect(rig.launches.count == 1 && rig.launches.first?.hasSuffix(" -seed") == true)
    }

    /// A rig whose post-launch hook exits 1, so every launch throws `hook_failed`.
    static func failingHookRig() throws -> StepRunnerRig {
        let rig = try StepRunnerRig(yaml: StepRunnerRig.yaml + "\nhooks:\n  post-launch: ./settle.sh\n")
        rig.worktree.runner.stub(["sh", "-c", "./settle.sh"], exitCode: 1)
        return rig
    }

    /// What a first `open` throws (here a failed post-launch hook) is the run's failure on that line, with the tree
    /// and a screenshot.
    @Test func aFirstOpenThatThrowsIsStartFailedOnItsLine() async throws {
        let rig = try Self.failingHookRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("open fresh\nexpect id:tapCount\n"), device: nil,
                                               start: .relaunch, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .startFailed && failure.file == "<stdin>" && failure.line == 1)
        #expect(failure.text == "open fresh" && failure.error.code == .hookFailed)
        #expect(failure.error.message == "the post-launch hook failed (exit 1)")
        #expect(failure.tree != nil && failure.screenshot != nil && outcome.done.isEmpty)
    }

    /// What the relaunch throws (here a failed post-launch hook) is the run's failure, with no line.
    @Test func aRelaunchThatThrowsIsStartFailed() async throws {
        let rig = try Self.failingHookRig()
        defer { rig.remove() }
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\n"), device: nil, start: .relaunch,
                                               in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .startFailed && failure.file == nil && failure.line == nil && failure.text == nil)
        #expect(failure.error.code == .hookFailed && failure.error.message == "the post-launch hook failed (exit 1)")
        #expect(failure.tree != nil && failure.screenshot != nil)
        #expect(outcome.done.isEmpty && rig.companion.hidStreams.isEmpty)
    }

    /// A missing build is found before anything runs, so it is thrown, not reported as a failed start.
    @Test func aMissingBuildIsThrownBeforeTheStart() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        var state = try AppStateStore.load(rig.ctx.paths)
        state.builds = [:]
        try AppStateStore.save(state, rig.ctx.paths)
        let cases: [(String, StepStart)] = [("tap id:gearButton\n", .relaunch),
                                            ("open item id=3\nexpect id:touchCanvas\n", .none),
        ]
        for (text, relaunch) in cases {
            let plan = try await rig.plan(text)
            let error = await #expect(throws: XcdError.self) {
                try await rig.runner.run(plan, device: nil, start: relaunch, in: &rig.ctx)
            }
            #expect(error?.code == .appNotBuilt)
        }
        #expect(rig.launches.isEmpty && rig.detached.starts.isEmpty)
    }

    @Test func aRestartingOpenWhoseAppCrashesIsStartFailed() async throws {
        let rig = try StepRunnerRig(probe: FakeProbe(runningChecks: 0))
        defer { rig.remove() }
        let report = try rig.writeCrashReport()
        let outcome = try await rig.runner.run(try rig.plan("open fresh\nexpect id:tapCount\n"), device: nil,
                                               start: .relaunch, in: &rig.ctx)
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
                                               start: .relaunch, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .unreachable && failure.line == 1 && failure.error.code == .waitTimeout)
        #expect(outcome.done.isEmpty && rig.launches.count == 1)
    }

    /// The link to the running app ends it.
    @Test func anOpenInTheBatchWhoseAppCrashesCarriesTheCrash() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let report = try rig.writeCrashReport()
        let running = rig.appRunning
        rig.worktree.runner.stub(["xcrun", "simctl", "openurl"]) { _ in
            running.set(false)
            return ProcessOutput()
        }
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\nopen item id=3\n"), device: nil,
                                               start: .relaunch, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .unreachable && failure.line == 2 && outcome.done.map(\.line) == [1])
        expectCrash(failure.error, report: report, log: try rig.lastAppLog())
        #expect(rig.launches.count == 1)
    }

    @Test func anOpenInsideTheBatchLooksThroughTheBatch() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        rig.appRunning.set(true)
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\nopen item id=3\n"), device: nil,
                                               start: .none, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [1, 2])
        let links = rig.worktree.runner.commandLines.filter { $0.contains("simctl openurl ") }
        #expect(links.count == 1 && links.first?.hasSuffix(" app://item/3") == true)
        #expect(rig.made.value.count == 1 && rig.launches.isEmpty)
    }

    /// The tap ends the app. The `open` after it fails and never starts the app again: a fresh start would hide the
    /// crash, and the route's arrival would then pass.
    @Test func anOpenInsideTheBatchNeverStartsAStoppedApp() async throws {
        let running = Shared<Shared<Bool>?>(nil)
        let companion = try ScriptedCompanion { call in
            if case .hid = call { running.value?.set(false) }
            return nil
        }
        let rig = try StepRunnerRig(companion: companion)
        defer { rig.remove() }
        running.set(rig.appRunning)
        let outcome = try await rig.runner.run(try rig.plan("tap id:gearButton\nopen item id=3\n"), device: nil,
                                               start: .relaunch, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .unreachable && failure.line == 2 && outcome.done.map(\.line) == [1])
        #expect(failure.error.code == .appCrashed)
        #expect(failure.error.message == "the app was not running when this line began, so the route was not opened")
        #expect(failure.error.details == ["an open after the first step sends to the running app and never starts it"])
        #expect(failure.error.next
            == "an earlier step may have ended the app: check its logs with `xcd logs`, then run the steps again")
        #expect(rig.launches.count == 1 && failure.tree != nil)
        #expect(!rig.worktree.runner.commandLines.contains { $0.contains("simctl openurl ") })
    }

    /// A first `open` that does not restart the app runs before the batch too: it starts an app that is not running
    /// there, with no `ui` lock held, so a post-launch hook may run `xcd ui`.
    @Test func aPlainFirstOpenRunsBeforeTheBatch() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        _ = try await rig.base.service.provisioner.ensure("iphone", in: &rig.ctx)
        let lock = try rig.base.files().uiLock
        let held = Shared<[Bool]>([])
        let companion = rig.companion
        rig.worktree.runner.stub(["xcrun", "simctl", "openurl"]) { _ in
            held.change { $0.append(FileLock.isHeld(at: lock)) }
            try companion.show("touch")
            return ProcessOutput()
        }
        let outcome = try await rig.runner.run(try rig.plan("open item id=3\nexpect id:touchCanvas\n"), device: nil,
                                               start: .none, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [1, 2])
        #expect(held.value == [false] && rig.launches.count == 1)
        // The route's look takes the lock on its own, so the batch that follows is a second client.
        #expect(rig.made.value.count == 2)
    }

    /// The first `open` found the app up, and its link ended it: the route did not arrive, and nothing was started.
    @Test func aPlainFirstOpenWhoseLinkEndsTheRunningAppIsUnreachable() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        rig.appRunning.set(true)
        let running = rig.appRunning
        rig.worktree.runner.stub(["xcrun", "simctl", "openurl"]) { _ in
            running.set(false)
            return ProcessOutput()
        }
        let outcome = try await rig.runner.run(try rig.plan("open item id=3\nexpect id:touchCanvas\n"), device: nil,
                                               start: .none, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .unreachable && failure.line == 1 && failure.error.code == .appCrashed)
        #expect(outcome.done.isEmpty && rig.launches.isEmpty)
    }

    /// The caller started the app, and it was gone by the time of the first `open`: the open does not start it again.
    @Test func aPlainFirstOpenAfterTheCallersStartFailsWhenTheAppIsGone() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let plan = try await rig.plan("open item id=3\ntap id:gearButton\n")
        let outcome = try await rig.runner.run(plan, device: nil, start: .started, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .startFailed && failure.line == 1 && failure.error.code == .appCrashed)
        #expect(failure.error.message == StepRunner.notRunning.message)
        #expect(failure.error.details == StepRunnerTests.afterStartDetails)
        #expect(failure.error.next == StepRunnerTests.afterStartNext)
        #expect(outcome.done.isEmpty && rig.launches.isEmpty)
        #expect(!rig.worktree.runner.commandLines.contains { $0.contains("simctl openurl ") })
    }

    /// The relaunch's hook ends the app after the crash watch has seen it run: the plain `open` finds it gone.
    @Test func aPlainFirstOpenAfterARelaunchFailsWhenTheAppDiedInBetween() async throws {
        let rig = try StepRunnerRig(yaml: StepRunnerRig.yaml + "\nhooks:\n  post-launch: ./settle.sh\n",
                                    probe: FakeProbe())
        defer { rig.remove() }
        let running = rig.appRunning
        rig.worktree.runner.stub(["sh", "-c", "./settle.sh"]) { _ in
            running.set(false)
            return ProcessOutput()
        }
        let plan = try await rig.plan("open item id=3\ntap id:gearButton\n")
        let outcome = try await rig.runner.run(plan, device: nil, start: .relaunch, in: &rig.ctx)
        let failure = try #require(outcome.failure)
        #expect(failure.kind == .startFailed && failure.line == 1 && failure.error.code == .appCrashed)
        #expect(failure.error.details == StepRunnerTests.afterStartDetails)
        #expect(failure.error.next == StepRunnerTests.afterStartNext)
        #expect(rig.launches.count == 1)
        #expect(!rig.worktree.runner.commandLines.contains { $0.contains("simctl openurl ") })
    }

    /// Nobody started the app, so a plain first `open` may: today's behaviour, pinned.
    @Test func aPlainFirstOpenWithNoStartMayStartTheApp() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let plan = try await rig.plan("open item id=3\nexpect id:touchCanvas\n")
        let outcome = try await rig.runner.run(plan, device: nil, start: .none, in: &rig.ctx)
        #expect(outcome.failure == nil && outcome.done.map(\.line) == [1, 2])
        #expect(rig.launches.count == 1)
    }
}
