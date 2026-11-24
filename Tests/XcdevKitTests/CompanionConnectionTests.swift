import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The live client: one gRPC client over the companion's Unix socket. Nothing here starts a companion.
@Suite struct CompanionConnectionTests {
    /// A Unix socket bound at `path` that nobody listens on, so a connection to it is refused.
    static func boundWithoutListening(_ path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0, "bind \(path): errno \(errno)")
        return descriptor
    }

    /// A socket file that is not there, and one whose connection is refused, read as a lost companion at once: the
    /// call is not left waiting for its deadline, which would read as a slow one.
    @Test func aSocketNobodyListensOnIsUnreachableAtOnce() async throws {
        let folder = "/tmp/xcc-\(UUID().uuidString.prefix(8))"           // short: a socket path has 103 bytes
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let refusing = folder + "/refusing.sock"
        let descriptor = try Self.boundWithoutListening(refusing)
        defer { close(descriptor) }
        for socket in [folder + "/missing.sock", refusing] {
            let connection = CompanionConnection(socket: socket)
            let (outcome, elapsed) = await EngineThread.timed {
                try Blocking.run(step: "read", deadline: .patient, margin: .patient) {
                    try await connection.accessibilityInfo(IdbBackend.request(), deadline: .patient)
                }
            }
            connection.close()
            #expect(outcome.backendError?.kind == .unreachable, "\(socket)")
            #expect(outcome.backendError?.step == "read" && elapsed < .patient, "\(socket)")
        }
    }

    /// A read of a crowded screen is never refused for its size: the largest recorded is about 100 KB.
    @Test func repliesUpTo16MiBAreTaken() throws {
        #expect(CompanionConnection.replyLimit == 16 * 1024 * 1024)
        let transport = try CompanionConnection.transport(socket: "/tmp/xcd-idb-U.sock")
        let methods = [
            Idb_CompanionService.Method.accessibility_info.descriptor, Idb_CompanionService.Method.describe.descriptor,
        ]
        for method in methods {
            let limits = transport.config(forMethod: method)
            #expect(limits?.maxResponseMessageBytes == CompanionConnection.replyLimit, "\(method)")
            // grpc-swift's HTTP/2 transport caps a reply at the request limit, so that is raised too.
            #expect(limits?.maxRequestMessageBytes == CompanionConnection.replyLimit, "\(method)")
        }
    }
}
