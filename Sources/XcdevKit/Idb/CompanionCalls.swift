import GRPCCore

/// The calls xcd makes to idb's companion, each given the time it may take.
protocol CompanionCalls: Sendable {
    /// The accessibility tree the request asks for, as the companion's JSON.
    func accessibilityInfo(_ request: Idb_AccessibilityInfoRequest, deadline: Duration) async throws -> String
    /// Sends the events in one stream; returns once the companion has performed them all.
    func hid(_ events: [Idb_HIDEvent], deadline: Duration) async throws
    func getOrientation(deadline: Duration) async throws -> Idb_GetOrientationResponse.Orientation
    func setOrientation(_ orientation: Idb_HIDEvent.HIDOrientationType, deadline: Duration) async throws
    func listApps(deadline: Duration) async throws -> [Idb_InstalledAppInfo]
    func describe(deadline: Duration) async throws -> Idb_TargetDescription
    /// The foldable's measured hinge angle in degrees, 0 closed to 180 flat.
    func hingeAngle(deadline: Duration) async throws -> Double
}

/// `CompanionCalls` over a gRPC client connected to the companion. Each call's deadline is its gRPC timeout.
struct GRPCCompanionCalls<Transport: ClientTransport>: CompanionCalls {
    private let client: Idb_CompanionService.Client<Transport>

    init(client: GRPCClient<Transport>) {
        self.client = Idb_CompanionService.Client(wrapping: client)
    }

    func accessibilityInfo(_ request: Idb_AccessibilityInfoRequest, deadline: Duration) async throws -> String {
        try await client.accessibility_info(request, options: Self.options(deadline)).json
    }

    /// Every event is written and the stream ended before the reply is awaited: the companion answers only once the
    /// stream has ended and its events are done.
    func hid(_ events: [Idb_HIDEvent], deadline: Duration) async throws {
        _ = try await client.hid(options: Self.options(deadline), requestProducer: { writer in
            try await writer.write(contentsOf: events)
        })
    }

    func getOrientation(deadline: Duration) async throws -> Idb_GetOrientationResponse.Orientation {
        try await client.get_orientation(Idb_GetOrientationRequest(), options: Self.options(deadline)).orientation
    }

    func setOrientation(_ orientation: Idb_HIDEvent.HIDOrientationType, deadline: Duration) async throws {
        let request = Idb_SetOrientationRequest.with { $0.orientation = orientation }
        _ = try await client.set_orientation(request, options: Self.options(deadline))
    }

    func listApps(deadline: Duration) async throws -> [Idb_InstalledAppInfo] {
        try await client.list_apps(Idb_ListAppsRequest(), options: Self.options(deadline)).apps
    }

    func describe(deadline: Duration) async throws -> Idb_TargetDescription {
        try await client.describe(Idb_TargetDescriptionRequest(), options: Self.options(deadline)).targetDescription
    }

    func hingeAngle(deadline: Duration) async throws -> Double {
        try await client.hinge_angle(Idb_HingeAngleRequest(), options: Self.options(deadline)).angle
    }

    private static func options(_ deadline: Duration) -> CallOptions {
        var options = CallOptions.defaults
        options.timeout = deadline
        return options
    }
}
