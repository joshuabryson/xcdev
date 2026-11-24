import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The bridge from the engine's thread to async calls: `Blocking.run`, the errors it throws, and the thread itself.
/// Every `Blocking.run` here is made from `EngineThread`, as the engine makes it, never from a task.
@Suite struct BlockingTests {
    @Test func aMissedDeadlineIsABackendDeadlineError() async {
        let calls = FakeCompanionCalls([.json("[]")], delay: .milliseconds(500))
        let (outcome, elapsed) = await EngineThread.timed {
            try Blocking.run(step: "read", deadline: .milliseconds(100), margin: .milliseconds(100)) {
                try await calls.accessibilityInfo(Idb_AccessibilityInfoRequest(), deadline: .milliseconds(100))
            }
        }
        #expect(elapsed < .milliseconds(400))
        #expect(outcome.backendError?.kind == .deadline)
        #expect(outcome.backendError?.step == "read" && outcome.backendError?.deadline == .milliseconds(100))
    }

    /// The companion's own word that a call ran out of time names the time the call was given, as a wait that ran
    /// out does.
    @Test func aDeadlineTheCompanionReportsCarriesTheCallsDeadline() async {
        let (outcome, _) = await EngineThread.timed {
            try Blocking.run(step: "read", deadline: .seconds(5), margin: .patient) { () async throws -> Int in
                throw RPCError(code: .deadlineExceeded, message: "the call timed out")
            }
        }
        #expect(outcome.backendError == BackendError(kind: .deadline, step: "read", message: "the call timed out",
                                                     deadline: .seconds(5)))
    }

    /// A call stuck where cancellation does not reach still lets the caller go at its deadline, and is cancelled.
    @Test func aCallThatIgnoresCancellationDoesNotHoldTheCaller() async {
        let gate = Gate()
        let cancelled = Shared<Bool?>(nil)
        let ended = DispatchSemaphore(value: 0)
        let (outcome, elapsed) = await EngineThread.timed {
            try Blocking.run(step: "tap", deadline: .milliseconds(100), margin: .milliseconds(100)) {
                await gate.wait()
                cancelled.set(Task.isCancelled)
                ended.signal()
            }
        }
        gate.open()
        let finished = await EngineThread.run { ended.wait(timeout: .now() + DurationText.seconds(.patient)) }
        #expect(elapsed < .milliseconds(400))
        #expect(outcome.backendError?.kind == .deadline)
        #expect(outcome.backendError?.step == "tap")
        #expect(finished == .success && cancelled.value == true)
    }

    @Test func aCallsOwnErrorComesBackAsABackendErrorWithItsStep() async throws {
        let (outcome, _) = await EngineThread.timed {
            try Blocking.run(step: "keys", deadline: .patient) { () async throws -> Int in
                throw RPCError(code: .unavailable, message: "the socket closed")
            }
        }
        #expect(outcome.backendError == BackendError(kind: .unreachable, step: "keys", message: "the socket closed"))
        let (answered, _) = await EngineThread.timed { try Blocking.run(step: "read", deadline: .patient) { 7 } }
        #expect(try answered.get() == 7)
    }

    @Test func grpcErrorsMapToBackendErrorKinds() {
        func mapped(_ error: any Error) -> BackendError { BackendError.from(error, step: "read") }
        #expect(mapped(RPCError(code: .unavailable, message: "no companion")).kind == .unreachable)
        #expect(mapped(RPCError(code: .deadlineExceeded, message: "late")).kind == .deadline)
        let noFront = "The simulator's accessibility service named no frontmost application"
        #expect(mapped(RPCError(code: .internalError, message: noFront)).kind == .nothingInFront)
        #expect(mapped(RPCError(code: .internalError, message: "boom"))
                == BackendError(kind: .failed, step: "read", message: "boom"))
        // A point read where nothing is stays a plain failure; the backend decides what it means.
        #expect(mapped(RPCError(code: .internalError, message: "No accessibility element at (1, 2)")).kind == .failed)
        #expect(mapped(RPCError(code: .notFound, message: noFront)).kind == .failed)
        #expect(mapped(CocoaError(.fileNoSuchFile)).kind == .failed)
        let tooOld = BackendError(kind: .tooOld, step: "version check", message: "legacy reply")
        #expect(mapped(tooOld) == tooOld)
        #expect(tooOld.description == "version check: legacy reply")
    }

    @Test func theEngineThreadHasAnEightMegabyteStack() async {
        let size = await EngineThread.run { Thread.current.stackSize }
        #expect(size == 8 << 20)
    }
}
