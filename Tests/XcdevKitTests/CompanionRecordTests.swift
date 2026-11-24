import Darwin
import Foundation
import Testing
@testable import XcdevKit

@Suite struct CompanionRecordTests {
    @Test func theVersionComesFromTheCellarPath() {
        #expect(CompanionRecord.version(ofExecutable: "/opt/homebrew/Cellar/idb-companion/1.7.8/bin/idb_companion")
            == "1.7.8")
        #expect(CompanionRecord.version(ofExecutable: "/usr/local/bin/idb_companion") == nil)
        #expect(CompanionRecord.version(ofExecutable: "/opt/homebrew/Cellar/other/2.0/bin/x") == nil)
    }

    @Test func theExecutableIsFoundOnPathThenInTheHomebrewFolders() {
        let present: Set<String> = ["/opt/homebrew/bin/idb_companion", "/usr/local/bin/idb_companion",
                                    "/custom/idb_companion",
                                   ]
        #expect(CompanionRecord.executable(environment: ["PATH": "/x:/custom"], exists: present.contains)
            == "/custom/idb_companion")
        #expect(CompanionRecord.executable(environment: ["PATH": "/x"], exists: present.contains)
            == "/opt/homebrew/bin/idb_companion")
        #expect(CompanionRecord.executable(environment: [:], exists: { $0 == "/usr/local/bin/idb_companion" })
            == "/usr/local/bin/idb_companion")
        #expect(CompanionRecord.executable(environment: ["PATH": "/x"], exists: { _ in false }) == nil)
    }

    @Test func aRecordWithoutSpringBoardsPidStillDecodes() throws {
        let record = CompanionRecord(pid: 1, startTime: 2, executable: "/x/idb_companion", version: "1.7.8",
                                     socket: "/t/s.sock", bootedAt: 3, startedAt: Date(timeIntervalSince1970: 4),
                                     replyChecked: true, springBoardPid: 9)
        let encoded = try JSONCoding.encoder(pretty: false).encode(record)
        #expect(try JSONCoding.decoder.decode(CompanionRecord.self, from: encoded) == record)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["springBoardPid"] = nil
        let old = try JSONCoding.decoder.decode(CompanionRecord.self,
                                                from: JSONSerialization.data(withJSONObject: object))
        #expect(old.springBoardPid == nil)
        #expect(old.developerDir == nil)
        object["developerDir"] = "/Applications/Xcode.app/Contents/Developer"
        let pinned = try JSONCoding.decoder.decode(CompanionRecord.self,
                                                   from: JSONSerialization.data(withJSONObject: object))
        #expect(pinned.developerDir == "/Applications/Xcode.app/Contents/Developer")
        #expect(old.pid == 1)
    }

    @Test func aSocketThatListensAcceptsAndOneThatDoesNotDoesNot() {
        let path = "/tmp/xcd-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(path) }
        #expect(!CompanionRecord.accepts(socket: path))
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bound == 0)
        #expect(listen(listener, 4) == 0)
        #expect(CompanionRecord.accepts(socket: path))
    }
}
