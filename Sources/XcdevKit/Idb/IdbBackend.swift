import Foundation

/// `SimulatorBackend` over idb's companion. Each call is made from the engine's thread and waited for with
/// `Blocking.run`, with the deadline the companion is given plus `waitMargin`. One instance serves one command.
///
/// Every accessibility read is a COMPLETE read of the XCUITest tree: it costs no more than the other formats, and its
/// reply names the backend and client that served it, which is checked on every reply, and the screen's scale and turn.
/// SpringBoard on a foldable is also read for no client (see `springBoardOnFoldable`).
/// Input is never sent twice: a touch, key, button, or turn whose call failed may still have happened.
final class IdbBackend: SimulatorBackend {
    let capabilities = BackendCapabilities(buttons: [.home], rotates: true, readsAppBehindAlerts: false,
                                           imagePasteboard: false)

    /// A reply has shown that idb's companion serves the XCUITest tree: in this command, or (`replyChecked`) before.
    private(set) var replyCheckPassed: Bool

    let calls: any CompanionCalls
    /// SpringBoard's process, which xcd looks up when it starts the companion; nil when it is not known.
    let springBoardPid: Int32?
    let waitMargin: Duration
    /// Seconds on a steady clock, for how long the keys sent so far still take.
    let clock: () -> Double
    /// When, on `clock`, the app should have taken every key stroke sent so far; nil before any. A batch hands it from
    /// one request's backend to the next.
    private(set) var keysTakenBy: Double?
    /// The simulator's displays, from `describe`, asked for at most once.
    private var displays: [Idb_Display]?

    static let springBoard = "com.apple.springboard"
    /// Everything xcd's elements take, so the whole read and a lookup ask for the same.
    static let keys = [
        "AXLabel", "AXUniqueId", "AXValue", "placeholder", "frame", "type", "subrole", "enabled", "traits", "pid",
    ]
    /// The time a read, or any call that is not input, is given.
    static let callDeadline: Duration = .seconds(5)

    init(calls: any CompanionCalls, replyChecked: Bool, springBoardPid: Int32?, waitMargin: Duration = .seconds(1),
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, keysTakenBy: Double? = nil) {
        self.calls = calls
        replyCheckPassed = replyChecked
        self.springBoardPid = springBoardPid
        self.waitMargin = waitMargin
        clock = now
        self.keysTakenBy = keysTakenBy
    }

    /// The front application's process, from a read of every element's process alone: about half a whole read.
    func front() throws -> FrontApp? {
        let header: IdbReplyHeader
        do {
            header = try read(Self.request(keys: ["pid"]), step: "front").header
        } catch let error as BackendError where error.kind == .nothingInFront {
            return nil
        }
        return header.elements.first?.pid.map { FrontApp(pid: $0, isSystem: isSpringBoard($0)) }
    }

    /// The whole read; a lookup asks for the same, since it needs every field the read gives. It is made again when
    /// the screen changed between SpringBoard's two reads on a foldable, up to `readsWhileChanging` times in all.
    func readScreen(lookup _: Bool) throws -> ScreenRead {
        for _ in 1...Self.readsWhileChanging {
            if let read = try readScreenOnce() { return read }
        }
        throw BackendError(kind: .failed, step: "read", message: "the screen changed between idb's two reads of "
            + "SpringBoard \(Self.readsWhileChanging) times running")
    }

    /// How many times the whole read is made while the screen keeps changing between SpringBoard's two reads.
    static let readsWhileChanging = 3

