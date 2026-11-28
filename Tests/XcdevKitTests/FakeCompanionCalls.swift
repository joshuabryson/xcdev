import Foundation
import SwiftProtobuf
import Synchronization
@testable import XcdevKit

/// A `CompanionCalls` that answers from one queue of canned replies, in the order the calls come, and records every
/// call with its deadline. With a `delay`, each reply waits that long first, as a slow companion does; the wait ends
/// early when the call is cancelled. A call with no reply left, or whose reply is for another kind of call, throws
/// `FakeCompanionCalls.Unanswered`, which names the call.
///
/// Made with `init(recording:)`, it answers from a recording of idb's companion instead (see there).
final class FakeCompanionCalls: CompanionCalls {
    /// One call, as the fake received it.
    enum Call: Equatable, Sendable {
        case accessibilityInfo(Idb_AccessibilityInfoRequest)
        case hid([Idb_HIDEvent])
        case getOrientation
        case setOrientation(Idb_HIDEvent.HIDOrientationType)
        case listApps
        case describe
        case hingeAngle
    }

    /// A canned answer: what a call returns, `.done` for a call that returns nothing, or an error it throws.
    enum Reply: Sendable {
        case json(String)
        case orientation(Idb_GetOrientationResponse.Orientation)
        case apps([Idb_InstalledAppInfo])
        case target(Idb_TargetDescription)
        case angle(Double)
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

    /// A call the recording holds no answer for.
    struct Unrecorded: Error, CustomStringConvertible {
        let call: Call

        var description: String { "the recording holds no answer for \(call)" }
    }

    /// One recorded call and the companion's answer to it.
    private struct Recorded {
        let call: Call
        let reply: Reply
    }

    /// The replies still to give, and what was asked so far. With a recording, `replies` is unused.
    private struct State {
        var replies: [Reply]
        var recorded: [Recorded]?
        var calls: [Call] = []
        var deadlines: [Duration] = []
    }

    let delay: Duration
    private let state: Mutex<State>

    init(_ replies: [Reply] = [], delay: Duration = .zero) {
        self.delay = delay
        state = Mutex(State(replies: replies))
    }

    /// Answers from the recording in `folder` (`Fixtures/Idb/<screen>`), whose `calls.json` lists each call idb's
    /// companion was asked, its request as protobuf JSON, and the file holding the answer. A call gets the answer to
    /// the recorded call of its kind whose request is equal, as often as it is asked; a call the recording does not
    /// hold throws `Unrecorded`, which names its request, and so fails the test.
    init(recording folder: URL) throws {
        delay = .zero
        let list = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("calls.json")))
        let recorded = try (list as? [[String: Any]] ?? []).map { try Self.recorded($0, in: folder) }
        state = Mutex(State(replies: [], recorded: recorded))
    }

    /// One entry of `calls.json`, read.
    private static func recorded(_ entry: [String: Any], in folder: URL) throws -> Recorded {
        let file = folder.appendingPathComponent(entry["file"] as? String ?? "")
        let answer = try String(contentsOf: file, encoding: .utf8)
        let request = try JSONSerialization.data(withJSONObject: entry["request"] ?? [:])
        switch entry["call"] as? String {
        case "accessibility_info":
            let request = try Idb_AccessibilityInfoRequest(jsonString: String(decoding: request, as: UTF8.self))
            return Recorded(call: .accessibilityInfo(request), reply: .json(answer))
        case "describe":
            return Recorded(call: .describe,
                            reply: .target(try Idb_TargetDescriptionResponse(jsonString: answer).targetDescription))
        case "list_apps":
            return Recorded(call: .listApps, reply: .apps(try Idb_ListAppsResponse(jsonString: answer).apps))
        case "get_orientation":
            return Recorded(call: .getOrientation,
                            reply: .orientation(try Idb_GetOrientationResponse(jsonString: answer).orientation))
        default:
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
        }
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

    func hingeAngle(deadline: Duration) async throws -> Double {
        try await answer(.hingeAngle, deadline: deadline) { reply in
            if case .angle(let angle) = reply { return angle }
            return nil
        }
    }

    /// Records the call, takes the next reply (or the recorded one), and waits out the delay. Returns what `fits` takes
    /// from the reply, or throws the reply's error, `Unrecorded` when a recording has no answer, or `Unanswered` when
    /// there is no reply or it does not fit.
    private func answer<Value>(_ call: Call, deadline: Duration, _ fits: (Reply) -> Value?) async throws -> Value {
        let reply = try state.withLock { state -> Reply? in
            state.calls.append(call)
            state.deadlines.append(deadline)
            if let recorded = state.recorded {
                guard let match = recorded.first(where: { $0.call == call }) else { throw Unrecorded(call: call) }
                return match.reply
            }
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
