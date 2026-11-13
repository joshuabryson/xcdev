import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What the actions share: the keyboard's area, the tree after an action, and an app that an action ended.
@Suite struct EngineActionsTests {
    static let screen = TreeBuilderTests.screen
    static let bundle = "dev.xcdev.SampleApp"

    static func node(_ type: Int, id: String = "", label: String = "", _ frame: ScreenRect,
                     _ children: [SnapshotNode] = []) -> SnapshotNode {
        TreeBuilderTests.node(type, id: id, label: label, frame: frame, children)
    }

    /// The form's own window, as a real app reports it (seen on iOS 27.0).
    static let form = node(4, screen, [
        node(1, screen, [
            TreeBuilderTests.node(49, id: "email", value: "Email", placeholder: "Email",
                                  frame: ScreenRect(x: 32, y: 164, w: 338, h: 22)),
            node(9, id: "signIn", label: "Sign In", ScreenRect(x: 16, y: 288, w: 370, h: 52)),
            node(9, id: "low", label: "Low", ScreenRect(x: 16, y: 560, w: 370, h: 20)),
            node(9, id: "far", label: "Far away", ScreenRect(x: 16, y: 3574, w: 370, h: 52)),
        ]),
    ])

    /// The two windows iOS adds while the keyboard is up: a placeholder (`inputView`), and the keyboard with a bar
    /// above its keys and a row of buttons below them.
    static let keyboardWindows = [
        node(4, screen, [
            node(1, screen, [
                node(1, ScreenRect(x: 0, y: 546, w: 402, h: 328), [
                    node(1, id: "inputView", ScreenRect(x: 0, y: 546, w: 402, h: 328)),
                ]),
            ]),
        ]),
        node(4, screen, [
            node(1, screen, [
                node(1, ScreenRect(x: 0, y: 546, w: 402, h: 328), assistantBarAndKeys + [
                    node(1, ScreenRect(x: 0, y: 590, w: 402, h: 284),
                         [node(9, label: "Emoji", ScreenRect(x: 8.5, y: 805.7, w: 68, h: 68.7))]),
                ]),
            ]),
        ]),
    ]

    /// The keyboard's assistant bar and its keys, the same in each keyboard window here.
    static let assistantBarAndKeys = [
        node(1, id: "SystemInputAssistantView", ScreenRect(x: 0, y: 546, w: 402, h: 44),
             [node(9, ScreenRect(x: 0, y: 546, w: 134, h: 44))]),
        node(1, ScreenRect(x: 0, y: 590, w: 402, h: 226), [
            node(19, ScreenRect(x: 0, y: 590, w: 402, h: 226),
                 [node(20, label: "Q", ScreenRect(x: 4.7, y: 597, w: 39.3, h: 54))]),
        ]),
    ]

    static let app = node(2, label: "SampleApp", screen, [form])
    static let appWithKeyboard = node(2, label: "SampleApp", screen, [form] + keyboardWindows)

    func make(_ app: SnapshotNode = app) -> (RunnerEngine, FakeDevice) {
        let device = FakeDevice(app: app, system: RunnerEngineTests.home)
        return (RunnerEngine(device: device), device)
    }

    func request(_ target: TargetSpec, timeout: Double = 2, tree: Bool = false) -> TargetRequest {
        var request = TargetRequest(bundleId: Self.bundle, system: false, target: target, role: nil, index: nil,
                                    timeout: timeout, gone: false)
        request.tree = tree
        return request
    }

    // MARK: The element-aware seam

    /// A root that contains its children, so the engine's own hit-testing finds them on screen.
    static let wide = ScreenRect(x: 0, y: 0, w: 400, h: 800)

    static func seamApp(_ children: [SnapshotNode]) -> SnapshotNode {
        node(2, id: "app", wide, children)
    }

    static func seamDevice(_ children: [SnapshotNode]) -> FakeDevice {
        FakeDevice(app: seamApp(children), system: RunnerEngineTests.home)
    }

    @Test func aTapGoesThroughTheElementAwareSeamWithTheNodeItFound() {
        let device = Self.seamDevice([Self.node(9, id: "go", ScreenRect(x: 10, y: 20, w: 100, h: 40))])
        let engine = RunnerEngine(device: device)
        guard case .success = engine.tap(request(.id("go"))) else { Issue.record("the tap failed"); return }
        #expect(device.nodeEvents == ["tap node:go"])
        #expect(device.taps.map { "\($0.x),\($0.y)" } == ["60.0,40.0"])     // the default still taps the centre
    }

