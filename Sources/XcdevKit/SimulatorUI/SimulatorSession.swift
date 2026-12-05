import Foundation

/// What one request on a simulator came to: the engine's answer, and what the service needs to decide whether idb's
/// companion is restarted and the request sent again.
struct SimulatorOutcome<Payload> {
    let result: Result<Payload, RunnerFailure>
    /// The connection to the companion was lost, so `result` is not what the engine would have found.
    let connectionLost: Bool
    /// A touch, key, button, or turn went to the companion, so the request may have acted.
    let inputSent: Bool
    /// The last error a call to the companion ended in.
    let backendError: BackendError?
    /// A reply showed the companion serves the XCUITest tree, in this request or before it.
    let replyCheckPassed: Bool
}

/// What one request of a batch hands the next in place of the ref file and a new client: the refs and the driver's
/// memory, the client and the companion's socket it speaks to, and when the keys sent so far will have been taken.
struct SimulatorCarry: Sendable {
    var refs: SimulatorRefs
    var calls: any CompanionCalls
    var socket: String
    /// On the driver's clock; nil before any key was sent.
    var keysTakenBy: Double?
}

/// What the simulator driver asks of the system: the time, a pause, and whether a process runs. Tests stand in for
/// them, so nothing waits and no real process is asked about.
struct DriverSystem: Sendable {
    var now: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    var pause: @Sendable (Double) -> Void = { usleep(useconds_t(max(0, $0) * 1_000_000)) }
    var alive: @Sendable (Int32) -> Bool = { kill($0, 0) == 0 }
}

/// One `ui` request on a simulator: the engine runs in this process, on its own thread, over the driver over idb's
/// companion, with the refs and driver memory of the request before. On its own, a request loads them from the ref
/// file and saves them again after it. In a batch, they come from the request before, with its client and keys
/// clock, and go on to the next.
struct SimulatorSession {
    let device: String
    let udid: String
    let refFile: String
    let companion: CompanionRecord
    /// Makes the client for one request; tests pass one that answers as a recorded companion does.
    let makeCalls: @Sendable (CompanionRecord) -> any CompanionCalls
    /// How long past a call's deadline its wait goes on.
    var waitMargin: Duration = .seconds(1)
    /// The driver's clock, pause, and process check.
    var system = DriverSystem()

    /// What one request's engine left behind, handed back from its thread.
    private struct Finished: Sendable {
        let reply: Data
        let refs: SimulatorRefs
        let notes: [String]
        let connectionLost: Bool
        let inputSent: Bool
        let lastError: BackendError?
        let replyCheckPassed: Bool
        let keysTakenBy: Double?
    }

    /// What the report says of the device; `restarted` when this command replaced a companion that stopped answering.
    func session(restarted: Bool) -> RunnerSession {
        RunnerSession(device: device, udid: udid, restarted: restarted)
    }

    /// The driver, the backend, and the engine are made on the engine's thread and die there; the client is closed
    /// once they are done. The refs are saved whatever the answer, and the reply is read as `MacUISession` reads it.
    func perform<Request: Encodable, Payload: Codable>(_ path: String,
                                                       _ request: Request) async throws -> SimulatorOutcome<Payload> {
        let body = try JSONEncoder().encode(request)
        let saved = SimulatorRefStore.load(refFile, bootedAt: companion.bootedAt)
        let calls = makeCalls(companion)
        let carried = SimulatorCarry(refs: saved, calls: calls, socket: companion.socket, keysTakenBy: nil)
        let finished = await EngineThread.run { [self] in run(path, body, carried) }
        (calls as? CompanionConnection)?.close()
        try SimulatorRefStore.save(finished.refs, to: refFile)
        return try outcome(of: finished)
    }

    /// One request of a batch: the refs, the client, and the keys clock come from the request before and go on to
    /// the next, so nothing is loaded, saved, made, or closed. Refs from an earlier boot mean nothing, as in the file.
    func perform<Request: Encodable, Payload: Codable>(_ path: String, _ request: Request,
                                                       carried: SimulatorCarry) async throws
        -> (SimulatorOutcome<Payload>, SimulatorCarry) {
        let body = try JSONEncoder().encode(request)
        var carried = carried
        if carried.refs.bootedAt != companion.bootedAt { carried.refs = .empty }
        let start = carried
        let finished = await EngineThread.run { [self] in run(path, body, start) }
        carried.refs = finished.refs
        carried.keysTakenBy = finished.keysTakenBy
        return (try outcome(of: finished), carried)
    }

    /// The engine's reply, read as `MacUISession` reads it, with the driver's notes and what the connection did.
    private func outcome<Payload: Codable>(of finished: Finished) throws -> SimulatorOutcome<Payload> {
        guard let reply = try? JSONDecoder().decode(RunnerReply<Payload>.self, from: finished.reply) else {
            throw XcdError(.runnerFailed, "the UI driver gave a reply xcd could not read",
                           next: "run `xcd ui stop`, then retry",
                           details: [String(decoding: finished.reply.prefix(400), as: UTF8.self)])
        }
        let result: Result<Payload, RunnerFailure>
        if let payload = reply.result, reply.ok {
            result = .success(Self.withNotes(payload, finished.notes))
        } else {
            result = .failure(reply.failure ?? RunnerFailure(code: RunnerFailure.Code.internal,
                                                             message: "the driver gave no result"))
        }
        return SimulatorOutcome(result: result, connectionLost: finished.connectionLost,
                                inputSent: finished.inputSent, backendError: finished.lastError,
                                replyCheckPassed: finished.replyCheckPassed)
    }

    /// Runs on the engine's thread, where the backend may wait for each call.
    private func run(_ path: String, _ body: Data, _ carried: SimulatorCarry) -> Finished {
        let saved = carried.refs
        let backend = IdbBackend(calls: carried.calls, replyChecked: companion.replyChecked,
                                 springBoardPid: companion.springBoardPid, waitMargin: waitMargin, now: system.now,
                                 keysTakenBy: carried.keysTakenBy)
        let driver = SimulatorDriver(backend: backend, memory: saved.memory, now: system.now, pause: system.pause,
                                     alive: system.alive)
        let engine = RunnerEngine(device: driver, refs: saved.refs, lastRef: saved.lastRef, refNodes: saved.refNodes,
                                  refScreen: saved.refScreen)
        let reply = engine.handle(path: path, body: body)
        let refs = SimulatorRefs(refs: engine.refs, lastRef: engine.lastRefNumber, refNodes: engine.refNodes,
                                 refScreen: engine.refScreen, memory: driver.memory, bootedAt: companion.bootedAt)
        return Finished(reply: reply, refs: refs, notes: driver.notes, connectionLost: driver.unreachable,
                        inputSent: driver.inputSent, lastError: driver.lastError,
                        replyCheckPassed: backend.replyCheckPassed, keysTakenBy: backend.keysTakenBy)
    }

    /// The driver's notes on a tree result, and on an action's `--tree`; other payloads pass through.
    static func withNotes<Payload>(_ payload: Payload, _ notes: [String]) -> Payload {
        guard !notes.isEmpty else { return payload }
        func noted(_ tree: TreeResult) -> TreeResult {
            var tree = tree
            tree.notes = (tree.notes ?? []) + notes
            return tree
        }
        if let tree = payload as? TreeResult { return (noted(tree) as? Payload) ?? payload }
        if var action = payload as? ActionResult, let tree = action.tree {
            action.tree = noted(tree)
            return (action as? Payload) ?? payload
        }
        return payload
    }
}
