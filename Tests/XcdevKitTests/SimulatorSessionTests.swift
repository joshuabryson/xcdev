import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension DriverSystem {
    /// A clock that moves only when the driver pauses, and every process alive but the `ended` ones.
    static func standingStill(_ clock: Shared<Double>, ended: Shared<Set<Int32>> = Shared([])) -> DriverSystem {
        DriverSystem(now: { clock.value }, pause: { seconds in clock.change { $0 += seconds } },
                     alive: { !ended.value.contains($0) })
    }
}

/// One request on a simulator: the real engine and driver over `IdbBackend`, over a companion that answers with the
/// recordings of the sample screen. The driver's clock stands still unless a test moves it, and its pauses wait for
/// nothing.
@Suite struct SimulatorSessionTests {
    static let bundle = SimulatorUIRig.bundle
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xcd session \(UUID().uuidString)").path
    var refFile: String { folder + "/state/ui-sim-iphone.json" }

    static func record(bootedAt: Double = 1_791_000_000, replyChecked: Bool = false,
                       springBoardPid: Int32? = SimulatorUIRig.springBoard) -> CompanionRecord {
        CompanionRecord(pid: 50_001, startTime: 1_791_030_001, executable: SimulatorUIRig.executable, version: nil,
                        socket: "/tmp/xcd-idb-U.sock", bootedAt: bootedAt, startedAt: SimulatorUIRig.started,
                        replyChecked: replyChecked, springBoardPid: springBoardPid)
    }

    /// A session over `companion`, whose driver's clock reads `clock`.
    func session(_ companion: any CompanionCalls, record: CompanionRecord = record(),
                 clock: Shared<Double> = Shared(1_000)) -> SimulatorSession {
        SimulatorSession(device: "iphone", udid: "U", refFile: refFile, companion: record,
                         makeCalls: { _ in companion }, waitMargin: .patient, system: .standingStill(clock))
    }

    static let appTree = TreeRequest(bundleId: bundle, system: false, all: false)
    static let systemTree = TreeRequest(bundleId: nil, system: true, all: false)

    static func tap(_ target: TargetSpec, system: Bool = false, tree: Bool = false) -> TargetRequest {
        var request = TargetRequest(bundleId: system ? nil : bundle, system: system, target: target, role: nil,
                                    index: nil, timeout: 2, gone: false)
        request.tree = tree
        return request
    }

    func remove() { try? FileManager.default.removeItem(atPath: folder) }

    @Test func aRequestLoadsAndSavesTheRefs() async throws {
        defer { remove() }
        let companion = try ScriptedCompanion()
        let read: SimulatorOutcome<TreeResult> = try await session(companion).perform(RunnerProtocol.treePath,
                                                                                      Self.appTree)
        let signIn = try #require(try read.result.get().elements.first { $0.identifier == "signInButton" })
        let ref = try #require(signIn.ref)
        let saved = SimulatorRefStore.load(refFile, bootedAt: Self.record().bootedAt)
        #expect(saved.refs[ref] != nil && saved.refNodes[ref] != nil && saved.bootedAt == Self.record().bootedAt)
        #expect(saved.memory.appPids == [Self.bundle: 90036])

        // The next command makes a new session, which finds the ref without a tree of its own.
        let next = try ScriptedCompanion()
        let tapped: SimulatorOutcome<ActionResult> = try await session(next).perform(RunnerProtocol.tapPath,
                                                                                     Self.tap(.ref(ref)))
        let action = try tapped.result.get()
        #expect(action.element?.identifier == "signInButton" && action.x == 201 && action.y == 314)
        #expect(tapped.inputSent && !tapped.connectionLost && tapped.backendError == nil)
        #expect(next.hidStreams.count == 1 && next.screenReads == 0)

        // Refs saved under another boot mean nothing to this one.
        let rebooted = session(try ScriptedCompanion(), record: Self.record(bootedAt: 1_791_500_000))
        let stale: SimulatorOutcome<ActionResult> = try await rebooted.perform(RunnerProtocol.tapPath,
                                                                               Self.tap(.ref(ref)))
        guard case .failure(let failure) = stale.result else {
            Issue.record("a ref of another boot was tapped")
            return
        }
        #expect(failure.code == RunnerFailure.Code.staleRef && !stale.inputSent)
    }

