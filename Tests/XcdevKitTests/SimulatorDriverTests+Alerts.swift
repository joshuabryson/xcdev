import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A system alert: SpringBoard is in front, the app behind it cannot be read, and the alert is carved out of
/// SpringBoard's tree with each button once.
extension SimulatorDriverTests {
    @Test func theAlertIsCarvedWithEachButtonOnce() throws {
        let saved = Fixture.string("Screens/photos-alert.json")
        let read = try JSONDecoder().decode(ScreenRead.self, from: Data(saved.utf8))
        let fake = backend([read])
        let driver = make(fake)
        #expect(driver.appState(Self.bundle) == .foreground)
        let alert = try #require(driver.systemAlert())
        #expect(alert.elementType == 7 && alert.label == "Allow “SampleApp” to access your photo library?")
        let buttons = Self.everyNode(alert).filter { $0.elementType == 9 }.map(\.label)
        #expect(buttons == ["Select Photos", "Allow Full Access", "Don’t Allow"])
        #expect(fake.calls[.read] == 1)
    }

    /// Buttons are the same when their labels are and their frames are within half a point; the first is kept, and
    /// what was under a repeat stays.
    @Test func aRepeatedButtonIsTheSameLabelWithinHalfAPoint() throws {
        let frame = ScreenRect(x: 57, y: 600, w: 288, h: 48)
        let near = ScreenRect(x: 57.4, y: 600.4, w: 288, h: 48)
        let apart = ScreenRect(x: 57, y: 600.6, w: 288, h: 48)
        func button(_ label: String, _ frame: ScreenRect, _ children: [ScreenElement] = []) -> ScreenElement {
            Self.element(9, label: label, frame: frame, pid: Self.springBoardPid, children)
        }
        let text = Self.element(48, label: "OK", frame: frame, pid: Self.springBoardPid)
        let sheet = Self.element(7, label: "Sure?", frame: Self.screen, pid: Self.springBoardPid, [
            button("OK", frame, [button("OK", near, [text])]), button("OK", apart), button("Cancel", frame),
        ])
        var read = Self.systemRead(alert: false)
        read.root.children = [sheet]
        let driver = make(backend([read]))
        _ = driver.appState(Self.bundle)
        let alert = try #require(driver.systemAlert())
        let kept = Self.everyNode(alert).dropFirst().map { "\($0.elementType) \($0.label) \($0.frame.y)" }
        #expect(kept == ["9 OK 600.0", "48 OK 600.0", "9 OK 600.6", "9 Cancel 600.0"])
    }

    @Test func anAlertReadsTheAppAsForegroundWithANote() throws {
        let fake = backend([Self.systemRead(alert: true)])
        let driver = make(fake)
        #expect(!driver.readsAppBehindAlerts)
        #expect(driver.appState(Self.bundle) == .foreground)
        #expect(driver.notes == [SimulatorDriver.behindAlertNote])
        #expect(try driver.appSnapshot(Self.bundle) == Self.standIn)
        #expect(driver.systemAlert()?.label == "Allow access?")
        #expect(fake.calls[.read] == 1)

        // The Home Screen is no alert.
        let home = make(backend([Self.systemRead(alert: false)]))
        #expect(home.appState(Self.bundle) == .background && home.systemAlert() == nil)
    }

    /// `node` and every node under it, depth first.
    static func everyNode(_ node: SnapshotNode) -> [SnapshotNode] {
        [node] + node.children.flatMap(everyNode)
    }
}
