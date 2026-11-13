import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// When the watchdog ends: its lease or its clone is gone, or the clone is no longer booted, as `simctl list` says.
extension DeviceWatchdogTests {
    @Test func aGoneLeaseEndsTheWatchdog() async throws {
        defer { cleanUp() }
        try writeRecord(pid: 4242)
        var dog = watchdog()
        #expect(await dog.poll() == .exit(0))
        #expect(record() == nil)
    }

    @Test func anExitingWatchdogLeavesAnotherWatchdogsRecord() async throws {
        defer { cleanUp() }
        try writeRecord(pid: 9999)
        var dog = watchdog()
        #expect(await dog.poll() == .exit(0))
        #expect(record()?.process.pid == 9999)
    }

    @Test func aCloneNoLongerBootedEndsTheWatchdog() async throws {
        defer { cleanUp() }
        try leases.save(stale)
        try writeRecord(pid: 4242)
        sims.setState("Shutdown", udid: "U1")
        var dog = watchdog()
        #expect(await dog.poll() == .exit(0))
        #expect(leases.load("U1") == nil)
        #expect(record() == nil)
        #expect(!fake.commandLines.contains { $0.contains("shutdown") })
    }

    /// A command holding the lease of a clone that is not booted, such as `xcd test` before its xcodebuild boots it,
    /// keeps the session: the watchdog waits.
    @Test func aCloneNotBootedWhileTheLeaseIsHeldIsWaitedFor() async throws {
        defer { cleanUp() }
        try leases.save(stale)
        try writeRecord(pid: 4242)
        sims.setState("Shutdown", udid: "U1")
        let held = try await FileLock.hold(at: leases.files("U1").lock)
        defer { FileLock.release(held) }
        var dog = watchdog()
        #expect(await dog.poll() == .wait)
        #expect(leases.load("U1") != nil)
        #expect(record() != nil)
    }

    /// The minute's list said Shutdown, but the clone booted before the watchdog took the lock: the list read inside
    /// the lock wins.
    @Test func aCloneBootedAgainBeforeTheLockIsTakenIsKept() async throws {
        defer { cleanUp() }
        try leases.save(.sample(udid: "U1", renewedAt: start, idle: 600, root: root))
        try writeRecord(pid: 4242)
        let lists = Counter(), shutDown = Self.catalog.replacingOccurrences(of: "Booted", with: "Shutdown")
        fake.stub(["xcrun", "simctl", "list"]) { _ in
            ProcessOutput(stdout: lists.increment() == 1 ? shutDown : Self.catalog)
        }
        var dog = watchdog()
        #expect(await dog.poll() == .wait)
        #expect(lists.value == 2)
        #expect(leases.load("U1") != nil)
        #expect(record() != nil)
    }

    @Test func aCloneGoneFromTheListEndsTheWatchdog() async throws {
        defer { cleanUp() }
        try leases.save(stale)
        try writeRecord(pid: 4242)
        sims.deleteExternally(udid: "U1")
        var dog = watchdog()
        #expect(await dog.poll() == .exit(0))
        #expect(leases.load("U1") == nil)
        #expect(record() == nil)
        #expect(lines.value.contains("U1 is no longer booted"))
    }

    @Test func aListThatFailsCountsAsBooted() async throws {
        defer { cleanUp() }
        try leases.save(.sample(udid: "U1", renewedAt: start, idle: 600, root: root))
        fake.stub(["xcrun", "simctl", "list"], exitCode: 1, stderr: "CoreSimulatorService connection became invalid")
        var dog = watchdog()
        #expect(await dog.poll() == .wait)
        #expect(leases.load("U1") != nil)
        #expect(lines.value.first?.hasPrefix("simctl list failed: ") == true)
    }

    @Test func theListIsReadOncePerMinute() async throws {
        defer { cleanUp() }
        try leases.save(.sample(udid: "U1", renewedAt: start, idle: 600, root: root))
        var dog = watchdog()
        _ = await dog.poll()
        clock.set(start + 5)
        _ = await dog.poll()
        clock.set(start + 65)
        _ = await dog.poll()
        #expect(fake.commandLines.filter { $0.contains("simctl list") }.count == 2)
    }
}
