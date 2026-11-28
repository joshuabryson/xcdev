import GRPCCore
import GRPCInProcessTransport
import GRPCProtobuf
import SwiftProtobuf
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `GRPCCompanionCalls` against idb's CompanionService served in this process over grpc-swift's in-process transport,
/// called as the engine calls it: from its own thread, through `Blocking.run`.
@Suite struct CompanionCallsTests {
    static let read = Idb_AccessibilityInfoRequest.with {
        $0.backend = .axCoresimulator
        $0.clientType = .xctest
        $0.format = .complete
    }

    /// A tap's three events: touch down, a 0.03 s pause, touch up.
    static let tap: [Idb_HIDEvent] = {
        func press(_ direction: Idb_HIDEvent.HIDDirection) -> Idb_HIDEvent {
            .with { event in
                event.press.action.touch.point = .with { point in
                    point.x = 100
                    point.y = 200
                }
                event.press.direction = direction
            }
        }
        return [press(.down), .with { $0.delay.duration = 0.03 }, press(.up)]
    }()

    @Test func aSynchronousCallerGetsTheReplyFromAnInProcessCompanion() async throws {
        let companion = InProcessCompanion()
        try await companion.serve { calls in
            let (json, _) = await EngineThread.timed {
                try Blocking.run(step: "read", deadline: .patient) {
                    try await calls.accessibilityInfo(Self.read, deadline: .patient)
                }
            }
            #expect(try json.get() == "[]")
            let (sent, _) = await EngineThread.timed {
                try Blocking.run(step: "tap", deadline: .patient) { try await calls.hid(Self.tap, deadline: .patient) }
            }
            try sent.get()
        }
        #expect(companion.reads.value == [Self.read])
        #expect(companion.hidStreams.value == [Self.tap])
    }

    @Test func everyCallReachesItsMethod() async throws {
        let companion = InProcessCompanion()
        try await companion.serve { calls in
            #expect(try await calls.getOrientation(deadline: .patient) == .landscapeLeft)
            try await calls.setOrientation(.landscapeRight, deadline: .patient)
            #expect(try await calls.listApps(deadline: .patient).map(\.bundleID) == ["com.example.Sample"])
            #expect(try await calls.describe(deadline: .patient).udid == "0F6D1A52-9C3B-4E7A-8D21-5B4C3A2E1F90")
            #expect(try await calls.hingeAngle(deadline: .patient) == 92.6)
        }
        #expect(companion.orientationsSet.value == [.landscapeRight])
    }

    /// The companion holds the read until the test lets it go. The call's own timeout ends it, long before
    /// `Blocking.run` would give up on it.
    @Test func aCallEndsAtItsOwnDeadline() async throws {
        let gate = Gate()
        let companion = InProcessCompanion(readGate: gate)
        try await companion.serve { calls in
            let (outcome, elapsed) = await EngineThread.timed {
                try Blocking.run(step: "read", deadline: .milliseconds(100), margin: .patient) {
                    try await calls.accessibilityInfo(Self.read, deadline: .milliseconds(100))
                }
            }
            gate.open()
            #expect(elapsed < .patient)
            #expect(outcome.backendError?.kind == .deadline)
            #expect(outcome.backendError?.step == "read")
        }
    }

    /// The fake stands in for the gRPC calls: it answers from its queue in order and records each call.
    @Test func theFakeAnswersInOrderAndRecordsEachCall() async throws {
        let fake = FakeCompanionCalls([.json("[]"), .done, .orientation(.portrait), .done, .apps([]), .target(.init())])
        #expect(try await fake.accessibilityInfo(Self.read, deadline: .seconds(5)) == "[]")
        try await fake.hid(Self.tap, deadline: .seconds(6))
        #expect(try await fake.getOrientation(deadline: .seconds(5)) == .portrait)
        try await fake.setOrientation(.landscapeLeft, deadline: .seconds(5))
        #expect(try await fake.listApps(deadline: .seconds(5)).isEmpty)
        #expect(try await fake.describe(deadline: .seconds(5)) == Idb_TargetDescription())
        #expect(fake.calls == [
            .accessibilityInfo(Self.read), .hid(Self.tap), .getOrientation, .setOrientation(.landscapeLeft), .listApps,
            .describe,
        ])
        #expect(fake.deadlines == [.seconds(5), .seconds(6), .seconds(5), .seconds(5), .seconds(5), .seconds(5)])
        await #expect(throws: FakeCompanionCalls.Unanswered.self) { try await fake.hid([], deadline: .seconds(5)) }
        fake.queue(.json("[]"), .failure(RPCError(code: .unavailable, message: "gone")))
        await #expect(throws: FakeCompanionCalls.Unanswered.self) { try await fake.hid([], deadline: .seconds(5)) }
        await #expect(throws: RPCError.self) { try await fake.listApps(deadline: .seconds(5)) }
    }
}

