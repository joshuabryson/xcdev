import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunnerEngineTests {
    @Test func aSnapshotThatFailsOnceDoesNotEndATapOrAWait() throws {
        let (engine, device) = make(FakeDevice(app: Self.appWithoutKeyboard, system: Self.home))
        device.snapshotsToFail = 1
        #expect(try engine.tap(request(.id("signIn"), timeout: 1)).get().element?.identifier == "signIn")
        #expect(device.taps.count == 1 && device.pauses == 1)
        device.snapshotsToFail = 1
        #expect(try engine.wait(request(.id("signIn"), timeout: 1)).get().element?.identifier == "signIn")
        #expect(device.pauses == 2)
    }

    @Test func aSnapshotThatKeepsFailingIsReportedAtTheDeadline() {
        let (engine, device) = make()
        device.failSnapshots = true
        guard case .failure(let tap) = engine.tap(request(.id("signIn"), timeout: 0.5)) else {
            Issue.record("tapped"); return
        }
        #expect(tap.code == RunnerFailure.Code.internal && tap.message == "the tap failed: snapshot failed")
        #expect(device.pauses >= 4 && device.taps.isEmpty)
        device.pauses = 0
        guard case .failure(let wait) = engine.wait(request(.id("signIn"), timeout: 0.5)) else {
            Issue.record("met"); return
        }
        #expect(wait.code == RunnerFailure.Code.internal && wait.message == "the wait failed: snapshot failed"
                && device.pauses >= 4)
        // The last look decides: a snapshot that works again at the end gives the ordinary answer.
        device.failSnapshots = false
        device.snapshotsToFail = 2
        guard case .failure(let missing) = engine.tap(request(.id("never"), timeout: 0.5)) else {
            Issue.record("tapped"); return
        }
        #expect(missing.code == RunnerFailure.Code.notFound)
    }

    @Test func theTimeoutIsClamped() {
        let (engine, device) = make()
        _ = engine.tap(request(.id("never"), timeout: 1e9))
        #expect(device.pauses >= 1100 && device.pauses <= 1200)             // 120 s at 0.1 s
        device.pauses = 0
        _ = engine.tap(request(.id("never"), timeout: .nan))
        #expect(device.pauses == 0)
        _ = engine.wait(request(.id("never"), timeout: -5))
        #expect(device.pauses == 0)
    }

    @Test func waitingForAGoneRefAndForAPoint() throws {
        let (engine, _) = make()
        guard case .failure(let unknown) = engine.wait(request(.ref("e9"), timeout: 0.2, gone: true)) else {
            Issue.record("met"); return
        }
        #expect(unknown.code == RunnerFailure.Code.staleRef)                // never issued: unknown, not gone
        guard case .failure(let point) = engine.wait(request(.point(x: 1, y: 2))) else { Issue.record("met"); return }
        #expect(point.code == RunnerFailure.Code.badRequest && point.message.contains("point"))
    }

    @Test func aKnownRefWhoseElementWentIsGone() throws {
        let (engine, device) = make()
        _ = try engine.tree(TreeRequest(bundleId: "b", system: false, all: false)).get()
        device.app = TreeBuilderTests.node(2, frame: Self.screen, [])
        #expect(try engine.wait(request(.ref("e1"), gone: true)).get().element == nil)
    }

    @Test func waitReturnsWhenTheElementAppearsOrGoes() throws {
        let (engine, device) = make()
        #expect(try engine.wait(request(.id("signIn"))).get().element?.identifier == "signIn")
        #expect(device.pauses == 0)
        guard case .failure(let timeout) = engine.wait(request(.id("never"), timeout: 0.5)) else {
            Issue.record("met"); return
        }
        #expect(timeout.code == RunnerFailure.Code.waitTimeout && !timeout.seen.isEmpty)
        #expect(try engine.wait(request(.id("never"), gone: true)).get().element == nil)  // already gone
        guard case .failure(let stays) = engine.wait(request(.id("signIn"), timeout: 0.5, gone: true)) else {
            Issue.record("met"); return
        }
        #expect(stays.code == RunnerFailure.Code.waitTimeout)
        #expect(try engine.wait(request(.id("far"), gone: true)).get().element == nil)    // off screen counts as gone
    }
}
