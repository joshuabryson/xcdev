import Foundation
import GRPCCore
import Synchronization
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui` on a simulator through idb's companion: finding the clone, the clone's lock, and what a companion that
/// stops answering, an old one, and a slow one come to.
@Suite struct UIServiceIdbTests {
    let options = SimulatorUIRig.options
    static let gone = RPCError(code: .unavailable, message: "the socket closed")
    /// What an action that may have happened says to do next.
    static let checkFirst = "check with `xcd ui tree` whether it happened before doing it again"

    /// A companion whose connection is lost on every read.
    static func losingReads() throws -> ScriptedCompanion {
        try ScriptedCompanion { call in
            guard case .accessibilityInfo = call else { return nil }
            return .failure(gone)
        }
    }

    // MARK: - The clone and its lock

    @Test func aSecondCommandOnTheSameCloneIsRefused() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        let calls = companion.calls.count
        let error = try await FileLock.withLock(at: try rig.files().uiLock) {
            await #expect(throws: XcdError.self) { _ = try await rig.service.tree(all: false, options, in: &rig.ctx) }
        }
        #expect(error?.code == .runnerFailed && error?.message == "another ui command is running in this worktree")
        #expect(error?.next == "wait for it to finish, then retry")
        #expect(companion.calls.count == calls && rig.detached.starts.count == 1)
    }

    /// The lock is held while the companion starts and while the engine calls it, and let go after.
    @Test func theLockIsHeldForTheWholeRequest() async throws {
        let lock = Shared<String?>(nil)
        let duringStart = Shared<[Bool]>([])
        let duringCalls = Shared<[Bool]>([])
        let companion = try ScriptedCompanion { _ in
            if let path = lock.value { duringCalls.change { $0.append(FileLock.isHeld(at: path)) } }
            return nil
        }
        let rig = try SimulatorUIRig([companion], onStart: {
            if let path = lock.value { duringStart.change { $0.append(FileLock.isHeld(at: path)) } }
        })
        defer { rig.remove() }
        _ = try await rig.service.supervisor.provisioner.ensure("iphone", in: &rig.ctx)
        lock.set(try rig.files().uiLock)
        _ = try await rig.service.tap("id:signInButton", options, in: &rig.ctx)
        #expect(duringStart.value == [true])
        #expect(duringCalls.value.count == companion.calls.count && duringCalls.value.allSatisfy { $0 })
        #expect(try !companion.calls.isEmpty && !FileLock.isHeld(at: rig.files().uiLock))
    }

    /// A live companion proves the clone is booted, so the command asks simctl nothing.
    @Test func theFastPathSkipsSimctl() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        #expect(rig.commands(after: 0).contains { $0.contains("simctl list") })
        let count = rig.worktree.runner.commandLines.count
        let report = try await rig.service.tree(all: false, options, in: &rig.ctx)
        #expect(rig.commands(after: count) == [])
        #expect(try report.udid == rig.udid() && !report.restarted && rig.detached.starts.count == 1)
    }

    @Test func aDeadRecordTakesTheFullPath() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        let first = try #require(try rig.record())
        rig.detached.exit(pid: first.pid)
        let count = rig.worktree.runner.commandLines.count
        let report = try await rig.service.tree(all: false, options, in: &rig.ctx)
        #expect(rig.commands(after: count).contains { $0.contains("simctl list") })
        #expect(try rig.detached.starts.count == 2 && rig.record()?.pid != first.pid)
        // A companion that left by itself is no news: only one that stopped answering during the command is.
        #expect(!report.restarted)
    }

    /// SpringBoard's pid is the record's while that process runs; once it has gone it is looked up again, and the
    /// record keeps the new one.
    @Test func aGoneSpringBoardIsLookedUpAgain() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        #expect(try rig.record()?.springBoardPid == SimulatorUIRig.springBoard)
        // SpringBoard's lookups: a start's accessibility steps are spawns too.
        let spawns = { rig.worktree.runner.commandLines.filter { $0.contains("launchctl list") }.count }
        #expect(spawns() == 1)
        rig.ended.change { $0.insert(SimulatorUIRig.springBoard) }
        // SpringBoard came back as the sample app's process, so the app now reads as the system.
        rig.worktree.runner.stub(["xcrun", "simctl", "spawn"], stdout: SimulatorUIRig.launchctl(90036))
        var system = options
        system.system = true
        let report = try await rig.service.tree(all: false, system, in: &rig.ctx)
        #expect(spawns() == 2 && rig.made.value.last?.springBoardPid == 90036)
        #expect(try rig.record()?.springBoardPid == 90036 && report.tree.notes == nil)
    }

    // MARK: - A companion that stops answering

    @Test func aReadIsResentOnceOnANewCompanion() async throws {
        let fresh = try ScriptedCompanion()
        let rig = try SimulatorUIRig([try Self.losingReads(), fresh])
        defer { rig.remove() }
        let report = try await rig.service.tree(all: false, options, in: &rig.ctx)
        #expect(report.restarted && report.text.hasSuffix("\n" + UIText.restartNote))
        #expect(try rig.detached.starts.count == 2 && fresh.screenReads == 1 && rig.record()?.restarted == true)
    }

    @Test func anActionThatSentInputIsNotResent() async throws {
        let lost = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            return .failure(Self.gone)
        }
        let fresh = try ScriptedCompanion()
        let rig = try SimulatorUIRig([lost, fresh])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tap("id:signInButton", options, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed)
        #expect(error?.message == "the UI driver stopped answering during the tap, so it may or may not have happened")
        #expect(error?.next == Self.checkFirst + "; idb's companion has been restarted")
        // Sent once, and the companion was replaced.
        #expect(lost.hidStreams.count == 1 && fresh.calls.isEmpty && rig.detached.starts.count == 2)
    }

    /// An action whose connection was lost before any touch went out cannot have happened, so it is sent again.
    @Test func anActionThatSentNothingIsResent() async throws {
        let lost = try Self.losingReads()
        let fresh = try ScriptedCompanion()
        let rig = try SimulatorUIRig([lost, fresh])
        defer { rig.remove() }
        let report = try await rig.service.tap("id:signInButton", options, in: &rig.ctx)
        #expect(report.restarted && report.element?.identifier == "signInButton")
        #expect(lost.hidStreams.isEmpty && fresh.hidStreams.count == 1 && rig.detached.starts.count == 2)
    }

    @Test func aSecondLossIsRunnerFailed() async throws {
        let rig = try SimulatorUIRig([try Self.losingReads()])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed
                && error?.message == "idb's companion stopped answering again right after a restart")
        #expect(error?.next == "run `xcd ui stop`, then retry")
        #expect(try error?.details == ["log: \(rig.files().companionLog)"] && rig.detached.starts.count == 2)
    }

    // MARK: - An old companion, a slow one, and the reply check

    @Test func anOldCompanionIsToolMissing() async throws {
        // A reply in the legacy shape: a companion too old to know the COMPLETE format answers so.
        let legacy = Fixture.string("Idb/sample/full.ax.json")
        let cellar = "/opt/homebrew/Cellar/idb-companion/1.7.6/bin/idb_companion"
        for (executable, named) in [(cellar, " (1.7.6)"), (SimulatorUIRig.executable, "")] {
            let old = try ScriptedCompanion { call in
                guard case .accessibilityInfo = call else { return nil }
                return .json(legacy)
            }
            let rig = try SimulatorUIRig([old], executable: executable)
            defer { rig.remove() }
            let error = await #expect(throws: XcdError.self) {
                _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
            }
            #expect(error?.code == .toolMissing
                    && error?.message == "this idb_companion\(named) is older than 1.7.8, which xcd needs")
            #expect(error?.next == "ask the user to upgrade idb's companion (`brew upgrade meta/fb/idb-companion`), "
                    + "then retry" && error?.details.isEmpty == false)
            #expect(try rig.detached.starts.count == 1 && rig.record()?.replyChecked == false)
        }
    }

    /// A missed deadline names the step and the time it had, and is neither restarted nor sent again.
    @Test func aDeadlineNamesTheStep() async throws {
        let slow = try ScriptedCompanion { call in
            guard case .accessibilityInfo = call else { return nil }
            return .failure(RPCError(code: .deadlineExceeded, message: "the call timed out"))
        }
        let rig = try SimulatorUIRig([slow])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed && error?.message == "idb's companion did not answer the read within 5.0s")
        #expect(error?.next == "run `xcd ui stop`, then retry")
        #expect(try error?.details == ["log: \(rig.files().companionLog)"])
        #expect(rig.detached.starts.count == 1 && slow.screenReads == 1)
    }

    /// The first passing reply is written to the record once; the next request's backend starts from it, and the
    /// record is not written again.
    @Test func aPassingReplyCheckIsRecordedOnce() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        #expect(try rig.record()?.replyChecked == true && rig.made.value.map(\.replyChecked) == [false])
        // A mark in the record, which a rewrite would drop.
        let file = try rig.files().companionRecord
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file)))
            as? [String: Any])
        json["mark"] = true
        try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: file))
        _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        #expect(rig.made.value.map(\.replyChecked) == [false, true])
        #expect(try String(contentsOfFile: file, encoding: .utf8).contains("\"mark\""))
    }

    // MARK: - A Mac

    @Test func macDevicesStillUseTheMacSession() async throws {
        let mac = UIServiceMacTests()
        defer { mac.worktree.remove() }
        var (service, ctx) = try mac.setup(FakeAccessibility(app: UIServiceMacTests.app))
        let detached = FakeDetachedProcesses()
        let paths = GlobalPaths(base: mac.worktree.root + "/home")
        let made = Counter()
        service.companions = CompanionSupervisor(detached: detached, runner: mac.worktree.runner, globalPaths: paths,
                                                 environment: [:], isExecutable: { _ in true })
        service.makeCalls = { _ in
            made.increment()
            return FakeCompanionCalls()
        }
        let report = try await service.tree(all: false, mac.options, in: &ctx)
        #expect(report.tree.hidden == true && report.udid == "pid 7")
        #expect(made.value == 0 && detached.starts.isEmpty && !Disk.exists(paths.devicesDirectory))
    }
}

/// An action whose touch went out and that then did not finish may have happened: whatever stopped it, the error
/// says so and says to look at the tree before doing it again, and nothing sends it again.
extension UIServiceIdbTests {
    /// A restart that fails after a touch went out never hides that the touch may have happened: the restart is
    /// only tried, so that the next command finds a companion, and its failure is a detail.
    @Test func aFailedRestartAfterInputStillSaysItMayHaveHappened() async throws {
        let lost = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            return .failure(Self.gone)
        }
        let starts = Counter()
        let rig = try SimulatorUIRig([lost], onStart: {
            guard starts.increment() > 1 else { return }
            throw XcdError(.subprocessFailed, "could not launch \(SimulatorUIRig.executable): Bad CPU type")
        })
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tap("id:signInButton", options, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed)
        #expect(error?.message == "the UI driver stopped answering during the tap, so it may or may not have happened")
        #expect(error?.next == Self.checkFirst)
        #expect(error?.details.first?.hasPrefix("the restart failed: ") == true)
        #expect(try error?.details.last == "log: \(rig.files().companionLog)")
        #expect(lost.hidStreams.count == 1 && starts.value == 2 && rig.detached.starts.count == 1)
    }

    /// An action sent again after a loss that came before any touch, whose touch then goes out on the new companion
    /// before that one is lost too, may have happened: it is not sent a third time, by xcd or by the agent.
    @Test func aSecondLossAfterInputMayHaveHappened() async throws {
        let lostOnTap = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            return .failure(Self.gone)
        }
        let rig = try SimulatorUIRig([try Self.losingReads(), lostOnTap])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tap("id:signInButton", options, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed && error?.message == "idb's companion stopped answering again right "
                + "after a restart, during the tap, so it may or may not have happened")
        #expect(error?.next == Self.checkFirst)
        #expect(try error?.details == ["log: \(rig.files().companionLog)"])
        #expect(lostOnTap.hidStreams.count == 1 && rig.detached.starts.count == 2)
    }

    /// The look at the front application that the tree after a tap starts with, missing its deadline, is no answer:
    /// an app leaving the front can leave it unanswered (seen after Home on a busy Mac). The tree's own read answers,
    /// and the command succeeds.
    @Test func aStalledFrontLookAfterTheTapIsNoAnswer() async throws {
        let late = try ScriptedCompanion { call in
            guard case .accessibilityInfo(let request) = call, request.keys == ["pid"] else { return nil }
            return .failure(RPCError(code: .deadlineExceeded, message: "the call timed out"))
        }
        let rig = try SimulatorUIRig([late])
        defer { rig.remove() }
        var withTree = options
        withTree.tree = true
        _ = try await rig.service.tap("id:signInButton", withTree, in: &rig.ctx)
        #expect(late.hidStreams.count == 1 && rig.detached.starts.count == 1)
    }

    /// A deadline missed after the tap went out, on the tree's read after it, still ends the command, though the
    /// engine reports the tap done. The tap went out, so it is not to be sent again before the tree says whether it
    /// happened.
    @Test func aDeadlineAfterTheEngineFinishedStillEndsTheCommand() async throws {
        let tapped = Mutex(false)
        let late = try ScriptedCompanion { call in
            if case .hid = call { tapped.withLock { $0 = true } }
            guard case .accessibilityInfo(let request) = call, request.keys != ["pid"], tapped.withLock({ $0 }) else {
                return nil
            }
            return .failure(RPCError(code: .deadlineExceeded, message: "the call timed out"))
        }
        let rig = try SimulatorUIRig([late])
        defer { rig.remove() }
        var withTree = options
        withTree.tree = true
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tap("id:signInButton", withTree, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed)
        #expect(error?.message == "idb's companion did not answer the read within 5.0s during the tap, so it may or "
                + "may not have happened")
        #expect(error?.next == Self.checkFirst)
        #expect(try error?.details == ["log: \(rig.files().companionLog)"])
        #expect(late.hidStreams.count == 1 && rig.detached.starts.count == 1)
    }

    /// The tap's own call missed its deadline: the companion may have carried it out, so it is never sent again.
    @Test func aDeadlineOnTheTapItselfMayHaveHappened() async throws {
        let late = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            return .failure(RPCError(code: .deadlineExceeded, message: "the call timed out"))
        }
        let rig = try SimulatorUIRig([late])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tap("id:signInButton", options, in: &rig.ctx)
        }
        #expect(error?.code == .runnerFailed)
        #expect(error?.message == "idb's companion did not answer the tap within 5.0s, so it may or may not have "
                + "happened")
        #expect(error?.next == Self.checkFirst)
        #expect(late.hidStreams.count == 1 && rig.detached.starts.count == 1)
    }
}
