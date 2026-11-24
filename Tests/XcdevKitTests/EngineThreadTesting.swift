@testable import XcdevKit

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
