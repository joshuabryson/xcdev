import Foundation

/// Touches, keys, buttons, and turns, each sent as one `hid` stream (or one orientation call) that the companion has
/// performed when it answers. None is ever sent again after a failure: it may have happened.
extension IdbBackend {
    /// How long a tap holds the touch down.
    static let tapHold = 0.03
    /// How long the Home button is held down.
    static let homeHold = 0.1
    /// The companion's step between a swipe's touch moves, in points: idb-cli's own, which scrolls as XCUITest's drag.
    static let swipeDelta = 10.0
    /// The part of a stopping drag, in points, that moves slowly at the end.
    static let stoppingTail = 30.0
    /// The time of each of the slow finish's moves, in seconds.
    static let stoppingTailStep = 0.05
    /// The time the app takes for each key stroke: it adds to the deadline of the stream that holds it, and carries
    /// over to the calls after it (see `keysSent`).
    static let strokeTime: Duration = .milliseconds(25)

    func touch(_ touch: Touch) throws {
        switch touch {
        case .tap(let point):
            try send([Self.touch(point, .down), Self.delay(Self.tapHold), Self.touch(point, .up)],
                     step: "tap", lasting: Self.tapHold)
        case .hold(let point, let seconds):
            try send([Self.touch(point, .down), Self.delay(seconds), Self.touch(point, .up)],
                     step: "hold", lasting: seconds)
        case .drag(let start, let end, let seconds):
            let swipe = Idb_HIDEvent.with {
                $0.swipe = .with {
                    $0.start = Self.point(start)
                    $0.end = Self.point(end)
                    $0.duration = seconds
                    $0.delta = Self.swipeDelta
                }
            }
            try send([swipe], step: "drag", lasting: seconds)
        case .stoppingDrag(let start, let end, let seconds):
            try stoppingDrag(from: start, to: end, seconds: seconds)
        }
    }

    /// One stream: touch down at the start, moves 10 points apart (each a touch-down at the new point after a delay),
    /// then the last 30 points as moves `stoppingTailStep` apart, then touch up. A drag of 30 points or less is all
    /// finish.
    private func stoppingDrag(from start: ScreenPoint, to end: ScreenPoint, seconds: Double) throws {
        let (across, down) = (end.x - start.x, end.y - start.y)
        let distance = (across * across + down * down).squareRoot()
        var events = [Self.touch(start, .down)]
        var lasting: Double
        if distance <= Self.stoppingTail {
            events += Self.moves(from: start, to: end, step: Self.stoppingTailStep)
            lasting = Self.stoppingTailStep * Double(max(1, Int((distance / Self.swipeDelta).rounded())))
        } else {
            let slowStart = ScreenPoint(x: end.x - across / distance * Self.stoppingTail,
                                        y: end.y - down / distance * Self.stoppingTail)
            let steps = max(1, Int(((distance - Self.stoppingTail) / Self.swipeDelta).rounded()))
            events += Self.moves(from: start, to: slowStart, step: seconds / Double(steps))
            events += Self.moves(from: slowStart, to: end, step: Self.stoppingTailStep)
            lasting = seconds + Self.stoppingTailStep * 3
        }
        events.append(Self.touch(end, .up))
        try send(events, step: "drag", lasting: lasting)
    }

    /// `max(1, round(distance / 10))` evenly spaced moves, each after a delay of `step`, the last on `end`.
    private static func moves(from start: ScreenPoint, to end: ScreenPoint, step: Double) -> [Idb_HIDEvent] {
        let distance = ((end.x - start.x) * (end.x - start.x) + (end.y - start.y) * (end.y - start.y)).squareRoot()
        let count = max(1, Int((distance / swipeDelta).rounded()))
        return (1...count).flatMap { index -> [Idb_HIDEvent] in
            let fraction = Double(index) / Double(count)
            let point = index == count
                ? end
                : ScreenPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            return [delay(step), touch(point, .down)]
        }
    }

    /// The strokes in one stream, whose time carries over to the calls after it, whether or not the call answered.
    func keys(_ strokes: [KeyStroke]) throws {
        guard !strokes.isEmpty else { return }
        let events = strokes.flatMap(Self.events)
        let typing = Self.strokeTime * strokes.count
        let sentAt = clock()
        defer { keysSent(at: sentAt, taking: typing) }
        try call("keys", deadline: Self.callDeadline + typing) { try await $0.hid(events, deadline: $1) }
    }

    /// The Home button; the companion has no other button xcd offers.
    func press(_ button: HardwareButton) throws {
        let type: Idb_HIDEvent.HIDButtonType
        switch button {
        case .home:
            type = .home
        case .action, .camera:
            throw BackendError(kind: .failed, step: "button",
                               message: "idb's companion has no \(button.rawValue) button")
        }
        let event = { (direction: Idb_HIDEvent.HIDDirection) in
            Idb_HIDEvent.with {
                $0.press = .with {
                    $0.action = .with { $0.button = .with { $0.button = type } }
                    $0.direction = direction
                }
            }
        }
        try send([event(.down), Self.delay(Self.homeHold), event(.up)], step: "button", lasting: Self.homeHold)
    }

    /// The device's physical orientation; nil when it lies face up or face down, or the simulator does not know it yet
    /// (as after a boot, until the first turn).
    func deviceOrientation() throws -> DeviceOrientation? {
        let orientation = try call("orientation", deadline: Self.callDeadline) {
            try await $0.getOrientation(deadline: $1)
        }
        switch orientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .unknown, .faceUp, .faceDown, .UNRECOGNIZED: return nil
        }
    }

    func setOrientation(_ orientation: DeviceOrientation) throws {
        let turn: Idb_HIDEvent.HIDOrientationType = switch orientation {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        }
        try call("set orientation", deadline: Self.callDeadline) { try await $0.setOrientation(turn, deadline: $1) }
    }

    // MARK: Events

    /// Sends `events` in one stream, given the usual deadline plus the time they take.
    private func send(_ events: [Idb_HIDEvent], step: String, lasting seconds: Double) throws {
        let deadline = Self.callDeadline + .milliseconds(Int((seconds * 1000).rounded()))
        try call(step, deadline: deadline) { try await $0.hid(events, deadline: $1) }
    }

    private static func point(_ point: ScreenPoint) -> Idb_Point {
        .with {
            $0.x = point.x
            $0.y = point.y
        }
    }

    private static func touch(_ point: ScreenPoint, _ direction: Idb_HIDEvent.HIDDirection) -> Idb_HIDEvent {
        .with {
            $0.press = .with {
                $0.action = .with { $0.touch = .with { $0.point = Self.point(point) } }
                $0.direction = direction
            }
        }
    }

    /// A stroke's key down and up, with Shift and then Command held down around it when the stroke needs them.
    private static func events(_ stroke: KeyStroke) -> [Idb_HIDEvent] {
        var modifiers: [Int] = []
        if stroke.shift { modifiers.append(KeyTable.shiftUsage) }
        if stroke.command { modifiers.append(KeyTable.commandUsage) }
        return modifiers.map { key($0, .down) } + [key(stroke.usage, .down), key(stroke.usage, .up)]
            + modifiers.reversed().map { key($0, .up) }
    }

    private static func key(_ usage: Int, _ direction: Idb_HIDEvent.HIDDirection) -> Idb_HIDEvent {
        .with {
            $0.press = .with {
                $0.action = .with { $0.key = .with { $0.keycode = UInt64(usage) } }
                $0.direction = direction
            }
        }
    }

    private static func delay(_ seconds: Double) -> Idb_HIDEvent {
        .with { $0.delay = .with { $0.duration = seconds } }
    }
}
