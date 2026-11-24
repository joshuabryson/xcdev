import Foundation

/// The thread the UI engine runs a request on. The engine is synchronous and waits for each call to idb's companion
/// with `Blocking.run`, which must never wait on a thread of Swift's cooperative pool; this is a plain thread instead.
enum EngineThread {
    /// The main thread's size, since a deep tree is read recursively.
    static let stackSize = 8 << 20

    /// Runs `body` on a new thread with an 8 MB stack and resumes with its result.
    static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: body()) }
            thread.stackSize = stackSize
            thread.start()
        }
    }
}
