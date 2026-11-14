import Synchronization

/// Set once, when a part of the sim agent stops working: the accessibility channel, or a connection to the HID
/// daemon. The part sets it on its own thread; the agent's watch reads it on another.
final class DeadFlag: Sendable {
    private let dead = Mutex(false)

    func set() { dead.withLock { $0 = true } }
    var isSet: Bool { dead.withLock { $0 } }
}
