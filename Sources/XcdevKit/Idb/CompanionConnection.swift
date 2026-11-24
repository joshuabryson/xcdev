import GRPCCore
import GRPCNIOTransportHTTP2

/// idb's companion over its Unix socket, for one request: one gRPC client, whose connections run in a task until
/// `close`. Each call first tries the socket. A companion that has gone would otherwise leave the call queued in the
/// client until its deadline, and a gone companion must read as lost, which is restarted, not as slow, which is not.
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

    /// The client, once the socket has taken a connection; `unavailable` otherwise, which reads as a lost connection.
    private func connected() throws -> GRPCCompanionCalls<HTTP2ClientTransport.Posix> {
        guard let calls, CompanionRecord.accepts(socket: socket) else {
            throw RPCError(code: .unavailable, message: "idb's companion is not taking connections at \(socket)")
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
}