    /// Each call a companion was asked, named as xcd's steps name them.
    static func steps(_ companion: ScriptedCompanion) -> [String] {
        companion.calls.map { call in
            switch call {
            case .accessibilityInfo(let request) where request.hasPoint: "point read"
            case .accessibilityInfo(let request) where request.keys == ["pid"]: "front"
            case .accessibilityInfo: "read"
            case .hid: "hid"
            case .listApps: "app list"
            case .describe: "describe"
            case .hingeAngle: "hinge angle"
            case .getOrientation: "orientation"
            case .setOrientation: "set orientation"
            }
        }
    }

    /// A point tap and a ref tap, each a new command after a tree, make only the calls the tap needs (spec §1's
    /// 0.25 s bars rest on them): the app's process is in the ref file, so nothing is read to learn whether the app
    /// runs before or after the tap. A first command, with no process saved, asks the app list once.
    @Test func aPointTapAndARefTapMakeOnlyTheCallsTheyNeed() async throws {
        defer { remove() }
        let first = try ScriptedCompanion()
        let point = Self.tap(.point(x: 201, y: 314))
        let cold: SimulatorOutcome<ActionResult> = try await session(first).perform(RunnerProtocol.tapPath, point)
        _ = try cold.result.get()
        #expect(Self.steps(first) == ["app list", "hid"])

        let read: SimulatorOutcome<TreeResult> = try await session(try ScriptedCompanion())
            .perform(RunnerProtocol.treePath, Self.appTree)
        let ref = try #require(try read.result.get().elements.first { $0.identifier == "signInButton" }?.ref)
        let pointed = try ScriptedCompanion()
        let warm: SimulatorOutcome<ActionResult> = try await session(pointed).perform(RunnerProtocol.tapPath, point)
        _ = try warm.result.get()
        #expect(Self.steps(pointed) == ["hid"])
        let reffed = try ScriptedCompanion()
        let byRef: SimulatorOutcome<ActionResult> = try await session(reffed).perform(RunnerProtocol.tapPath,
                                                                                     Self.tap(.ref(ref)))
        #expect(try byRef.result.get().element?.identifier == "signInButton")
        #expect(Self.steps(reffed) == ["front", "point read", "hid"])
    }

    @Test func theLastGestureCrossesCommands() async throws {
        defer { remove() }
        let clock = Shared(1_000.0)
        let scope = ActionScope(bundleId: Self.bundle, system: false, timeout: 2, tree: false)
        let swipe = SwipeRequest(scope: scope, direction: .up, on: nil, from: nil, to: nil)
        let swiped: SimulatorOutcome<ActionResult> = try await session(try ScriptedCompanion(), clock: clock)
            .perform(RunnerProtocol.swipePath, swipe)
        _ = try swiped.result.get()
        #expect(SimulatorRefStore.load(refFile, bootedAt: Self.record().bootedAt).memory.lastGesture == 1_000)

        // Half a second later the next command's first read waits for the screen to hold still: two reads, not one.
        clock.change { $0 += 0.5 }
        let next = try ScriptedCompanion()
        let read: SimulatorOutcome<TreeResult> = try await session(next, clock: clock).perform(RunnerProtocol.treePath,
                                                                                              Self.appTree)
        _ = try read.result.get()
        #expect(next.screenReads == 2)
        // That read used the gesture up, so the one after it reads once.
        let after = try ScriptedCompanion()
        let again: SimulatorOutcome<TreeResult> = try await session(after, clock: clock)
            .perform(RunnerProtocol.treePath, Self.appTree)
        _ = try again.result.get()
        #expect(after.screenReads == 1)
    }

