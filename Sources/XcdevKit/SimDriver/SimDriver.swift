import Foundation

/// `DeviceDriving` for an iPhone or iPad simulator, from the Mac: it reads through the simulator's accessibility
/// translator, and touches and types through its HID daemon. One lives in the sim agent for the agent's life.
///
/// Every call must come from one thread, the engine's, except `channelDead` and `dead`, which any thread may read.
public final class SimDriver: DeviceDriving {
    /// What a read says of an app whose root never gained children: its accessibility is off, or it is still
    /// launching. xcd finds it by `emptyTreeWords`, which hold no quote: the engine wraps a thrown failure as
    /// `\(error)`, which escapes the apostrophe.
    static let emptyTree = "the app's accessibility tree is empty"
    static let emptyTreeWords = "accessibility tree is empty"
    /// The way out every refusal names: the runner does what the agent cannot yet. xcd reads these words too.
    static let useRunner = "use `--driver runner`"

    /// The first read within 1 s of a gesture reads until two reads agree on every frame, for at most 1 s.
    static let settleWindow = 1.0
    static let settleLimit = 1.0
    /// An app whose tree is empty is read again every 0.25 s for up to 5 s: one just launched may not have it up yet.
    static let emptyWait = 5.0
    static let emptyInterval = 0.25
    /// Seconds the probe after an abandoned request, or after a gap, gets.
    static let probeTimeout = 1.0
    /// The first read after this many seconds without one probes the service first, so a service that stopped
    /// answering meanwhile costs the probe's 1 s instead of a read's 5 s request timeouts.
    static let gapBeforeProbe = 60.0
    /// A read more than this many seconds after the last checks the rotation for a half turn.
    static let turnCheckAfter = 1.0
    /// Home is the consumer usage 0x40 on the button page, held 100 ms.
    static let homeUsage = 0x40
    static let homeHold = 0.1
    private static let alertType = 7

    public let scale: Double
    let gestures: Gestures
    /// Interface points to the panel's, in the rotation last calibrated.
    private(set) var geometry: PanelGeometry
    /// When the last tap, press, or drag ended; nil once a read has come after it.
    var lastGesture: Double?

    private let reader: AXReader
    private let presence: AppPresence
    private let clock: () -> Double
    private let waitFor: (Double) -> Void
    /// The app size the rotation was last calibrated for, and when the app was last read.
    private var calibratedSize: (width: Double, height: Double)?
    private var lastRead: Double?
    /// From the last app read: the app's process, its root's frame, the frontmost application, and the processes of
    /// the web pages joined into its tree.
    private var appPid: Int32?
    private var screen: ScreenRect?
    private var front: (any AXElementHandle)?
    private var contentPids: Set<Int32> = []
    /// The channel's abandoned count when the service last answered.
    private var answeredAt: Int
    /// When a read last found the channel working.
    private var checkedAt: Double?
    /// Set when the accessibility service stops answering; the agent's watch reads it on its own thread.
    let dead = DeadFlag()

    /// `scale` is the device type's screen scale, and `portraitSize` its screen in points, upright.
    init(reader: AXReader, presence: AppPresence, sender: any HIDSending, scale: Double,
         portraitSize: (width: Double, height: Double),
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         pause: @escaping (Double) -> Void = { usleep(useconds_t($0 * 1_000_000)) }) {
        self.reader = reader
        self.presence = presence
        self.scale = scale
        geometry = PanelGeometry(portraitWidth: portraitSize.width, portraitHeight: portraitSize.height,
                                 rotation: .upright)
        gestures = Gestures(sender: sender, pause: pause)
        clock = now
        waitFor = pause
        answeredAt = reader.abandoned
    }

    public func appState(_ bundleId: String) -> AppRunState { presence.state(of: bundleId) }

    public var orientation: String { geometry.rotation.orientationWord }
    public var keyboardAppears: Bool { true }
    public func pause(_ seconds: Double) { waitFor(seconds) }
    public func now() -> Double { clock() }

