import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The companion supervisor over fake detached processes. A companion's socket is "listening" when the test's set
/// holds its path, which a started companion joins unless the test says it never answers. The clock moves only when
/// the supervisor sleeps.
@Suite struct CompanionSupervisorTests {
    static let udid = "0F6D1A52-9C3B-4E7A-8D21-5B4C3A2E1F90"
    static let other = "7B1E4C20-33AA-4F0B-9E55-0C1D2E3F4A5B"
    static let started = Date(timeIntervalSince1970: 1_791_100_000)
    static let developerDir = "/Applications/Xcode.app/Contents/Developer"
    static let launchctl = "PID\tStatus\tLabel\n-\t0\tcom.apple.cfprefsd.xpc.daemon\n"
        + "612\t0\tcom.apple.SpringBoard\n640\t0\tcom.apple.backboardd\n"

    struct Setup {
        let supervisor: CompanionSupervisor
        let detached: FakeDetachedProcesses
        let runner: FakeProcessRunner
        let paths: GlobalPaths
        let root: String
        let tempFolder: String
        let elapsed: Shared<Duration>
        let sleeps: Shared<[Duration]>
        let listening: Shared<Set<String>>

        func files(_ udid: String = CompanionSupervisorTests.udid) -> DeviceFiles {
            DeviceFiles(udid: udid, globalPaths: paths)
        }

        func socket(_ udid: String = CompanionSupervisorTests.udid) -> String { tempFolder + "xcd-idb-\(udid).sock" }

        func target(_ udid: String = CompanionSupervisorTests.udid, device: String = "iphone") -> CompanionTarget {
            CompanionTarget(udid: udid, device: device, paths: WorktreePaths(root: root + "/wt"),
                            developerDir: CompanionSupervisorTests.developerDir)
        }

        /// Moves the clock on, as time passing between commands.
        func advance(_ seconds: Int) { elapsed.change { $0 += .seconds(seconds) } }
    }

    /// `neverAccepts` makes a started companion's socket stay closed; `installed` says whether `idb_companion` exists.
    func setup(neverAccepts: Bool = false, installed: Bool = true, tempFolder: String? = nil,
               onStart: (@Sendable (Invocation, String) throws -> Void)? = nil,
               onStop: @escaping @Sendable (FakeDetachedProcesses.Stop) -> Void = { _ in },
               processList: String = "") -> Setup {
        let root = "/tmp/xcc-\(UUID().uuidString.prefix(8))"             // short: a socket path has 103 bytes
        let folder = tempFolder ?? root + "/t/"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let listening = Shared(Set<String>())
        let fake = FakeDetachedProcesses(onStart: { invocation, log in
            try onStart?(invocation, log)
            guard !neverAccepts, let index = invocation.arguments.firstIndex(of: "--grpc-domain-sock") else { return }
            let socket = invocation.arguments[index + 1]
            listening.change { $0.insert(socket) }
        }, onStop: onStop)
        let runner = FakeProcessRunner()
        runner.stub(["ps"], stdout: processList)
        runner.stub(["xcrun", "simctl", "spawn"], stdout: Self.launchctl)
        let paths = GlobalPaths(base: root + "/home")
        let (elapsed, sleeps) = (Shared(Duration.zero), Shared<[Duration]>([]))
        let binary = "/opt/test/bin/idb_companion"
        let supervisor = CompanionSupervisor(
            detached: fake, runner: runner, globalPaths: paths, environment: ["PATH": "/opt/test/bin"],
            tempFolder: { folder }, accepts: { listening.value.contains($0) },
            now: { Self.started.addingTimeInterval(DurationText.seconds(elapsed.value)) },
            sleep: { duration in
                sleeps.change { $0.append(duration) }
                elapsed.change { $0 += duration }
            },
            isExecutable: { installed && $0 == binary })
        return Setup(supervisor: supervisor, detached: fake, runner: runner, paths: paths, root: root,
                     tempFolder: folder, elapsed: elapsed, sleeps: sleeps, listening: listening)
    }

    func remove(_ fake: Setup) { try? FileManager.default.removeItem(atPath: fake.root) }