    /// One whole read; nil when the screen changed between SpringBoard's two reads on a foldable.
    private func readScreenOnce() throws -> ScreenRead? {
        let (json, header) = try read(Self.request(), step: "read")
        guard !header.elements.isEmpty else {
            throw BackendError(kind: .nothingInFront, step: "read",
                               message: "idb's reply names no application in front")
        }
        let display = header.screen?.display
        guard let scale = display?.scale, let rotation = display?.rotation else {
            throw BackendError(kind: .failed, step: "read", message: "idb's reply does not give the screen's scale "
                + "and rotation")
        }
        let orientation = try interfaceOrientation(rotation: rotation, display: display?.uniqueID)
        let front = header.elements.first?.pid
        let root: ScreenElement
        if front.map(isSpringBoard) == true, let display, let id = display.uniqueID, try isOnFoldable(id) {
            guard let shown = try springBoardOnFoldable(stored: json, display: display) else { return nil }
            root = shown
        } else {
            root = try mergingWebPages(into: IdbTranslation.root(fromJSON: json))
        }
        return ScreenRead(root: root, frontIsSystem: isSpringBoard(root.pid), scale: scale,
                          interfaceOrientation: orientation)
    }

    /// SpringBoard on a foldable (seen on the iPhone Duo, iOS 27.2). Its XCUITest tree, `stored`, is the one it
    /// stored: both displays' windows, and Home Screen icons whose frames may come from either display's layout. The
    /// tree it builds for no client is live and holds only the shown display, with frames on that display's upright
    /// panel, but no alert's own element, which the engine needs to see an alert. The stored tree holds an alert as
    /// SpringBoard just made it, also on the upright panel. So the read is the stored tree's alert alone when there
    /// is one, and otherwise the live tree, each turned onto the screen. Nil when the live read is not SpringBoard's
    /// on `display` at the same turn: the screen changed between the two reads.
    private func springBoardOnFoldable(stored: String, display: IdbReplyDisplay) throws -> ScreenElement? {
        var root = try IdbTranslation.panelRoot(fromJSON: stored)
        if let alert = SimulatorDriver.alert(in: root) {
            root.children = [alert]
            return root
        }
        let (live, header) = try read(Self.request(client: .unspecified), step: "read", client: "")
        let shown = header.screen?.display
        guard header.elements.first?.pid.map(isSpringBoard) == true, shown?.uniqueID == display.uniqueID,
              shown?.rotation == display.rotation else { return nil }
        return try IdbTranslation.panelRoot(fromJSON: live)
    }

    /// The element at `point`, which may belong to another process than the front application's (WebKit's in a web
    /// view, SpringBoard's on the status bar); nil when nothing is there.
    func element(at point: ScreenPoint) throws -> ScreenElement? {
        guard let reply = try pointRead(point, step: "point read") else { return nil }
        return try IdbTranslation.element(fromJSON: reply.json)
    }

    /// The running app's process, from the companion's app list; SpringBoard's is the one xcd was given, since the
    /// list names SpringBoard with no process. SpringBoard's bundle id is matched in any case: xcd also spells it
    /// `com.apple.SpringBoard`.
    func appProcess(_ bundleId: String) throws -> Int32? {
        if bundleId.lowercased() == Self.springBoard { return springBoardPid }
        let apps = try call("app list", deadline: Self.callDeadline) { try await $0.listApps(deadline: $1) }
        let app = apps.first { $0.bundleID == bundleId && $0.processState == .running }
        return app.flatMap { Int32(exactly: $0.processIdentifier) }.flatMap { $0 > 0 ? $0 : nil }
    }

    // MARK: Calls

    /// One call to the companion, from the engine's thread. It is given `deadline` plus the time the keys sent before
    /// it still take (see `keysSent`), and `body` passes that on to the companion as its second argument.
    func call<Value: Sendable>(_ step: String, deadline: Duration,
                               _ body: @escaping @Sendable (any CompanionCalls, Duration) async throws -> Value)
        throws -> Value {
        let calls = self.calls
        let given = deadline + keysTimeLeft()
        return try Blocking.run(step: step, deadline: given, margin: waitMargin) { try await body(calls, given) }
    }

    /// Notes a key stream sent at `sentAt` whose strokes take `typing`. The companion answers a stream once it has
    /// queued it, while the app takes the strokes after any still queued, so every call until they have had that time
    /// is given what is left of it: the first read after 300 strokes waits 12.5 s, not 5 s (seen: a read 3 ms after
    /// such a stream stalled 2.7 s on the busy app).
    func keysSent(at sentAt: Double, taking typing: Duration) {
        keysTakenBy = max(keysTakenBy ?? sentAt, sentAt) + DurationText.seconds(typing)
    }

