import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The agent's transport over real Unix sockets in a temporary folder, at paths longer than `sun_path`'s 104 bytes, as
/// under `~/Library/Application Support`.
@Suite struct AgentTransportTests {
    static let udid = "0F6D1A52-9C3B-4E7A-8D21-5B4C3A2E1F90"

    let home = NSTemporaryDirectory() + "agent-transport-\(UUID().uuidString)"
    var files: DeviceFiles { DeviceFiles(udid: Self.udid, globalPaths: GlobalPaths(base: home)) }
    var endpoint: RunnerEndpoint { RunnerEndpoint(socket: files.driverSocket) }

    /// A socket that reads one line from each connection and answers what `answer` returns for it; nil closes the
    /// connection without a reply.
    final class LineServer: Sendable {
        let lines = Shared<[Data]>([])
        private let listener: AgentListener
        private let done = DispatchSemaphore(value: 0)

        init(at path: String, answer: @escaping @Sendable (Data) -> Data?) throws {
            try Disk.makeFolder((path as NSString).deletingLastPathComponent)
            let listener = try AgentListener.open(at: path)
            self.listener = listener
            let (lines, done) = (lines, done)
            Thread {
                while let connection = listener.next(readLimit: 2, writeLimit: 2) {
                    let line = AgentSocket.readLine(connection) ?? Data()
                    lines.change { $0.append(line) }
                    if let reply = answer(line) { AgentSocket.write(reply, to: connection) }
                    close(connection)
                }
                done.signal()
            }.start()
        }

        func stop() {
            listener.wake()
            _ = done.wait(timeout: .now() + 1)
            listener.closeSocket()
            listener.closePipe()
        }
    }

    /// Whether `semaphore` is signalled within `seconds`. A plain function, so an async test can wait on a thread.
    static func signalled(_ semaphore: DispatchSemaphore, within seconds: Double = 5) -> Bool {
        semaphore.wait(timeout: .now() + seconds) == .success
    }

    @Test func transportRoundTripsAnEnvelopeOverASocket() async throws {
        defer { Disk.remove(home) }
        let reply = Data(#"{"ok":true,"result":{"label":"Go"}}"#.utf8 + [0x0A])
        let server = try LineServer(at: files.driverSocket) { _ in reply }
        defer { server.stop() }
        #expect(files.driverSocket.utf8.count > 104)
        let (status, body) = try await AgentTransport().send(to: endpoint, path: "/tap",
                                                             body: Data(#"{"label":"Go"}"#.utf8), timeout: .seconds(2))
        #expect(status == 200 && String(decoding: body, as: UTF8.self) == #"{"ok":true,"result":{"label":"Go"}}"#)
        let line = try #require(server.lines.value.first)
        #expect(try JSONDecoder().decode(AgentEnvelope.self, from: line)
                == AgentEnvelope(path: "/tap", body: Data(#"{"label":"Go"}"#.utf8)))
        // A GET's nil body goes as an empty one.
        _ = try await AgentTransport().send(to: endpoint, path: "/health", body: nil, timeout: .seconds(2))
        #expect(try JSONDecoder().decode(AgentEnvelope.self, from: server.lines.value[1])
                == AgentEnvelope(path: "/health", body: Data()))
    }

    /// The real agent, busy with one request, answers the next as busy: the runner's 409, and its error. The first
    /// request runs until the test lets it end, however long the test itself waits to be scheduled.
    @Test func aBusyAgentIsTheRunnersBusyError() async throws {
        defer { Disk.remove(home) }
        let (entered, release) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let record = SimAgentRecord(pid: getpid(), startTime: 7, fingerprint: "fp", developerDir: "/X")
        let ended = DispatchSemaphore(value: 0)
        let files = files
        Thread {
            let agent = SimAgent(files: files, record: record, handle: { _, _ in
                entered.signal()
                _ = release.wait(timeout: .now() + 30)
                return Data("{}".utf8)
            }, isBooted: { true }, now: { 0 }, watchInterval: 0.01)
            _ = agent.run()
            ended.signal()
        }.start()
        for _ in 0..<500 where !Disk.exists(files.driverRecord) { usleep(2_000) }
        let first = AgentSocket.prepare(try AgentSocket.connect(to: files.driverSocket, within: 1), readLimit: 5,
                                        writeLimit: 2)
        defer { close(first) }
        defer { release.signal() }
        AgentSocket.write(try JSONEncoder().encode(AgentEnvelope(path: "/tree", body: Data())) + [0x0A], to: first)
        #expect(Self.signalled(entered))

        let raw = try await AgentTransport().send(to: endpoint, path: "/tap", body: Data(), timeout: .seconds(2))
        #expect(raw.status == 409 && raw.body.isEmpty)
        let (endpoint, request) = (endpoint, TreeRequest(bundleId: "b", system: false, all: false))
        let error = await #expect(throws: XcdError.self) {
            let _: Result<TreeResult, RunnerFailure> = try await RunnerClient(transport: AgentTransport())
                .call(RunnerProtocol.treePath, request, to: endpoint, timeout: .seconds(2))
        }
        #expect(error?.code == .runnerFailed && error?.message == "another ui command is running in this worktree")

        release.signal()
        #expect(AgentSocket.readLine(first) == Data("{}".utf8))
        _ = try await AgentTransport().send(to: endpoint, path: SimAgent.exitPath, body: nil, timeout: .seconds(2))
        #expect(Self.signalled(ended))
    }

    /// The agent closes a queued request unanswered as it ends, so the caller starts a fresh one.
    @Test func aConnectionClosedWithoutAReplyIsUnreachable() async throws {
        defer { Disk.remove(home) }
        let server = try LineServer(at: files.driverSocket) { _ in nil }
        defer { server.stop() }
        let endpoint = endpoint
        await #expect(throws: RunnerUnreachable.self) {
            _ = try await AgentTransport().send(to: endpoint, path: "/tree", body: Data(), timeout: .seconds(2))
        }
        #expect(server.lines.value.count == 1)
    }

    @Test func aSocketThatTakesNoConnectionIsUnreachable() async throws {
        defer { Disk.remove(home) }
        let endpoint = endpoint
        await #expect(throws: RunnerUnreachable.self) {
            _ = try await AgentTransport().send(to: endpoint, path: "/tree", body: Data(), timeout: .seconds(2))
        }
        let runner = RunnerEndpoint(port: 51_234, token: "t")
        await #expect(throws: RunnerUnreachable.self) {
            _ = try await AgentTransport().send(to: runner, path: "/tree", body: Data(), timeout: .seconds(2))
        }
    }

    @Test func anAgentThatTakesTooLongToReplyIsUnreachable() async throws {
        defer { Disk.remove(home) }
        let server = try LineServer(at: files.driverSocket) { _ in
            usleep(300_000)
            return Data("{}\n".utf8)
        }
        defer { server.stop() }
        let endpoint = endpoint
        await #expect(throws: RunnerUnreachable.self) {
            _ = try await AgentTransport().send(to: endpoint, path: "/tree", body: Data(), timeout: .milliseconds(100))
        }
    }

    @Test func aSocketEndpointHasNoPortOrToken() {
        let endpoint = RunnerEndpoint(socket: "/s/driver.sock")
        #expect(endpoint.socket == "/s/driver.sock" && endpoint.port == 0 && endpoint.token.isEmpty)
        #expect(RunnerEndpoint(port: 1, token: "t").socket == nil)
        let session = RunnerSession(device: "iphone", udid: "U", port: 0, token: "", restarted: false,
                                    socket: "/s/driver.sock")
        #expect(session.endpoint == endpoint)
    }
}