    /// What is at a point given in interface points; nil when nothing answers.
    private func element(atX x: Double, y: Double) -> AXHit? {
        let point = geometry.panelPoint(x: x, y: y)
        return try? reader.hit(panelX: point.x, panelY: point.y)
    }
}

// MARK: - The app's tree

extension SimDriver {
    public func appSnapshot(_ bundleId: String) throws -> SnapshotNode {
        try appSnapshot(bundleId, forLookup: false)
    }

    /// The app's tree, with the lookup's smaller set of attributes when `forLookup`. The first read within 1 s of a
    /// gesture reads until two reads in a row agree on every frame, for at most 1 s, and then takes the last.
    public func appSnapshot(_ bundleId: String, forLookup: Bool) throws -> SnapshotNode {
        guard let pid = presence.pid(of: bundleId) else {
            throw SimDriverError(step: "read", detail: "\(bundleId) is not running")
        }
        let attributes = forLookup ? AXAttributes.lookup : AXAttributes.full
        let settling = lastGesture.map { now() - $0 < Self.settleWindow } ?? false
        lastGesture = nil
        let tree = try settling ? settledApp(pid, attributes: attributes) : readyApp(pid, attributes: attributes)
        appPid = pid
        screen = tree.frame
        calibrate(for: tree)
        return tree
    }

    private func settledApp(_ pid: Int32, attributes: [Int]) throws -> SnapshotNode {
        let started = now()
        var last = try readyApp(pid, attributes: attributes)
        while now() - started < Self.settleLimit {
            let next = try readyApp(pid, attributes: attributes)
            if Self.frames(of: next) == Self.frames(of: last) { return next }
            last = next
        }
        return last
    }

    private static func frames(of node: SnapshotNode) -> [ScreenRect] {
        [node.frame] + node.children.flatMap(frames(of:))
    }

    /// The app's tree once it has one. A root without children is an app whose accessibility is off or not up yet,
    /// whatever the frontmost lookup says, so it is read again every 0.25 s for up to 5 s.
    private func readyApp(_ pid: Int32, attributes: [Int]) throws -> SnapshotNode {
        let started = now()
        while true {
            let tree = try readApp(pid, attributes: attributes)
            if !tree.children.isEmpty { return tree }
            guard now() - started + Self.emptyInterval <= Self.emptyWait else {
                throw RunnerFailure(code: RunnerFailure.Code.internal, message: Self.emptyTree)
            }
            pause(Self.emptyInterval)
        }
    }

    /// One read of the app. Its root is the frontmost application when that is the app, else the app by pid, as under
    /// a system alert, which puts SpringBoard in front. A web view takes the page shown at its centre.
    private func readApp(_ pid: Int32, attributes: [Int]) throws -> SnapshotNode {
        let (root, front) = try root(of: pid)
        self.front = front
        contentPids = []
        return try reader.read(root, attributes: attributes, remote: { page(at: $0, appPid: pid) })
    }

    /// The root to read for a process, and the frontmost application, which is the root when it is that process.
    private func root(of pid: Int32) throws -> (root: any AXElementHandle, front: (any AXElementHandle)?) {
        try checkChannel()
        let front = try reader.frontmost()
        if let front, front.pid == pid { return (front, front) }
        guard let root = try reader.application(pid: pid) else {
            throw SimDriverError(step: "read", detail: "the accessibility service names no application for \(pid)")
        }
        return (root, front)
    }

    /// The page a web view at `frame` shows: the application of the process at its centre, unless that is the app or
    /// SpringBoard. Its process then counts as the app's content, so a hit on it is no alert.
    private func page(at frame: ScreenRect, appPid: Int32) -> (any AXElementHandle)? {
        guard let found = element(atX: frame.midX, y: frame.midY), found.pid != appPid,
              found.pid != presence.springBoardPid(), let page = try? reader.application(pid: found.pid) else {
            return nil
        }
        contentPids.insert(found.pid)
        return page
    }
}

