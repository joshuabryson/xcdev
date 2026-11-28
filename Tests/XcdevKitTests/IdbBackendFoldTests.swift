import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What `IdbBackend` sends and reads for a foldable's hinge, over the fake companion.
@Suite struct IdbBackendFoldTests {
    private static func display(_ name: String, active: Bool) -> Idb_Display {
        .with {
            $0.name = name
            $0.active = active
        }
    }

    private static func target(_ displays: Idb_Display...) -> FakeCompanionCalls.Reply {
        .target(.with { $0.displays = displays })
    }

    @Test func aHingeIsOneEventInOneStream() async throws {
        let fake = FakeCompanionCalls([.done])
        try await IdbRecording.run(fake) { try $0.setHinge(90) }.get()
        #expect(fake.calls == [.hid([Idb_HIDEvent.with { $0.hinge = .with { $0.angle = 90 } }])])
        #expect(fake.deadlines == [.seconds(10)])
    }

    @Test func theHingeAngleIsTheCompanions() async throws {
        let fake = FakeCompanionCalls([.angle(87.4)])
        let angle = try await IdbRecording.run(fake) { try $0.hingeAngle() }.get()
        #expect(angle == 87.4)
        #expect(fake.deadlines == [.seconds(5)])
    }

    @Test func aFailedHingeCallNamesItsStep() async throws {
        let failure = RPCError(code: .internalError, message: "no hinge")
        let hinge = FakeCompanionCalls([.failure(failure)])
        let hingeError = try await IdbRecording.run(hinge) { backend in
            IdbRecording.error { try backend.setHinge(90) }
        }.get()
        #expect(hingeError?.kind == .failed && hingeError?.step == "hinge" && hingeError?.message == "no hinge")

        let angle = FakeCompanionCalls([.failure(failure)])
        let angleError = try await IdbRecording.run(angle) { backend in
            IdbRecording.error { _ = try backend.hingeAngle() }
        }.get()
        #expect(angleError?.kind == .failed && angleError?.step == "hinge angle")
        #expect(angleError?.message == "no hinge")
    }

    @Test func theActiveDisplayComesFromTheRecordings() async throws {
        for (screen, expected) in [("duo-closed", FoldDisplay.cover), ("duo-open", .inner)] {
            let fake = try IdbRecording.calls(screen)
            let shown = try await IdbRecording.run(fake) { try $0.activeDisplay() }.get()
            #expect(shown == expected)
        }
    }

    @Test func theActiveDisplayIsReadFreshEachTime() async throws {
        let fake = FakeCompanionCalls([
            Self.target(Self.display("LCD", active: true), Self.display("LCD-1", active: false)),
            Self.target(Self.display("LCD", active: false), Self.display("LCD-1", active: true)),
        ])
        let shown = try await IdbRecording.run(fake) { [try $0.activeDisplay(), try $0.activeDisplay()] }.get()
        #expect(shown == [.cover, .inner])
        #expect(fake.calls == [.describe, .describe])
        #expect(fake.deadlines == [.seconds(10), .seconds(10)])
    }

    @Test func noKnownActiveDisplayIsNil() async throws {
        let fake = FakeCompanionCalls([
            Self.target(Self.display("LCD", active: false)),
            Self.target(Self.display("LCD", active: false), Self.display("TVOut", active: true)),
        ])
        let shown = try await IdbRecording.run(fake) { [try $0.activeDisplay(), try $0.activeDisplay()] }.get()
        #expect(shown == [nil, nil])
    }

    @Test func theSideOfAnAngleSwapsAt85Degrees() {
        #expect(FoldDisplay.side(of: 84.9) == .cover)
        #expect(FoldDisplay.side(of: 85) == .inner)
    }
}