    @Test func aSwipeOnAnElementAsksTheDeviceToScrollFirstAndDragsOnlyWhenItDeclines() {
        let device = Self.seamDevice([Self.node(26, id: "list", ScreenRect(x: 0, y: 0, w: 100, h: 400))])
        let engine = RunnerEngine(device: device)
        let scope = ActionScope(bundleId: Self.bundle, system: false, timeout: 1, tree: false)
        let element = ElementQuery(target: .id("list"), role: nil, index: nil)
        device.scrolls = true
        _ = engine.swipe(SwipeRequest(scope: scope, direction: .up, on: element, from: nil, to: nil))
        #expect(device.nodeEvents == ["scroll node:list up"] && !device.events.contains { $0.hasPrefix("drag") })
        device.scrolls = false
        _ = engine.swipe(SwipeRequest(scope: scope, direction: .up, on: element, from: nil, to: nil))
        #expect(device.events.contains { $0.hasPrefix("drag") })
    }

    @Test func anEngineMadeWithSavedRefsKeepsTheirNumbersAndNeverReusesOne() {
        let goButton = Self.node(9, id: "go", ScreenRect(x: 10, y: 20, w: 100, h: 40))
        let more = Self.node(9, id: "more", ScreenRect(x: 10, y: 80, w: 100, h: 40))
        let device = Self.seamDevice([goButton])
        let first = RunnerEngine(device: device)
        _ = first.tree(TreeRequest(bundleId: Self.bundle, system: false, all: false))
        let second = RunnerEngine(device: device, refs: first.refs, lastRef: first.lastRefNumber)
        guard case .success(let tapped) = second.tap(request(.ref("e1"))) else {
            Issue.record("e1 should still name the button"); return
        }
        #expect(tapped.element?.identifier == "go" && second.lastRefNumber == 1)
        // A new element appears: it gets e2, never the e1 that is taken.
        device.app = Self.seamApp([goButton, more])
        let treeRequest = TreeRequest(bundleId: Self.bundle, system: false, all: false)
        guard case .success(let tree) = second.tree(treeRequest) else {
            Issue.record("the tree failed"); return
        }
        #expect(tree.elements.first { $0.identifier == "more" }?.ref == "e2" && second.lastRefNumber == 2)
    }