// MARK: - Rotation

extension SimDriver {
    /// Learns the rotation from one element at a known place when the app's size changes: the tree's frames are in
    /// interface points, and nothing the driver reads names the rotation that maps them to the panel. A half turn
    /// keeps the size, so a read more than 1 s after the last also hit-tests the probe where the kept rotation puts
    /// it, and calibrates when that misses. A probe no rotation explains keeps the last rotation. The size is tried
    /// again on the next read when there was nothing to probe, or when the rotation kept cannot give its shape, a
    /// landscape one for a portrait screen or the reverse.
    private func calibrate(for tree: SnapshotNode) {
        let size = (width: tree.frame.w, height: tree.frame.h)
        let readAt = now()
        defer { lastRead = readAt }
        let sameSize = calibratedSize.map { $0 == size } ?? false
        if sameSize, let previous = lastRead, readAt - previous <= Self.turnCheckAfter { return }
        guard let probe = Self.probe(below: tree, screen: tree.frame), !(sameSize && aims(at: probe)) else { return }
        let found = PanelGeometry.calibrate(
            screen: tree.frame, probe: probe, hit: { try? reader.hit(panelX: $0, panelY: $1) },
            portraitWidth: geometry.portraitWidth, portraitHeight: geometry.portraitHeight)
        if let found { geometry.rotation = found }
        let landscape = geometry.rotation == .landscapeLeft || geometry.rotation == .landscapeRight
        if landscape == (size.width > size.height) { calibratedSize = size }
    }

    /// Before a gesture at a point when nothing has been read yet: the point comes from an earlier agent's tree or the
    /// runner's, but a new agent starts upright, and rotating goes through the runner, which stops the agent. So the
    /// frontmost application is read once, and its rotation learned, before the point is turned into a touch.
    func learnRotationBeforeFirstGesture() throws {
        guard lastRead == nil else { return }
        try checkChannel()
        guard let front = try reader.frontmost() else { return }
        calibrate(for: try reader.read(front, attributes: AXAttributes.lookup))
    }

    /// Whether the hit where the kept rotation puts the probe's centre finds the probe.
    private func aims(at probe: SnapshotNode) -> Bool {
        guard let found = element(atX: probe.frame.midX, y: probe.frame.midY) else { return false }
        return found.elementType == probe.elementType && found.identifier == probe.identifier
            && found.label == probe.label
    }

    /// The first node below `node`, in reading order, with an identifier or label, no children, and a frame wholly on
    /// `screen` that tells a half turn. A hit test answers the innermost element at a point, so a container is never
    /// what it finds.
    private static func probe(below node: SnapshotNode, screen: ScreenRect) -> SnapshotNode? {
        for child in node.children {
            let named = !child.identifier.isEmpty || !child.label.isEmpty
            if named, child.children.isEmpty, wholly(child.frame, on: screen),
               PanelGeometry.tellsHalfTurns(child.frame, on: screen) { return child }
            if let found = probe(below: child, screen: screen) { return found }
        }
        return nil
    }

    private static func wholly(_ frame: ScreenRect, on screen: ScreenRect) -> Bool {
        !frame.isEmpty && frame.x >= screen.x && frame.y >= screen.y && frame.x + frame.w <= screen.x + screen.w
            && frame.y + frame.h <= screen.y + screen.h
    }
}

// MARK: - SpringBoard and system alerts

