import Foundation

/// Many requests on one simulator from one process (a step file's steps): one `ui` lock, one set of refs in memory,
/// and one connection to the clone's companion for them all. Each request still keeps a single command's restart and
/// resend rules, and another command meanwhile is refused as busy.
extension UIService {
    /// Runs `body` with a copy of this service whose requests share the batch. The clone's lock is taken first, or
    /// the batch is refused as busy; the refs are saved and the connection closed when `body` ends, whether or not it
    /// threw. A Mac device has no lock or companion, so its `body` runs with this service as it is.
    public func batched<T: Sendable>(device: String?, in ctx: inout WorktreeContext,
                                     _ body: (UIService, inout WorktreeContext) async throws -> T) async throws -> T {
        if isMac(device, in: ctx) { return try await body(self, &ctx) }
        let target = try await companionTarget(device: device, in: &ctx)
        let refFile = SimulatorRefStore.file(ctx.paths, device: target.device)
        let lock = DeviceFiles(udid: target.udid, globalPaths: companions.globalPaths).uiLock
        let ran: Result<T, any Error>? = try await FileLock.withLockIfFree(at: lock) {
            let batch = SimulatorBatch(target: target, refs: SimulatorRefStore.load(refFile))
            var batchedUI = self
            batchedUI.batch = batch
            let result: Result<T, any Error>
            do {
                result = .success(try await body(batchedUI, &ctx))
            } catch {
                result = .failure(error)
            }
            let saved = Result { try SimulatorRefStore.save(batch.end(), to: refFile) }
            // The body's own failure says more than a ref file that could not be written.
            return result.flatMap { value in saved.map { value } }
        }
        guard let ran else { throw Self.busy }
        return try ran.get()
    }
}