/// idb's CompanionService, served in this process: a fixed answer for each method, and a record of what each got.
private struct InProcessCompanion: RegistrableRPCService {
    let reads = Shared<[Idb_AccessibilityInfoRequest]>([])
    let hidStreams = Shared<[[Idb_HIDEvent]]>([])
    let orientationsSet = Shared<[Idb_HIDEvent.HIDOrientationType]>([])
    /// When given, a read is answered only once it opens.
    var readGate: Gate?

    func registerMethods<Transport: ServerTransport>(with router: inout RPCRouter<Transport>) {
        let (reads, hidStreams, orientationsSet, readGate) = (reads, hidStreams, orientationsSet, readGate)
        let method = Idb_CompanionService.Method.self
        Self.unary(&router, method.accessibility_info.descriptor) { (request: Idb_AccessibilityInfoRequest) in
            reads.change { $0.append(request) }
            await readGate?.wait()
            return Idb_AccessibilityInfoResponse.with { $0.json = "[]" }
        }
        Self.unary(&router, method.get_orientation.descriptor) { (_: Idb_GetOrientationRequest) in
            Idb_GetOrientationResponse.with { $0.orientation = .landscapeLeft }
        }
        Self.unary(&router, method.set_orientation.descriptor) { (request: Idb_SetOrientationRequest) in
            orientationsSet.change { $0.append(request.orientation) }
            return Idb_SetOrientationResponse()
        }
        Self.unary(&router, method.list_apps.descriptor) { (_: Idb_ListAppsRequest) in
            Idb_ListAppsResponse.with { $0.apps = [.with { $0.bundleID = "com.example.Sample" }] }
        }
        Self.unary(&router, method.describe.descriptor) { (_: Idb_TargetDescriptionRequest) in
            Idb_TargetDescriptionResponse.with { $0.targetDescription.udid = "0F6D1A52-9C3B-4E7A-8D21-5B4C3A2E1F90" }
        }
        Self.unary(&router, method.hinge_angle.descriptor) { (_: Idb_HingeAngleRequest) in
            Idb_HingeAngleResponse.with { $0.angle = 92.6 }
        }
        // As idb's companion does, the events are taken until the stream ends, and only then answered.
        router.registerHandler(forMethod: method.hid.descriptor,
                               deserializer: ProtobufDeserializer<Idb_HIDEvent>(),
                               serializer: ProtobufSerializer<Idb_HIDResponse>()) { request, _ in
            var events: [Idb_HIDEvent] = []
            for try await event in request.messages { events.append(event) }
            hidStreams.change { [events] in $0.append(events) }
            return StreamingServerResponse(single: ServerResponse(message: Idb_HIDResponse()))
        }
    }

    /// Serves this companion while `body` makes calls over a client connected to it.
    func serve(_ body: (any CompanionCalls) async throws -> Void) async throws {
        let transport = InProcessTransport()
        try await withGRPCServer(transport: transport.server, services: [self]) { _ in
            try await withGRPCClient(transport: transport.client) { client in
                try await body(GRPCCompanionCalls(client: client))
            }
        }
    }

    private static func unary<Transport: ServerTransport, Input: SwiftProtobuf.Message, Output: SwiftProtobuf.Message>(
        _ router: inout RPCRouter<Transport>, _ method: MethodDescriptor,
        answer: @escaping @Sendable (Input) async throws -> Output
    ) {
        router.registerHandler(forMethod: method, deserializer: ProtobufDeserializer<Input>(),
                               serializer: ProtobufSerializer<Output>()) { request, _ in
            let request = try await ServerRequest(stream: request)
            return StreamingServerResponse(single: ServerResponse(message: try await answer(request.message)))
        }
    }
}