extension SimDriver {
    /// SpringBoard's tree: the frontmost application when SpringBoard is in front, else SpringBoard by pid. An overlay
    /// another process shows over it is added, unless SpringBoard's tree already holds an alert. It is looked for
    /// only with SpringBoard in front or nothing named: an alert puts SpringBoard in front, and what is at the
    /// centre of another app is that app's, its web pages included.
    public func systemSnapshot() throws -> SnapshotNode {
        guard let springBoard = presence.springBoardPid() else {
            throw SimDriverError(step: "app list", detail: "the simulator's process list names no SpringBoard")
        }
        let (root, front) = try root(of: springBoard)
        var tree = try reader.read(root, attributes: AXAttributes.full)
        let overSpringBoard = front.map { $0.pid == springBoard } ?? true
        if overSpringBoard, !Self.holdsAlert(tree),
           let overlay = SystemOverlay.collect(appPid: springBoard, contentPids: [], screen: tree.frame,
                                               hit: { element(atX: $0, y: $1) }) {
            tree.children.append(overlay)
        }
        return tree
    }

    /// The system alert over the app last read. SpringBoard's own tree comes first when SpringBoard is in front, as
    /// an alert puts it, with an extension's window joined in; otherwise hit tests on a 50 pt grid, which can miss a
    /// button under 50 pt.
    public func systemAlert() -> SnapshotNode? {
        guard let appPid, let screen, (try? checkChannel()) != nil else { return nil }
        let springBoard = presence.springBoardPid()
        if let front, front.pid == springBoard, let tree = try? reader.read(front, attributes: AXAttributes.full),
           let alert = SystemOverlay.fromSpringBoard(tree, resolve: {
               extensionWindow(at: $0, appPid: appPid, springBoard: springBoard)
           }) {
            return alert
        }
        return SystemOverlay.collect(appPid: appPid, contentPids: contentPids, screen: screen,
                                     hit: { element(atX: $0, y: $1) })
    }

    /// The first window of the process at the centre of `frame`, read as another process's content; nil when the app
    /// or SpringBoard is there.
    private func extensionWindow(at frame: ScreenRect, appPid: Int32, springBoard: Int32?) -> SnapshotNode? {
        guard let found = element(atX: frame.midX, y: frame.midY), found.pid != appPid, found.pid != springBoard,
              let root = try? reader.application(pid: found.pid),
              let tree = try? reader.read(root, attributes: AXAttributes.full, grafted: true) else { return nil }
        return tree.children.first
    }

    static func holdsAlert(_ node: SnapshotNode) -> Bool {
        node.elementType == alertType || node.children.contains(where: holdsAlert)
    }
}

// MARK: - Ref taps, and a service that stops answering

extension SimDriver {
    /// Whether the ref's element is still the one at its centre, and enabled: an element of the app with the same
    /// role, identifier, and label. Anything over it, or a move, makes the hit answer something else. A disabled one
    /// is left to the full read, which refuses it as the runner does. The app must be in front: an alert puts
    /// SpringBoard there, and a hit outside the alert's box can still name the app's element.
    public func stillThere(_ node: FlatNode) -> Bool {
        guard !channelDead, reader.abandoned == answeredAt, let appPid, (try? reader.frontmost())?.pid == appPid,
              let found = element(atX: node.frame.midX, y: node.frame.midY) else { return false }
        return found.pid == appPid && found.enabled && ElementRole.name(for: found.elementType) == node.role
            && found.identifier == node.identifier && found.label == node.label
    }

    /// Whether the accessibility service stopped answering. The agent then exits, and the next command starts a
    /// fresh one.
    public var channelDead: Bool { dead.isSet }

    private static let stopped = SimDriverError(
        step: "read", detail: "the simulator's accessibility service stopped answering")

    /// Before a read: when a request was abandoned since the service last answered, or no read came for a minute, one
    /// frontmost lookup gets 1 s. A service that does not answer that either has stopped, and every read from then on
    /// throws.
    private func checkChannel() throws {
        guard !channelDead else { throw Self.stopped }
        let time = now()
        let afterGap = checkedAt.map { time - $0 >= Self.gapBeforeProbe } ?? false
        if reader.abandoned > answeredAt || afterGap, !reader.answers(within: Self.probeTimeout) {
            dead.set()
            throw Self.stopped
        }
        answeredAt = reader.abandoned
        checkedAt = time
    }
}