    @Test func theKeyboardsBarsAreHiddenAndCoverWhatIsUnderThem() throws {
        let (engine, device) = make(Self.appWithKeyboard)
        let tree = try engine.tree(TreeRequest(bundleId: Self.bundle, system: false, all: false)).get()
        #expect(tree.keyboard && tree.elements.map(\.identifier) == ["email", "signIn", "low"])
        // "low" is above the keys but under the bar over them.
        guard case .failure(let covered) = engine.tap(request(.id("low"), timeout: 0.3)) else {
            Issue.record("tapped"); return
        }
        #expect(covered.code == RunnerFailure.Code.notHittable
                && covered.message == "the element is covered by the keyboard")
        _ = try engine.tap(request(.id("signIn"))).get()
        #expect(device.events == ["tap 201,314"])
        // Without the keyboard nothing covers it.
        device.app = Self.app
        _ = try engine.tap(request(.id("low"))).get()
        #expect(device.events.last == "tap 201,570")
    }

    /// The same two windows when the focused field has a UIKit input accessory view (seen on iOS 27.0): the bar is
    /// in the app's own window beside the placeholder, and the keyboard's container starts at the bar's top edge.
    static let accessoryWindows = [
        node(4, screen, [
            node(1, screen, [
                node(1, ScreenRect(x: 0, y: 502, w: 402, h: 372), [
                    node(24, id: "Toolbar", label: "Toolbar", ScreenRect(x: 0, y: 502, w: 402, h: 44), [
                        node(9, id: "accMark", label: "Mark", ScreenRect(x: 21, y: 505, w: 61.7, h: 38)),
                    ]),
                    node(1, id: "inputView", ScreenRect(x: 0, y: 546, w: 402, h: 328)),
                ]),
            ]),
        ]),
        node(4, screen, [
            node(1, screen, [
                node(1, ScreenRect(x: 0, y: 502, w: 402, h: 372),
                     [node(1, ScreenRect(x: 0, y: 502, w: 402, h: 44))] + assistantBarAndKeys),
            ]),
        ]),
    ]

    @Test func aBarTheAppPutAboveTheKeyboardCanBeTapped() throws {
        let row = Self.node(9, id: "behind", label: "Behind the bar", ScreenRect(x: 16, y: 500, w: 370, h: 44))
        let behind = Self.node(4, Self.screen, [Self.node(1, Self.screen, [row])])
        let (engine, device) = make(Self.node(2, label: "SampleApp", Self.screen,
                                              [Self.form, behind] + Self.accessoryWindows))
        let tree = try engine.tree(TreeRequest(bundleId: Self.bundle, system: false, all: false)).get()
        #expect(tree.keyboard && tree.elements.map(\.identifier).contains("accMark"))
        _ = try engine.tap(request(.id("accMark"))).get()
        #expect(device.events == ["tap 51.9,524"])
        // What the keys and the bar are over is still covered.
        for id in ["low", "behind"] {
            guard case .failure(let covered) = engine.tap(request(.id(id), timeout: 0.3)) else {
                Issue.record("tapped \(id)"); continue
            }
            #expect(covered.code == RunnerFailure.Code.notHittable
                    && covered.message == "the element is covered by the keyboard")
        }
    }

    @Test func aFailedSnapshotAtTheDeadlineKeepsTheLastRealAnswer() {
        let (engine, device) = make()
        device.onPause = { if $0.pauses == 1 { $0.failSnapshots = true } }
        guard case .failure(let failure) = engine.tap(request(.id("never"), timeout: 0.5)) else {
            Issue.record("tapped"); return
        }
        #expect(failure.code == RunnerFailure.Code.notFound && failure.seen.contains("Sign In") && device.pauses >= 4)
    }

    @Test func anActionSendsTheTreeBackOnlyWhenAsked() throws {
        let (engine, device) = make()
        #expect(try engine.tap(request(.id("signIn"))).get().tree == nil)
        #expect(device.pauses == 0 && engine.refs.isEmpty)
        let result = try engine.tap(request(.id("signIn"), tree: true)).get()
        #expect(result.tree?.elements.map(\.ref) == ["e1", "e2", "e3"] && result.tree?.state == "foreground")
        #expect(device.pauses == 1 && device.clock == 0.3)                 // the effect had time to show
        #expect(engine.refs.keys.sorted() == ["e1", "e2", "e3"])           // the newest tree's refs
        _ = try engine.tap(request(.ref("e2"))).get()
        #expect(device.events.last == "tap 201,314")
    }

    @Test func theTreeIsLeftOutWhenItCannotBeReadAfterTheAction() throws {
        let (engine, device) = make()
        device.onGesture = { $0.failSnapshots = true }
        let result = try engine.tap(request(.id("signIn"), tree: true)).get()
        #expect(result.tree == nil && result.element?.identifier == "signIn" && device.pauses == 5)
    }

    @Test func anActionThatEndsTheAppIsACrash() {
        let (engine, device) = make()
        device.onGesture = { $0.state = .notRunning }
        guard case .failure(let crash) = engine.tap(request(.id("signIn"), tree: true)) else {
            Issue.record("no failure"); return
        }
        #expect(crash.code == RunnerFailure.Code.appCrashed
                && crash.message == "the app is no longer running after the tap")
        #expect(device.events == ["tap 201,314"] && device.pauses == 0)    // tapped once; no tree is read
        // An app that only went to the background was not ended.
        device.state = .foreground
        device.onGesture = { $0.state = .background }
        #expect((try? engine.tap(request(.id("signIn"))).get()) != nil)
    }

    @Test func aPointTapWhileTheAppIsNotRunningIsNotACrash() throws {
        let (engine, device) = make()
        device.state = .notRunning
        #expect(try engine.tap(request(.point(x: 10, y: 20))).get().x == 10)
        device.state = .foreground
        device.onGesture = { $0.state = .notRunning }
        guard case .failure(let crash) = engine.tap(request(.point(x: 10, y: 20))) else {
            Issue.record("no failure"); return
        }
        #expect(crash.code == RunnerFailure.Code.appCrashed)
        // The system has no app to lose.
        let home = TargetRequest(bundleId: nil, system: true, target: .label("Settings"), role: nil, index: nil,
                                 timeout: 1, gone: false)
        #expect(try engine.tap(home).get().element?.label == "Settings")
    }

    @Test func aGestureThatThrowsIsReportedAndNotRepeated() {
        let (engine, device) = make()
        device.failGestures = true
        guard case .failure(let failure) = engine.tap(request(.id("signIn"), timeout: 1)) else {
            Issue.record("tapped"); return
        }
        #expect(failure.code == RunnerFailure.Code.internal && failure.message == "the tap failed: gesture failed"
                && device.pauses == 0)
    }
}

@Suite struct EngineGestureTests {
    let base = EngineActionsTests()

    func swipe(_ direction: SwipeDirection?, on target: TargetSpec? = nil, from start: ScreenPoint? = nil,
               to end: ScreenPoint? = nil, timeout: Double = 1) -> SwipeRequest {
        SwipeRequest(scope: ActionScope(bundleId: EngineActionsTests.bundle, system: false, timeout: timeout,
                                        tree: false),
                     direction: direction, on: target.map { ElementQuery(target: $0, role: nil, index: nil) },
                     from: start, to: end)
    }

