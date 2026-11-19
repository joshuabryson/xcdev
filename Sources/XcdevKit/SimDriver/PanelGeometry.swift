import Foundation

/// The simulator's interface rotation, as the panel sees it.
enum Rotation: String, Equatable, CaseIterable {
    case upright, upsideDown, landscapeLeft, landscapeRight

    /// The word `devicectl` and the runner's tree header use.
    var orientationWord: String {
        switch self {
        case .upright: "portrait"
        case .upsideDown: "portrait-upside-down"
        case .landscapeLeft: "landscape-left"
        case .landscapeRight: "landscape-right"
        }
    }
}

/// Interface points to the portrait panel's points and fractions. The digitizer takes fractions of the portrait panel
/// in every rotation.
struct PanelGeometry: Equatable {
    let portraitWidth: Double
    let portraitHeight: Double
    var rotation: Rotation

    func panelPoint(x: Double, y: Double) -> (x: Double, y: Double) {
        switch rotation {
        case .upright: (x, y)
        case .upsideDown: (portraitWidth - x, portraitHeight - y)
        case .landscapeLeft: (portraitWidth - y, x)
        case .landscapeRight: (y, portraitHeight - x)
        }
    }

    func fraction(x: Double, y: Double) -> (x: Double, y: Double) {
        let point = panelPoint(x: x, y: y)
        return (point.x / portraitWidth, point.y / portraitHeight)
    }

    /// Whether a hit at the frame's centre can tell a rotation from its half turn. The half turn puts that centre where
    /// the other puts its reflection through the screen's centre, so a frame that holds the reflection is found under
    /// both, a label at the screen's centre among them.
    static func tellsHalfTurns(_ frame: ScreenRect, on screen: ScreenRect) -> Bool {
        let x = 2 * screen.midX - frame.midX
        let y = 2 * screen.midY - frame.midY
        return x < frame.x || x > frame.x + frame.w || y < frame.y || y > frame.y + frame.h
    }

    /// The rotation whose panel point for the probe's centre hits the probe; nil when none does. A screen wider than
    /// tall can only be a landscape, otherwise a portrait.
    static func calibrate(screen: ScreenRect, probe: SnapshotNode, hit: (Double, Double) -> AXHit?,
                          portraitWidth: Double, portraitHeight: Double) -> Rotation? {
        let candidates: [Rotation] = screen.w > screen.h ? [.landscapeLeft, .landscapeRight] : [.upright, .upsideDown]
        return candidates.first { rotation in
            let geometry = PanelGeometry(portraitWidth: portraitWidth, portraitHeight: portraitHeight,
                                         rotation: rotation)
            let point = geometry.panelPoint(x: probe.frame.midX, y: probe.frame.midY)
            guard let found = hit(point.x, point.y) else { return false }
            return found.elementType == probe.elementType && found.identifier == probe.identifier
                && found.label == probe.label
        }
    }
}
