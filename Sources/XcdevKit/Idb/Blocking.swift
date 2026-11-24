import Foundation
import GRPCCore
import Synchronization

/// Makes one async call from the engine's synchronous code and waits for it.
enum Blocking {
    /// Runs `call` and waits for it on a semaphore, for `deadline` plus `margin`. Never call it from a
    /// cooperative-pool thread: the call needs one of those threads to run while this one waits, so call it from
    /// `EngineThread`. When the wait runs out, the call is cancelled and `.deadline` is thrown at once, without
    /// waiting for the call to end. Every thrown error is a `BackendError` (see `BackendError.from`); a missed
    /// deadline carries `deadline`, the time the call was given.
    static func run<T: Sendable>(step: String, deadline: Duration, margin: Duration = .seconds(1),
                                 _ call: @escaping @Sendable () async throws -> T) throws -> T {
        assert(withUnsafeCurrentTask { $0 == nil }, "Blocking.run waits on a semaphore; call it from EngineThread")
        let outcome = Outcome<T>()
        let task = Task {
            do {
                outcome.finish(.success(try await call()))
            } catch {
                outcome.finish(.failure(error))
            }
        }
        let limit = deadline + margin
        guard let result = outcome.wait(seconds: DurationText.seconds(limit)) else {
            task.cancel()
            throw BackendError(kind: .deadline, step: step,
                               message: "idb's companion did not answer within \(DurationText.format(limit))",
                               deadline: deadline)
        }
        do {
            return try result.get()
        } catch {
            var failure = BackendError.from(error, step: step)
            if failure.kind == .deadline, failure.deadline == nil { failure.deadline = deadline }
            throw failure
        }
    }

    /// A call's result, handed from its task to the thread waiting for it.
    private final class Outcome<T: Sendable>: Sendable {
        private let done = DispatchSemaphore(value: 0)
        private let result = Mutex<Result<T, any Error>?>(nil)

        func finish(_ result: Result<T, any Error>) {
            self.result.withLock { $0 = result }
            done.signal()
        }

        /// The result once the call has finished; nil when it has not within `seconds`.
        func wait(seconds: Double) -> Result<T, any Error>? {
            guard done.wait(timeout: .now() + seconds) == .success else { return nil }
            return result.withLock { $0 }
        }
    }
}

extension BackendError {
    /// The words idb's companion uses when the simulator's accessibility service names no frontmost application, as
    /// it does for a moment after a boot or an app's launch.
    private static let noFrontmostApplication = "named no frontmost application"

    /// What a call's error means to the engine. A `BackendError` keeps its own kind and step.
    static func from(_ error: any Error, step: String) -> BackendError {
        if let error = error as? BackendError { return error }
        guard let error = error as? RPCError else {
            return BackendError(kind: .failed, step: step, message: String(describing: error))
        }
        let kind: Kind = switch error.code {
        case .unavailable: .unreachable
        case .deadlineExceeded: .deadline
        case .internalError where error.message.contains(noFrontmostApplication): .nothingInFront
        default: .failed
        }
        return BackendError(kind: kind, step: step, message: error.message)
    }
}
