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

/// What the simulator driver asks of the system: the time, a pause, and whether a process runs. Tests stand in for
/// them, so nothing waits and no real process is asked about.
struct DriverSystem: Sendable {
    var now: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    var pause: @Sendable (Double) -> Void = { usleep(useconds_t(max(0, $0) * 1_000_000)) }
    var alive: @Sendable (Int32) -> Bool = { kill($0, 0) == 0 }
}

/// One `ui` request on a simulator: the engine runs in this process, on its own thread, over the driver over idb's
/// companion, with the refs and driver memory of the last command, which are saved again after it.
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
    }

    /// What the report says of the device; `restarted` when this command replaced a companion that stopped answering.
    func session(restarted: Bool) -> RunnerSession {
        RunnerSession(device: device, udid: udid, port: 0, token: "", restarted: restarted)
    }

    /// The driver, the backend, and the engine are made on the engine's thread and die there; the client is closed
    /// once they are done. The refs are saved whatever the answer, and the reply is read as `MacUISession` reads it.
    func perform<Request: Encodable, Payload: Codable>(_ path: String,
                                                       _ request: Request) async throws -> SimulatorOutcome<Payload> {
        let body = try JSONEncoder().encode(request)
        let saved = SimulatorRefStore.load(refFile, bootedAt: companion.bootedAt)
        let calls = makeCalls(companion)
        let finished = await EngineThread.run { [self] in run(path, body, saved: saved, calls: calls) }
        (calls as? CompanionConnection)?.close()
        try SimulatorRefStore.save(finished.refs, to: refFile)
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
    private func run(_ path: String, _ body: Data, saved: SimulatorRefs, calls: any CompanionCalls) -> Finished {
        let backend = IdbBackend(calls: calls, replyChecked: companion.replyChecked,
                                 springBoardPid: companion.springBoardPid, waitMargin: waitMargin, now: system.now)
        let driver = SimulatorDriver(backend: backend, memory: saved.memory, now: system.now, pause: system.pause,
                                     alive: system.alive)
        let engine = RunnerEngine(device: driver, refs: saved.refs, lastRef: saved.lastRef, refNodes: saved.refNodes,
                                  refScreen: saved.refScreen)
        let reply = engine.handle(path: path, body: body)
        let refs = SimulatorRefs(refs: engine.refs, lastRef: engine.lastRefNumber, refNodes: engine.refNodes,
                                 refScreen: engine.refScreen, memory: driver.memory, bootedAt: companion.bootedAt)
        return Finished(reply: reply, refs: refs, notes: driver.notes, connectionLost: driver.unreachable,
                        inputSent: driver.inputSent, lastError: driver.lastError,
                        replyCheckPassed: backend.replyCheckPassed)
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
