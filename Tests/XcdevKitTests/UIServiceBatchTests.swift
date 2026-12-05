import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `UIService.batched`: many requests in one process under one `ui` lock, over one connection to the clone's
/// companion, with the refs in memory until the batch ends. Each request still keeps the restart and resend rules of
/// a single command.
@Suite struct UIServiceBatchTests {
    @Test func aBatchTakesTheLockOnceAndOneConnection() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let options = SimulatorUIRig.options
        _ = try await rig.service.provisioner.ensure("iphone", in: &rig.ctx)
        let lock = try rig.files().uiLock
        var other = rig.ctx          // a second command's own context: `rig.ctx` is borrowed by the batch
        try await rig.service.batched(device: nil, in: &rig.ctx) { ui, ctx in
            #expect(FileLock.isHeld(at: lock))
            _ = try await ui.tree(all: false, options, in: &ctx)
            _ = try await ui.tap("id:signInButton", options, in: &ctx)
            _ = try await ui.wait("id:tapCount", gone: false, options, in: &ctx)
            // Another command meanwhile is refused, as today.
            await #expect(throws: XcdError.self) { _ = try await rig.service.tree(all: false, options, in: &other) }
        }
        #expect(rig.made.value.count == 1 && !FileLock.isHeld(at: lock))
    }

    /// A batch whose lock another command holds is refused before its body runs, as a single command is.
    @Test func aBatchIsRefusedWhileAnotherCommandHoldsTheLock() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        _ = try await rig.service.provisioner.ensure("iphone", in: &rig.ctx)
        let ran = Shared(false)
        let error = try await FileLock.withLock(at: try rig.files().uiLock) {
            await #expect(throws: XcdError.self) {
                try await rig.service.batched(device: nil, in: &rig.ctx) { _, _ in ran.set(true) }
            }
        }
        #expect(error?.message == UIService.busy.message && error?.next == UIService.busy.next)
        #expect(!ran.value && rig.made.value.isEmpty)
    }

    @Test func refsAreSavedOnceWhenTheBatchEnds() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let refFile = SimulatorRefStore.file(rig.ctx.paths, device: "iphone")
        try await rig.service.batched(device: nil, in: &rig.ctx) { ui, ctx in
            _ = try await ui.tree(all: false, SimulatorUIRig.options, in: &ctx)
            #expect(!Disk.exists(refFile))
        }
        let saved = try JSONCoding.decoder.decode(SimulatorRefs.self,
                                                  from: Data(contentsOf: URL(fileURLWithPath: refFile)))
        #expect(saved.lastRef > 0)
    }

    @Test func refsAreSavedWhenTheBodyThrows() async throws {
        struct Stopped: Error {}
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        _ = try await rig.service.provisioner.ensure("iphone", in: &rig.ctx)
        let lock = try rig.files().uiLock
        let refFile = SimulatorRefStore.file(rig.ctx.paths, device: "iphone")
        await #expect(throws: Stopped.self) {
            try await rig.service.batched(device: nil, in: &rig.ctx) { ui, ctx in
                _ = try await ui.tree(all: false, SimulatorUIRig.options, in: &ctx)
                #expect(!Disk.exists(refFile))
                throw Stopped()
            }
        }
        let saved = try JSONCoding.decoder.decode(SimulatorRefs.self,
                                                  from: Data(contentsOf: URL(fileURLWithPath: refFile)))
        #expect(saved.lastRef > 0 && !FileLock.isHeld(at: lock))
    }

    @Test func theSettleRuleSeesTheGestureOfTheStepBefore() async throws {
        // A tap then a tree read costs the same reads in a batch as in two commands.
        func reads(batched: Bool) async throws -> Int {
            let companion = try ScriptedCompanion()
            let rig = try SimulatorUIRig([companion])
            defer { rig.remove() }
            let options = SimulatorUIRig.options
            if batched {
                try await rig.service.batched(device: nil, in: &rig.ctx) { ui, ctx in
                    _ = try await ui.tap("id:signInButton", options, in: &ctx)
                    _ = try await ui.tree(all: false, options, in: &ctx)
                }
            } else {
                _ = try await rig.service.tap("id:signInButton", options, in: &rig.ctx)
                _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
            }
            return companion.screenReads
        }
        #expect(try await reads(batched: true) == reads(batched: false))
    }

    /// Review Focus 3. The connection is lost during a tap's touch: the tap may have happened, so it is never sent
    /// again and the batch's request fails as a single command's does. The next request in the same batch speaks to
    /// the restarted companion over a new client.
    @Test func aConnectionLostDuringAnActionInABatchIsNeverResent() async throws {
        let touches = Shared(0)
        let companion = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            touches.change { $0 += 1 }
            return touches.value == 1 ? .failure(UIServiceIdbTests.gone) : nil
        }
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let options = SimulatorUIRig.options
        try await rig.service.batched(device: nil, in: &rig.ctx) { ui, ctx in
            let error = await #expect(throws: XcdError.self) {
                _ = try await ui.tap("id:signInButton", options, in: &ctx)
            }
            #expect(error?.code == .runnerFailed)
            #expect(error?.message
                == "the UI driver stopped answering during the tap, so it may or may not have happened")
            #expect(error?.next == UIServiceIdbTests.checkFirst + "; idb's companion has been restarted")
            let report = try await ui.tree(all: false, options, in: &ctx)
            #expect(!report.tree.elements.isEmpty)
        }
        let made = rig.made.value
        #expect(made.count == 2 && made.first?.pid != made.last?.pid && rig.detached.starts.count == 2)
        #expect(companion.hidStreams.count == 1)
    }

    /// A read whose first attempt loses the connection is sent again on the restarted companion over a new client, as
    /// a single command's read is.
    @Test func aReadThatLostItsLinkInABatchIsResentOnANewClient() async throws {
        let lost = try UIServiceIdbTests.losingReads()
        let fresh = try ScriptedCompanion()
        let rig = try SimulatorUIRig([lost, fresh])
        defer { rig.remove() }
        let options = SimulatorUIRig.options
        let report = try await rig.service.batched(device: nil, in: &rig.ctx) { ui, ctx in
            try await ui.tree(all: false, options, in: &ctx)
        }
        #expect(report.restarted && !lost.calls.isEmpty && fresh.screenReads == 1)
        let made = rig.made.value
        #expect(made.count == 2 && made.first?.pid != made.last?.pid && rig.detached.starts.count == 2)
    }

    /// A lost connection whose companion can't be restarted ("stopped twice within a minute") leaves the same
    /// companion process recorded. The client that lost its link is dropped all the same, so the next request (a
    /// run's evidence tree) makes a new one.
    @Test func aClientThatLostItsLinkIsDroppedWhenTheCompanionStays() async throws {
        let losing = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            return .failure(UIServiceIdbTests.gone)
        }
        let touches = Shared(0)
        let restarted = try ScriptedCompanion { call in
            guard case .hid = call else { return nil }
            touches.change { $0 += 1 }
            return touches.value == 1 ? .failure(UIServiceIdbTests.gone) : nil
        }
        let rig = try SimulatorUIRig([losing, restarted])
        defer { rig.remove() }
        let options = SimulatorUIRig.options
        try await rig.service.batched(device: nil, in: &rig.ctx) { ui, ctx in
            await #expect(throws: XcdError.self) { _ = try await ui.tap("id:signInButton", options, in: &ctx) }
            let refused = await #expect(throws: XcdError.self) {
                _ = try await ui.tap("id:signInButton", options, in: &ctx)
            }
            #expect(refused?.details.first
                == "the restart failed: idb's companion for iphone stopped twice within a minute")
            _ = try await ui.tree(all: false, options, in: &ctx)
        }
        let made = rig.made.value
        try #require(made.count == 3)
        #expect(made[1].pid == made[2].pid && rig.detached.starts.count == 2)
    }

    /// A batched service that escapes its body sends nothing once the batch has ended: it would send without the
    /// lock, over a client nobody closes, with refs nobody saves. Nor does it start a companion without the lock.
    @Test func aBatchedServiceSendsNothingAfterTheBatchEnds() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let options = SimulatorUIRig.options
        let escaped = try await rig.service.batched(device: nil, in: &rig.ctx) { ui, ctx in
            _ = try await ui.tree(all: false, options, in: &ctx)
            return ui
        }
        rig.detached.exit(pid: try #require(rig.made.value.first).pid)
        let calls = companion.calls.count
        let error = await #expect(throws: XcdError.self) {
            _ = try await escaped.tree(all: false, options, in: &rig.ctx)
        }
        #expect(error?.code == .internalError && error?.message == "a ui request was sent after its batch ended")
        #expect(companion.calls.count == calls && rig.made.value.count == 1 && rig.detached.starts.count == 1)
    }

    @Test func aBatchOnAMacRunsTheBodyUnbatched() async throws {
        let base = UIServiceMacTests()
        defer { base.worktree.remove() }
        var (service, ctx) = try base.setup(FakeAccessibility(app: UIServiceMacTests.app))
        let options = base.options
        let report = try await service.batched(device: nil, in: &ctx) { ui, ctx in
            #expect(ui.batch == nil)
            return try await ui.tree(all: false, options, in: &ctx)
        }
        #expect(report.tree.elements.map(\.identifier).contains("increment"))
    }
}
