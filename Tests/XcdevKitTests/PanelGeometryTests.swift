import Foundation
import Testing
@testable import XcdevKit

@Suite struct PanelGeometryTests {
    func geometry(_ rotation: Rotation) -> PanelGeometry {
        PanelGeometry(portraitWidth: 402, portraitHeight: 874, rotation: rotation)
    }

    @Test func interfacePointsBecomePanelPointsInEveryRotation() {
        #expect(geometry(.upright).panelPoint(x: 100, y: 300) == (x: 100, y: 300))
        #expect(geometry(.upsideDown).panelPoint(x: 100, y: 300) == (x: 302, y: 574))
        #expect(geometry(.landscapeLeft).panelPoint(x: 700, y: 300) == (x: 102, y: 700))
        #expect(geometry(.landscapeRight).panelPoint(x: 700, y: 300) == (x: 300, y: 174))
    }

    @Test func fractionsAreOfThePortraitPanel() {
        let fraction = geometry(.landscapeLeft).fraction(x: 437, y: 201)
        #expect(fraction.x == 0.5 && fraction.y == 0.5)
    }

    @Test func eachRotationHasItsOrientationWord() {
        #expect(Rotation.allCases.map(\.orientationWord)
                == ["portrait", "portrait-upside-down", "landscape-left", "landscape-right"])
    }

    // MARK: Calibration

    let probe = SnapshotNode(elementType: 9, identifier: "go", label: "Go", value: nil, placeholder: nil,
                             frame: ScreenRect(x: 600, y: 100, w: 200, h: 100), enabled: true, selected: false,
                             children: [])

    func hit(_ element: SnapshotNode) -> AXHit {
        AXHit(pid: 1, elementType: element.elementType, identifier: element.identifier, label: element.label,
              frame: element.frame)
    }

    /// A hit test that finds `probe` only at the panel point `rotation` gives for its centre.
    func calibrated(screen: ScreenRect, answeringAt rotation: Rotation?, as found: SnapshotNode? = nil) -> Rotation? {
        let target = rotation.map { geometry($0).panelPoint(x: probe.frame.midX, y: probe.frame.midY) }
        return PanelGeometry.calibrate(screen: screen, probe: probe, hit: { x, y in
            guard let target, x == target.x, y == target.y else { return nil }
            return hit(found ?? probe)
        }, portraitWidth: 402, portraitHeight: 874)
    }

    @Test func calibrationPicksTheRotationWhoseHitFindsTheElement() {
        let wide = ScreenRect(x: 0, y: 0, w: 874, h: 402)
        let tall = ScreenRect(x: 0, y: 0, w: 402, h: 874)
        #expect(calibrated(screen: wide, answeringAt: .landscapeRight) == .landscapeRight)
        #expect(calibrated(screen: wide, answeringAt: .landscapeLeft) == .landscapeLeft)
        #expect(calibrated(screen: tall, answeringAt: .upsideDown) == .upsideDown)
        #expect(calibrated(screen: tall, answeringAt: .upright) == .upright)
    }

    @Test func calibrationOnlyTriesTheRotationsOfTheScreensShape() {
        #expect(calibrated(screen: ScreenRect(x: 0, y: 0, w: 874, h: 402), answeringAt: .upright) == nil)
    }

    @Test func calibrationIsNilWhenTheHitIsAnotherElement() {
        var other = probe
        other.label = "Stop"
        #expect(calibrated(screen: ScreenRect(x: 0, y: 0, w: 402, h: 874), answeringAt: .upright, as: other) == nil)
    }
}
