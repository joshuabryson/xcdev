import Foundation
import Testing
@testable import XcdevKit

/// A system alert found by hit tests over the screen, and from SpringBoard's own tree.
@Suite struct SystemOverlayTests {
    let phone = ScreenRect(x: 0, y: 0, w: 402, h: 874)

    func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ScreenRect { ScreenRect(x: x, y: y, w: w, h: h) }

    func hit(_ pid: Int32, _ type: Int, _ identifier: String, _ frame: ScreenRect) -> AXHit {
        AXHit(pid: pid, elementType: type, identifier: identifier, label: identifier, frame: frame)
    }

    /// SpringBoard's permission alert: a dimming view over everything, and three buttons stacked inside the alert.
    func springBoardButtons(_ x: Double, _ y: Double) -> AXHit? {
        let buttons = [
            hit(5, 9, "kTCCServicePhotos-limited-button", rect(60, 450, 282, 60)),
            hit(5, 9, "kTCCServicePhotos-allow-button", rect(60, 520, 282, 60)),
            hit(5, 9, "kTCCServicePhotos-deny-button", rect(60, 590, 282, 60)),
        ]
        if let button = buttons.first(where: { $0.frame.contains(x: x, y: y) }) { return button }
        return hit(5, 1, "dim", phone)
    }

    @Test func aSystemAlertIsCollectedFromHitTests() {
        let alert = SystemOverlay.collect(appPid: 10, contentPids: [], screen: phone, hit: springBoardButtons)
        #expect(alert?.elementType == 7)
        let buttons = alert?.children.filter { $0.elementType == 9 }.map(\.identifier)
        #expect(buttons == ["kTCCServicePhotos-limited-button", "kTCCServicePhotos-allow-button",
                            "kTCCServicePhotos-deny-button",
        ])
        #expect(alert?.frame == phone)
        let order = alert?.children.map { [$0.frame.y, $0.frame.x] } ?? []
        #expect(order == order.sorted { $0.lexicographicallyPrecedes($1) })
        // No part of an alert has keyboard focus, and saying so keeps the engine from pasting into it.
        #expect(alert?.focused == false && alert?.children.allSatisfy { $0.focused == false } == true)
    }

    @Test func theAlertIsTheUnionOfWhatWasFound() {
        let small = rect(50, 400, 100, 100)
        let wide = rect(300, 700, 50, 50)
        let hits: (Double, Double) -> AXHit? = { x, y in
            if small.contains(x: x, y: y) { return self.hit(5, 9, "small", small) }
            if wide.contains(x: x, y: y) { return self.hit(5, 9, "wide", wide) }
            return self.hit(5, 9, "centre", self.rect(150, 380, 100, 100))
        }
        let alert = SystemOverlay.collect(appPid: 10, contentPids: [], screen: phone, hit: hits)
        #expect(alert?.frame == rect(50, 380, 300, 370))
    }

    @Test func anExtensionsRelativeFramesAreDropped() {
        let hits: (Double, Double) -> AXHit? = { x, y in
            // The centre belongs to SpringBoard; the extension answers a point in its own frame at (8, 101).
            x == 201 && y == 437 ? self.hit(5, 9, "centre", self.phone)
                : self.hit(5, 48, "relative", self.rect(8, 101, 100, 20))
        }
        let alert = SystemOverlay.collect(appPid: 10, contentPids: [], screen: phone, hit: hits)
        #expect(alert?.children.map(\.identifier) == ["centre"])
    }

    @Test func identicalHitsAreOneChild() {
        let alert = SystemOverlay.collect(appPid: 10, contentPids: [], screen: phone) { _, _ in
            self.hit(5, 9, "ok", self.phone)
        }
        #expect(alert?.children.count == 1)
    }

    @Test func nothingOverTheAppIsNoAlert() {
        let appOnly: (Double, Double) -> AXHit? = { _, _ in self.hit(10, 9, "app", self.phone) }
        #expect(SystemOverlay.collect(appPid: 10, contentPids: [], screen: phone, hit: appOnly) == nil)
        let content: (Double, Double) -> AXHit? = { _, _ in self.hit(20, 9, "web", self.phone) }
        #expect(SystemOverlay.collect(appPid: 10, contentPids: [20], screen: phone, hit: content) == nil)
        #expect(SystemOverlay.collect(appPid: 10, contentPids: [], screen: phone) { _, _ in nil } == nil)
    }

    @Test func theGridIsOnlyWalkedWhenTheCentreIsSomeoneElses() {
        var points: [[Double]] = []
        _ = SystemOverlay.collect(appPid: 10, contentPids: [], screen: phone) { x, y in
            points.append([x, y])
            return self.hit(10, 9, "app", self.phone)
        }
        #expect(points == [[201, 437]])
    }

    // MARK: - From SpringBoard's tree

    func node(_ type: Int, _ label: String, _ frame: ScreenRect, children: [SnapshotNode] = []) -> SnapshotNode {
        SnapshotNode(elementType: type, identifier: "", label: label, value: nil, placeholder: nil, frame: frame,
                     enabled: true, selected: false, children: children)
    }

    func springBoardTree() -> SnapshotNode {
        let placeholder = node(1, "slot", rect(0, 300, 270, 100))
        let alert = node(7, "Allow Photos?", rect(60, 300, 282, 300), children: [
            node(48, "message", rect(70, 320, 262, 40)),
            node(2, "wrapper", rect(60, 360, 282, 100), children: [placeholder]),
            node(9, "Deny", rect(60, 560, 282, 44)),
        ])
        return node(2, "SpringBoard", phone, children: [node(1, "wallpaper", phone), alert])
    }

    @Test func theAlertInSpringBoardsTreeHasItsPlaceholderFilled() {
        var asked: [ScreenRect] = []
        let content = node(48, "6 Photos", rect(0, 0, 200, 20))
        let alert = SystemOverlay.fromSpringBoard(springBoardTree()) { frame in
            asked.append(frame)
            return content
        }
        #expect(alert?.elementType == 7 && alert?.label == "Allow Photos?")
        #expect(asked == [rect(0, 300, 270, 100)])
        #expect(alert?.children[1].children[0].children == [content])
        #expect(alert?.children[0].children.isEmpty == true && alert?.children[2].children.isEmpty == true)
    }

    @Test func aTreeWithoutAnAlertGivesNil() {
        let plain = node(2, "Home", phone, children: [node(1, "icons", phone)])
        #expect(SystemOverlay.fromSpringBoard(plain) { _ in nil } == nil)
    }

    @Test func aPlaceholderNothingResolvesStaysChildless() {
        let alert = SystemOverlay.fromSpringBoard(springBoardTree()) { _ in nil }
        #expect(alert?.children[1].children[0].children.isEmpty == true)
    }
}
