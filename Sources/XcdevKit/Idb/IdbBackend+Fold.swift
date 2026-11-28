/// The iPhone Duo's hinge over idb's companion.
extension IdbBackend: FoldableBackend {
    /// A hinge `hid` reply took up to 4.7 s right after a boot, and `describe` blocks 5.0 to 5.1 s while the Duo's
    /// display is changing.
    static let foldDeadline: Duration = .seconds(10)

    func hingeAngle() throws -> Double {
        try call("hinge angle", deadline: Self.callDeadline) { try await $0.hingeAngle(deadline: $1) }
    }

    /// One hinge event, alone in its stream. The request is an absolute angle, so a caller may send it again.
    func setHinge(_ degrees: Double) throws {
        let event = Idb_HIDEvent.with { $0.hinge = .with { $0.angle = degrees } }
        try call("hinge", deadline: Self.foldDeadline) { try await $0.hid([event], deadline: $1) }
    }

    /// The display `describe` marks active: `LCD` is the cover, `LCD-1` the inner one. Asked every time, since the
    /// display changes with the hinge, and apart from the cache `isInnerDisplay` keeps.
    func activeDisplay() throws -> FoldDisplay? {
        let displays = try call("describe", deadline: Self.foldDeadline) {
            try await $0.describe(deadline: $1).displays
        }
        switch displays.first(where: \.active)?.name {
        case "LCD": return .cover
        case "LCD-1": return .inner
        default: return nil
        }
    }
}
