import GRPCCore
import GRPCNIOTransportHTTP2

/// idb's companion over its Unix socket, for one request or for the requests of one batch: one gRPC client, whose
/// connections run in a task until `close`. A call to a socket that is missing, or that nobody listens on, ends at
/// once as `unavailable`, which reads as a lost companion, so it is restarted rather than waited for.
final class CompanionConnection: CompanionCalls {
    /// The largest reply taken: far above the largest read recorded (about 100 KB), so a read of a crowded screen never
    /// fails on its size.
    static let replyLimit = 16 << 20

    let socket: String
    private let client: GRPCClient<HTTP2ClientTransport.Posix>?
    private let calls: GRPCCompanionCalls<HTTP2ClientTransport.Posix>?

    init(socket: String) {
        self.socket = socket
        // The target is a Unix socket, which the transport always resolves; a failure leaves every call unreachable.
        guard let transport = try? Self.transport(socket: socket) else {
            client = nil
            calls = nil
            return
        }
        let client = GRPCClient(transport: transport)
        self.client = client
        calls = GRPCCompanionCalls(client: client)
        Task { try? await client.runConnections() }
    }

    /// The transport to the socket, which takes replies up to `replyLimit`. grpc-swift's HTTP/2 transport caps a reply
    /// at the request limit, so both limits are raised.
    static func transport(socket: String) throws -> HTTP2ClientTransport.Posix {
        let limits = MethodConfig(names: [MethodConfig.Name(service: "")], maxRequestMessageBytes: replyLimit,
                                  maxResponseMessageBytes: replyLimit)
        return try HTTP2ClientTransport.Posix(target: .unixDomainSocket(path: socket), transportSecurity: .plaintext,
                                              serviceConfig: ServiceConfig(methodConfig: [limits]))
    }

    /// Lets the calls in flight finish, then ends the client's connections.
    func close() { client?.beginGracefulShutdown() }

    /// The client; `unavailable`, which reads as a lost connection, when it could not be made.
    private func connected() throws -> GRPCCompanionCalls<HTTP2ClientTransport.Posix> {
        guard let calls else {
            throw RPCError(code: .unavailable, message: "no client could be made for idb's companion at \(socket)")
        }
        return calls
    }

    func accessibilityInfo(_ request: Idb_AccessibilityInfoRequest, deadline: Duration) async throws -> String {
        try await connected().accessibilityInfo(request, deadline: deadline)
    }

    func hid(_ events: [Idb_HIDEvent], deadline: Duration) async throws {
        try await connected().hid(events, deadline: deadline)
    }

    func getOrientation(deadline: Duration) async throws -> Idb_GetOrientationResponse.Orientation {
        try await connected().getOrientation(deadline: deadline)
    }

    func setOrientation(_ orientation: Idb_HIDEvent.HIDOrientationType, deadline: Duration) async throws {
        try await connected().setOrientation(orientation, deadline: deadline)
    }

    func listApps(deadline: Duration) async throws -> [Idb_InstalledAppInfo] {
        try await connected().listApps(deadline: deadline)
    }

    func describe(deadline: Duration) async throws -> Idb_TargetDescription {
        try await connected().describe(deadline: deadline)
    }

    func hingeAngle(deadline: Duration) async throws -> Double {
        try await connected().hingeAngle(deadline: deadline)
    }
}