    /// A point tap in the command after a swipe: half a second later it reads until the screen holds still before the
    /// touch, as the swipe's momentum may still be moving it (spec §7); a second and a half later only the tap goes
    /// out, as in `aPointTapAndARefTapMakeOnlyTheCallsTheyNeed`.
    @Test(arguments: [(0.5, true), (1.5, false)])
    func aPointTapRightAfterASwipeInTheCommandBeforeSettles(after: Double, settles: Bool) async throws {
        defer { remove() }
        let clock = Shared(1_000.0)
        let scope = ActionScope(bundleId: Self.bundle, system: false, timeout: 2, tree: false)
        let swipe = SwipeRequest(scope: scope, direction: .up, on: nil, from: nil, to: nil)
        let swiped: SimulatorOutcome<ActionResult> = try await session(try ScriptedCompanion(), clock: clock)
            .perform(RunnerProtocol.swipePath, swipe)
        _ = try swiped.result.get()
        clock.change { $0 += after }
        let next = try ScriptedCompanion()
        let tapped: SimulatorOutcome<ActionResult> = try await session(next, clock: clock)
            .perform(RunnerProtocol.tapPath, Self.tap(.point(x: 201, y: 314)))
        _ = try tapped.result.get()
        let steps = Self.steps(next)
        #expect(steps.last == "hid" && steps.filter { $0 == "hid" }.count == 1, "\(steps)")
        #expect(next.screenReads == (settles ? 2 : 0), "\(steps)")
    }

    @Test func notesAreStampedOntoTheTree() async throws {
        defer { remove() }
        let companion = try ScriptedCompanion()
        // SpringBoard is not in front, so a tree of the system has only a stand-in, and says why.
        let system: SimulatorOutcome<TreeResult> = try await session(companion).perform(RunnerProtocol.treePath,
                                                                                        Self.systemTree)
        #expect(try system.result.get().notes == [SimulatorDriver.systemOnlyNote])
        // An action's `--tree` carries them too.
        let tapped: SimulatorOutcome<ActionResult> = try await session(companion)
            .perform(RunnerProtocol.tapPath, Self.tap(.point(x: 201, y: 314), system: true, tree: true))
        #expect(try tapped.result.get().tree?.notes == [SimulatorDriver.systemOnlyNote])
        // A read with nothing to say has no notes.
        let app: SimulatorOutcome<TreeResult> = try await session(companion).perform(RunnerProtocol.treePath,
                                                                                     Self.appTree)
        #expect(try app.result.get().notes == nil)
    }

    /// SpringBoard is told by the pid the record holds: given the app's pid, the app reads as the system.
    @Test func springBoardIsTheProcessTheRecordNames() async throws {
        defer { remove() }
        let session = session(try ScriptedCompanion(), record: Self.record(springBoardPid: 90036))
        let system: SimulatorOutcome<TreeResult> = try await session.perform(RunnerProtocol.treePath, Self.systemTree)
        let tree = try system.result.get()
        #expect(tree.notes == nil && tree.elements.contains { $0.identifier == "signInButton" })
    }

    /// The backend starts from the record's reply check: with no reply read, the outcome says what the record said.
    @Test func theReplyCheckStartsFromTheRecord() async throws {
        defer { remove() }
        let failing = try ScriptedCompanion { call in
            guard case .accessibilityInfo = call else { return nil }
            return .failure(RPCError(code: .internalError, message: "boom"))
        }
        for checked in [false, true] {
            let outcome: SimulatorOutcome<TreeResult> = try await session(failing, record: Self.record(
                replyChecked: checked)).perform(RunnerProtocol.treePath, Self.appTree)
            #expect(outcome.replyCheckPassed == checked && outcome.backendError?.kind == .failed)
            guard case .failure = outcome.result else {
                Issue.record("a read that failed gave a tree")
                continue
            }
        }
        let passing: SimulatorOutcome<TreeResult> = try await session(try ScriptedCompanion())
            .perform(RunnerProtocol.treePath, Self.appTree)
        #expect(passing.replyCheckPassed)
    }

