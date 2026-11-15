import Darwin
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The sim agent over a real Unix socket in a temporary folder, with a stand-in for the engine, a clock the test moves,
/// and a clone whose booted state the test sets. The agent checks them every 10 ms.
@Suite struct SimAgentTests {
    /// A real udid's length, so the socket's path is longer than `sun_path`'s 104 bytes, as under
    /// `~/Library/Application Support`.
    static let udid = "0F6D1A52-9C3B-4E7A-8D21-5B4C3A2E1F90"
    static let mine = SimAgentRecord(pid: getpid(), startTime: 7, fingerprint: "fp", developerDir: "/X")

    let home = NSTemporaryDirectory() + "sim-agent-\(UUID().uuidString)"
    let clock = Shared(0.0)
    let booted = Shared(true)
    let broken = Shared(false)
    var files: DeviceFiles { DeviceFiles(udid: Self.udid, globalPaths: GlobalPaths(base: home)) }

    /// An agent running on a thread of its own.
    struct Running {
        let code: Shared<Int32?>
        let ended: DispatchSemaphore

        /// Its exit code once it has ended, waiting up to `seconds`; nil while it runs.
        func exitCode(within seconds: Double = 1) -> Int32? {
            guard ended.wait(timeout: .now() + seconds) == .success else { return nil }
            ended.signal()
            return code.value
        }
    }

    struct NeverReady: Error {}

    /// Starts an agent and returns once its record is on disk, which it writes once its socket listens. `onEnd` runs
    /// once the agent has ended, as its process would exit.
    func start(record: SimAgentRecord = mine, watchInterval: Double = 0.01,
               handle: @escaping @Sendable (String, Data) -> Data = { _, _ in Data("{}".utf8) },
               onEnd: @escaping @Sendable () -> Void = {}) throws -> Running {
        let (files, clock, booted, broken) = (files, clock, booted, broken)
        let running = Running(code: Shared(nil), ended: DispatchSemaphore(value: 0))
        Thread {
            let agent = SimAgent(files: files, record: record, handle: handle, isBooted: { booted.value },
                                 isBroken: { broken.value }, now: { clock.value }, watchInterval: watchInterval)
            running.code.set(agent.run())
            onEnd()
            running.ended.signal()
        }.start()
        for _ in 0..<500 where !Disk.exists(files.driverRecord) { usleep(2_000) }
        guard Disk.exists(files.driverRecord) else { throw NeverReady() }
        return running
    }

    /// A connection to the agent with one request written to it.
    func open(_ path: String, _ body: Data = Data()) throws -> Int32 {
        let connection = try AgentSocket.connect(to: files.driverSocket, within: 1)
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let line = try JSONEncoder().encode(AgentEnvelope(path: path, body: body)) + Data("\n".utf8)
        #expect(AgentSocket.write(line, to: connection))
        return connection
    }

    /// Everything the agent writes before it closes the connection.
    func readAll(_ connection: Int32) -> String {
        var bytes: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while case let count = read(connection, &chunk, chunk.count), count > 0 { bytes += chunk[..<count] }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// One request and the whole reply.
    func send(_ path: String, _ body: Data = Data()) throws -> String {
        let connection = try open(path, body)
        defer { close(connection) }
        return readAll(connection)
    }

    func mode(_ path: String) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
    }

    // MARK: - Requests

