/// The display a foldable shows: the cover (closed) or the inner one (open).
enum FoldDisplay: String, Equatable, Sendable, CaseIterable {
    case cover, inner

    /// The display an angle shows: the inner one from 85 degrees, else the cover.
    static func side(of degrees: Double) -> FoldDisplay { degrees >= 85 ? .inner : .cover }

    /// The display's name in idb's `describe` and in simctl's `--display`.
    var screenName: String { self == .cover ? "LCD" : "LCD-1" }
}

/// The display a foldable shows, which a screenshot or recording of it captures: it has two, and simctl captures
/// neither unless one is named.
protocol FoldDisplayReading: Sendable {
    /// The display the device's foldable shows; `device` nil is the default device.
    func foldDisplay(device: String?, in ctx: inout WorktreeContext) async throws -> FoldDisplay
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
