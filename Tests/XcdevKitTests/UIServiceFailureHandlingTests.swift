import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// How the service treats each failure code the engine gives, a companion that refuses a call, point waits, and the
/// timeout clamp.
@Suite struct UIServiceFailureHandlingTests {
    let options = SimulatorUIRig.options

    /// What a tap on `target` throws when the engine answers `failure`.
    func tapError(_ failure: RunnerFailure, target: String = "id:x") -> XcdError? {
        UIRunnerErrors.error(failure, target: target, timeout: options.effectiveTimeout)
    }

    @Test func everyRunnerFailureCodeMapsToAnErrorWithANext() {
        let codes = [
            RunnerFailure.Code.notFound, RunnerFailure.Code.notHittable, RunnerFailure.Code.ambiguous,
            RunnerFailure.Code.staleRef, RunnerFailure.Code.waitTimeout, RunnerFailure.Code.appNotForeground,
            RunnerFailure.Code.appCrashed, RunnerFailure.Code.unsupported, RunnerFailure.Code.nothingFocused,
            RunnerFailure.Code.badRequest, RunnerFailure.Code.internal, "something_new",
        ]
        #expect(Set(codes.dropLast()) == Set(UIRunnerErrors.mappers.keys))
        for code in codes {
            let error = UIRunnerErrors.error(RunnerFailure(code: code, message: "m"), target: "id:x",
                                             timeout: .seconds(1))
            #expect(error.next?.isEmpty == false, "\(code) has a next")
            #expect(error.code != .internalError, "\(code) is not generic")
        }
        let unknown = UIRunnerErrors.error(RunnerFailure(code: "something_new", message: "m"), target: "id:x",
                                           timeout: .seconds(1))
        #expect(unknown.code == .runnerFailed && unknown.message.contains("something_new"))
    }