    /// A record for a process the fake runs with `arguments`, and a listening socket, as another xcd left them.
    func place(_ fake: Setup, pid: Int32, arguments: [String], udid: String = udid) throws {
        let record = CompanionRecord(pid: pid, startTime: 9, executable: "/opt/test/bin/idb_companion", version: nil,
                                     socket: fake.socket(udid), bootedAt: 1, startedAt: Self.started,
                                     replyChecked: false, springBoardPid: nil)
        try Disk.makeFolder(fake.files(udid).folder)
        let data = try JSONCoding.encoder(pretty: true).encode(record)
        try data.write(to: URL(fileURLWithPath: fake.files(udid).companionRecord))
        fake.detached.adopt(ProcessIdentity(pid: pid, startTime: 9, arguments: arguments))
        fake.listening.change { $0.insert(fake.socket(udid)) }
    }

    // MARK: - Reuse

    @Test func aLiveRecordIsReusedWithoutStarting() async throws {
        let fake = setup()
        defer { remove(fake) }
        #expect(fake.supervisor.live(udid: Self.udid) == nil)
        let first = try await fake.supervisor.companion(for: fake.target())
        #expect(fake.supervisor.live(udid: Self.udid) == first)
        let second = try await fake.supervisor.companion(for: fake.target())
        #expect(second == first)
        #expect(fake.detached.starts.count == 1)
    }

    @Test func aRecordWhosePidIsNoLongerACompanionIsReplaced() async throws {
        let fake = setup()
        defer { remove(fake) }
        try place(fake, pid: 4_242, arguments: ["/usr/bin/vim", "notes.txt"])
        #expect(fake.supervisor.live(udid: Self.udid) == nil)
        let record = try await fake.supervisor.companion(for: fake.target())
        #expect(record.pid != 4_242)
        #expect(fake.detached.starts.count == 1)
    }

    @Test func aReusedPidIsNeverStopped() async throws {
        let fake = setup()
        defer { remove(fake) }
        try place(fake, pid: 4_242, arguments: ["/usr/bin/vim", "notes.txt"])
        _ = try await fake.supervisor.companion(for: fake.target())
        #expect(!fake.detached.stops.contains { $0.pid == 4_242 })
        #expect(fake.detached.inspector.identity(of: 4_242) != nil)       // still running
        #expect(await fake.supervisor.stop(udid: Self.udid) == "stopped idb's companion")
        #expect(fake.detached.inspector.identity(of: 4_242) != nil)
    }

    @Test func aStopLeavesAReusedPidAlone() async throws {
        let fake = setup()
        defer { remove(fake) }
        try place(fake, pid: 4_242, arguments: ["/usr/bin/vim", "notes.txt"])
        #expect(await fake.supervisor.stop(udid: Self.udid) == "removed the stale companion record")
        #expect(fake.detached.stops.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fake.files().companionRecord))
    }

    @Test func aPidWithAnotherStartTimeIsNotThatCompanion() async throws {
        let fake = setup()
        defer { remove(fake) }
        try place(fake, pid: 4_242, arguments: ["/opt/test/bin/idb_companion", "--udid", Self.udid])
        // The pid now belongs to a newer process with the same arguments.
        fake.detached.adopt(ProcessIdentity(pid: 4_242, startTime: 10,
                                            arguments: ["/opt/test/bin/idb_companion", "--udid", Self.udid]))
        #expect(fake.supervisor.live(udid: Self.udid) == nil)
        #expect(await fake.supervisor.stop(udid: Self.udid) == "removed the stale companion record")
        #expect(fake.detached.stops.isEmpty)
    }

