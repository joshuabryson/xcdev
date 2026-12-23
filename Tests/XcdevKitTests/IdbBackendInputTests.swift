import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What `IdbBackend` sends idb's companion for each gesture, key, button, and turn, checked as the generated messages
/// themselves.
@Suite struct IdbBackendInputTests {
    // MARK: Touches

    @Test func aTapIsDownHoldUpInOneStream() async throws {
        let fake = try await Self.sent(.done) { try $0.touch(.tap(ScreenPoint(x: 100, y: 200))) }
        #expect(fake.calls == [.hid([Self.touch(100, 200, .down), Self.delay(0.03), Self.touch(100, 200, .up)])])
        #expect(fake.deadlines == [.seconds(5) + .milliseconds(30)])
    }

    @Test func aHoldWaitsItsDuration() async throws {
        let point = ScreenPoint(x: 30.5, y: 40)
        let fake = try await Self.sent(.done) { try $0.touch(.hold(point, seconds: 1.5)) }
        #expect(fake.calls == [.hid([Self.touch(30.5, 40, .down), Self.delay(1.5), Self.touch(30.5, 40, .up)])])
        #expect(fake.deadlines == [.milliseconds(6500)])
    }

    @Test func aDragIsOneSwipe() async throws {
        let (start, end) = (ScreenPoint(x: 201, y: 437), ScreenPoint(x: 201, y: 87.4))
        let fake = try await Self.sent(.done) { try $0.touch(.drag(from: start, to: end, seconds: 0.3)) }
        let swipe = Idb_HIDEvent.with {
            $0.swipe = .with {
                $0.start = .with { $0.x = 201; $0.y = 437 }
                $0.end = .with { $0.x = 201; $0.y = 87.4 }
                $0.duration = 0.3
                $0.delta = 10
            }
        }
        #expect(fake.calls == [.hid([swipe])])
        #expect(fake.deadlines == [.milliseconds(5300)])
    }

    @Test func aStoppingDragSlowsItsLastThirtyPoints() async throws {
        let (start, end) = (ScreenPoint(x: 100, y: 500), ScreenPoint(x: 100, y: 400))
        let fake = try await Self.sent(.done) { try $0.touch(.stoppingDrag(from: start, to: end, seconds: 0.35)) }
        var expected = [Self.touch(100, 500, .down)]
        for y in stride(from: 490.0, through: 430, by: -10) {
            expected += [Self.delay(0.35 / 7), Self.touch(100, y, .down)]
        }
        for y in [420.0, 410, 400] { expected += [Self.delay(0.05), Self.touch(100, y, .down)] }
        expected.append(Self.touch(100, 400, .up))
        #expect(fake.calls == [.hid(expected)])
    }

    @Test func aStoppingDragOfThirtyPointsOrLessIsAllSlow() async throws {
        let (start, end) = (ScreenPoint(x: 100, y: 500), ScreenPoint(x: 100, y: 475))
        let fake = try await Self.sent(.done) { try $0.touch(.stoppingDrag(from: start, to: end, seconds: 9)) }
        var expected = [Self.touch(100, 500, .down)]
        for index in 1...3 {
            let y = index == 3 ? 475 : 500 + (475.0 - 500) * Double(index) / 3
            expected += [Self.delay(0.05), Self.touch(100, y, .down)]
        }
        expected.append(Self.touch(100, 475, .up))
        #expect(fake.calls == [.hid(expected)])
    }

    @Test func aStoppingDragsDeadlineAddsItsTime() async throws {
        let (start, end) = (ScreenPoint(x: 100, y: 500), ScreenPoint(x: 100, y: 400))
        let fake = try await Self.sent(.done) { try $0.touch(.stoppingDrag(from: start, to: end, seconds: 0.35)) }
        #expect(fake.deadlines == [.seconds(5) + .milliseconds(500)])
    }

