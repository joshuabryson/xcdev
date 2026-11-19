import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// The rotation a gesture needs when nothing has been read yet, and a probe that cannot tell a half turn.
extension SimDriverTests {
    /// A new agent starts upright, and rotating goes through the runner, which stops the agent: a point tap that comes
    /// first reads the frontmost app once to learn the rotation, and the next tap reads nothing.
    @Test func aPointTapBeforeAnyReadLearnsTheRotationFirst() throws {
        let side = Side()
        side.right = true
        let hits = Counter()
        landscapeApp(side: side, hits: hits)
        let driver = makeDriver()
        try driver.tap(x: 140, y: 70)
        let aimed = PanelGeometry(portraitWidth: 402, portraitHeight: 874, rotation: .landscapeRight)
            .fraction(x: 140, y: 70)
        #expect(sender.events.first == "touch began \(aimed.x),\(aimed.y)")
        #expect(driver.orientation == "landscape-right" && hits.count == 2)
        try driver.tap(x: 140, y: 70)
        #expect(hits.count == 2)
    }

    /// A label at the screen's centre is where both landscapes put it, so the probe is the next named element.
    @Test func aCentredProbeIsPassedOverForOneThatTellsTheSidesApart() throws {
        let title = Self.node(48, "Title", CGRect(x: 337, y: 181, width: 200, height: 40))
        let button = Self.node(9, "Go", CGRect(x: 100, y: 50, width: 80, height: 40))
        channel.frontmostElement = Self.app(frame: CGRect(x: 0, y: 0, width: 874, height: 402),
                                            content: [title, button])
        // The title's centre, (437, 201), is the panel's centre, (201, 437), in either landscape; the button answers
        // only at landscape-right's point for its centre.
        channel.hits = { x, y in
            if x == 201 && y == 437 { return title }
            return x == 70 && y == 734 ? button : nil
        }
        let driver = makeDriver()
        _ = try driver.appSnapshot("app")
        #expect(driver.orientation == "landscape-right")
    }
}