    /// A lost connection and the input sent before it are the outcome's, for the service to decide what comes next.
    @Test func theOutcomeSaysWhatTheConnectionDid() async throws {
        defer { remove() }
        let gone = RPCError(code: .unavailable, message: "the socket closed")
        let lostOnTap = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            return .failure(gone)
        }
        let tapped: SimulatorOutcome<ActionResult> = try await session(lostOnTap)
            .perform(RunnerProtocol.tapPath, Self.tap(.id("signInButton")))
        #expect(tapped.connectionLost && tapped.inputSent && tapped.backendError?.kind == .unreachable)
        let lostOnRead = try ScriptedCompanion { call in
            guard case .accessibilityInfo = call else { return nil }
            return .failure(gone)
        }
        let read: SimulatorOutcome<ActionResult> = try await session(lostOnRead)
            .perform(RunnerProtocol.tapPath, Self.tap(.id("signInButton")))
        #expect(read.connectionLost && !read.inputSent && lostOnRead.hidStreams.isEmpty)
    }

    /// 40 characters typed into the focused field of the keyboard recording: a second of key strokes.
    static let typing = TypeRequest(scope: ActionScope(bundleId: bundle, system: false, timeout: 2, tree: false),
                                    text: String(repeating: "a", count: 40), into: nil, clear: false, submit: false)

    /// The deadline the first accessibility read of `companion` was given.
    static func firstReadDeadline(_ companion: FakeCompanionCalls) throws -> Duration {
        let read = zip(companion.calls, companion.deadlines).first { call, _ in
            if case .accessibilityInfo = call { return true }
            return false
        }
        return try #require(read?.1)
    }

    /// In a batch, the keys sent by one request still take time in the next: its first read is given what is left of
    /// them on top of the usual deadline.
    @Test func theKeysClockCarriesToTheNextRequest() async throws {
        defer { remove() }
        let clock = Shared(1_000.0)
        let session = session(try ScriptedCompanion("keyboard"), clock: clock)
        let start = SimulatorCarry(refs: .empty, calls: try ScriptedCompanion("keyboard"),
                                   socket: Self.record().socket, keysTakenBy: nil)
        let (typed, afterTyping): (SimulatorOutcome<ActionResult>, SimulatorCarry) = try await session
            .perform(RunnerProtocol.typePath, Self.typing, carried: start)
        #expect(try typed.result.get().method == "keyboard")
        let keysTakenBy = try #require(afterTyping.keysTakenBy)
        #expect(keysTakenBy > clock.value)

        let reading = try FakeCompanionCalls(recording: Fixture.url("Idb/keyboard"))
        var carry = afterTyping
        carry.calls = reading
        let (read, _): (SimulatorOutcome<TreeResult>, SimulatorCarry) = try await session
            .perform(RunnerProtocol.treePath, Self.appTree, carried: carry)
        _ = try read.result.get()
        #expect(try Self.firstReadDeadline(reading) > IdbBackend.callDeadline)
    }

    /// A request on its own loads the refs, makes its client, closes it, and saves the refs, as before batches: the
    /// keys typed by one command are not carried into the next, whose first read gets the usual deadline.
    @Test func theOneShotPerformIsUnchanged() async throws {
        defer { remove() }
        let typed: SimulatorOutcome<ActionResult> = try await session(try ScriptedCompanion("keyboard"))
            .perform(RunnerProtocol.typePath, Self.typing)
        #expect(try typed.result.get().method == "keyboard" && Disk.exists(refFile))
        let reading = try FakeCompanionCalls(recording: Fixture.url("Idb/keyboard"))
        let read: SimulatorOutcome<TreeResult> = try await session(reading).perform(RunnerProtocol.treePath,
                                                                                    Self.appTree)
        _ = try read.result.get()
        #expect(try Self.firstReadDeadline(reading) == IdbBackend.callDeadline)
    }

    @Test func aReplyTheEngineCannotGiveIsRunnerFailed() async throws {
        defer { remove() }
        // A tree asked for as an action's result: the engine's reply is not one.
        let error = await #expect(throws: XcdError.self) {
            let _: SimulatorOutcome<ActionResult> = try await session(try ScriptedCompanion())
                .perform(RunnerProtocol.treePath, Self.appTree)
        }
        #expect(error?.code == .runnerFailed && error?.message == "the UI driver gave a reply xcd could not read")
        #expect(error?.next == "run `xcd ui stop`, then retry")
    }
}
