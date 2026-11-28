/// The display a foldable shows: the cover (closed) or the inner one (open).
enum FoldDisplay: String, Equatable, Sendable {
    case cover, inner

    /// The display an angle shows: the inner one from 85 degrees, else the cover.
    static func side(of degrees: Double) -> FoldDisplay { degrees >= 85 ? .inner : .cover }
}

/// A foldable's hinge, in xcd's terms. Only `sim fold` uses it.
protocol FoldableBackend: AnyObject {
    /// The measured hinge angle in degrees; step "hinge angle".
    func hingeAngle() throws -> Double
    /// Sends the angle; returns once the tool has sent it; step "hinge".
    func setHinge(_ degrees: Double) throws
    /// The active display, read fresh on every call; nil when it is none xcd knows; step "describe".
    func activeDisplay() throws -> FoldDisplay?
    func deviceOrientation() throws -> DeviceOrientation?
}
