import Foundation

/// Where input events go: the simulator's HID daemon, or a fake in tests.
public protocol HIDSending: AnyObject {
    func touch(_ phase: TouchPhase, fractionX: Double, fractionY: Double) throws
    func key(_ usage: Int, down: Bool) throws
    func button(usage: Int, down: Bool) throws
}

public enum TouchPhase: UInt64, Sendable { case began = 0, moved = 1, ended = 2 }

/// Taps, presses, drags, and key strokes as timed event sequences. `pause` waits that many seconds.
struct Gestures {
    static let hold = 0.03
    static let wait = 0.02
    static let step = 10.0
    /// A drag rests this long where it starts before it moves, as a finger lands before it slides.
    static let dragHold = 0.05

    let sender: any HIDSending
    let pause: (Double) -> Void

    init(sender: any HIDSending, pause: @escaping (Double) -> Void) {
        self.sender = sender
        self.pause = pause
    }

    func tap(_ point: (x: Double, y: Double), geometry: PanelGeometry) throws {
        try press(point, duration: Self.hold, geometry: geometry)
    }

    /// Touch down, `duration` seconds, touch up, then the wait.
    func press(_ point: (x: Double, y: Double), duration: Double, geometry: PanelGeometry) throws {
        let panel = geometry.fraction(x: point.x, y: point.y)
        try sender.touch(.began, fractionX: panel.x, fractionY: panel.y)
        pause(duration)
        try sender.touch(.ended, fractionX: panel.x, fractionY: panel.y)
        pause(Self.wait)
    }

    /// Down at `from` for the drag's hold, moves of about 10 points spread over `duration`, up at `to`, then the wait.
    func drag(from: ScreenPoint, to: ScreenPoint, duration: Double, geometry: PanelGeometry) throws {
        let distance = hypot(to.x - from.x, to.y - from.y)
        let steps = max(1, Int((distance / Self.step).rounded(.up)))
        let start = geometry.fraction(x: from.x, y: from.y)
        try sender.touch(.began, fractionX: start.x, fractionY: start.y)
        pause(Self.dragHold)
        for index in 1...steps {
            pause(duration / Double(steps))
            let along = Double(index) / Double(steps)
            let next = geometry.fraction(x: from.x + (to.x - from.x) * along, y: from.y + (to.y - from.y) * along)
            try sender.touch(.moved, fractionX: next.x, fractionY: next.y)
        }
        let end = geometry.fraction(x: to.x, y: to.y)
        try sender.touch(.ended, fractionX: end.x, fractionY: end.y)
        pause(Self.wait)
    }

    /// Each stroke down and up, with shift or command held around it.
    func keys(_ strokes: [KeyStroke]) throws {
        for stroke in strokes {
            let held = (stroke.command ? [KeyTable.commandUsage] : []) + (stroke.shift ? [KeyTable.shiftUsage] : [])
            for usage in held { try sender.key(usage, down: true) }
            try sender.key(stroke.usage, down: true)
            try sender.key(stroke.usage, down: false)
            for usage in held.reversed() { try sender.key(usage, down: false) }
        }
    }
}
