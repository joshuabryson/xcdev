import Darwin
import Foundation

/// Carries `ui` requests to a clone's sim agent: one `AgentEnvelope` line over its Unix socket, and one reply line
/// back. It connects through `AgentSocket`, whose addresses take the device folder's long paths.
public struct AgentTransport: RunnerTransport {
    /// Seconds the agent's socket gets to take the connection.
    static let connectLimit = 1.0
    /// Seconds the request gets to be written.
    static let writeLimit = 5.0
    /// The longest reply read: a whole tree, which a request line's limit would cut short.
    static let replyLimit = 64 << 20
    /// The agent's answer while it handles another request, without its newline.
    static let busyLine = SimAgent.busyReply.dropLast()

    public init() {
        // Stateless: each request makes its own connection.
    }

    /// Sends `path` and `body` (nil as an empty body) and reads the reply within `timeout`. A busy agent answers 409,
    /// as a busy runner does; any other line answers 200. Throws `RunnerUnreachable` when the connection fails, or
    /// closes without a line: the agent closes the requests it has not answered as it ends.
    public func send(to endpoint: RunnerEndpoint, path: String, body: Data?,
                     timeout: Duration) async throws -> (status: Int, body: Data) {
        guard let socket = endpoint.socket else { throw RunnerUnreachable(reason: "the endpoint has no agent socket") }
        let request = try JSONEncoder().encode(AgentEnvelope(path: path, body: body ?? Data())) + [0x0A]
        let readLimit = max(DurationText.seconds(timeout), 0.001)
        // A connection is taken at once, or refused at once, unless the agent has a backlog of connections it has not
        // accepted.
        let connection: Int32
        do {
            connection = try AgentSocket.connect(to: socket, within: Self.connectLimit)
        } catch {
            throw RunnerUnreachable(reason: "\(error)")
        }
        let line = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            // The read blocks for as long as the request runs, so it waits on a thread of its own: neither the threads
            // that run Swift tasks nor GCD's, which other blocked work can hold.
            Thread {
                continuation.resume(with: Result { try Self.exchange(request, on: connection, readLimit: readLimit) })
            }.start()
        }
        return line == Self.busyLine ? (409, Data()) : (200, line)
    }

    /// Writes `request` on `connection`, returns the agent's reply line, and closes the connection.
    static func exchange(_ request: Data, on connection: Int32, readLimit: Double) throws -> Data {
        defer { close(connection) }
        _ = AgentSocket.prepare(connection, readLimit: readLimit, writeLimit: writeLimit)
        guard AgentSocket.write(request, to: connection) else {
            throw RunnerUnreachable(reason: "the sim agent closed its socket before it took the request")
        }
        guard let line = AgentSocket.readLine(connection, limit: replyLimit) else {
            throw RunnerUnreachable(reason: "the sim agent closed its socket without a reply, or sent none within "
                                        + "\(readLimit) s")
        }
        return line
    }
}
