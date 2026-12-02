import Foundation
import Testing
@testable import XcdevKit

/// SpringBoard's live tree on a foldable, translated: its frames are on the shown display's upright panel, and the
/// screen is that panel turned by the reply's rotation.
@Suite struct IdbPanelTranslationTests {
    /// A rotation, the screen it gives a 100×200 panel, and where the panel's element at 10,20 30×40 is on it.
    struct PanelTurn: Sendable, CustomTestStringConvertible {
        let rotation: Int
        let screen: (w: Double, h: Double)
        let frame: ScreenRect

        var testDescription: String { "\(rotation)°" }
    }

    static let panelTurns = [
        PanelTurn(rotation: 0, screen: (100, 200), frame: ScreenRect(x: 10, y: 20, w: 30, h: 40)),
        PanelTurn(rotation: 90, screen: (200, 100), frame: ScreenRect(x: 140, y: 10, w: 40, h: 30)),
        PanelTurn(rotation: 180, screen: (100, 200), frame: ScreenRect(x: 60, y: 140, w: 30, h: 40)),
        PanelTurn(rotation: 270, screen: (200, 100), frame: ScreenRect(x: 20, y: 60, w: 40, h: 30)),
    ]

    /// SpringBoard's live tree on a foldable gives frames on the display's upright panel; the screen is the panel
    /// turned by the reply's rotation, and the root takes the screen's size.
    @Test(arguments: panelTurns)
    func aPanelReadIsTurnedOntoTheScreen(_ turn: PanelTurn) throws {
        let screen = #"{"width": \#(turn.screen.w), "height": \#(turn.screen.h), "display": {"rotation": "#
            + #"\#(turn.rotation), "scale": 3}}"#
        let json = #"{"screen": \#(screen), "elements": [{"type": "Application", "pid": 5, "frame": {"x": 0, "#
            + #""y": 0, "width": 50, "height": 60}, "children": [{"type": "Button", "label": "Settings", "#
            + #""traits": ["LaunchIcon"], "frame": {"x": 10, "y": 20, "width": 30, "height": 40}}]}]}"#
        let root = try IdbTranslation.panelRoot(fromJSON: json)
        #expect(root.node.frame == ScreenRect(x: 0, y: 0, w: turn.screen.w, h: turn.screen.h))
        let icon = try #require(root.children.first)
        #expect(icon.node.frame == turn.frame)
        // The live tree has no windows: its icons sit right under the application, and stay icons.
        #expect(icon.node.label == "Settings" && icon.pid == 5)
        #expect(ElementRole.name(for: icon.node.elementType) == "icon")
    }

    /// A panel read must say how the screen is turned.
    @Test func aPanelReadWithoutItsTurnFails() {
        let replies = [
            #"{"elements": [{"type": "Application"}]}"#,
            #"{"screen": {"width": 1, "height": 2, "display": {"rotation": 45}}, "#
                + #""elements": [{"type": "Application"}]}"#,
        ]
        for reply in replies {
            let error = #expect(throws: BackendError.self) { try IdbTranslation.panelRoot(fromJSON: reply) }
            #expect(error?.kind == .failed && error?.step == "read", "\(reply)")
        }
    }
}