    @Test func aNewerRecordIsKeptWhenAnOldCompanionIsStopped() async throws {
        let recordFile = Shared("")
        let fake = setup(onStop: { _ in
            // Another command wrote a newer record while the old companion was ending.
            let newer = CompanionRecord(pid: 4_242, startTime: 77, executable: "x", version: nil, socket: "/tmp/x",
                                        bootedAt: 1, startedAt: Self.started, replyChecked: false)
            try? JSONCoding.encoder(pretty: false).encode(newer).write(to: URL(fileURLWithPath: recordFile.value))
        })
        defer { remove(fake) }
        recordFile.set(fake.files().companionRecord)
        try place(fake, pid: 4_242, arguments: ["/opt/test/bin/idb_companion", "--udid", Self.udid])
        #expect(await fake.supervisor.stop(udid: Self.udid) == "stopped idb's companion")
        let kept = try #require(fake.supervisor.record(udid: Self.udid))
        #expect(kept.startTime == 77)
    }

    @Test func aCompanionStartedByAnotherIsLeftAlone() async throws {
        let fake = setup()
        defer { remove(fake) }
        fake.detached.adopt(ProcessIdentity(pid: 5_151, startTime: 3,
                                            arguments: ["/opt/test/bin/idb_companion", "--udid", Self.udid]))
        #expect(await fake.supervisor.stop(udid: Self.udid) == nil)
        #expect(fake.detached.stops.isEmpty)
        #expect(fake.detached.inspector.identity(of: 5_151) != nil)
        #expect(fake.supervisor.live(udid: Self.udid) == nil)
    }

    // MARK: - Starting

    @Test func aStaleSocketIsRemovedBeforeTheStart() async throws {
        let existedAtStart = Shared(true)
        let socketPath = Shared("")
        let fake = setup(onStart: { _, _ in
            existedAtStart.set(FileManager.default.fileExists(atPath: socketPath.value))
        })
        defer { remove(fake) }
        socketPath.set(fake.socket())
        #expect(FileManager.default.createFile(atPath: fake.socket(), contents: Data()))
        _ = try await fake.supervisor.companion(for: fake.target())
        #expect(existedAtStart.value == false)
    }

