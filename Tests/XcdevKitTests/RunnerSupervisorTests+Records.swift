import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunnerSupervisorTests {
    /// The record holds the bearer token.
    @Test func theRecordIsReadableOnlyByItsOwner() async throws {
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup()
        _ = try await supervisor.session(device: nil, in: &ctx)
        let file = ctx.paths.runnerFile(device: "iphone")
        func mode() throws -> Int? {
            (try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber)?.intValue
        }
        #expect(try mode() == 0o600)
        try Runners.save(try #require(Runners.load(file)), to: file)    // saved over an existing record
        #expect(try mode() == 0o600)
    }

    /// The record is created with its final mode and moved into place, so no other user can ever read the token.
    @Test func aRecordSavedOverAReadableFileIsPrivateAndLeavesNothingBehind() throws {
        defer { worktree.remove() }
        let folder = worktree.root + "/state"
        let file = folder + "/ui-runner-iphone.json"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: file, contents: Data("old".utf8),
                                               attributes: [.posixPermissions: 0o644]))
        let process = ProcessIdentity(pid: 7, startTime: 1, arguments: ["xcodebuild"])
        let record = RunnerRecord(device: "iphone", udid: "U", process: process,
                                  token: "secret", port: 40000, runnerKey: "k", log: "/l", readyFile: "/r",
                                  startedAt: Date(timeIntervalSince1970: 0), restarts: [], failed: false)
        try Runners.save(record, to: file)
        #expect((try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber)?.intValue
                == 0o600)
        #expect(Runners.load(file) == record && record.endpoint == RunnerEndpoint(port: 40000, token: "secret"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["ui-runner-iphone.json"])
        // A folder that can't be written to is an error, not a silent loss.
        #expect(throws: (any Error).self) { try Runners.save(record, to: "/dev/null/nope/ui-runner-iphone.json") }
        // A record that can't be moved into place says why, and its temporary file is removed.
        let taken = folder + "/taken"
        try FileManager.default.createDirectory(atPath: taken + "/inside", withIntermediateDirectories: true)
        let failure = #expect(throws: XcdError.self) { try Runners.save(record, to: taken) }
        #expect(failure?.code == .internalError && failure?.message.hasPrefix("could not write \(taken): ") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
                == ["taken", "ui-runner-iphone.json"])
    }

    /// The file is born with its final mode, and only if nothing is there already: no one else's file is written
    /// into.
    @Test func aPrivateFileIsCreatedOwnerOnlyAndNeverOverAnExistingOne() throws {
        defer { worktree.remove() }
        try FileManager.default.createDirectory(atPath: worktree.root, withIntermediateDirectories: true)
        let file = worktree.root + "/private.tmp"
        let large = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        try Runners.writePrivate(large, to: file)
        #expect((try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber)?.intValue
                == 0o600)
        #expect(FileManager.default.contents(atPath: file) == large)
        #expect(throws: POSIXError(.EEXIST)) { try Runners.writePrivate(Data("new".utf8), to: file) }
        #expect(FileManager.default.contents(atPath: file) == large)    // what was there is untouched
        try Runners.writePrivate(Data(), to: worktree.root + "/empty.tmp")
        #expect(FileManager.default.contents(atPath: worktree.root + "/empty.tmp") == Data())
        #expect(throws: POSIXError(.ENOTDIR)) { try Runners.writePrivate(Data("x".utf8), to: "/dev/null/nope.tmp") }
    }

    @Test func stoppingAnOldRecordLeavesANewerRunnersFilesAlone() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        let (supervisor, ctx) = try setup(detached: detached)
        let file = ctx.paths.runnerFile(device: "iphone")
        let ready = supervisor.globalPaths.runnerReadyFile(udid: "U")
        func record(pid: Int32) -> RunnerRecord {
            let process = ProcessIdentity(pid: pid, startTime: 1, arguments: ["xcodebuild", Runners.marker])
            return RunnerRecord(device: "iphone", udid: "U", process: process, token: "t", port: 1, runnerKey: "k",
                                log: "/l", readyFile: ready, startedAt: Date(timeIntervalSince1970: 0),
                                restarts: [], failed: false)
        }
        let newer = record(pid: 2)
        try Runners.save(newer, to: file)
        try FileManager.default.createDirectory(atPath: (ready as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try "{}".write(toFile: ready, atomically: true, encoding: .utf8)
        // An older record, loaded before the restart.
        await Runners.stop(record(pid: 1), file: file, detached: detached)
        #expect(Runners.load(file) == newer && FileManager.default.fileExists(atPath: ready))
        await Runners.stop(newer, file: file, detached: detached)
        #expect(Runners.load(file) == nil && !FileManager.default.fileExists(atPath: ready))
    }

    @Test func stoppingAStaleRecordSaysSoInsteadOfClaimingToHaveStoppedIt() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        let (supervisor, ctx) = try setup(detached: detached)
        let process = ProcessIdentity(pid: 9, startTime: 1, arguments: ["xcodebuild", Runners.marker])
        let stale = RunnerRecord(device: "iphone", udid: "U", process: process, token: "t", port: 1, runnerKey: "k",
                                 log: "/l", readyFile: "/r", startedAt: Date(timeIntervalSince1970: 0),
                                 restarts: [], failed: false)
        try Runners.save(stale, to: ctx.paths.runnerFile(device: "iphone"))
        let notes = try await supervisor.stop(device: nil, in: ctx)
        #expect(notes == ["removed the stale iphone UI runner record"] && detached.stops.isEmpty)
    }

    @Test func stoppingUsesSIGTERMAndRemovesTheRecordAndReadyFile() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: Self.writesReady)
        var (supervisor, ctx) = try setup(detached: detached)
        let session = try await supervisor.session(device: nil, in: &ctx)
        let ready = supervisor.globalPaths.runnerReadyFile(udid: session.udid)
        #expect(FileManager.default.fileExists(atPath: ready))
        let notes = try await supervisor.stop(device: nil, in: ctx)
        #expect(notes == ["stopped the iphone UI runner"])
        #expect(detached.stops.map(\.signal) == [SIGTERM])
        #expect(Runners.load(ctx.paths.runnerFile(device: "iphone")) == nil)
        #expect(!FileManager.default.fileExists(atPath: ready))
        #expect(try await supervisor.stop(device: nil, in: ctx).isEmpty)
    }
}
