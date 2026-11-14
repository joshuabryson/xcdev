import Foundation
import XcdevKit

/// An `HIDSending` that records what it was asked, as "touch began 0.5,0.5", "key 4 down", "button 64 up", and, when
/// used as a gesture's `pause`, "pause 0.03".
public final class FakeHIDSender: HIDSending {
    public private(set) var events: [String] = []
    public var failure: (any Error)?

    public init() { /* records only */ }

    public func touch(_ phase: TouchPhase, fractionX: Double, fractionY: Double) throws {
        try record("touch \(phase) \(fractionX),\(fractionY)")
    }

    public func key(_ usage: Int, down: Bool) throws { try record("key \(usage) \(down ? "down" : "up")") }

    public func button(usage: Int, down: Bool) throws { try record("button \(usage) \(down ? "down" : "up")") }

    /// A gesture's `pause`: records the wait instead of sleeping.
    public func pause(_ seconds: Double) { events.append("pause \(seconds)") }

    private func record(_ event: String) throws {
        if let failure { throw failure }
        events.append(event)
    }
}