    @Test func anEnvelopeGoesToTheEngineAndItsReplyComesBack() throws {
        defer { Disk.remove(home) }
        let asked = Shared<[String]>([])
        let agent = try start { path, body in
            asked.change { $0.append(path + " " + String(decoding: body, as: UTF8.self)) }
            return Data(#"{"ok":true,"result":{"label":"Go"}}"#.utf8)
        }
        #expect(try send("/tap", Data(#"{"label":"Go"}"#.utf8)) == #"{"ok":true,"result":{"label":"Go"}}"# + "\n")
        #expect(asked.value == [#"/tap {"label":"Go"}"#])
        _ = try send("/exit")
        #expect(agent.exitCode() == 0)
    }

    @Test func aSecondRequestWhileOneRunsIsBusy() throws {
        defer { Disk.remove(home) }
        let (entered, release) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let agent = try start { _, _ in
            entered.signal()
            _ = release.wait(timeout: .now() + 2)
            return Data(#"{"first":true}"#.utf8)
        }
        let first = try open("/tree")
        defer { close(first) }
        #expect(entered.wait(timeout: .now() + 1) == .success)
        #expect(try send("/tap") == #"{"busy":true}"# + "\n")
        release.signal()
        #expect(readAll(first) == #"{"first":true}"# + "\n")    // the first is unaffected
        _ = try send("/exit")
        #expect(agent.exitCode() == 0)
    }

    @Test func aReplyIsOneLine() throws {
        defer { Disk.remove(home) }
        struct Shot: Codable, Equatable { let ok: Bool; let png: Data }
        let shot = Shot(ok: true, png: Data((0..<3_000).map { UInt8($0 % 256) }))
        let agent = try start { _, _ in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            return (try? encoder.encode(shot)) ?? Data()
        }
        let reply = try send("/screenshot")
        #expect(reply.hasSuffix("\n") && !reply.dropLast().contains("\n"))
        #expect(try JSONDecoder().decode(Shot.self, from: Data(reply.utf8)) == shot)
        _ = try send("/exit")
        #expect(agent.exitCode() == 0)
    }

    @Test func aLineThatIsNoEnvelopeIsABadRequest() throws {
        defer { Disk.remove(home) }
        let asked = Shared(0)
        let agent = try start { _, _ in
            asked.change { $0 += 1 }
            return Data()
        }
        let connection = AgentSocket.prepare(try AgentSocket.connect(to: files.driverSocket, within: 1),
                                             readLimit: 2, writeLimit: 2)
        defer { close(connection) }
        #expect(AgentSocket.write(Data("tap Go\n".utf8), to: connection))
        let reply = try JSONDecoder().decode(RunnerReply<HealthInfo>.self, from: Data(readAll(connection).utf8))
        #expect(reply.failure?.code == RunnerFailure.Code.badRequest && asked.value == 0)
        _ = try send("/exit")
        #expect(agent.exitCode() == 0)
    }

    // MARK: - How it ends

    @Test func anExitRequestEndsTheAgentAndRemovesItsFiles() throws {
        defer { Disk.remove(home) }
        let agent = try start()
        #expect(try send("/exit") == #"{"ok":true}"# + "\n")
        #expect(agent.exitCode() == 0)
        #expect(!Disk.exists(files.driverSocket) && !Disk.exists(files.driverRecord))
    }

    @Test func theAgentExitsWhenItsCloneIsNoLongerBooted() throws {
        defer { Disk.remove(home) }
        let asked = Shared(0)
        let agent = try start { _, _ in
            asked.change { $0 += 1 }
            return Data()
        }
        #expect(agent.exitCode(within: 0.05) == nil)
        booted.set(false)
        #expect(agent.exitCode() == 0)
        #expect(asked.value == 0 && !Disk.exists(files.driverRecord))
        #expect(throws: SimDriverError.self) { try AgentSocket.connect(to: files.driverSocket, within: 0.2) }
    }

    @Test func theAgentExitsAfterFifteenIdleMinutes() throws {
        defer { Disk.remove(home) }
        let agent = try start()
        clock.set(600)
        _ = try send("/health")     // a request starts the fifteen minutes again
        clock.set(1_500)
        #expect(agent.exitCode(within: 0.05) == nil)
        clock.set(1_500.5)
        #expect(agent.exitCode() == 0)
    }

    @Test func aNewerAgentsFilesAreLeftAlone() throws {
        defer { Disk.remove(home) }
        let agent = try start()
        let newer = SimAgentRecord(pid: 99_999, startTime: 8, fingerprint: "fp", developerDir: "/X")
        try SimAgents.save(newer, in: files)
        _ = try send("/exit")
        #expect(agent.exitCode() == 0)
        #expect(SimAgents.record(files) == newer && Disk.exists(files.driverSocket))
    }

    // MARK: - How its start is marked

    static func start(of record: SimAgentRecord, clean: Bool = false) -> AgentStart {
        AgentStart(pid: record.pid, startTime: record.startTime, startedAt: Date(timeIntervalSince1970: 0),
                   clean: clean)
    }

    /// Its clone not booted (its link broken too, as a shutdown breaks it), the idle limit, and `/exit` are clean ends:
    /// each marks the agent's own start clean, and no other.
    @Test func everyCleanEndMarksItsOwnStartClean() throws {
        defer { Disk.remove(home) }
        let other = AgentStart(pid: 1, startTime: 1, startedAt: Date(timeIntervalSince1970: 0), clean: false)
        let (booted, broken, clock) = (booted, broken, clock)
        let ends: [(String, () throws -> Void)] = [
            ("not booted", { booted.set(false); broken.set(true) }),
            ("idle", { clock.set(1_000) }),
            ("exit", { _ = try send("/exit") }),
        ]
        for (way, end) in ends {
            try SimAgents.withStarts(in: files) { $0 = [other, Self.start(of: Self.mine)] }
            booted.set(true)
            broken.set(false)
            clock.set(0)
            let agent = try start()
            try end()
            #expect(agent.exitCode() == 0, "\(way)")
            #expect(try SimAgents.withStarts(in: files) { $0 } == [other, Self.start(of: Self.mine, clean: true)],
                    "\(way)")
        }
    }

    @Test func aBrokenLinkToABootedCloneLeavesItsStartUnclean() throws {
        defer { Disk.remove(home) }
        try SimAgents.withStarts(in: files) { $0 = [Self.start(of: Self.mine)] }
        let agent = try start()
        broken.set(true)
        #expect(agent.exitCode() == 0)
        #expect(try SimAgents.withStarts(in: files) { $0 } == [Self.start(of: Self.mine)])
        #expect(!Disk.exists(files.driverRecord))
    }

    /// A command that finds the socket closed must find the mark too, so the mark comes before any thread is woken.
    @Test func aCleanEndIsMarkedBeforeTheSocketCloses() throws {
        defer { Disk.remove(home) }
        try Disk.makeFolder(files.folder)
        let listener = try AgentListener.open(at: files.driverSocket)
        defer {
            listener.closeSocket()
            listener.closePipe()
        }
        let (order, woken) = (Shared<[String]>([]), DispatchSemaphore(value: 0))
        let state = AgentState(listener: listener, lastRequest: 0, onCleanEnd: {
            usleep(20_000)
            order.change { $0.append("marked") }
        })
        Thread {
            _ = listener.next(readLimit: 1, writeLimit: 1)
            order.change { $0.append("woken") }
            woken.signal()
        }.start()
        state.end("asked to exit", clean: true)
        #expect(woken.wait(timeout: .now() + 1) == .success)
        #expect(order.value == ["marked", "woken"])
    }

    // MARK: - Its files

    @Test func itsRecordIsPrivateAndNamesItself() throws {
        defer { Disk.remove(home) }
        try Disk.makeFolder(files.folder)
        try Data("left by a killed agent".utf8).write(to: URL(fileURLWithPath: files.driverSocket))
        let agent = try start()
        #expect(files.driverSocket.utf8.count > 104)
        let data = try Data(contentsOf: URL(fileURLWithPath: files.driverRecord))
        #expect(try JSONDecoder().decode(SimAgentRecord.self, from: data) == Self.mine)
        #expect(try mode(files.driverRecord) == 0o600)
        #expect(try mode(files.driverSocket) == 0o600)
        #expect((try FileManager.default.attributesOfItem(atPath: files.driverSocket)[.type] as? FileAttributeType)
            == .typeSocket)
        _ = try send("/exit")
        #expect(agent.exitCode() == 0)
    }

