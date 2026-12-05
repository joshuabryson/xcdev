import Foundation
import Synchronization

/// One clone's refs and client to its companion, kept by one process for a batch of requests under the clone's `ui`
/// lock: a step file's steps. The refs stay in memory and are saved once, when the batch ends. The client is kept while
/// the companion is the one it was made for and the connection holds. A restart starts a new companion process on the
/// same socket path, and that one gets a new client; the old one is closed. Once the batch has ended, nothing is sent.
final class SimulatorBatch: Sendable {
    let target: CompanionTarget
    private let state: Mutex<State>

    /// A request sent through a batched service after the batch ended: it would hold no lock, and its client and refs
    /// would never be closed or saved.
    static let ended = XcdError(.internalError, "a ui request was sent after its batch ended",
                                next: "send ui requests from inside the batch's body")

    private struct State {
        /// The client and what the last request left; nil before the first request.
        var carry: SimulatorCarry?
        /// The companion process the client may be used for; nil when it may not be used again: before the first
        /// request, and once its connection was lost. Such a client is closed when the next one is made.
        var madeFor: (pid: Int32, startTime: Double)?
        /// What the next request starts from, and what the batch's end saves.
        var refs: SimulatorRefs
        var ended = false
    }

    init(target: CompanionTarget, refs: SimulatorRefs) {
        self.target = target
        state = Mutex(State(carry: nil, madeFor: nil, refs: refs))
    }

    /// Throws `ended` once the batch has ended.
    func checkOpen() throws {
        if state.withLock({ $0.ended }) { throw Self.ended }
    }

    /// What a request on `record`'s companion starts from: the client kept while it may be used for that companion,
    /// otherwise a new one from `makeCalls`, after the old one is closed. The keys clock is the app's, so it stays.
    /// Throws `ended` once the batch has ended.
    func carry(for record: CompanionRecord,
               makeCalls: @Sendable (CompanionRecord) -> any CompanionCalls) throws -> SimulatorCarry {
        try state.withLock { state in
            if state.ended { throw Self.ended }
            if let kept = state.carry, kept.socket == record.socket,
               state.madeFor?.pid == record.pid, state.madeFor?.startTime == record.startTime {
                return SimulatorCarry(refs: state.refs, calls: kept.calls, socket: kept.socket,
                                      keysTakenBy: kept.keysTakenBy)
            }
            (state.carry?.calls as? CompanionConnection)?.close()
            let made = SimulatorCarry(refs: state.refs, calls: makeCalls(record), socket: record.socket,
                                      keysTakenBy: state.carry?.keysTakenBy)
            state.carry = made
            state.madeFor = (record.pid, record.startTime)
            return made
        }
    }

    /// Keeps what a request left for the next one. A client whose connection was lost is never used again, even when
    /// the companion stays the same process: a restart that is refused leaves it in place.
    func keep(_ carry: SimulatorCarry, connectionLost: Bool) {
        state.withLock { state in
            // A request still running when the batch ended: its refs come too late to be saved.
            guard !state.ended else { return }
            state.carry = carry
            state.refs = carry.refs
            if connectionLost { state.madeFor = nil }
        }
    }

    /// Closes the client and gives the refs to save. Every request after it throws `ended`.
    func end() -> SimulatorRefs {
        state.withLock { state in
            (state.carry?.calls as? CompanionConnection)?.close()
            state.carry = nil
            state.madeFor = nil
            state.ended = true
            return state.refs
        }
    }
}