    @Test func theStartCommandIsExact() async throws {
        let fake = setup()
        defer { remove(fake) }
        let record = try await fake.supervisor.companion(for: fake.target())
        let start = try #require(fake.detached.starts.first)
        #expect(start.invocation.executable == "/opt/test/bin/idb_companion")
        #expect(start.invocation.arguments == [
            "--udid", Self.udid, "--grpc-domain-sock", fake.socket(), "--terminate-offline", "true",
            "--idle-shutdown-time", "900", "--log-file-path", fake.files().companionLog, "--log-level", "info",
        ])
        #expect(start.invocation.environment == ["DEVELOPER_DIR": Self.developerDir])
        #expect(start.log == fake.files().companionLog)
        #expect(record.socket == fake.socket())
        #expect(record.pid == start.identity.pid)
        #expect(record.startTime == start.identity.startTime)
        #expect(record.replyChecked == false)
        #expect(record.startedAt == Self.started)
    }

    @Test func aCompanionThatNeverAcceptsIsRunnerFailed() async throws {
        let fake = setup(neverAccepts: true)
        defer { remove(fake) }
        let error = await #expect(throws: XcdError.self) { try await fake.supervisor.companion(for: fake.target()) }
        #expect(error?.code == .runnerFailed)
        #expect(error?.message.contains("did not start within") == true)
        #expect(error?.next == "run `xcd ui stop`, then retry")
        #expect(error?.details == ["log: \(fake.files().companionLog)"])
        let pid = try #require(fake.detached.starts.first?.identity.pid)
        #expect(fake.detached.stops.contains(.init(pid: pid, signal: SIGTERM)))
        #expect(fake.sleeps.value.reduce(.zero, +) >= .seconds(10))
        #expect(fake.sleeps.value.allSatisfy { $0 == .milliseconds(50) })
        #expect(fake.supervisor.live(udid: Self.udid) == nil)
    }

    /// A companion that cannot be launched at all is `runner_failed`, with the launcher's words and a step to take;
    /// one that ended as it started keeps the launcher's own step, which names the log.
    @Test func aLaunchFailureSaysWhatToDo() async throws {
        let binary = "/opt/test/bin/idb_companion"
        let fake = setup(onStart: { invocation, _ in
            throw XcdError(.subprocessFailed, "could not launch \(invocation.executable): Bad CPU type in executable",
                           details: ["command: \(invocation.commandLine)"])
        })
        defer { remove(fake) }
        let error = await #expect(throws: XcdError.self) { try await fake.supervisor.companion(for: fake.target()) }
        #expect(error?.code == .runnerFailed && error?.message == "idb's companion for iphone could not start: "
                + "could not launch \(binary): Bad CPU type in executable")
        #expect(error?.next == "check that `\(binary) --version` runs; if it does not, ask the user to reinstall "
                + "idb's companion (`brew reinstall meta/fb/idb-companion`), then retry")
        #expect(error?.details.first?.hasPrefix("command: ") == true
                && error?.details.first?.contains("--udid \(Self.udid)") == true)
        #expect(error?.details.last == "log: \(fake.files().companionLog)")
        #expect(fake.detached.starts.isEmpty && fake.supervisor.record(udid: Self.udid) == nil)

        let ended = setup(onStart: { _, log in
            throw XcdError(.subprocessFailed, "`\(binary) --udid U` exited as soon as it started",
                           next: "read its output in \(log)")
        })
        defer { remove(ended) }
        let quick = await #expect(throws: XcdError.self) { try await ended.supervisor.companion(for: ended.target()) }
        #expect(quick?.code == .runnerFailed && quick?.next == "read its output in \(ended.files().companionLog)")
    }

    @Test func aMissingCompanionIsToolMissingWithTheInstallLines() async throws {
        let fake = setup(installed: false)
        defer { remove(fake) }
        let error = await #expect(throws: XcdError.self) { try await fake.supervisor.companion(for: fake.target()) }
        #expect(error?.code == .toolMissing)
        #expect(error?.details == ["brew tap meta/fb", "brew trust meta/fb", "brew install meta/fb/idb-companion"])
        #expect(error?.next != nil)
        #expect(fake.detached.starts.isEmpty)
    }

    @Test func aSocketPathOf104BytesIsRefused() async throws {
        let folder = "/" + String(repeating: "a", count: 58) + "/"            // 60 bytes: a 109-byte path
        #expect(folder.utf8.count == 60)
        let fake = setup(tempFolder: folder)
        defer { remove(fake) }
        let error = await #expect(throws: XcdError.self) { try await fake.supervisor.companion(for: fake.target()) }
        #expect(error?.code == .runnerFailed)
        #expect(error?.message.contains(folder + "xcd-idb-\(Self.udid).sock") == true)
        #expect(error?.next == "report this: xcd needs a per-user temporary folder path under 55 bytes")
        #expect(fake.detached.starts.isEmpty)

        let fits = "/" + String(repeating: "a", count: 47) + "/"               // 49 bytes: 98
        #expect(try CompanionRecord.socketPath(udid: Self.udid, tempFolder: fits).utf8.count == 98)
        let exact = "/" + String(repeating: "a", count: 53) + "/"              // 55 bytes: 104
        #expect(throws: XcdError.self) { try CompanionRecord.socketPath(udid: Self.udid, tempFolder: exact) }
        let last = "/" + String(repeating: "a", count: 52) + "/"               // 54 bytes: 103
        #expect(try CompanionRecord.socketPath(udid: Self.udid, tempFolder: last).utf8.count == 103)
    }

    @Test func twoClonesGetTwoSocketsAndRecords() async throws {
        let fake = setup()
        defer { remove(fake) }
        let first = try await fake.supervisor.companion(for: fake.target())
        let second = try await fake.supervisor.companion(for: fake.target(Self.other, device: "ipad"))
        #expect(first.socket != second.socket)
        #expect(first.pid != second.pid)
        #expect(FileManager.default.fileExists(atPath: fake.files().companionRecord))
        #expect(FileManager.default.fileExists(atPath: fake.files(Self.other).companionRecord))
        #expect(await fake.supervisor.stop(udid: Self.udid) == "stopped idb's companion")
        #expect(fake.supervisor.live(udid: Self.other) == second)
        #expect(fake.supervisor.live(udid: Self.udid) == nil)
    }

}
