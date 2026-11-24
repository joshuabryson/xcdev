import Darwin
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension IdbIntegrationTests {
    /// One key round trip from xcd's own client, through `IdbBackend` and idb's companion: a letter and a shifted
    /// letter typed into the fixture's name field read back as "aB", and Command-A then Delete leave it empty. The
    /// companion is started here, as xcd starts it, on the test's own clone.
    @Test(.timeLimit(.minutes(60))) func aLetterAShiftedLetterAndCommandAReachTheField() async throws {
        let project = try keysProject()
        try await withCleanup(project) { _ in
            try await keysXcd(["run"], project, launchArguments: ["-probeScreens"], timeout: .seconds(1800))
            let context = try await keysXcd(["context"], project, json: false)
            let udid = try #require(context.split(separator: "\n").first { $0.hasPrefix("XCD_UDID=") }?
                .dropFirst("XCD_UDID=".count), "xcd context named no clone: \(context)")
            try await withCompanion(udid: String(udid), project) { calls in
                let outcome = await EngineThread.run { Result { try Self.typeAndClear(calls) } }
                let (typed, cleared) = try outcome.get()
                #expect(typed == "aB", "the name field read \(typed ?? "nothing") after typing aB")
                #expect((cleared ?? "").isEmpty, "the name field read \(cleared ?? "") after Command-A and Delete")
            }
        }
    }

    /// On the engine's thread: shows the Controls tab, focuses the name field, types "aB", reads the field, then
    /// selects all, deletes, and reads it again. Returns the two values read. It runs outside the test's task, so it
    /// throws errors rather than recording issues.
    private static func typeAndClear(_ calls: any CompanionCalls) throws -> (typed: String?, cleared: String?) {
        let backend = IdbBackend(calls: calls, replyChecked: false, springBoardPid: nil)
        let controls = try waitFor(backend, "the Controls tab") { $0.label == "Controls" && $0.elementType == 9 }
        try backend.touch(.tap(center(controls)))
        let field = try waitFor(backend, "the name field") { $0.identifier == "nameField" }
        try backend.touch(.tap(center(field)))
        _ = try waitFor(backend, "the name field's focus") { $0.identifier == "nameField" && $0.focused == true }
        measureDescribe(calls)

        try backend.keys(KeyTable.strokes(for: "aB").get())
        let typed = try fieldValue(backend) { $0 == "aB" }
        guard let selectAll = KeyTable.named("a", command: true), let delete = KeyTable.named("\u{8}", command: false)
        else { throw BackendError(kind: .failed, step: "test", message: "the key table has no Command-A or Delete") }
        try backend.keys([selectAll, delete])
        let cleared = try fieldValue(backend) { ($0 ?? "").isEmpty }
        return (typed, cleared)
    }

    /// The first element `matches` finds in a read, read every 0.25 s for up to 60 s; a read that fails, as the first
    /// on a companion that has only just opened its socket can, is read again.
    private static func waitFor(_ backend: IdbBackend, _ what: String,
                                _ matches: (SnapshotNode) -> Bool) throws -> SnapshotNode {
        let deadline = Date().addingTimeInterval(60)
        var lastError: (any Error)?
        while Date() < deadline {
            do {
                if let found = flat(try backend.readScreen(lookup: true).root.snapshot).first(where: matches) {
                    return found
                }
            } catch {
                lastError = error
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw BackendError(kind: .failed, step: "test", message: "\(what) did not appear within 60 s"
            + (lastError.map { "; the last read failed: \($0)" } ?? ""))
    }

    /// The name field's value once `settled` accepts it, or the last value read after 5 s.
    private static func fieldValue(_ backend: IdbBackend, _ settled: (String?) -> Bool) throws -> String? {
        let deadline = Date().addingTimeInterval(5)
        var value: String?
        repeat {
            value = flat(try backend.readScreen(lookup: true).root.snapshot)
                .first { $0.identifier == "nameField" }?.value
            if settled(value) { return value }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        return value
    }

    /// What a `describe` costs, which `IdbBackend` asks once per command on iOS 27. A call that fails is listed with
    /// its error, so its time is not taken for a describe's.
    private static func measureDescribe(_ calls: any CompanionCalls) {
        var times: [String] = []
        for _ in 1...5 {
            let start = ContinuousClock.now
            do {
                _ = try Blocking.run(step: "describe", deadline: .seconds(5)) {
                    try await calls.describe(deadline: .seconds(5))
                }
                times.append(String(format: "%.1f", DurationText.seconds(ContinuousClock.now - start) * 1000))
            } catch {
                times.append("failed (\(error))")
            }
        }
        let line = "MEASURED describe: \(times.joined(separator: ", ")) ms\n"
        print(line, terminator: "")
        FileHandle.standardError.write(Data(line.utf8))
    }

    private static func flat(_ node: SnapshotNode) -> [SnapshotNode] {
        [node] + node.children.flatMap(flat)
    }

    private static func center(_ node: SnapshotNode) -> ScreenPoint {
        ScreenPoint(x: node.frame.midX, y: node.frame.midY)
    }

    // MARK: The companion

    /// Starts idb's companion for `udid` with xcd's start line, waits up to 10 s for its socket, runs `body` with a
    /// client connected to it, then stops it and removes the socket.
    private func withCompanion(udid: String, _ project: TempProject,
                               _ body: (any CompanionCalls) async throws -> Void) async throws {
        let executable = try #require(Self.companionExecutable(), "idb_companion is not installed")
        let socket = try Self.socketPath(udid: udid)
        let folder = DeviceFiles(udid: udid, globalPaths: GlobalPaths(base: project.home)).folder
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: socket)
        let companion = Process()
        companion.executableURL = URL(fileURLWithPath: executable)
        companion.arguments = [
            "--udid", udid, "--grpc-domain-sock", socket, "--terminate-offline", "true", "--idle-shutdown-time", "900",
            "--log-file-path", folder + "/companion.log", "--log-level", "info",
        ]
        companion.standardOutput = FileHandle.nullDevice
        companion.standardError = FileHandle.nullDevice
        try companion.run()
        defer {
            companion.terminate()
            companion.waitUntilExit()
            try? FileManager.default.removeItem(atPath: socket)
        }
        let opened = ContinuousClock.now + .seconds(10)
        let log = folder + "/companion.log"
        while !FileManager.default.fileExists(atPath: socket) {
            try #require(ContinuousClock.now < opened, "idb_companion did not open \(socket) within 10 s; see \(log)")
            try await Task.sleep(for: .milliseconds(100))
        }
        let transport = try HTTP2ClientTransport.Posix(target: .unixDomainSocket(path: socket),
                                                       transportSecurity: .plaintext)
        try await withGRPCClient(transport: transport) { client in
            try await body(GRPCCompanionCalls(client: client))
        }
    }

    /// `idb_companion` on PATH, then where Homebrew puts it.
    private static func companionExecutable() -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return (path + ["/opt/homebrew/bin", "/usr/local/bin"]).map { $0 + "/idb_companion" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The companion's socket: `xcd-idb-<udid>.sock` in the per-user temporary folder, the whole path under 104 bytes.
    private static func socketPath(udid: String) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        try #require(length > 0, "no per-user temporary folder")
        let folder = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let socket = folder + "xcd-idb-\(udid).sock"
        try #require(socket.utf8.count < 104, "the socket path is \(socket.utf8.count) bytes: \(socket)")
        return socket
    }

    // MARK: The project

    /// A copy of the sample app whose default device is an iPhone 18 Pro on iOS 27.2.
    private func keysProject() throws -> TempProject {
        try TempProject.make(config: """
        version: 1
        project: SampleApp.xcodeproj
        schemes: { app: SampleApp, test: SampleApp }
        defaultDevice: iphone
        devices:
          iphone: { type: "iPhone 18 Pro", runtime: "iOS 27.2" }
        """, name: "Idb Keys \(UUID().uuidString.prefix(6))",
             fixture: repoRoot + "/Fixtures/SampleApp", parent: testsHome)
    }

    /// Runs the xcd under test in `project`, with its own XCDEV_HOME, and requires it to succeed; returns its output.
    @discardableResult
    private func keysXcd(_ command: [String], _ project: TempProject, json: Bool = true, launchArguments: [String] = [],
                         timeout: Duration = .seconds(180)) async throws -> String {
        var arguments = command + (json ? ["--json"] : [])
        if !launchArguments.isEmpty { arguments += ["--"] + launchArguments }
        let out = try await runner.run(Invocation(xcdPath, arguments, environment: ["XCDEV_HOME": project.home],
                                                  workingDirectory: project.root, timeout: timeout))
        let said = "xcd \(arguments.joined(separator: " ")): exit \(out.exitCode)\n"
            + "\(out.stdoutString.suffix(1500))\n\(out.stderrString.suffix(1500))"
        try #require(out.exitCode == 0, "\(said)")
        return out.stdoutString
    }
}