    /// What is left, to the millisecond, of the time the keys sent so far take; zero once it has gone.
    private func keysTimeLeft() -> Duration {
        guard let keysTakenBy else { return .zero }
        let left = keysTakenBy - clock()
        return left > 0 ? .milliseconds(Int((left * 1000).rounded())) : .zero
    }

    /// One accessibility read, whose reply's provenance is checked: served for `client`, or for none when it is empty.
    func read(_ request: Idb_AccessibilityInfoRequest, step: String,
              client: String = IdbReplyCheck.client) throws -> (json: String, header: IdbReplyHeader) {
        let json = try call(step, deadline: Self.callDeadline) { try await $0.accessibilityInfo(request, deadline: $1) }
        let header = try IdbReplyCheck.checked(json, client: client)
        replyCheckPassed = true
        return (json, header)
    }

    /// A point read's reply; nil when the companion says no element is there.
    func pointRead(_ point: ScreenPoint, step: String) throws -> (json: String, header: IdbReplyHeader)? {
        do {
            return try read(Self.request(point: point), step: step)
        } catch let error as BackendError where error.kind == .failed && error.message.contains(Self.nothingThere) {
            return nil
        }
    }

    /// How the companion answers a point read where no element is.
    static let nothingThere = "No accessibility element at"

    /// A COMPLETE read of the XCUITest tree, of the screen or of the element at `point`; with `client` unspecified,
    /// the tree an application builds for no client.
    static func request(point: ScreenPoint? = nil, keys: [String] = keys,
                        client: Idb_AccessibilityInfoRequest.ClientType = .xctest) -> Idb_AccessibilityInfoRequest {
        Idb_AccessibilityInfoRequest.with {
            if let point { $0.point = .with { $0.x = point.x; $0.y = point.y } }
            $0.format = .complete
            $0.keys = keys
            $0.backend = .axCoresimulator
            $0.clientType = client
        }
    }

    // MARK: The screen

    private func isSpringBoard(_ pid: Int32) -> Bool { springBoardPid == pid }

    /// The interface's turn from the screen's rotation in degrees. The iPhone Duo's inner display reports its upright
    /// interface turned 90° (it is wider than tall); every other display reports upright as 0°.
    private func interfaceOrientation(rotation: Double, display: String?) throws -> DeviceOrientation {
        let turns: [Double: DeviceOrientation] = try display.map(isInnerDisplay) == true
            ? [90: .portrait, 0: .landscapeLeft, 180: .landscapeRight, 270: .portraitUpsideDown]
            : [0: .portrait, 270: .landscapeLeft, 90: .landscapeRight, 180: .portraitUpsideDown]
        guard let orientation = turns[rotation] else {
            throw BackendError(kind: .failed, step: "read", message: "idb's reply gives the screen a rotation of "
                + "\(rotation)°, which is no orientation")
        }
        return orientation
    }

    /// Whether the display with this id is the iPhone Duo's inner display, which `describe` names LCD-1.
    private func isInnerDisplay(_ id: String) throws -> Bool {
        try describedDisplays().contains { $0.name == FoldDisplay.inner.screenName && $0.uniqueID == id }
    }

    /// Whether the display with this id is a foldable's: one of a device whose displays include an inner one.
    private func isOnFoldable(_ id: String) throws -> Bool {
        let displays = try describedDisplays()
        return displays.contains { $0.uniqueID == id } && displays.contains { $0.name == FoldDisplay.inner.screenName }
    }

    /// The simulator's displays, from `describe`, asked for at most once.
    private func describedDisplays() throws -> [Idb_Display] {
        if let displays { return displays }
        let described = try call("describe", deadline: Self.callDeadline) {
            try await $0.describe(deadline: $1).displays
        }
        displays = described
        return described
    }
}