    @Test func aSocketPathTooLongForMacOSIsRefusedByName() {
        let path = "/" + String(repeating: "d", count: 250) + "/driver.sock"
        #expect(throws: SimDriverError(step: "socket", detail: "\(path) is 263 bytes; a socket's path can have 252"))
        {
            _ = try AgentSocket.listen(at: path)
        }
    }
}

// MARK: - The client side

extension SimAgentTests {
    @Test func aLiveAgentRunsWithItsMarkerAndFingerprintAndAccepts() throws {
        defer { Disk.remove(home) }
        let detached = FakeDetachedProcesses()
        let record = SimAgentRecord(pid: 4_242, startTime: 7, fingerprint: "fp", developerDir: "/X")
        #expect(!SimAgents.live(files, fingerprint: "fp", inspector: detached.inspector))
        let agent = try start(record: record)
        #expect(!SimAgents.live(files, fingerprint: "fp", inspector: detached.inspector))
        detached.adopt(ProcessIdentity(pid: 4_242, startTime: 7, arguments: ["xcd", "sleep"]))
        #expect(!SimAgents.live(files, fingerprint: "fp", inspector: detached.inspector))   // a reused pid
        detached.adopt(ProcessIdentity(pid: 4_242, startTime: 7, arguments: ["xcd", SimAgents.marker, Self.udid]))
        #expect(SimAgents.live(files, fingerprint: "fp", inspector: detached.inspector))
        #expect(!SimAgents.live(files, fingerprint: "another xcd", inspector: detached.inspector))
        _ = try send("/exit")
        #expect(agent.exitCode() == 0)
        try SimAgents.save(record, in: files)      // a record whose socket is gone
        #expect(!SimAgents.live(files, fingerprint: "fp", inspector: detached.inspector))
    }

