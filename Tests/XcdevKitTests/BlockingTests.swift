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
        #expect(outcome.backendError?.step == "read")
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

extension Duration {
    /// A deadline no call in these tests comes near, even while other tests hold Swift's threads for seconds, as the
    /// whole suite run in parallel does: a test that is not about deadlines uses it, so only a broken call fails it.
    static let patient: Duration = .seconds(30)
}

extension EngineThread {
    /// Runs `body` on the engine's thread, as the engine runs a request, and times it there. A test's own wait to
    /// resume afterwards, on a thread of Swift's pool that other tests may be holding, is not counted.
    static func timed<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async
        -> (result: Result<T, any Error>, elapsed: Duration) {
        await run {
            let start = ContinuousClock.now
            let result = Result { try body() }
            return (result, ContinuousClock.now - start)
        }
    }
}

extension Result {
    /// The `BackendError` this result failed with; nil when it succeeded or failed with another error.
    var backendError: BackendError? {
        guard case .failure(let error) = self else { return nil }
        return error as? BackendError
    }
}
