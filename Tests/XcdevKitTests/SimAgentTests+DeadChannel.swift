import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension SimAgentTests {
    /// An agent whose link to the clone dies during a request sends no reply: the client sees its connection end,
    /// which its command takes as an agent that stopped answering and retries once on a fresh agent. The dead agent
    /// leaves its start unclean and no files.
    @Test func aRequestThatKillsTheChannelGetsNoReplyAndEndsTheAgent() throws {
        defer { Disk.remove(home) }
        let broken = broken
        let agent = try start { _, _ in
            broken.set(true)
            return Data(#"{"ok":true}"#.utf8)
        }
        #expect(try send("/tap") == "")
        #expect(agent.exitCode() == 0)
        #expect(try SimAgents.withStarts(in: files) { $0 }.isEmpty)   // nothing marked it clean
        #expect(!Disk.exists(files.driverRecord) && !Disk.exists(files.driverSocket))
    }
}