    @Test func theFingerprintChangesWithTheBinaryOrTheXcode() throws {
        defer { Disk.remove(home) }
        try Disk.makeFolder(home)
        let binary = home + "/xcd"
        try Data("one".utf8).write(to: URL(fileURLWithPath: binary))
        let first = SimAgents.fingerprint(executable: binary, developerDir: "/A")
        #expect(SimAgents.fingerprint(executable: binary, developerDir: "/A") == first)
        #expect(SimAgents.fingerprint(executable: binary, developerDir: "/B") != first)
        try Data("three".utf8).write(to: URL(fileURLWithPath: binary))
        let rebuilt = SimAgents.fingerprint(executable: binary, developerDir: "/A")
        #expect(rebuilt != first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)],
                                              ofItemAtPath: binary)
        #expect(SimAgents.fingerprint(executable: binary, developerDir: "/A") != rebuilt)
    }

    @Test func stoppingAnAgentEndsItAndRemovesItsFiles() async throws {
        defer { Disk.remove(home) }
        let detached = FakeDetachedProcesses()
        let paths = GlobalPaths(base: home)
        #expect(await SimAgents.stop(udid: Self.udid, globalPaths: paths, detached: detached, reason: .deliberate)
            == nil)
        let record = SimAgentRecord(pid: 4_242, startTime: 7, fingerprint: "fp", developerDir: "/X")
        try SimAgents.save(record, in: files)
        try Data().write(to: URL(fileURLWithPath: files.driverSocket))
        detached.adopt(ProcessIdentity(pid: 4_242, startTime: 7, arguments: ["xcd", SimAgents.marker, Self.udid]))
        #expect(await SimAgents.stop(udid: Self.udid, globalPaths: paths, detached: detached, reason: .deliberate)
            == "stopped the sim agent")
        #expect(detached.stops == [FakeDetachedProcesses.Stop(pid: 4_242, signal: SIGTERM)])
        #expect(!Disk.exists(files.driverRecord) && !Disk.exists(files.driverSocket))
        try SimAgents.save(record, in: files)
        #expect(await SimAgents.stop(udid: Self.udid, globalPaths: paths, detached: detached, reason: .deliberate)
            == "removed the stale sim agent record")
        #expect(!Disk.exists(files.driverRecord))
    }
}
