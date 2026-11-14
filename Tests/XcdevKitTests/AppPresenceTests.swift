import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// Whether an app is in front, behind, or gone, from the processes a simulator lists.
@Suite struct AppPresenceTests {
    static let springBoard = "com.apple.SpringBoard"

    final class Counter { var count = 0 }

    /// A presence where `front` is the frontmost pid and `apps` the processes listed; SpringBoard is pid 5.
    func presence(front: Int32?, apps: [String: Int32], alertUp: Bool = false, listed: Counter = Counter())
        -> AppPresence {
        let rows = apps.merging([Self.springBoard: 5]) { first, _ in first }
        return AppPresence(frontmostPid: { front }, listApps: { listed.count += 1; return rows },
                           alive: { Set(rows.values).contains($0) }, alertUp: { _ in alertUp })
    }

    @Test func theAppInFrontIsForeground() {
        #expect(presence(front: 10, apps: ["b": 10]).state(of: "b") == .foreground)
    }

    @Test func aLiveAppBehindSpringBoardIsBackground() {
        #expect(presence(front: 5, apps: ["b": 10]).state(of: "b") == .background)
    }

    @Test func aLiveAppBehindAnotherAppIsBackground() {
        #expect(presence(front: 12, apps: ["b": 10, "c": 12]).state(of: "b") == .background)
    }

    @Test func anUnknownFrontmostReadsTheAppByPid() {
        #expect(presence(front: nil, apps: ["b": 10]).state(of: "b") == .foreground)
        #expect(presence(front: nil, apps: [:]).state(of: "b") == .notRunning)
    }

    @Test func anAppUnderASystemAlertIsForeground() {
        #expect(presence(front: 5, apps: ["b": 10], alertUp: true).state(of: "b") == .foreground)
    }

    @Test func anAlertOverAnotherAppDoesNotMakeThisOneForeground() {
        #expect(presence(front: 12, apps: ["b": 10, "c": 12], alertUp: true).state(of: "b") == .background)
    }

    @Test func aDeadAppIsNotRunning() {
        #expect(presence(front: 5, apps: [:]).state(of: "b") == .notRunning)
    }

    @Test func aRelaunchedAppIsFoundByItsNewPid() {
        var rows = ["b": Int32(10), Self.springBoard: 5]
        var alive: Set<Int32> = [10, 5]
        let presence = AppPresence(frontmostPid: { 11 }, listApps: { rows }, alive: { alive.contains($0) },
                                   alertUp: { _ in false })
        #expect(presence.pid(of: "b") == 10)
        alive = [11, 5]
        rows["b"] = 11
        #expect(presence.pid(of: "b") == 11)
        #expect(presence.state(of: "b") == .foreground)
    }

    @Test func aLivePidIsNotListedAgain() {
        let listed = Counter()
        let presence = presence(front: 10, apps: ["b": 10], listed: listed)
        _ = presence.pid(of: "b")
        _ = presence.state(of: "b")
        _ = presence.springBoardPid()
        #expect(listed.count == 1)
    }

    @Test func springBoardHasItsOwnRow() {
        #expect(presence(front: 10, apps: ["b": 10]).springBoardPid() == 5)
    }

    @Test func aListingThatFailsLeavesTheAppNotRunning() {
        struct Failure: Error {}
        let presence = AppPresence(frontmostPid: { 10 }, listApps: { throw Failure() }, alive: { _ in true },
                                   alertUp: { _ in false })
        #expect(presence.pid(of: "b") == nil && presence.state(of: "b") == .notRunning)
    }

    @Test func launchctlRowsNameAppsAndSpringBoard() {
        let output = """
        PID\tStatus\tLabel
        17657\t0\tcom.apple.SpringBoard
        23001\t0\tUIKitApplication:com.example.Trove[0x1a2b][rb-legacy]
        -\t0\tUIKitApplication:com.example.Asleep[0x3c4d]
        5\t0\tcom.apple.backboardd
        garbage
        """
        #expect(AppPresence.parse(launchctl: output) == [
            "com.apple.SpringBoard": 17657, "com.example.Trove": 23001,
        ])
    }

    /// A `simctl spawn` that hangs must not hold the agent's only queue.
    @Test func aListingThatHangsFailsAtItsDeadline() throws {
        #expect(try AppPresence.listing("/bin/echo", ["listed"], environment: nil, limit: 1) == Data("listed\n".utf8))
        let started = ProcessInfo.processInfo.systemUptime
        let error = #expect(throws: SimDriverError.self) {
            try AppPresence.listing("/bin/sleep", ["5"], environment: nil, limit: 0.1)
        }
        #expect(error?.step == "app list")
        #expect(ProcessInfo.processInfo.systemUptime - started < 1)
    }

    /// The live alert check: SpringBoard is the frontmost application, and its tree holds an alert.
    @Test func theLiveAlertCheckLooksInSpringBoardsFrontmostTree() {
        let channel = FakeAXChannel()
        let reader = AXReader(channel: channel)
        let alert = SimDriverTests.node(3, "Alert", SimDriverTests.goFrame, pid: 5)
        channel.frontmostElement = SimDriverTests.springBoard([alert])
        #expect(AppPresence.alertInFront(reader, springBoard: 5))
        #expect(!AppPresence.alertInFront(reader, springBoard: 6))
        channel.frontmostElement = SimDriverTests.springBoard()
        #expect(!AppPresence.alertInFront(reader, springBoard: 5))
        channel.frontmostElement = nil
        #expect(!AppPresence.alertInFront(reader, springBoard: 5))
    }
}
