import Foundation

/// `xcd sim fold`: a foldable's hinge through the clone's idb companion, under the clone's lock, with the restart rule
/// of the `ui` commands. The display a foldable shows is read the same way for its screenshots and recordings.
extension UIService: FoldDisplayReading {
    /// Reports the posture, or sets the hinge and waits up to 5 s for the simulator to show it. A device without a
    /// hinge is refused before its clone is booted or a companion is started.
    public func fold(_ options: FoldOptions, in ctx: inout WorktreeContext) async throws -> PostureReport {
        let (name, target) = try await hingeTarget(options.device, in: &ctx)
        let requested = options.requestedDegrees
        let verdict = try await foldUnderLock(requested, target)
        let (state, sent) = (verdict.state, requested != nil && !verdict.already)
        return PostureReport(device: name, udid: target.udid, posture: state.posture.rawValue, angle: state.degrees,
                             display: state.display.rawValue, orientation: state.orientation?.rawValue,
                             route: sent ? PostureRouteID.direct.rawValue : nil, verified: verdict.verified,
                             already: verdict.already, worktree: ctx.state.name)
    }

    /// The display a foldable shows, read as `fold` with no argument reads it: nothing is sent.
    func foldDisplay(device: String?, in ctx: inout WorktreeContext) async throws -> FoldDisplay {
        let (_, target) = try await hingeTarget(device, in: &ctx)
        return try await foldUnderLock(nil, target).state.display
    }

    /// The device's name and its clone's companion. A device without a hinge is refused before its clone is booted
    /// or a companion is started.
    private func hingeTarget(_ device: String?,
                             in ctx: inout WorktreeContext) async throws -> (name: String, target: CompanionTarget) {
        let name = try provisioner.deviceName(device, config: ctx.config)
        let clone = try await provisioner.ensure(name, in: &ctx)
        try Self.requireHinge(clone, name: name, devices: ctx.state.devices)
        return (name, try await companionTarget(device: name, in: &ctx))
    }

    /// A fold under the clone's lock, which a second command finds held and is refused at once.
    private func foldUnderLock(_ degrees: Double?, _ target: CompanionTarget) async throws -> FoldVerdict {
        let lock = DeviceFiles(udid: target.udid, globalPaths: companions.globalPaths).uiLock
        guard let verdict = try await FileLock.withLockIfFree(at: lock, { try await foldLocked(degrees, target) })
        else { throw Self.busy }
        return verdict
    }

    /// `platform_unsupported` for a clone without a hinge; the hint names this worktree's foldable devices.
    static func requireHinge(_ clone: ProvisionedDevice, name: String,
                             devices: [String: ProvisionedDevice]) throws {
        guard !Foldables.isFoldable(deviceTypeIdentifier: clone.deviceTypeIdentifier) else { return }
        let foldables = devices.filter { Foldables.isFoldable(deviceTypeIdentifier: $0.value.deviceTypeIdentifier) }
        let names = foldables.keys.sorted()
        throw XcdError(.platformUnsupported, "device '\(name)' (\(clone.deviceType)) has no hinge",
                       next: names.isEmpty
                           ? "add a foldable under `devices:` in .xcdev.yml, "
                               + "e.g. `duo: { type: \"iPhone Duo\", runtime: \"27.1\" }`"
                           : "pass --device \(names.joined(separator: "|"))")
    }

    /// Under the clone's lock. When the connection is lost, a new companion is started and the fold sent once more:
    /// its request is an absolute angle, so a second send ends where one does. A second loss is `runner_failed`.
    private func foldLocked(_ degrees: Double?, _ target: CompanionTarget) async throws -> FoldVerdict {
        var outcome = await fold(degrees, on: try await companions.companion(for: target))
        if Self.connectionLost(outcome) {
            outcome = await fold(degrees, on: try await companions.restart(for: target))
            if Self.connectionLost(outcome) {
                throw XcdError(.runnerFailed, "idb's companion stopped answering again right after a restart",
                               next: "run `xcd ui stop`, then retry", details: [companionLog(target)])
            }
        }
        return try outcome.mapError { foldError($0, target) }.get()
    }

    /// One fold on `record`'s companion, on the engine's thread, where the backend may wait for each call; the
    /// client is closed once it is done.
    private func fold(_ degrees: Double?, on record: CompanionRecord) async -> Result<FoldVerdict, any Error> {
        let calls = makeCalls(record)
        let (margin, system) = (waitMargin, driverSystem)
        let outcome = await EngineThread.run {
            Result {
                let backend = IdbBackend(calls: calls, replyChecked: record.replyChecked,
                                         springBoardPid: record.springBoardPid, waitMargin: margin)
                let driver = FoldDriver(backend: backend, now: system.now, pause: system.pause)
                guard let degrees else { return FoldVerdict(state: try driver.state(), verified: true, already: false) }
                return try driver.fold(to: degrees)
            }
        }
        (calls as? CompanionConnection)?.close()
        return outcome
    }

    private static func connectionLost(_ outcome: Result<FoldVerdict, any Error>) -> Bool {
        guard case .failure(let error as BackendError) = outcome else { return false }
        return error.kind == .unreachable
    }

    /// A missed deadline is the companion's, as in the `ui` commands; any other error the companion gives, and a
    /// display that never follows the hinge, is the fold's, and says what the simulator showed.
    private func foldError(_ error: any Error, _ target: CompanionTarget) -> any Error {
        if let unseen = error as? FoldNotShown {
            let (asked, seen) = (Int(unseen.requested.rounded()), unseen.seen)
            return XcdError(.postureFailed, "the simulator did not show the hinge at \(asked)° within "
                                + DurationText.format(.seconds(FoldDriver.timeout)),
                            next: "run `xcd sim fold` to see the posture it is in, then `xcd doctor`",
                            details: ["seen: hinge \(Int(seen.degrees.rounded()))°, display \(seen.display.rawValue)"])
        }
        guard let error = error as? BackendError else { return error }
        guard error.kind != .deadline else {
            let late = "idb's companion did not answer the \(error.step)"
                + (error.deadline.map { " within \(DurationText.format($0))" } ?? "")
            return XcdError(.runnerFailed, late, next: "run `xcd ui stop`, then retry", details: [companionLog(target)])
        }
        return XcdError(.postureFailed, "the fold failed at the \(error.step)",
                        next: "run `xcd sim fold` to see the posture, then `xcd doctor`",
                        details: [error.message, companionLog(target)])
    }
}