    @Test func anAppThatIsNotInFrontSaysSoAndHowToFixIt() {
        let error = tapError(RunnerFailure(code: RunnerFailure.Code.appNotForeground,
                                                     message: "the app is in the background"))
        #expect(error?.code == .elementNotFound && error?.code.exitCode == 1)
        #expect(error?.message.contains("isn't in the foreground") == true
                && error?.message.contains("in the background") == true)
        #expect(error?.next == "bring the app to the foreground with `xcd launch` or `xcd run`, then retry")
    }

    @Test func badRequestAndInternalAreRunnerFailures() {
        let bad = tapError(RunnerFailure(code: RunnerFailure.Code.badRequest, message: "unknown path /x"))
        #expect(bad?.code == .runnerFailed && bad?.code.exitCode == 3
                && bad?.message.contains("unknown path /x") == true)
        #expect(bad?.next?.contains("xcd ui stop") == true)
        let inner = tapError(RunnerFailure(code: RunnerFailure.Code.internal, message: "the tap failed",
                                                     issues: ["boom"]))
        #expect(inner?.code == .runnerFailed && inner?.code.exitCode == 3 && inner?.details == ["boom"]
                && inner?.next?.isEmpty == false)
    }

    @Test func aCoveredElementKeepsWhatCoversIt() {
        let alert = tapError(RunnerFailure(code: RunnerFailure.Code.notHittable,
                                                     message: "the element is covered by a system alert",
                                                     frame: ScreenRect(x: 1, y: 2, w: 3, h: 4)))
        #expect(alert?.code == .elementNotHittable && alert?.message == "id:x is covered by a system alert (1,2 3x4)")
        #expect(alert?.next?.contains("system alert") == true)
        let keyboard = tapError(RunnerFailure(code: RunnerFailure.Code.notHittable,
                                                        message: "the element is covered by the keyboard"))
        #expect(keyboard?.message == "id:x is covered by the keyboard" && keyboard?.next?.contains("keyboard") == true)
    }

    @Test func anAmbiguousReplyListsItsCandidatesWithTheirRefs() {
        var one = UIServiceTests.element
        one.ref = "e1"
        var two = UIServiceTests.element
        two.ref = "e2"
        let error = tapError(RunnerFailure(code: RunnerFailure.Code.ambiguous, message: "2 elements match",
                                                     candidates: [one, two]),
                                       target: "label:Sign In")
        #expect(error?.code == .elementAmbiguous && error?.details.count == 2)
        #expect(error?.details[0].hasPrefix("e1") == true && error?.details[1].hasPrefix("e2") == true)
        // The refs of an earlier tree stay as they were, so nothing is said about them.
        #expect(error?.next?.contains("`ref:eN`") == true && error?.next?.contains("earlier tree") == false)
    }

    @Test func suggestionsCompareTheTargetsTextWithoutItsPrefix() {
        let seen = ["Sign In", "signIn", "Email", "Welcome back"]
        for target in ["label~Emial", "label:Emial", "id:Emial"] {
            let failure = RunnerFailure(code: RunnerFailure.Code.notFound, message: "no element matches", seen: seen)
            let error = tapError(failure, target: target)
            #expect(error?.message == "no element matches \(target)")
            #expect(error?.next == "closest on screen: Email; run `xcd ui tree` to see everything", "\(target)")
        }
    }

    @Test func anElementThatDidNotGoAwayIsStillOnScreenAfterTheTimeout() {
        let error = UIRunnerErrors.error(RunnerFailure(code: RunnerFailure.Code.waitTimeout,
                                                       message: "the element is still on screen"),
                                         target: "id:spinner", timeout: .seconds(3))
        #expect(error.code == .waitTimeout && error.message == "id:spinner is still on screen after 3.0s")
    }

    @Test func anUnknownRoleIsRefusedBeforeAnyCompanionStarts() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        var wrong = options
        wrong.role = "buton"
        let tap = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tap("label:Sign In", wrong, in: &rig.ctx)
        }
        #expect(tap?.code == .usage && tap?.message == "'buton' is not a role")
        #expect(tap?.next == "use one of: " + ElementRole.all.joined(separator: ", "))
        let wait = await #expect(throws: XcdError.self) {
            _ = try await rig.service.wait("label:Sign In", gone: false, wrong, in: &rig.ctx)
        }
        #expect(wait?.code == .usage && companion.calls.isEmpty && rig.detached.starts.isEmpty)
        var right = options
        right.role = "button"
        _ = try await rig.service.tap("label:Sign In", right, in: &rig.ctx)
        #expect(companion.hidStreams.count == 1)
    }

    @Test func theRoleNamesAreEveryRoleTheTreeCanShow() {
        #expect(ElementRole.all == ElementRole.all.sorted() && Set(ElementRole.all).count == ElementRole.all.count)
        #expect(Set(ElementRole.all) == Set(ElementRole.names.values).union(["other"]))
        #expect(ElementRole.interactive.isSubset(of: ElementRole.all)
                && ElementRole.structural.isSubset(of: ElementRole.all))
    }

    @Test func aTreeOfABackgroundAppSaysHowToGoOn() {
        func report(_ state: String) -> UITreeReport {
            var tree = UIServiceTests.tree
            tree.state = state
            return UITreeReport(device: "iphone", udid: "U", restarted: false, tree: tree, worktree: "feat")
        }
        #expect(report("background").text.hasSuffix(
            "\nnext: bring it forward with `xcd launch`, or act on the Home Screen with `--system`"))
        #expect(report("not_running").text.hasSuffix("\nnext: start the app with `xcd run` or `xcd launch`"))
        #expect(!report("foreground").text.contains("next:") && !report("system").text.contains("next:"))
    }

    @Test func notHittableIsDescribedWithEveryReason() {
        #expect(ErrorCode.elementNotHittable.summary
            == "The element exists but is off screen, disabled, or covered by a system alert or the keyboard, "
            + "so it wasn't acted on.")
    }

    @Test func aWaitForAPointIsRefusedBeforeAnyCompanionStarts() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.wait("@10,20", gone: false, options, in: &rig.ctx)
        }
        #expect(error?.code == .usage && error?.next?.isEmpty == false)
        #expect(companion.calls.isEmpty && rig.detached.starts.isEmpty)
    }

    @Test func theTimeoutIsClampedToTwoMinutes() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        var long = options
        long.timeout = .seconds(900)
        #expect(try rig.service.targetRequest("id:x", gone: false, long, in: rig.ctx).timeout == 120)
        let error = UIRunnerErrors.error(RunnerFailure(code: RunnerFailure.Code.waitTimeout,
                                                       message: "the element did not appear"),
                                         target: "id:x", timeout: long.effectiveTimeout)
        #expect(error.message == "id:x did not appear within 2m00s")
    }

    /// A companion that answers a call with an error of its own is alive: the error is the command's, and the
    /// companion is neither restarted nor asked again.
    @Test func aCompanionThatRefusesACallIsNotRestarted() async throws {
        let refusing = try ScriptedCompanion { call in
            guard case .accessibilityInfo = call else { return nil }
            return .failure(RPCError(code: .internalError, message: "boom"))
        }
        let rig = try SimulatorUIRig([refusing])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed && error?.message.contains("boom") == true)
        #expect(error?.next?.isEmpty == false)
        #expect(rig.detached.starts.count == 1 && refusing.screenReads == 1)
    }

    /// The companion's own words, with the step they came from, inside the engine's: never the failure's fields.
    @Test func aCompanionErrorDuringAReadIsWordedAsTheCompanionSaidIt() async throws {
        let refusing = try ScriptedCompanion { call in
            guard case .accessibilityInfo = call else { return nil }
            return .failure(RPCError(code: .internalError, message: "the accessibility service is busy"))
        }
        let rig = try SimulatorUIRig([refusing])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed)
        #expect(error?.message == "could not read the screen: read: the accessibility service is busy")
        #expect(error?.message.contains("RunnerFailure(") == false)
    }

    /// `ui stop` still stops a UI runner an earlier xcd left, found by the arguments it was started with, and
    /// `--rebuild` discards its build.
    @Test func stopWithRebuildDiscardsTheBuildAfterStopping() async throws {
        let runners = RunnerSupervisorTests()
        defer { runners.worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: RunnerSupervisorTests.writesReady)
        let (supervisor, opened) = try runners.setup(detached: detached)
        var ctx = opened
        let service = UIService(supervisor: supervisor)
        _ = try await supervisor.session(device: nil, in: &ctx)
        let pid = try #require(detached.starts.first?.identity.pid)
        runners.worktree.runner.stub(["ps"], stdout: CompanionLeftoverRunnerTests.listing(pid))
        let report = try await service.stop(device: nil, rebuild: true, in: &ctx)
        #expect(report.text == "stopped a leftover UI runner\nremoved the leftover UI runner record\n"
                + "no refs to forget for iphone\ndiscarded any old UI runner build; idb's companion needs none")
        #expect(detached.stops == [.init(pid: pid, signal: SIGTERM)])
        let xcode = try await service.supervisor.provisioner.ensureXcode(&ctx)
        #expect(!FileManager.default.fileExists(atPath: service.supervisor.builder.directory(for: xcode)))
    }
}
