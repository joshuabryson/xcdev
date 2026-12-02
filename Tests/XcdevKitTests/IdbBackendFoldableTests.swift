import Foundation
import Testing
@testable import XcdevKit

/// SpringBoard on a foldable. Its XCUITest tree is the one it stored: both displays' windows, and icons whose frames
/// may come from either display's layout. So the backend reads it again with no client, a tree SpringBoard builds
/// live, whose frames are on the shown display's upright panel, and turns them onto the screen; an alert, which the
/// live tree drops, is taken from the stored tree and turned the same way.
@Suite struct IdbBackendFoldableTests {
    static let springBoard: Int32 = 70720
    static let duo = Idb_TargetDescription.with {
        $0.displays = [
            Idb_Display.with { $0.name = "LCD"; $0.uniqueID = "cover" },
            Idb_Display.with { $0.name = "LCD-1"; $0.uniqueID = "inner" },
        ]
    }
    static let phone = Idb_TargetDescription.with {
        $0.displays = [Idb_Display.with { $0.name = "LCD"; $0.uniqueID = "phone" }]
    }

    /// A COMPLETE reply from ax-coresimulator, for `client` (nil: none), on a screen of `screen`'s size turned by
    /// `rotation`, of `display`.
    static func reply(client: String?, rotation: Int, display: String?, screen: (w: Int, h: Int),
                      elements: String) -> String {
        let client = client.map { #"{"type": "\#($0)"}"# } ?? "null"
        let uniqueID = display.map { #", "unique_id": "\#($0)""# } ?? ""
        return #"{"backend": "ax-coresimulator", "client": \#(client), "screen": {"width": \#(screen.w), "#
            + #""height": \#(screen.h), "display": {"rotation": \#(rotation), "scale": 3\#(uniqueID)}}, "#
            + #""elements": \#(elements)}"#
    }

    /// An application `pid` holding the Settings icon at each frame, as `[x, y, w, h]`.
    static func settings(pid: Int32, at frames: [[Int]]) -> String {
        let icons = frames.map { frame in
            #"{"type": "Button", "label": "Settings", "identifier": "Settings", "traits": ["LaunchIcon"], "#
                + #""frame": {"x": \#(frame[0]), "y": \#(frame[1]), "width": \#(frame[2]), "height": \#(frame[3])}}"#
        }
        return #"[{"type": "Application", "pid": \#(pid), "children": [\#(icons.joined(separator: ", "))]}]"#
    }

    /// SpringBoard's stored tree on the open Duo: two Settings icons, one where the screen shows nothing.
    static let storedOpen = reply(client: "xctest", rotation: 90, display: "inner", screen: (200, 100),
                                  elements: settings(pid: springBoard, at: [[1, 2, 3, 4], [5, 6, 7, 8]]))
    /// SpringBoard's live tree on the open Duo: the one Settings icon, at 10,20 30×40 on the upright panel.
    static let liveOpen = reply(client: nil, rotation: 90, display: "inner", screen: (200, 100),
                                elements: settings(pid: springBoard, at: [[10, 20, 30, 40]]))

    static func icons(_ read: ScreenRead) -> [ScreenElement] {
        IdbRecording.flat(read.root).filter { ElementRole.name(for: $0.node.elementType) == "icon" }
    }

    @Test func springBoardOnTheInnerDisplayIsReadLive() async throws {
        let fake = FakeCompanionCalls([.json(Self.storedOpen), .target(Self.duo), .json(Self.liveOpen)])
        let read = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) {
            try $0.readScreen(lookup: false)
        }.get()
        #expect(Self.icons(read).map(\.node.frame) == [ScreenRect(x: 140, y: 10, w: 40, h: 30)])
        #expect(read.frontIsSystem && read.interfaceOrientation == .portrait && read.scale == 3)
        #expect(read.root.node.frame == ScreenRect(x: 0, y: 0, w: 200, h: 100))
        let requests = IdbRecording.requests(fake)
        #expect(requests.map(\.clientType) == [.xctest, .unspecified])
        for request in requests {
            #expect(request.backend == .axCoresimulator && request.format == .complete
                        && request.keys == IdbBackendTests.keys && !request.hasPoint)
        }
    }

