import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// The simulator driver over a fake accessibility channel and HID sender, with a clock that moves only when the
/// driver pauses. The app is "app", pid 10; SpringBoard is pid 5.
@Suite struct SimDriverTests {
    final class Clock { var now = 0.0 }
    final class Counter { var count = 0 }

    static let phone = CGRect(x: 0, y: 0, width: 402, height: 874)
    static let goFrame = CGRect(x: 16, y: 340, width: 370, height: 52)

    let channel = FakeAXChannel()
    let sender = FakeHIDSender()
    let clock = Clock()

    func makeDriver() -> SimDriver {
        let (channel, sender, clock) = (channel, sender, clock)
        let presence = AppPresence(frontmostPid: { channel.frontmostElement?.pid },
                                   listApps: { ["app": 10, AppPresence.springBoardLabel: 5] }, alive: { _ in true },
                                   alertUp: { _ in false })
        return SimDriver(reader: AXReader(channel: channel), presence: presence, sender: sender, scale: 3,
                         portraitSize: (width: 402, height: 874), now: { clock.now },
                         pause: { clock.now += $0; sender.pause($0) })
    }

    /// An element whose identifier and label are both `name`.
    static func node(_ type: Int, _ name: String, _ frame: CGRect, _ children: [FakeAXElement] = [],
                     pid: Int32 = 10) -> FakeAXElement {
        FakeAXElement(pid: pid, values: [61: type, 25: name, 33: name, 21: NSValue(rect: frame)], children: children)
    }

    /// An application element over one window holding `content`, a Go button unless given.
    static func app(_ name: String = "Sample", frame: CGRect = phone, pid: Int32 = 10,
                    content: [FakeAXElement]? = nil) -> FakeAXElement {
        node(1, name, frame, [node(2, "", frame, content ?? [node(9, "Go", goFrame, pid: pid)], pid: pid)], pid: pid)
    }

    /// Counts the reads of `root`, each of which asks for the root's attributes once, and runs `change` with the
    /// count before the read is answered.
    func countReads(of root: FakeAXElement, change: @escaping (Int) -> Void = { _ in }) -> Counter {
        let reads = Counter()
        channel.onAttributes = { element in
            guard element === root else { return }
            reads.count += 1
            change(reads.count)
        }
        return reads
    }

    static func moved(_ button: FakeAXElement, toY y: Double) {
        button.values[21] = NSValue(rect: CGRect(x: 16, y: y, width: 370, height: 52))
    }

    // MARK: - The app's tree

    @Test func aTreeIsTheFrontmostAppsFullRead() throws {
        channel.frontmostElement = Self.app()
        channel.applications[10] = Self.app("ByPid")
        let tree = try makeDriver().appSnapshot("app")
        #expect(tree.label == "Sample" && tree.children.first?.children.first?.identifier == "Go")
        #expect(channel.asked.first == AXAttributes.full && !channel.asked.contains(AXAttributes.lookup))
    }

    @Test func aLookupUsesTheLookupSet() throws {
        channel.frontmostElement = Self.app()
        _ = try makeDriver().appSnapshot("app", forLookup: true)
        #expect(channel.asked.first == AXAttributes.lookup && !channel.asked.contains(AXAttributes.full))
    }

    @Test func theAppIsReadByPidWhenNothingIsFrontmost() throws {
        channel.applications[10] = Self.app("ByPid")
        let driver = makeDriver()
        #expect(try driver.appSnapshot("app").label == "ByPid")
        // A system alert over the app puts SpringBoard in front; the app is still read by pid.
        channel.frontmostElement = Self.app("SpringBoard", pid: 5)
        #expect(try driver.appSnapshot("app").label == "ByPid")
    }

    // MARK: - Settling

    @Test func theFirstReadAfterAGestureWaitsForTwoAlikeReads() throws {
        let root = Self.app()
        channel.frontmostElement = root
        let button = root.children[0].children[0]
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        let reads = countReads(of: root) { read in
            if read == 2 { Self.moved(button, toY: 300) }
        }
        try driver.tap(x: 10, y: 10)
        let tree = try driver.appSnapshot("app")
        #expect(reads.count == 3)
        #expect(tree.children[0].children[0].frame == ScreenRect(x: 16, y: 300, w: 370, h: 52))
    }

