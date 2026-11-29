import Foundation

/// What a foldable shows now: its hinge angle, the lit display, and the device's orientation.
struct FoldState: Equatable, Sendable {
    var degrees: Double
    /// The active display `describe` names, else `FoldDisplay.side(of: degrees)`.
    var display: FoldDisplay
    /// Nil when the simulator does not know it yet, or it could not be read.
    var orientation: DeviceOrientation?

    var posture: Posture { Posture.nearest(degrees) }

    /// The angle is within the tolerance of the request, and the display agrees with it.
    func satisfies(_ requested: Double) -> Bool {
        abs(degrees - requested) <= Posture.angleTolerance
            && FoldDriver.displayAgrees(display, requested: requested)
    }
}

/// The outcome of a fold.
struct FoldVerdict: Equatable, Sendable {
    var state: FoldState
    var verified: Bool
    /// The state already satisfied the request, so nothing was sent.
    var already: Bool
}

/// The display never agreed with the request within the wait.
struct FoldNotShown: Error, Equatable {
    let requested: Double
    let seen: FoldState
}

/// xcd's fold logic, once, for any tool: send the angle, then poll until the angle and the lit display agree.
struct FoldDriver {
    static let timeout = 5.0
    static let pollInterval = 0.1

    private let backend: any FoldableBackend
    private let now: () -> Double
    private let pause: (Double) -> Void

    init(backend: any FoldableBackend,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         pause: @escaping (Double) -> Void = { usleep(useconds_t(max(0, $0) * 1_000_000)) }) {
        self.backend = backend
        self.now = now
        self.pause = pause
    }

    /// Reads the angle, the display, and the orientation once each. An orientation that cannot be read is left out.
    func state() throws -> FoldState {
        let angle = try backend.hingeAngle()
        let display = try backend.activeDisplay() ?? .side(of: angle)
        return FoldState(degrees: angle, display: display, orientation: orientation())
    }

    /// Folds to an angle. Nothing is sent when the state already satisfies it; the angle is sent once otherwise.
    func fold(to degrees: Double) throws -> FoldVerdict {
        let current = try state()
        if current.satisfies(degrees) { return FoldVerdict(state: current, verified: true, already: true) }
        try backend.setHinge(degrees)
        let deadline = now() + Self.timeout
        while true {
            let angle = try backend.hingeAngle()
            if abs(angle - degrees) <= Posture.angleTolerance {
                let display = try backend.activeDisplay() ?? .side(of: angle)
                if Self.displayAgrees(display, requested: degrees) {
                    let state = FoldState(degrees: angle, display: display, orientation: orientation())
                    return FoldVerdict(state: state, verified: true, already: false)
                }
            }
            if now() >= deadline { break }
            pause(Self.pollInterval)
        }
        let seen = try state()
        guard Self.displayAgrees(seen.display, requested: degrees) else {
            throw FoldNotShown(requested: degrees, seen: seen)
        }
        return FoldVerdict(state: seen, verified: seen.satisfies(degrees), already: false)
    }

    /// A request of 0 needs the cover; 90 and up needs the inner display; between, either.
    static func displayAgrees(_ display: FoldDisplay, requested: Double) -> Bool {
        if requested <= 0 { return display == .cover }
        if requested >= 90 { return display == .inner }
        return true
    }

    private func orientation() -> DeviceOrientation? {
        (try? backend.deviceOrientation()) ?? nil
    }
}
