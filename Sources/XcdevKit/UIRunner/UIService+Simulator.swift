import Foundation

/// A simulator device runs the engine in this process over idb's companion. One command at a time uses a clone: each
/// request holds the clone's lock from starting or finding the companion to saving the refs, and a batch holds it for
/// all of its requests (UIService+Batch.swift).
extension UIService {
    static let busy = XcdError(.runnerFailed, "another ui command is running in this worktree",
                               next: "wait for it to finish, then retry")

    /// Sends one request to the device's clone, under the clone's lock, which a second command finds held and is
    /// refused at once. In a batch, the batch holds the lock and has found the clone; once it has ended, nothing is
    /// started or sent.
    func simulatorSend<Request: Encodable, Payload: Codable>(
        _ exchange: RunnerExchange<Request>, as payload: Payload.Type, _ options: UIOptions,
        in ctx: inout WorktreeContext
    ) async throws -> (RunnerSession, Result<Payload, RunnerFailure>) {
        if let batch {
            try batch.checkOpen()
            let refFile = SimulatorRefStore.file(ctx.paths, device: batch.target.device)
            return try await locked(exchange, as: payload, batch.target, refFile: refFile)
        }
        let target = try await companionTarget(options, in: &ctx)
        let refFile = SimulatorRefStore.file(ctx.paths, device: target.device)
        let lock = DeviceFiles(udid: target.udid, globalPaths: companions.globalPaths).uiLock
        var answer: (RunnerSession, Result<Payload, RunnerFailure>)?
        let ran = try await FileLock.withLockIfFree(at: lock) {
            answer = try await locked(exchange, as: payload, target, refFile: refFile)
            return true
        }
        guard ran != nil, let answer else { throw Self.busy }
        return answer
    }

    func companionTarget(_ options: UIOptions, in ctx: inout WorktreeContext) async throws -> CompanionTarget {
        try await companionTarget(device: options.device, in: &ctx)
    }

    /// The clone the device names. A recorded companion still running for it proves the clone is booted, so simctl
    /// is not asked; otherwise the clone is made, booted, and leased.
    func companionTarget(device: String?, in ctx: inout WorktreeContext) async throws -> CompanionTarget {
        let name = try provisioner.deviceName(device, config: ctx.config)
        if let udid = ctx.state.devices[name]?.udid, companions.live(udid: udid) != nil {
            return CompanionTarget(udid: udid, device: name, paths: ctx.paths, developerDir: ctx.xcode?.developerDir)
        }
        let (device, xcode) = try await provisioner.uiClone(name, in: &ctx)
        return CompanionTarget(udid: device.udid, device: name, paths: ctx.paths, developerDir: xcode.developerDir)
    }

    /// Under the clone's lock: the companion and the request. When the connection was lost, a new companion is
    /// started, and the request is sent once more if it is a read or a wait, or an action that sent nothing yet: one
    /// that sent a touch or a key may already have happened. For that one the new companion is only tried, so the
    /// next command finds one running, and a restart that fails never hides that the action may have happened.
    private func locked<Request: Encodable, Payload: Codable>(
        _ exchange: RunnerExchange<Request>, as payload: Payload.Type, _ target: CompanionTarget, refFile: String
    ) async throws -> (RunnerSession, Result<Payload, RunnerFailure>) {
        let first = try await perform(exchange, as: payload, on: companions.companion(for: target), target, refFile)
        guard first.outcome.connectionLost else {
            return (first.session.session(restarted: false), try answer(first, exchange, target))
        }
        guard exchange.resend || !first.outcome.inputSent else {
            let lost = "the UI driver stopped answering during the \(exchange.what)"
            do {
                _ = try await companions.restart(for: target)
            } catch {
                let words = (error as? XcdError)?.message ?? error.localizedDescription
                throw Self.mayHaveHappened(lost, details: ["the restart failed: \(words)", companionLog(target)])
            }
            throw Self.mayHaveHappened(lost, restarted: true, details: [])
        }
        let fresh = try await companions.restart(for: target)
        let again = try await perform(exchange, as: payload, on: fresh, target, refFile)
        guard !again.outcome.connectionLost else {
            let lostAgain = "idb's companion stopped answering again right after a restart"
            if again.outcome.inputSent {
                throw Self.mayHaveHappened(lostAgain + ", during the \(exchange.what)", details: [companionLog(target)])
            }
            throw XcdError(.runnerFailed, lostAgain, next: "run `xcd ui stop`, then retry",
                           details: [companionLog(target)])
        }
        return (again.session.session(restarted: true), try answer(again, exchange, target))
    }

