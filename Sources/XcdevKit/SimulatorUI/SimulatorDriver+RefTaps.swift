import Foundation

/// A ref tap that skips the full read, from the front application and one point read.
extension SimulatorDriver {
    /// Whether the ref's element is still the one at its centre, and enabled: an element of the app in front with the
    /// same role, identifier, and label. Anything over it, or a move, makes the point read answer something else; a
    /// disabled one is left to the full read, which refuses it. The app in front must be one whose process xcd looked
    /// up, and never SpringBoard: an alert puts SpringBoard in front, and a point outside the alert can still name the
    /// app's element. A web page's elements are WebKit's, so a ref tap there takes the full read. Any failure is no.
    /// The front application read here answers the `appState` that follows, which then makes no call.
    func stillThere(_ node: FlatNode) -> Bool {
        lookedAtScreen = true
        do {
            guard let front = try call({ try backend.front() }) else { return false }
            keepFront(front)
            guard !front.isSystem, memory.appPids.values.contains(front.pid) else { return false }
            let centre = ScreenPoint(x: node.frame.midX, y: node.frame.midY)
            guard let found = try call({ try backend.element(at: centre) }) else { return false }
            return found.pid == front.pid && found.node.enabled
                && ElementRole.name(for: found.node.elementType) == node.role
                && found.node.identifier == node.identifier && found.node.label == node.label
        } catch {
            return false
        }
    }
}
