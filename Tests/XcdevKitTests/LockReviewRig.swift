import Foundation
import XcdevTestSupport
@testable import XcdevKit

/// A git repository with no commits yet, an approval log under its own home, and a lock reviewer over both. Git runs
/// for real. `commit()` stages everything, the `.xcdev.yml` and the lock included.
struct LockReviewRig {
    static let when = Date(timeIntervalSince1970: 1_800_000_000)

    let project: TempProject
    let log: ApprovalLog
    let config: XcdevConfig

    var root: String { project.root }

    init(config yaml: String = "version: 1\nproject: App.xcodeproj\n") throws {
        project = try TempProject.make(config: yaml)
        // TempProject commits its files. Start again with no commits, so each test commits what it needs.
        try FileManager().removeItem(atPath: project.root + "/.git")
        try TempProject.git(["init", "-q", "-b", "main"], in: project.root)
        log = ApprovalLog.at(globalPaths: GlobalPaths(base: project.home), projectRoot: project.root)
        config = try ConfigLoader.parse(main: yaml)
    }

    var reviewer: LockReviewer {
        LockReviewer(git: GitHistory(runner: RoutingRunner(fake: FakeProcessRunner()), root: root), log: log,
                     library: StepLibrary(worktreeRoot: root, parse: StepTestParser.parse), now: { Self.when })
    }

    func review() async throws -> LockReview {
        try await reviewer.review(tracked: config, merged: config)
    }

    func remove() { project.remove() }

    func write(_ path: String, _ text: String) throws {
        try project.write(text, to: path)
    }

    func delete(_ path: String) throws {
        try FileManager().removeItem(atPath: root + "/" + path)
    }

    func commit() throws {
        try project.commit()
    }

    /// The lock file's text, or nil when there is none.
    var lockText: String? {
        try? String(contentsOfFile: root + "/" + JourneyLock.file, encoding: .utf8)
    }

    func writeLock(_ text: String) throws {
        try write(JourneyLock.file, text)
    }

    /// What approving a file writes: an `approved` entry with the file's fingerprint as it is now, in the log and
    /// in the lock.
    func approve(_ kind: LockEntry.Kind, _ name: String) async throws {
        let folder = kind == .path ? "paths" : "journeys"
        let data = try Data(contentsOf: URL(fileURLWithPath: "\(root)/xcdev/\(folder)/\(name).steps"))
        let entry = LockEntry(fingerprint: Fingerprints.of(data), state: .approved, kind: kind, name: name)
        try await log.append([entry], now: Self.when)
        var lock = try JourneyLock.load(worktreeRoot: root)
        lock[kind, name] = entry
        try lock.save(worktreeRoot: root)
    }

    /// What approving a deletion writes: a deletion record, and the entry gone from the lock.
    func approveDeletion(_ kind: LockEntry.Kind, _ name: String) async throws {
        try await log.appendDeletion(kind: kind, name: name, now: Self.when)
        var lock = try JourneyLock.load(worktreeRoot: root)
        lock[kind, name] = nil
        try lock.save(worktreeRoot: root)
    }

    /// The fingerprint the lock holds for a file with this text.
    static func fingerprint(_ text: String) -> String {
        Fingerprints.of(Data(text.utf8))
    }
}
