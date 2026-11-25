import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension IdbIntegrationTests {
    /// One key round trip from xcd's own client, through `IdbBackend` and idb's companion: a letter and a shifted
    /// letter typed into the fixture's name field read back as "aB", and Command-A then Delete leave it empty. The
    /// companion is started here by xcd's `CompanionSupervisor`, with its start line, on the test's own clone.
    @Test(.timeLimit(.minutes(60))) func aLetterAShiftedLetterAndCommandAReachTheField() async throws {
        try await withApp { project in
            let udid = try await tree(project).run.udid
            try await withSupervisedCompanion(udid: udid, project) { calls, record in
                let springBoard = record.springBoardPid
                let outcome = await EngineThread.run {
                    Result { try Self.typeAndClear(calls, springBoardPid: springBoard) }
                }
                let (typed, cleared) = try outcome.get()
                #expect(typed == "aB", "the name field read \(typed ?? "nothing") after typing aB")
                #expect((cleared ?? "").isEmpty, "the name field read \(cleared ?? "") after Command-A and Delete")
            }
        }
    }

    /// On the engine's thread: shows the Controls tab, focuses the name field, types "aB", reads the field, then
    /// selects all, deletes, and reads it again. Returns the two values read. It runs outside the test's task, so it
    /// throws errors rather than recording issues.
    private static func typeAndClear(_ calls: any CompanionCalls,
                                     springBoardPid: Int32?) throws -> (typed: String?, cleared: String?) {
        let backend = IdbBackend(calls: calls, replyChecked: false, springBoardPid: springBoardPid)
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

    /// Stops the companion the xcd under test started for `udid`, starts a new one through xcd's own
    /// `CompanionSupervisor.companion(for:)`, which builds xcd's start line and waits up to 10 s for its socket, and
    /// runs `body` with a client connected to it. `withApp` stops the companion afterwards.
    private func withSupervisedCompanion(udid: String, _ project: TempProject,
                                         _ body: (any CompanionCalls, CompanionRecord) async throws -> Void)
        async throws {
        let supervisor = companions(project)
        _ = await supervisor.stop(udid: udid)
        let ctx = try await worktree(project)
        let target = CompanionTarget(udid: udid, device: TestDevice.iphone.rawValue, paths: ctx.paths,
                                     developerDir: ctx.xcode?.developerDir)
        let record = try await supervisor.companion(for: target)
        let connection = CompanionConnection(socket: record.socket)
        defer { connection.close() }
        try await body(connection, record)
    }
}