    /// An action that sent a touch, a key, a button, or a turn, and then did not finish: it may have happened, so it
    /// is never sent again, and the tree says whether it did. `cause` says what went wrong, and during what.
    static func mayHaveHappened(_ cause: String, restarted: Bool = false, details: [String]) -> XcdError {
        XcdError(.runnerFailed, cause + ", so it may or may not have happened",
                 next: "check with `xcd ui tree` whether it happened before doing it again"
                     + (restarted ? "; idb's companion has been restarted" : ""),
                 details: details)
    }

    /// One request on `record`'s companion. SpringBoard's pid is the record's while that process runs; otherwise it
    /// is looked up again, and the record keeps the new one. In a batch, the request starts from what the one before
    /// it left, over the batch's client while the companion is the one it was made for.
    private func perform<Request: Encodable, Payload: Codable>(
        _ exchange: RunnerExchange<Request>, as payload: Payload.Type, on record: CompanionRecord,
        _ target: CompanionTarget, _ refFile: String
    ) async throws -> (session: SimulatorSession, outcome: SimulatorOutcome<Payload>) {
        var record = record
        if record.springBoardPid.map(driverSystem.alive) != true {
            record.springBoardPid = await companions.refreshSpringBoard(udid: target.udid)
        }
        let session = SimulatorSession(device: target.device, udid: target.udid, refFile: refFile, companion: record,
                                       makeCalls: makeCalls, waitMargin: waitMargin, system: driverSystem)
        guard let batch else {
            let outcome: SimulatorOutcome<Payload> = try await session.perform(exchange.path, exchange.request)
            return (session, outcome)
        }
        let (outcome, left): (SimulatorOutcome<Payload>, SimulatorCarry) = try await session.perform(
            exchange.path, exchange.request, carried: try batch.carry(for: record, makeCalls: makeCalls))
        batch.keep(left, connectionLost: outcome.connectionLost)
        return (session, outcome)
    }

    /// The engine's answer, once the companion's own failures are taken out: one too old to serve the XCUITest tree,
    /// and a call that missed its deadline, which is never restarted or sent again. A deadline missed once input went
    /// out may have been missed after the companion carried that input out. A passing reply is written to the record
    /// the first time; the record is only a note, so one that cannot be written changes nothing.
    private func answer<Request, Payload>(_ performed: (session: SimulatorSession, outcome: SimulatorOutcome<Payload>),
                                          _ exchange: RunnerExchange<Request>,
                                          _ target: CompanionTarget) throws -> Result<Payload, RunnerFailure> {
        let (record, outcome) = (performed.session.companion, performed.outcome)
        if outcome.replyCheckPassed, !record.replyChecked { try? companions.markChecked(udid: target.udid) }
        switch outcome.backendError {
        case let error? where error.kind == .tooOld:
            throw XcdError(.toolMissing, "this idb_companion\(record.version.map { " (\($0))" } ?? "") is older "
                               + "than 1.7.8, which xcd needs",
                           next: "ask the user to upgrade idb's companion (`brew upgrade meta/fb/idb-companion`), "
                               + "then retry",
                           details: [error.message])
        case let error? where error.kind == .deadline:
            let late = "idb's companion did not answer the \(error.step)"
                + (error.deadline.map { " within \(DurationText.format($0))" } ?? "")
            guard outcome.inputSent else {
                throw XcdError(.runnerFailed, late, next: "run `xcd ui stop`, then retry",
                               details: [companionLog(target)])
            }
            let during = error.step == exchange.what ? "" : " during the \(exchange.what)"
            throw Self.mayHaveHappened(late + during, details: [companionLog(target)])
        default:
            return outcome.result
        }
    }

    /// The details line that names the clone's companion log.
    func companionLog(_ target: CompanionTarget) -> String {
        "log: " + DeviceFiles(udid: target.udid, globalPaths: companions.globalPaths).companionLog
    }
}