    /// The closed Duo's SpringBoard stores the inner display's windows too; its live tree is the cover's, upright.
    @Test func springBoardOnTheCoverIsReadLiveToo() async throws {
        let stored = Self.reply(client: "xctest", rotation: 0, display: "cover", screen: (100, 200),
                                elements: Self.settings(pid: Self.springBoard, at: [[1, 2, 3, 4], [5, 6, 7, 8]]))
        let live = Self.reply(client: nil, rotation: 0, display: "cover", screen: (100, 200),
                              elements: Self.settings(pid: Self.springBoard, at: [[10, 20, 30, 40]]))
        let fake = FakeCompanionCalls([.json(stored), .target(Self.duo), .json(live)])
        let read = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) {
            try $0.readScreen(lookup: false)
        }.get()
        #expect(Self.icons(read).map(\.node.frame) == [ScreenRect(x: 10, y: 20, w: 30, h: 40)])
        #expect(IdbRecording.requests(fake).map(\.clientType) == [.xctest, .unspecified])
    }

    /// Another device's SpringBoard, and SpringBoard on a reply that names no display (iOS 18 and 26), are read once.
    @Test func springBoardOnAnotherDeviceIsReadOnce() async throws {
        let phone = Self.reply(client: "xctest", rotation: 0, display: "phone", screen: (100, 200),
                               elements: Self.settings(pid: Self.springBoard, at: [[10, 20, 30, 40]]))
        let older = Self.reply(client: "xctest", rotation: 0, display: nil, screen: (100, 200),
                               elements: Self.settings(pid: Self.springBoard, at: [[10, 20, 30, 40]]))
        let fake = FakeCompanionCalls([.json(phone), .target(Self.phone), .json(older)])
        let reads = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) { backend in
            try [backend.readScreen(lookup: false), backend.readScreen(lookup: false)]
        }.get()
        let asGiven = [ScreenRect(x: 10, y: 20, w: 30, h: 40)]
        #expect(reads.map { Self.icons($0).map(\.node.frame) } == [asGiven, asGiven])
        #expect(IdbRecording.requests(fake).map(\.clientType) == [.xctest, .xctest])
    }

    /// An app's XCUITest tree on a foldable is already on the screen.
    @Test func anAppOnAFoldableIsReadOnce() async throws {
        let app = Self.reply(client: "xctest", rotation: 90, display: "inner", screen: (200, 100),
                             elements: Self.settings(pid: 5, at: [[10, 20, 30, 40]]))
        let fake = FakeCompanionCalls([.json(app), .target(Self.duo)])
        let read = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) {
            try $0.readScreen(lookup: false)
        }.get()
        #expect(!read.frontIsSystem && IdbRecording.requests(fake).count == 1)
        #expect(IdbRecording.flat(read.root).last?.node.frame == ScreenRect(x: 10, y: 20, w: 30, h: 40))
    }

    /// The live tree drops an alert's own element, which the engine needs to see the alert, while the stored tree
    /// holds the alert as SpringBoard just made it, on the same upright panel: the read is that alert alone, turned
    /// onto the screen, with nothing else from the stored tree.
    @Test func anAlertIsTakenFromTheStoredTreeAndTurned() async throws {
        let alert = #"{"type": "Sheet", "identifier": "staged-alert", "traits": ["Alert"], "frame": {"x": 10, "#
            + #""y": 20, "width": 30, "height": 40}, "children": [{"type": "Button", "identifier": "deny-button", "#
            + #""label": "Don’t Allow", "traits": ["Button"], "frame": {"x": 15, "y": 25, "width": 5, "height": 6}}]}"#
        let window = #"{"type": "Group", "frame": {"x": 0, "y": 0, "width": 100, "height": 200}, "children": ["#
            + #"{"type": "Button", "identifier": "Settings", "traits": ["LaunchIcon"], "frame": {"x": 1, "y": 2, "#
            + #""width": 3, "height": 4}}, \#(alert)]}"#
        let stored = Self.reply(client: "xctest", rotation: 90, display: "inner", screen: (200, 100),
                                elements: #"[{"type": "Application", "pid": \#(Self.springBoard), "children": "#
                                    + #"[\#(window)]}]"#)
        let fake = FakeCompanionCalls([.json(stored), .target(Self.duo)])
        let read = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) {
            try $0.readScreen(lookup: false)
        }.get()
        #expect(IdbRecording.requests(fake).map(\.clientType) == [.xctest])
        let found = read.root.children.map { "\(ElementRole.name(for: $0.node.elementType)) \($0.node.frame.text)" }
        #expect(found == ["alert \(ScreenRect(x: 140, y: 10, w: 40, h: 30).text)"])
        let deny = read.root.children.first?.children.first
        #expect(deny?.node.identifier == "deny-button" && deny?.node.frame == ScreenRect(x: 169, y: 15, w: 6, h: 5))
        #expect(read.frontIsSystem && read.root.node.frame == ScreenRect(x: 0, y: 0, w: 200, h: 100))
    }

    /// The open Duo's Photos alert, recorded 2026-12-01: each button where the screenshot showed it.
    @Test func theRecordedPhotosAlertIsTurnedOntoTheScreen() async throws {
        let screen = "duo-photos-alert-open"
        let calls = try IdbRecording.calls(screen)
        let read = try await IdbRecording.run(calls, springBoardPid: IdbRecording.springBoardPid(screen)) {
            try $0.readScreen(lookup: false)
        }.get()
        #expect(read.root.children.map { ElementRole.name(for: $0.node.elementType) } == ["alert"])
        let all = IdbRecording.flat(read.root)
        let frames = ["limited": 433.7, "allow": 489.7, "deny": 545.7].mapValues { ScreenRect(x: 331.7, y: $0, w: 288,
                                                                                                h: 48) }
        for (button, frame) in frames {
            let found = all.filter { $0.node.identifier == "kTCCServicePhotos-\(button)-button" }.map(\.node.frame)
            #expect(!found.isEmpty && found.allSatisfy { Self.near($0, frame) }, "\(button): \(found)")
        }
        #expect(IdbRecording.requests(calls).map(\.clientType) == [.xctest])
    }

    /// A recorded Home Screen, its Settings icon where the screenshot of it showed it, and its Safari icon in the dock.
    struct Recorded: Sendable, CustomTestStringConvertible {
        let screen: String
        let settings: ScreenRect
        let safari: ScreenRect

        var testDescription: String { screen }
    }

    /// Recorded 2026-12-01 on an iOS 27.2 Duo; the frames were checked against screenshots of the same screens.
    static let recorded = [
        Recorded(screen: "duo-home-open", settings: ScreenRect(x: 729.7, y: 346, w: 68, h: 86.7),
                 safari: ScreenRect(x: 871.2, y: 315.7, w: 64, h: 64)),
        Recorded(screen: "duo-home-closed", settings: ScreenRect(x: 286.7, y: 348.3, w: 68, h: 86.7),
                 safari: ScreenRect(x: 386.2, y: 320, w: 64, h: 64)),
    ]

    /// SpringBoard's stored tree on the Duo holds both displays, so each icon twice; the live one holds each once,
    /// where the screen shows it.
    @Test(arguments: recorded)
    func theRecordedHomeScreenIsReadLive(_ recorded: Recorded) async throws {
        let stored = try IdbTranslation.root(fromJSON: Fixture.string("Idb/\(recorded.screen)/complete.ax.json"))
        #expect(IdbRecording.flat(stored).filter { $0.node.identifier == "Settings" }.count == 2)

        let calls = try IdbRecording.calls(recorded.screen)
        let read = try await IdbRecording.run(calls, springBoardPid: IdbRecording.springBoardPid(recorded.screen)) {
            try $0.readScreen(lookup: false)
        }.get()
        let icons = Self.icons(read)
        let settings = icons.filter { $0.node.identifier == "Settings" }.map(\.node.frame)
        let safari = icons.filter { $0.node.identifier == "Safari" }.map(\.node.frame)
        #expect(settings.count == 1 && settings.allSatisfy { Self.near($0, recorded.settings) }, "\(settings)")
        #expect(safari.count == 1 && safari.allSatisfy { Self.near($0, recorded.safari) }, "\(safari)")
        #expect(read.frontIsSystem && IdbRecording.requests(calls).map(\.clientType) == [.xctest, .unspecified])
    }

    /// Within a tenth of a point: the recorded frames are thirds of a point.
    static func near(_ one: ScreenRect, _ other: ScreenRect) -> Bool {
        [one.x - other.x, one.y - other.y, one.w - other.w, one.h - other.h].allSatisfy { abs($0) < 0.1 }
    }

    /// An app launched between SpringBoard's two reads: the live tree is the app's, so the whole read is made again,
    /// and the app is read as on any device.
    @Test func anAppComingToTheFrontBetweenTheReadsIsReadAgain() async throws {
        let fake = FakeCompanionCalls([
            .json(Self.storedOpen), .target(Self.duo), .json(Self.appLive), .json(Self.app),
        ])
        let read = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) {
            try $0.readScreen(lookup: false)
        }.get()
        #expect(IdbRecording.requests(fake).map(\.clientType) == [.xctest, .unspecified, .xctest])
        #expect(!read.frontIsSystem && read.root.pid == 5)
        #expect(IdbRecording.flat(read.root).last?.node.frame == ScreenRect(x: 10, y: 20, w: 30, h: 40))
    }

    /// The open Duo turned to landscape-left between SpringBoard's two reads: the whole read is made again, so the tree
    /// and the orientation are both the turned screen's.
    @Test func aTurnBetweenTheReadsIsReadAgain() async throws {
        let stored = Self.reply(client: "xctest", rotation: 0, display: "inner", screen: (200, 100),
                                elements: Self.settings(pid: Self.springBoard, at: [[1, 2, 3, 4], [5, 6, 7, 8]]))
        let live = Self.reply(client: nil, rotation: 0, display: "inner", screen: (200, 100),
                              elements: Self.settings(pid: Self.springBoard, at: [[10, 20, 30, 40]]))
        let fake = FakeCompanionCalls([
            .json(Self.storedOpen), .target(Self.duo), .json(live), .json(stored), .json(live),
        ])
        let read = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) {
            try $0.readScreen(lookup: false)
        }.get()
        #expect(IdbRecording.requests(fake).map(\.clientType) == [.xctest, .unspecified, .xctest, .unspecified])
        #expect(read.interfaceOrientation == .landscapeLeft)
        #expect(Self.icons(read).map(\.node.frame) == [ScreenRect(x: 10, y: 20, w: 30, h: 40)])
    }

    /// Nothing in front by the live read: the whole read is made again, and fails as any read with nothing in front.
    @Test func nothingInFrontByTheLiveReadIsReadAgain() async throws {
        let live = Self.reply(client: nil, rotation: 90, display: "inner", screen: (200, 100), elements: "[]")
        let empty = Self.reply(client: "xctest", rotation: 90, display: "inner", screen: (200, 100), elements: "[]")
        let fake = FakeCompanionCalls([.json(Self.storedOpen), .target(Self.duo), .json(live), .json(empty)])
        let error = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) { backend in
            IdbRecording.error { _ = try backend.readScreen(lookup: false) }
        }.get()
        #expect(error?.kind == .nothingInFront, "\(String(describing: error))")
    }

    /// A screen that changes between SpringBoard's two reads every time fails the read after the third try.
    @Test func aScreenThatKeepsChangingFailsTheRead() async throws {
        let tries: [FakeCompanionCalls.Reply] = [.json(Self.storedOpen), .json(Self.appLive)]
        let fake = FakeCompanionCalls([.json(Self.storedOpen), .target(Self.duo), .json(Self.appLive)] + tries + tries)
        let error = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) { backend in
            IdbRecording.error { _ = try backend.readScreen(lookup: false) }
        }.get()
        #expect(error?.kind == .failed && error?.step == "read", "\(String(describing: error))")
        #expect(error?.message.contains("3 times") == true, "\(String(describing: error))")
        #expect(IdbRecording.requests(fake).count == 6)
    }

    /// An app on the open Duo, as the XCUITest client and no client read it.
    static let app = reply(client: "xctest", rotation: 90, display: "inner", screen: (200, 100),
                           elements: settings(pid: 5, at: [[10, 20, 30, 40]]))
    static let appLive = reply(client: nil, rotation: 90, display: "inner", screen: (200, 100),
                               elements: settings(pid: 5, at: [[10, 20, 30, 40]]))

    /// The live read must come from ax-coresimulator for no client: anything else is a companion xcd does not know.
    @Test func theLiveReadsProvenanceIsChecked() async throws {
        let otherBackend = Self.liveOpen.replacingOccurrences(of: #""backend": "ax-coresimulator""#,
                                                              with: #""backend": "ax""#)
        let automation = Self.liveOpen.replacingOccurrences(of: #""client": null"#,
                                                            with: #""client": {"type": "xctest"}"#)
        for live in [otherBackend, automation] {
            let fake = FakeCompanionCalls([.json(Self.storedOpen), .target(Self.duo), .json(live)])
            let error = try await IdbRecording.run(fake, springBoardPid: Self.springBoard) { backend in
                IdbRecording.error { _ = try backend.readScreen(lookup: false) }
            }.get()
            #expect(error?.kind == .tooOld && error?.step == "version check", "\(String(describing: error))")
            #expect(error?.message.contains("for no client") == true, "\(String(describing: error))")
        }
    }
}
