import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `IdbBackend`'s reads, over idb's recorded answers (`Fixtures/Idb/<screen>`) or over canned replies. Every call is
/// made from the engine's thread, as the engine makes it.
@Suite struct IdbBackendTests {
    /// What every read asks for.
    static let keys = [
        "AXLabel", "AXUniqueId", "AXValue", "placeholder", "frame", "type", "subrole", "enabled", "traits", "pid",
    ]

    // MARK: The read

    @Test func readsAskForTheXCUITestTree() async throws {
        let calls = try IdbRecording.calls("sample")
        let reads = try await IdbRecording.run(calls) { backend in
            try [backend.readScreen(lookup: false), backend.readScreen(lookup: true)]
        }.get()
        #expect(reads[0] == reads[1])
        let requests = IdbRecording.requests(calls)
        #expect(requests.count == 2)
        for request in requests {
            #expect(request.backend == .axCoresimulator && request.clientType == .xctest)
            #expect(request.format == .complete && request.keys == Self.keys && !request.hasPoint)
        }
        #expect(calls.deadlines.allSatisfy { $0 == .seconds(5) } && calls.deadlines.count == 3)
    }

    @Test func everyReplysProvenanceIsChecked() async throws {
        let calls = try IdbRecording.calls("sample")
        let checked = try await IdbRecording.run(calls) { backend in
            let before = backend.replyCheckPassed
            _ = try backend.front()
            return [before, backend.replyCheckPassed]
        }.get()
        #expect(checked == [false, true])

        // A companion checked before is still checked on every reply.
        let bridge = Fixture.string("Idb/web/web-bridge.ax.json")
        let fake = FakeCompanionCalls([.json(bridge), .json(bridge), .json(bridge)])
        let (passed, errors) = try await IdbRecording.run(fake, replyChecked: true) { backend in
            let errors = [
                IdbRecording.error { _ = try backend.readScreen(lookup: false) },
                IdbRecording.error { _ = try backend.front() },
                IdbRecording.error { _ = try backend.element(at: ScreenPoint(x: 1, y: 2)) },
            ]
            return (backend.replyCheckPassed, errors)
        }.get()
        #expect(passed)
        for error in errors {
            #expect(error?.kind == .tooOld && error?.step == "version check", "\(String(describing: error))")
            #expect(error?.message.contains("axbridge-exclusive") == true)
        }
    }

