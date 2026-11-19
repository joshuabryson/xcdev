import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// Gestures as event sequences, over a fake sender whose `pause` records instead of sleeping.
@Suite struct GesturesTests {
    let sender = FakeHIDSender()
    let upright = PanelGeometry(portraitWidth: 402, portraitHeight: 874, rotation: .upright)

    var gestures: Gestures { Gestures(sender: sender, pause: sender.pause) }

    @Test func aTapHoldsThirtyMillisecondsThenWaitsTwenty() throws {
        try gestures.tap((x: 201, y: 437), geometry: upright)
        #expect(sender.events == ["touch began 0.5,0.5", "pause 0.03", "touch ended 0.5,0.5", "pause 0.02"])
    }

    @Test func aPressHoldsForItsDuration() throws {
        try gestures.press((x: 201, y: 437), duration: 1.0, geometry: upright)
        #expect(sender.events == ["touch began 0.5,0.5", "pause 1.0", "touch ended 0.5,0.5", "pause 0.02"])
    }

    @Test func aDragPressesThenMovesInTenPointSteps() throws {
        try gestures.drag(from: ScreenPoint(x: 0, y: 0), to: ScreenPoint(x: 0, y: 100), duration: 0.1,
                          geometry: upright)
        #expect(Array(sender.events.prefix(2)) == ["touch began 0.0,0.0", "pause 0.05"])
        let touches = sender.events.filter { $0.hasPrefix("touch") }
        #expect(touches.count == 12)
        #expect(touches.first == "touch began 0.0,0.0" && touches.last == "touch ended 0.0,\(100.0 / 874.0)")
        #expect(touches.dropFirst().dropLast().allSatisfy { $0.hasPrefix("touch moved") })
        #expect(touches[10] == "touch moved 0.0,\(100.0 / 874.0)")
        #expect(sender.events.filter { $0 == "pause 0.01" }.count == 10 && sender.events.last == "pause 0.02")
    }

    @Test func aShortDragStillMovesOnce() throws {
        try gestures.drag(from: ScreenPoint(x: 5, y: 5), to: ScreenPoint(x: 5, y: 5), duration: 0.1, geometry: upright)
        #expect(sender.events.filter { $0.hasPrefix("touch moved") }.count == 1)
    }

    @Test func aRotatedGestureSendsPortraitPanelFractions() throws {
        let landscape = PanelGeometry(portraitWidth: 402, portraitHeight: 874, rotation: .landscapeLeft)
        try gestures.tap((x: 437, y: 201), geometry: landscape)
        #expect(sender.events.first == "touch began 0.5,0.5")
    }

    @Test func keysHoldShiftAndCommandAroundTheirKey() throws {
        try gestures.keys([
            KeyStroke(usage: 0x0B, shift: true, command: false),
            KeyStroke(usage: 0x04, shift: false, command: true),
        ])
        #expect(sender.events == [
            "key 225 down", "key 11 down", "key 11 up", "key 225 up",
            "key 227 down", "key 4 down", "key 4 up", "key 227 up",
        ])
    }

    @Test func aSenderFailureStopsTheGesture() {
        struct Dead: Error {}
        sender.failure = Dead()
        #expect(throws: Dead.self) { try gestures.tap((x: 1, y: 1), geometry: upright) }
        #expect(sender.events.isEmpty)
    }

    /// A shift key going up, a touch ending at the centre, and Home going up, with nothing down: they open the agent's
    /// three connections to dtuhidd without changing anything on the screen.
    @Test func aWarmUpSendsOneHarmlessEventOnEachConnection() throws {
        try sender.warmUp()
        #expect(sender.events == ["key 225 up", "touch ended 0.5,0.5", "button 64 up"])
    }
}