    /// A touch, a key, or a button the companion did not confirm may still have happened, so it is never sent again.
    @Test func inputIsNeverResent() async throws {
        for failure in [RPCError(code: .unavailable, message: "gone"), RPCError(code: .deadlineExceeded, message: "")] {
            let fake = FakeCompanionCalls([.failure(failure), .done])
            let error = try await IdbRecording.run(fake) { backend in
                IdbRecording.error { try backend.touch(.tap(ScreenPoint(x: 1, y: 2))) }
            }.get()
            #expect(error?.step == "tap" && [.unreachable, .deadline].contains(error?.kind))
            #expect(fake.calls.count == 1)
        }
    }

    // MARK: Keys

    @Test func keysHoldTheirModifiersAround() async throws {
        let strokes = try KeyTable.strokes(for: "aA").get() + [#require(KeyTable.named("a", command: true))]
        let fake = try await Self.sent(.done) { try $0.keys(strokes) }
        let (letter, shift, command) = (0x04, 0xE1, 0xE3)
        let expected = [
            Self.key(letter, .down), Self.key(letter, .up),
            Self.key(shift, .down), Self.key(letter, .down), Self.key(letter, .up), Self.key(shift, .up),
            Self.key(command, .down), Self.key(letter, .down), Self.key(letter, .up), Self.key(command, .up),
        ]
        #expect(fake.calls == [.hid(expected)])
        #expect(fake.deadlines == [.seconds(5) + .milliseconds(75)])

        // Both modifiers: Shift outside Command, each released in the reverse order.
        let both = try await Self.sent(.done) { try $0.keys([KeyStroke(usage: letter, shift: true, command: true)]) }
        let nested = [
            Self.key(shift, .down), Self.key(command, .down), Self.key(letter, .down), Self.key(letter, .up),
            Self.key(command, .up), Self.key(shift, .up),
        ]
        #expect(both.calls == [.hid(nested)])
    }

    @Test func noKeysSendNothing() async throws {
        let fake = try await Self.sent { try $0.keys([]) }
        #expect(fake.calls.isEmpty)
    }

    /// The companion answers a key stream once it has queued it, while the app is still taking its strokes, about
    /// 25 ms each: every call made before the stream's time is up gets the part of it not yet gone on top of its own.
    @Test func theCallsAfterALongKeyStreamGetTheTimeItHasLeft() async throws {
        let clock = Shared(100.0)
        let strokes = try KeyTable.strokes(for: String(repeating: "a", count: 300)).get()
        let fake = try await Self.sent(.done, .json(IdbRecording.reply()), .json(IdbRecording.reply()),
                                       .json(IdbRecording.reply()), clock: clock) { backend in
            try backend.keys(strokes)
            _ = try backend.front()
            clock.set(103)
            _ = try backend.front()
            clock.set(108)
            _ = try backend.front()
        }
        #expect(fake.deadlines == [.milliseconds(12_500), .milliseconds(12_500), .milliseconds(9500), .seconds(5)])
    }

    /// A stream sent while an earlier one's strokes are still being taken queues behind them, as `--submit`'s Return
    /// does after the text: the time left is both streams'.
    @Test func aKeyStreamRightAfterAnotherAddsToItsTime() async throws {
        let clock = Shared(100.0)
        let text = try KeyTable.strokes(for: String(repeating: "a", count: 300)).get()
        let enter = try #require(KeyTable.named("\n", command: false))
        let fake = try await Self.sent(.done, .done, .json(IdbRecording.reply()), clock: clock) { backend in
            try backend.keys(text)
            clock.set(101)
            try backend.keys([enter])
            _ = try backend.front()
        }
        #expect(fake.deadlines == [.milliseconds(12_500), .milliseconds(11_525), .milliseconds(11_525)])
    }

    /// One stroke barely moves the next call's deadline.
    @Test func aShortKeyStreamChangesAlmostNothing() async throws {
        let clock = Shared(100.0)
        let stroke = try #require(KeyTable.named("a", command: true))
        let fake = try await Self.sent(.done, .json(IdbRecording.reply()), clock: clock) { backend in
            try backend.keys([stroke])
            _ = try backend.front()
        }
        #expect(fake.deadlines == [.milliseconds(5025), .milliseconds(5025)])
    }

    // MARK: Buttons

    @Test func homeIsTheHomeButton() async throws {
        let fake = try await Self.sent(.done) { try $0.press(.home) }
        let home = { (direction: Idb_HIDEvent.HIDDirection) in
            Idb_HIDEvent.with {
                $0.press = .with {
                    $0.action = .with { $0.button = .with { $0.button = .home } }
                    $0.direction = direction
                }
            }
        }
        #expect(fake.calls == [.hid([home(.down), Self.delay(0.1), home(.up)])])
        #expect(fake.deadlines == [.seconds(5) + .milliseconds(100)])
    }

    @Test func aButtonOutsideTheCapabilitiesIsRefused() async throws {
        let fake = FakeCompanionCalls()
        let (capabilities, errors) = try await IdbRecording.run(fake) { backend in
            let action = IdbRecording.error { try backend.press(.action) }
            return (backend.capabilities, [action, IdbRecording.error { try backend.press(.camera) }])
        }.get()
        #expect(capabilities == BackendCapabilities(buttons: [.home], rotates: true, readsAppBehindAlerts: false,
                                                    imagePasteboard: false))
        #expect(errors.map { $0?.kind } == [.failed, .failed] && errors.map { $0?.step } == ["button", "button"])
        #expect(fake.calls.isEmpty)
    }

    // MARK: Orientation

    @Test func orientationMapsBothWays() async throws {
        let turns: [(DeviceOrientation, Idb_HIDEvent.HIDOrientationType)] = [
            (.portrait, .portrait), (.portraitUpsideDown, .portraitUpsideDown), (.landscapeLeft, .landscapeLeft),
            (.landscapeRight, .landscapeRight),
        ]
        let setter = FakeCompanionCalls(turns.map { _ in .done })
        let asked = turns.map(\.0)
        _ = try await IdbRecording.run(setter) { backend in try asked.forEach(backend.setOrientation) }.get()
        #expect(setter.calls == turns.map { .setOrientation($0.1) })
        #expect(setter.deadlines == turns.map { _ in .seconds(5) })

        let reported: [Idb_GetOrientationResponse.Orientation] = [
            .portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight, .faceUp, .faceDown, .unknown,
        ]
        let getter = FakeCompanionCalls(reported.map { .orientation($0) })
        let read = try await IdbRecording.run(getter) { backend in
            try reported.map { _ in try backend.deviceOrientation() }
        }.get()
        #expect(read == [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight, nil, nil, nil])
        #expect(getter.deadlines.allSatisfy { $0 == .seconds(5) })
    }

    // MARK: Helpers

    /// A fake that answered `replies`, after `body` has sent its input through a backend over it, whose clock is
    /// `clock` when it is given.
    static func sent(_ replies: FakeCompanionCalls.Reply...,
                     clock: Shared<Double>? = nil,
                     input body: @escaping @Sendable (IdbBackend) throws -> Void) async throws -> FakeCompanionCalls {
        let fake = FakeCompanionCalls(replies)
        let now: @Sendable () -> Double = { clock?.value ?? ProcessInfo.processInfo.systemUptime }
        try await IdbRecording.run(fake, now: now, body).get()
        return fake
    }

    static func touch(_ x: Double, _ y: Double, _ direction: Idb_HIDEvent.HIDDirection) -> Idb_HIDEvent {
        .with {
            $0.press = .with {
                $0.action = .with { $0.touch = .with { $0.point = .with { $0.x = x; $0.y = y } } }
                $0.direction = direction
            }
        }
    }

    static func key(_ usage: Int, _ direction: Idb_HIDEvent.HIDDirection) -> Idb_HIDEvent {
        .with {
            $0.press = .with {
                $0.action = .with { $0.key = .with { $0.keycode = UInt64(usage) } }
                $0.direction = direction
            }
        }
    }

    static func delay(_ seconds: Double) -> Idb_HIDEvent {
        .with { $0.delay = .with { $0.duration = seconds } }
    }
}