    @Test func aLegacyShapedReplyIsTooOld() async throws {
        // A NESTED reply: an array, the shape a companion too old to know COMPLETE answers in.
        let fake = FakeCompanionCalls([.json(Fixture.string("Idb/sample/full.ax.json"))])
        let (passed, error) = try await IdbRecording.run(fake) { backend in
            let error = IdbRecording.error { _ = try backend.readScreen(lookup: false) }
            return (backend.replyCheckPassed, error)
        }.get()
        #expect(error?.kind == .tooOld && error?.step == "version check" && !passed)
        #expect(IdbReplyCheck.verdict(completeJSON: Fixture.string("Idb/sample/full.ax.json")) == .legacyShape)
        #expect(IdbReplyCheck.verdict(completeJSON: "not JSON") == .legacyShape)
        #expect(IdbReplyCheck.verdict(completeJSON: #"{"backend": "ax-coresimulator"}"#) == .legacyShape)
        // Only the shape makes a reply legacy: a field of another type is read as missing.
        let odd = IdbRecording.reply(elements: #"[{"pid": "x"}]"#)
            .replacingOccurrences(of: #""screen": {"width""#, with: #""screen": 1, "unused": {"width""#)
        #expect(IdbReplyCheck.verdict(completeJSON: odd) == .passed)
        #expect(IdbReplyHeader(json: odd)?.screen == nil && IdbReplyHeader(json: odd)?.elements.first?.pid == nil)
    }

    @Test func anotherBackendInTheProvenanceIsTooOld() async throws {
        let complete = Fixture.string("Idb/sample/complete.ax.json")
        #expect(IdbReplyCheck.verdict(completeJSON: complete) == .passed)
        let otherBackend = complete.replacingOccurrences(of: #""backend":"ax-coresimulator""#, with: #""backend":"ax""#)
        let otherClient = complete.replacingOccurrences(of: #""type":"xctest""#, with: #""type":"voice_over""#)
        #expect(IdbReplyCheck.verdict(completeJSON: otherBackend) == .otherProvenance(backend: "ax", client: "xctest"))
        #expect(IdbReplyCheck.verdict(completeJSON: otherClient)
                == .otherProvenance(backend: "ax-coresimulator", client: "voice_over"))
        #expect(IdbReplyCheck.verdict(completeJSON: Fixture.string("Idb/web/web-bridge.ax.json"))
                == .otherProvenance(backend: "axbridge-exclusive", client: ""))

        let fake = FakeCompanionCalls([.json(otherBackend), .json(otherClient)])
        let errors = try await IdbRecording.run(fake) { backend in
            (1...2).map { _ in IdbRecording.error { _ = try backend.readScreen(lookup: false) } }
        }.get()
        #expect(errors.map { $0?.kind } == [.tooOld, .tooOld])
        #expect(errors.map { $0?.step } == ["version check", "version check"])
    }

    // MARK: The screen

    @Test func screenScaleAndTurnComeFromTheRead() async throws {
        let calls = try IdbRecording.calls("touch-landscape-left")
        let landscape = try await IdbRecording.run(calls) { try $0.readScreen(lookup: false) }.get()
        #expect(landscape.interfaceOrientation == .landscapeLeft && landscape.scale == 3)

        // The open Duo's inner display reads turned 90° when upright: `describe` names it, asked once per backend.
        let duo = try IdbRecording.calls("duo-open")
        let reads = try await IdbRecording.run(duo, springBoardPid: nil) { backend in
            try [backend.readScreen(lookup: false), backend.readScreen(lookup: true)]
        }.get()
        #expect(reads.map(\.interfaceOrientation) == [.portrait, .portrait])
        #expect(duo.calls.filter { $0 == .describe }.count == 1)
        let closed = try IdbRecording.calls("duo-closed")
        let cover = try await IdbRecording.run(closed, springBoardPid: nil) { try $0.readScreen(lookup: false) }.get()
        #expect(cover.interfaceOrientation == .portrait && cover.scale == 3)
    }

    /// A screen rotation, on an ordinary display or on the Duo's inner one, and the interface orientation it is.
    struct Turn: Sendable, CustomTestStringConvertible {
        let rotation: Int
        let inner: Bool
        let orientation: DeviceOrientation

        var testDescription: String { "\(rotation)° on \(inner ? "the inner" : "an ordinary") display" }
    }

    static let turns = [
        Turn(rotation: 0, inner: false, orientation: .portrait),
        Turn(rotation: 270, inner: false, orientation: .landscapeLeft),
        Turn(rotation: 90, inner: false, orientation: .landscapeRight),
        Turn(rotation: 180, inner: false, orientation: .portraitUpsideDown),
        Turn(rotation: 90, inner: true, orientation: .portrait),
        Turn(rotation: 0, inner: true, orientation: .landscapeLeft),
        Turn(rotation: 180, inner: true, orientation: .landscapeRight),
        Turn(rotation: 270, inner: true, orientation: .portraitUpsideDown),
    ]

    @Test(arguments: turns)
    func eachRotationIsAnInterfaceOrientation(_ turn: Turn) async throws {
        // An inner-display reply names its display, which `describe` lists as LCD-1. A reply that names no display,
        // as iOS 18 and 26 give, is an ordinary display's, with no `describe`.
        let reply = IdbRecording.reply(rotation: turn.rotation, display: turn.inner ? "inner" : nil)
        let cover = Idb_Display.with { $0.name = "LCD"; $0.uniqueID = "cover" }
        let inner = Idb_Display.with { $0.name = "LCD-1"; $0.uniqueID = "inner" }
        let target = Idb_TargetDescription.with { $0.displays = [cover, inner] }
        let fake = FakeCompanionCalls([.json(reply)] + (turn.inner ? [.target(target)] : []))
        let read = try await IdbRecording.run(fake) { try $0.readScreen(lookup: false) }.get()
        #expect(read.interfaceOrientation == turn.orientation && read.scale == 2)
        #expect(fake.calls.filter { $0 == .describe }.count == (turn.inner ? 1 : 0))
    }

    /// The Duo's cover display, named by the reply, is an ordinary one.
    @Test func theCoverDisplayIsOrdinary() async throws {
        let cover = Idb_Display.with { $0.name = "LCD"; $0.uniqueID = "cover" }
        let target = Idb_TargetDescription.with { $0.displays = [cover] }
        let fake = FakeCompanionCalls([.json(IdbRecording.reply(rotation: 270, display: "cover")), .target(target)])
        let read = try await IdbRecording.run(fake) { try $0.readScreen(lookup: false) }.get()
        #expect(read.interfaceOrientation == .landscapeLeft)
    }

    @Test func aReadThatDoesNotDescribeTheScreenFails() async throws {
        let noScreen = #"{"backend": "ax-coresimulator", "client": {"type": "xctest"}, "elements": [{"pid": 5}]}"#
        let fake = FakeCompanionCalls([.json(noScreen), .json(IdbRecording.reply(rotation: 45))])
        let errors = try await IdbRecording.run(fake) { backend in
            (1...2).map { _ in IdbRecording.error { _ = try backend.readScreen(lookup: false) } }
        }.get()
        #expect(errors.map { $0?.kind } == [.failed, .failed] && errors.map { $0?.step } == ["read", "read"])
    }

    // MARK: Front, point reads, and pids

    @Test(arguments: [
        ("sample", FrontApp(pid: 90036, isSystem: false)), ("home", FrontApp(pid: 70720, isSystem: true)),
        ("photos-alert", FrontApp(pid: 70720, isSystem: true)),
    ])
    func frontNamesTheAppAndSpringBoard(_ screen: String, _ expected: FrontApp) async throws {
        let calls = try IdbRecording.calls(screen)
        let (front, read) = try await IdbRecording.run(calls) { backend in
            try (backend.front(), backend.readScreen(lookup: true))
        }.get()
        #expect(front == expected && read.frontIsSystem == expected.isSystem)
        let request = try #require(IdbRecording.requests(calls).first)
        #expect(request.keys == ["pid"] && request.format == .complete)
        #expect(request.backend == .axCoresimulator && request.clientType == .xctest)
        #expect(calls.deadlines.first == .seconds(5))
    }

    /// The Duo's recordings come with no SpringBoard pid: nothing is the system then.
    @Test func withNoSpringBoardPidNothingIsTheSystem() async throws {
        let calls = try IdbRecording.calls("home")
        let front = try await IdbRecording.run(calls, springBoardPid: nil) { try $0.front() }.get()
        #expect(front == FrontApp(pid: 70720, isSystem: false))
    }

    @Test func theNoFrontmostErrorIsTyped() async throws {
        let noFront = RPCError(code: .internalError,
                               message: "The simulator's accessibility service named no frontmost application")
        let fake = FakeCompanionCalls([.failure(noFront), .failure(noFront), .json(IdbRecording.reply(elements: "[]"))])
        let (error, fronts) = try await IdbRecording.run(fake) { backend in
            let error = IdbRecording.error { _ = try backend.readScreen(lookup: false) }
            return try (error, [backend.front(), backend.front()])
        }.get()
        #expect(error == BackendError(kind: .nothingInFront, step: "read", message: noFront.message))
        #expect(fronts == [nil, nil])
    }

    /// A reply with no element names no front application either, so the read is tried again like one.
    @Test func aReadWithNoElementIsNothingInFront() async throws {
        let fake = FakeCompanionCalls([.json(IdbRecording.reply(elements: "[]"))])
        let error = try await IdbRecording.run(fake) { backend in
            IdbRecording.error { _ = try backend.readScreen(lookup: false) }
        }.get()
        #expect(error?.kind == .nothingInFront && error?.step == "read")
    }

    @Test(arguments: IdbRecording.screens)
    func aPointReadIsTranslatedLikeAFullRead(_ screen: String) async throws {
        let calls = try IdbRecording.calls(screen)
        let points = try IdbRecording.points(screen)
        let springBoardPid = IdbRecording.springBoardPid(screen)
        let (read, elements) = try await IdbRecording.run(calls, springBoardPid: springBoardPid) { backend in
            try (backend.readScreen(lookup: false), points.map { try backend.element(at: $0.point) })
        }.get()
        // The full read's element at a point is the one with the point read's frame: a point read can name an element
        // whose frame does not hold the point (a web view's text, a keyboard key next to the point).
        let full = IdbRecording.flat(read.root)
        for (recorded, element) in zip(points, elements) {
            let element = try #require(element, "\(screen) \(recorded.name)")
            let place = full.filter { IdbRecording.near($0.node.frame, element.node.frame) }
            let same = place.contains { IdbRecording.same($0, element) }
            if let gap = IdbRecording.pointGaps.first(where: { $0.screen == screen && $0.name == recorded.name }) {
                #expect(!same, "\(screen) \(recorded.name) is listed as a gap (\(gap.reason)) but the full read has it")
                continue
            }
            let there = place.map(IdbRecording.describe)
            #expect(same, "\(screen) \(recorded.name): \(IdbRecording.describe(element)); the full read has \(there)")
        }
        #expect(calls.deadlines.allSatisfy { $0 == .seconds(5) })
    }

    @Test func aPointReadWhereNothingIsIsNil() async throws {
        let nothing = RPCError(code: .internalError, message: "No accessibility element at (1.0, 2.0): the point may "
            + "be off-screen or covered by a fullscreen dialog")
        let fake = FakeCompanionCalls([.failure(nothing), .failure(RPCError(code: .internalError, message: "boom"))])
        let (element, error) = try await IdbRecording.run(fake) { backend in
            let element = try backend.element(at: ScreenPoint(x: 1, y: 2))
            return (element, IdbRecording.error { _ = try backend.element(at: ScreenPoint(x: 1, y: 2)) })
        }.get()
        #expect(element == nil && error == BackendError(kind: .failed, step: "point read", message: "boom"))
        let request = try #require(IdbRecording.requests(fake).first)
        #expect(request.point == .with { $0.x = 1; $0.y = 2 } && request.keys == Self.keys)
        #expect(request.format == .complete && request.backend == .axCoresimulator && request.clientType == .xctest)
    }

    @Test func appProcessFindsTheAppAndSpringBoard() async throws {
        let calls = try IdbRecording.calls("sample")
        let pids = try await IdbRecording.run(calls) { backend in
            try ["dev.xcdev.SampleApp", "com.apple.springboard", "com.apple.reminders", "dev.example.missing"]
                .map { try backend.appProcess($0) }
        }.get()
        // SpringBoard's pid is the one the backend was given; Reminders is installed but not running.
        #expect(pids == [90036, 70720, nil, nil])
        #expect(calls.calls == [.listApps, .listApps, .listApps])
        #expect(calls.deadlines == [.seconds(5), .seconds(5), .seconds(5)])
        let duo = try IdbRecording.calls("duo-open")
        let springBoard = try await IdbRecording.run(duo, springBoardPid: nil) {
            try $0.appProcess("com.apple.springboard")
        }.get()
        #expect(springBoard == nil && duo.calls.isEmpty)
        // Only a running app's process counts.
        let stopped = Idb_InstalledAppInfo.with {
            $0.bundleID = "dev.example.stopped"
            $0.processState = .notRunning
            $0.processIdentifier = 123
        }
        let fake = FakeCompanionCalls([.apps([stopped])])
        let pid = try await IdbRecording.run(fake) { try $0.appProcess("dev.example.stopped") }.get()
        #expect(pid == nil)
    }

    /// The engine spells SpringBoard's bundle id `com.apple.SpringBoard`, so its id is compared without case.
    @Test func springBoardIsFoundUnderEitherSpelling() async throws {
        let fake = FakeCompanionCalls()
        let pids = try await IdbRecording.run(fake) { backend in
            try ["com.apple.SpringBoard", "com.apple.springboard"].map { try backend.appProcess($0) }
        }.get()
        #expect(pids == [70720, 70720] && fake.calls.isEmpty)
    }
}

// MARK: Web content

extension IdbBackendTests {
    @Test func theWebPageIsMergedUnderItsWebView() async throws {
        let calls = try IdbRecording.calls("web")
        let read = try await IdbRecording.run(calls) { try $0.readScreen(lookup: false) }.get()
        // The innermost web view holds the page, from WebKit's process.
        let holder = try #require(IdbRecording.flat(read.root).last { $0.node.elementType == 58 })
        let page = holder.children.flatMap(IdbRecording.flat)
        let expected: [(String, Int)] = [
            ("Web heading", 48), ("A paragraph of web text.", 48), ("Web search", 49), ("Web button", 9),
            ("A web link", 42),
        ]
        for (label, type) in expected {
            let element = try #require(page.first { $0.node.label == label && $0.node.elementType == type }, "\(label)")
            #expect(element.pid == 90631, "\(label)")
        }
        // The XCUITest runner's tree of the same screen, by the looser bar for web pages. Besides the scroll bars,
        // the tab buttons are left out: idb names them by their SF Symbol, where the runner's saved tree has no
        // identifier (IdbTranslationTests lists it as a known difference).
        var nodes: [FlatNode] = []
        TreeBuilder.flatten(read.root.snapshot, source: .app, into: &nodes)
        let elements = nodes.map { TreeBuilder.element($0, ref: nil, screen: read.root.node.frame) }
        let tabs = ["Sample", "Controls", "Touch", "Web", "Lists"]
        let differences = RunnerTreeComparison.differences(
            saved: try RunnerTreeComparison.saved("web"), actual: elements, udid: "",
            bar: .loose { RunnerTreeComparison.scrollBar($0) || $0.role == "button" && tabs.contains($0.label) })
        #expect(differences.isEmpty, "\(differences.joined(separator: "\n"))")
        // The read, the bridge read that holds the page, and one point read at the web view's centre.
        let requests = IdbRecording.requests(calls)
        try #require(requests.map(\.backend) == [.axCoresimulator, .axbridgePersistent, .axCoresimulator])
        #expect(requests[1].clientType == .unspecified && requests[1].format == .complete)
        #expect(requests[1].keys == Self.keys)
        #expect(requests[2].point == .with { $0.x = 201; $0.y = 426.5 })
    }

    /// The Duo's Home Screens make a live read too (`IdbBackendFoldableTests`).
    @Test func aScreenWithoutAWebViewMakesOneRead() async throws {
        for screen in IdbRecording.screens where screen != "web" && !screen.hasPrefix("duo-home") {
            let calls = try IdbRecording.calls(screen)
            _ = try await IdbRecording.run(calls, springBoardPid: IdbRecording.springBoardPid(screen)) {
                try $0.readScreen(lookup: false)
            }.get()
            #expect(IdbRecording.requests(calls).count == 1, "\(screen)")
        }
    }
}