    @Test func settlingGivesUpAfterOneSecond() throws {
        let root = Self.app()
        channel.frontmostElement = root
        let button = root.children[0].children[0]
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        // Every read finds the button somewhere new, and takes 0.3 s.
        let reads = countReads(of: root) { read in
            Self.moved(button, toY: 300 + Double(read))
            clock.now += 0.3
        }
        try driver.tap(x: 10, y: 10)
        let tree = try driver.appSnapshot("app")
        #expect(reads.count == 4 && tree.children[0].children[0].frame.y == 304)
    }

    @Test func aReadLongAfterAGestureReadsOnce() throws {
        let root = Self.app()
        channel.frontmostElement = root
        let button = root.children[0].children[0]
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        let reads = countReads(of: root) { read in Self.moved(button, toY: 300 + Double(read)) }
        try driver.tap(x: 10, y: 10)
        clock.now += 1.5
        _ = try driver.appSnapshot("app")
        #expect(reads.count == 1)
    }

    // MARK: - An app not ready to be read

    @Test func aOneElementTreeIsRetriedThenExplained() throws {
        let empty = FakeAXElement(pid: 10)
        channel.frontmostElement = empty
        let driver = makeDriver()
        let reads = countReads(of: empty)
        #expect(throws: RunnerFailure(code: RunnerFailure.Code.internal,
                                      message: "the app's accessibility tree is empty")) {
            try driver.appSnapshot("app")
        }
        #expect(clock.now == 5 && reads.count == 21)
        #expect(sender.events.allSatisfy { $0 == "pause 0.25" } && sender.events.count == 20)

        // A tree that fills on the third read is answered then, 0.5 s in.
        let filling = FakeAXElement(pid: 10)
        channel.frontmostElement = filling
        clock.now = 0
        _ = countReads(of: filling) { read in
            guard read == 3 else { return }
            let ready = Self.app()
            filling.values = ready.values
            filling.children = ready.children
        }
        #expect(try driver.appSnapshot("app").label == "Sample")
        #expect(clock.now == 0.5)
    }

    // MARK: - Rotation

    @Test func aLandscapeAppIsCalibratedOnce() throws {
        let landscape = CGRect(x: 0, y: 0, width: 874, height: 402)
        let button = Self.node(9, "Go", CGRect(x: 100, y: 50, width: 80, height: 40))
        // The bar has a name too, but a hit at its centre answers what is there, so the probe is the button.
        let bar = Self.node(0, "Bar", CGRect(x: 0, y: 0, width: 874, height: 100), [button])
        channel.frontmostElement = Self.app(frame: landscape, content: [bar])
        let hits = Counter()
        // Under landscape-left the button's centre, (140, 70), is the panel point (402 - 70, 140).
        channel.hits = { x, y in
            hits.count += 1
            return x == 332 && y == 140 ? button : nil
        }
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        _ = try driver.appSnapshot("app")
        #expect(hits.count == 1 && driver.orientation == "landscape-left")
        try driver.tap(x: 140, y: 70)
        let aimed = PanelGeometry(portraitWidth: 402, portraitHeight: 874, rotation: .landscapeLeft)
            .fraction(x: 140, y: 70)
        #expect(sender.events.first == "touch began \(aimed.x),\(aimed.y)")

        // A new size that no rotation explains keeps the last rotation. A landscape one cannot give a portrait
        // screen, so the next read tries again.
        let portrait = Self.app()
        channel.frontmostElement = portrait
        _ = try driver.appSnapshot("app")
        #expect(hits.count == 3 && driver.orientation == "landscape-left")
        let upright = portrait.children[0].children[0]
        channel.hits = { x, y in
            hits.count += 1
            return x == 201 && y == 366 ? upright : nil
        }
        _ = try driver.appSnapshot("app")
        _ = try driver.appSnapshot("app")
        #expect(hits.count == 4 && driver.orientation == "portrait")
    }

    final class Side { var right = false }

    /// A landscape app whose Go button, centred at (140, 70), answers the hit at the panel point of landscape-left,
    /// (332, 140), or of landscape-right, (70, 734), as `side` says; `hits` counts every hit test.
    func landscapeApp(side: Side, hits: Counter) {
        let button = Self.node(9, "Go", CGRect(x: 100, y: 50, width: 80, height: 40))
        channel.frontmostElement = Self.app(frame: CGRect(x: 0, y: 0, width: 874, height: 402), content: [button])
        channel.hits = { x, y in
            hits.count += 1
            let aimed: (x: Double, y: Double) = side.right ? (70, 734) : (332, 140)
            return x == aimed.x && y == aimed.y ? button : nil
        }
    }

    /// A half turn keeps the size, so a read more than 1 s after the last checks the rotation with one hit.
    @Test func aHalfTurnIsFoundByACheckAfterASecond() throws {
        let side = Side()
        let hits = Counter()
        landscapeApp(side: side, hits: hits)
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        clock.now += 1.5
        _ = try driver.appSnapshot("app")
        #expect(hits.count == 2 && driver.orientation == "landscape-left")
        side.right = true
        clock.now += 1.5
        _ = try driver.appSnapshot("app")
        #expect(hits.count == 5 && driver.orientation == "landscape-right")
        try driver.tap(x: 140, y: 70)
        let aimed = PanelGeometry(portraitWidth: 402, portraitHeight: 874, rotation: .landscapeRight)
            .fraction(x: 140, y: 70)
        #expect(sender.events.first == "touch began \(aimed.x),\(aimed.y)")
    }

    /// The engine's polls come 0.1 s apart, and none of them pays for the check.
    @Test func aReadWithinASecondOfTheLastChecksNoTurn() throws {
        let hits = Counter()
        landscapeApp(side: Side(), hits: hits)
        let driver = makeDriver()
        for _ in 0..<3 {
            _ = try driver.appSnapshot("app")
            clock.now += 0.9
        }
        #expect(hits.count == 1)
    }

    // MARK: - A service that stops answering

    @Test func anUnansweringServiceMarksTheChannelDead() throws {
        channel.frontmostElement = Self.app()
        let driver = makeDriver()
        channel.abandoned = 1
        channel.answering = false
        let stopped = SimDriverError(step: "read", detail: "the simulator's accessibility service stopped answering")
        #expect(throws: stopped) { try driver.appSnapshot("app") }
        #expect(driver.channelDead && channel.abandoned == 2)
        // A dead channel is not asked again.
        #expect(throws: stopped) { try driver.systemSnapshot() }
        #expect(channel.abandoned == 2)
    }

    @Test func aServiceThatAnswersTheProbeIsReadAsUsual() throws {
        channel.frontmostElement = Self.app()
        let driver = makeDriver()
        channel.abandoned = 1
        #expect(try driver.appSnapshot("app").label == "Sample")
        #expect(!driver.channelDead)
    }

    /// The frontmost lookups one read of the app makes, from `clock.now`.
    func frontmostLookups(of driver: SimDriver) throws -> Int {
        let before = channel.kinds.count
        _ = try driver.appSnapshot("app")
        return channel.kinds.dropFirst(before).filter { $0 == .frontmost }.count
    }

    /// The first read after a minute without one probes the service once, as after an abandoned request; a read
    /// within the minute does not.
    @Test func aReadAMinuteAfterTheLastProbesOnce() throws {
        channel.frontmostElement = Self.app()
        let driver = makeDriver()
        let usual = try frontmostLookups(of: driver)
        clock.now += 59.5
        #expect(try frontmostLookups(of: driver) == usual)
        clock.now += 60
        #expect(try frontmostLookups(of: driver) == usual + 1)
        #expect(try frontmostLookups(of: driver) == usual)
        #expect(!driver.channelDead)
    }

    @Test func anUnansweredProbeAfterAMinuteMarksTheChannelDead() throws {
        channel.frontmostElement = Self.app()
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        clock.now += 60
        channel.answering = false
        let stopped = SimDriverError(step: "read", detail: "the simulator's accessibility service stopped answering")
        #expect(throws: stopped) { try driver.appSnapshot("app") }
        #expect(driver.channelDead && channel.abandoned == 1)
    }
}