    @Test func aLongPressHoldsTheElementsCentre() throws {
        let (engine, device) = base.make()
        var request = base.request(.id("signIn"))
        let result = try engine.longPress(request).get()
        #expect(device.events == ["press 201,314 1.0s"] && result.element?.identifier == "signIn"
                && result.x == 201 && result.y == 314)
        request.duration = 2.5
        _ = try engine.longPress(request).get()
        for (asked, held) in [(0.0, "0.1"), (1e9, "60.0"), (Double.nan, "1.0")] {
            request.duration = asked
            _ = try engine.longPress(request).get()
            #expect(device.events.last == "press 201,314 \(held)s")
        }
        #expect(device.events[1] == "press 201,314 2.5s")
        _ = try engine.longPress(base.request(.point(x: 5, y: 6))).get()
        #expect(device.events.last == "press 5,6 1.0s")
        guard case .failure(let missing) = engine.longPress(base.request(.id("nope"), timeout: 0.2)) else {
            Issue.record("pressed"); return
        }
        #expect(missing.code == RunnerFailure.Code.notFound && device.events.count == 6)
    }

    @Test func aDirectionSwipeGoesFromTheCentreAcrossTwoFifthsOfTheElement() throws {
        let (engine, device) = base.make()
        let result = try engine.swipe(swipe(.up, on: .id("signIn"))).get()         // 16,288 370x52
        #expect(device.events == ["drag 201,314 to 201,293.2 0.3s"])
        #expect(result.element?.identifier == "signIn" && result.x == 201 && result.y == 314 && result.toX == 201
                && result.toY == 293.2)
        _ = try engine.swipe(swipe(.right, on: .id("signIn"))).get()
        #expect(device.events.last == "drag 201,314 to 349,314 0.3s")
        // With no element: across the screen (402x874).
        let across = try engine.swipe(swipe(.up)).get()
        #expect(device.events.last == "drag 201,437 to 201,87.4 0.3s" && across.element == nil
                && abs((across.toY ?? 0) - 87.4) < 0.001)
        _ = try engine.swipe(swipe(.down)).get()
        #expect(device.events.last == "drag 201,437 to 201,786.6 0.3s")
        _ = try engine.swipe(swipe(.left)).get()
        #expect(device.events.last == "drag 201,437 to 40.2,437 0.3s")
    }

    @Test func aSwipeBetweenTwoPointsHappensWhateverIsOnScreen() throws {
        let (engine, device) = base.make()
        device.state = .background
        let between = swipe(nil, from: ScreenPoint(x: 10, y: 600), to: ScreenPoint(x: 10, y: 100))
        let result = try engine.swipe(between).get()
        #expect(device.events == ["drag 10,600 to 10,100 0.3s"] && result.x == 10 && result.y == 600
                && result.toY == 100 && device.pauses == 0)
        // A direction needs the app in front: its extent decides how far the swipe goes.
        guard case .failure(let away) = engine.swipe(swipe(.up, timeout: 0.3)) else { Issue.record("swiped"); return }
        #expect(away.code == RunnerFailure.Code.appNotForeground && device.events.count == 1 && device.pauses >= 2)
    }

    @Test func aSwipeNeedsADirectionOrBothPoints() {
        let (engine, device) = base.make()
        let point = ScreenPoint(x: 1, y: 2)
        let requests = [
            swipe(nil), swipe(nil, from: point), swipe(.up, from: point, to: point),
            swipe(nil, on: .id("signIn"), from: point, to: point),
        ]
        for bad in requests {
            guard case .failure(let failure) = engine.swipe(bad) else { Issue.record("swiped"); continue }
            #expect(failure.code == RunnerFailure.Code.badRequest)
        }
        guard case .failure(let off) = engine.swipe(swipe(.up, on: .id("far"), timeout: 0.2)) else {
            Issue.record("swiped"); return
        }
        #expect(off.code == RunnerFailure.Code.notHittable && device.events.isEmpty)
    }

    @Test func gesturesAreServedOverHTTP() throws {
        let (engine, device) = base.make()
        var press = base.request(.id("signIn"))
        press.duration = 2
        let pressed = try JSONDecoder().decode(RunnerReply<ActionResult>.self,
                                               from: engine.handle(path: "/longpress",
                                                                   body: try JSONEncoder().encode(press)))
        #expect(pressed.ok && device.events == ["press 201,314 2.0s"])
        let swiped = try JSONDecoder().decode(RunnerReply<ActionResult>.self,
                                              from: engine.handle(path: "/swipe",
                                                                  body: try JSONEncoder().encode(swipe(.up))))
        #expect(swiped.ok && abs((swiped.result?.toY ?? 0) - 87.4) < 0.001)
        let bad = try JSONDecoder().decode(RunnerReply<ActionResult>.self,
                                           from: engine.handle(path: "/swipe", body: Data("{}".utf8)))
        #expect(!bad.ok && bad.failure?.code == RunnerFailure.Code.badRequest)
    }
}
