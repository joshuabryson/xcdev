import Synchronization
@testable import XcdevKit

/// A `CompanionCalls` that answers from one queue of canned replies, in the order the calls come, and records every
/// call with its deadline. With a `delay`, each reply waits that long first, as a slow companion does; the wait ends
/// early when the call is cancelled. A call with no reply left, or whose reply is for another kind of call, throws
/// `FakeCompanionCalls.Unanswered`, which names the call.
final class FakeCompanionCalls: CompanionCalls {
    /// One call, as the fake received it.
    enum Call: Equatable, Sendable {
        case accessibilityInfo(Idb_AccessibilityInfoRequest)
        case hid([Idb_HIDEvent])
        case getOrientation
        case setOrientation(Idb_HIDEvent.HIDOrientationType)
        case listApps
        case describe
    }

    /// A canned answer: what a call returns, `.done` for a call that returns nothing, or an error it throws.
    enum Reply: Sendable {
        case json(String)
        case orientation(Idb_GetOrientationResponse.Orientation)
        case apps([Idb_InstalledAppInfo])
        case target(Idb_TargetDescription)
        case done
        case failure(any Error)
    }

    /// A call the queue had no fitting reply for.
    struct Unanswered: Error, CustomStringConvertible {
        let call: Call
        /// The reply that did not fit; nil when the queue was empty.
        let reply: Reply?

        var description: String {
            guard let reply else { return "the fake companion has no reply left for \(call)" }
            return "the fake companion's next reply, \(reply), does not answer \(call)"
        }
    }

    /// The replies still to give, and what was asked so far.
    private struct State {
        var replies: [Reply]
        var calls: [Call] = []
        var deadlines: [Duration] = []
    }

    let delay: Duration
    private let state: Mutex<State>

    init(_ replies: [Reply] = [], delay: Duration = .zero) {
        self.delay = delay
        state = Mutex(State(replies: replies))
    }

    /// Every call, in order.
    var calls: [Call] { state.withLock { $0.calls } }
    /// Each call's deadline, in the order of `calls`.
    var deadlines: [Duration] { state.withLock { $0.deadlines } }

    /// Adds replies to the end of the queue.
    func queue(_ replies: Reply...) { state.withLock { $0.replies += replies } }

    func accessibilityInfo(_ request: Idb_AccessibilityInfoRequest, deadline: Duration) async throws -> String {
        try await answer(.accessibilityInfo(request), deadline: deadline) { reply in
            if case .json(let json) = reply { return json }
            return nil
        }
    }

    func hid(_ events: [Idb_HIDEvent], deadline: Duration) async throws {
        try await answer(.hid(events), deadline: deadline, Self.done)
    }

    func getOrientation(deadline: Duration) async throws -> Idb_GetOrientationResponse.Orientation {
        try await answer(.getOrientation, deadline: deadline) { reply in
            if case .orientation(let orientation) = reply { return orientation }
            return nil
        }
    }

    func setOrientation(_ orientation: Idb_HIDEvent.HIDOrientationType, deadline: Duration) async throws {
        try await answer(.setOrientation(orientation), deadline: deadline, Self.done)
    }

    func listApps(deadline: Duration) async throws -> [Idb_InstalledAppInfo] {
        try await answer(.listApps, deadline: deadline) { reply in
            if case .apps(let apps) = reply { return apps }
            return nil
        }
    }

    func describe(deadline: Duration) async throws -> Idb_TargetDescription {
        try await answer(.describe, deadline: deadline) { reply in
            if case .target(let target) = reply { return target }
            return nil
        }
    }

    /// Records the call, takes the next reply, and waits out the delay. Returns what `fits` takes from the reply, or
    /// throws the reply's error, or `Unanswered` when there is no reply or it does not fit.
    private func answer<Value>(_ call: Call, deadline: Duration, _ fits: (Reply) -> Value?) async throws -> Value {
        let reply = state.withLock { state -> Reply? in
            state.calls.append(call)
            state.deadlines.append(deadline)
            return state.replies.isEmpty ? nil : state.replies.removeFirst()
        }
        if delay > .zero { try await Task.sleep(for: delay) }
        guard let reply else { throw Unanswered(call: call, reply: nil) }
        if case .failure(let error) = reply { throw error }
        guard let value = fits(reply) else { throw Unanswered(call: call, reply: reply) }
        return value
    }

    /// The fit for a call that returns nothing.
    private static func done(_ reply: Reply) -> Void? {
        if case .done = reply { return () }
        return nil
    }
}