/// SpringBoard's tree, system alerts, web pages, and what a person is told when a read fails.
extension SimDriverTests {
    // MARK: - SpringBoard, alerts, and web pages

    static func springBoard(_ content: [FakeAXElement]? = nil) -> FakeAXElement {
        app("SpringBoard", pid: 5, content: content ?? [node(9, "Maps", goFrame, pid: 5)])
    }

    @Test func theSystemTreeIsSpringBoardsWithAnOverlayItLacks() throws {
        channel.frontmostElement = Self.app()
        channel.applications[5] = Self.springBoard()
        channel.hits = { _, _ in Self.node(9, "Go", Self.goFrame) }
        let driver = makeDriver()
        let home = try driver.systemSnapshot()
        #expect(home.label == "SpringBoard" && home.children.count == 1)

        // Another process's overlay is added after SpringBoard's own windows.
        channel.frontmostElement = Self.springBoard()
        channel.hits = { _, _ in Self.node(9, "Allow", Self.phone, pid: 40) }
        let overlaid = try driver.systemSnapshot()
        #expect(overlaid.children.count == 2 && overlaid.children[1].elementType == 7)
        #expect(overlaid.children[1].children.map(\.identifier) == ["Allow"])

        // An alert already in SpringBoard's tree is not added a second time.
        channel.frontmostElement = Self.springBoard([Self.node(3, "Alert", Self.goFrame, pid: 5)])
        #expect(try driver.systemSnapshot().children.count == 1)
    }

    /// Only a frontmost SpringBoard, or none, can have a system overlay over it: an alert puts SpringBoard in front.
    /// A page at the centre of the app in front is that app's.
    @Test func aFrontAppsPageIsNoSystemOverlay() throws {
        let web = CGRect(x: 0, y: 100, width: 402, height: 700)
        channel.frontmostElement = Self.app(content: [Self.node(58, "", web)])
        channel.applications[5] = Self.springBoard()
        channel.hits = { _, _ in Self.node(9, "Read more", CGRect(x: 20, y: 200, width: 100, height: 30), pid: 30) }
        let driver = makeDriver()
        #expect(try driver.systemSnapshot().children.count == 1)
        // With nothing in front, what is over SpringBoard is looked for.
        channel.frontmostElement = nil
        #expect(try driver.systemSnapshot().children.count == 2)
    }

    @Test func anAlertComesFromSpringBoardsTreeFirst() throws {
        // SpringBoard's alert holds a childless stand-in for the window of an extension, pid 40.
        let slot = CGRect(x: 40, y: 300, width: 322, height: 200)
        let alert = Self.node(3, "Photos", Self.phone, [
            Self.node(0, "", slot, pid: 5), Self.node(9, "Allow", Self.goFrame, pid: 5),
        ], pid: 5)
        channel.frontmostElement = Self.springBoard([alert])
        channel.applications[10] = Self.app()
        let photos = Self.node(48, "6 Photos", CGRect(x: 8, y: 101, width: 100, height: 20), pid: 40)
        channel.applications[40] = Self.app("Extension", pid: 40, content: [photos])
        channel.hits = { x, y in slot.contains(CGPoint(x: x, y: y)) ? photos : nil }
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        let found = try #require(driver.systemAlert())
        #expect(found.elementType == 7 && found.children.map(\.identifier) == ["", "Allow"])
        let window = try #require(found.children[0].children.first)
        #expect(window.elementType == 1 && window.children.map(\.label) == ["6 Photos"])
    }

    @Test func anAlertFallsBackToTheGrid() throws {
        channel.frontmostElement = Self.app()
        channel.hits = { _, _ in Self.node(9, "Allow", Self.phone, pid: 40) }
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        #expect(driver.systemAlert()?.children.map(\.identifier) == ["Allow"])
    }

    @Test func aWebViewTakesThePageAtItsCentre() throws {
        let web = CGRect(x: 0, y: 100, width: 402, height: 700)
        channel.frontmostElement = Self.app(content: [Self.node(58, "", web)])
        let link = Self.node(9, "Read more", CGRect(x: 20, y: 200, width: 100, height: 30), pid: 30)
        channel.applications[30] = Self.node(83, "", web, [link], pid: 30)
        channel.hits = { _, _ in link }
        let driver = makeDriver()
        let page = try #require(try driver.appSnapshot("app").children[0].children[0].children.first)
        #expect(page.children.map(\.label) == ["Read more"])
        // The page is the app's own content, so a hit on it is no alert.
        #expect(driver.systemAlert() == nil)
    }

    // MARK: - What a person is told

    @Test func readFailuresReachAPersonWithANext() {
        channel.frontmostElement = FakeAXElement(pid: 10)
        let driver = makeDriver()
        let request = TreeRequest(bundleId: "app", system: false, all: false)
        func told(_ engine: RunnerEngine) -> XcdError? {
            guard case .failure(let failure) = engine.tree(request) else { return nil }
            return UIRunnerErrors.error(failure, target: "", timeout: .seconds(1))
        }
        let empty = told(RunnerEngine(device: driver))
        #expect(empty?.code == .runnerFailed && empty?.message == "the app's accessibility tree is empty")
        #expect(empty?.next == "relaunch the app with `xcd run` or `xcd launch`; xcd turns on its accessibility "
                + "before every launch it makes")

        channel.abandoned = 100
        channel.answering = false
        let dead = told(RunnerEngine(device: driver))
        #expect(dead?.code == .runnerFailed && dead?.message.hasSuffix("service stopped answering") == true)
        #expect(dead?.next == "run `xcd ui stop`, then retry; `xcd doctor` if it keeps happening")
    }
}
