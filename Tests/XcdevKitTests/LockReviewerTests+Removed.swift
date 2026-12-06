import Foundation
import Testing
@testable import XcdevKit

/// Paths and journeys with a record in the log, gone from the lock without an approved deletion. A file still in the
/// working tree gets its entry back from its newest record; a file gone from it is flagged.
extension LockReviewerTests {
    private func entry(_ kind: LockEntry.Kind, _ name: String, in rig: LockReviewRig) throws -> LockEntry? {
        try JourneyLock.load(worktreeRoot: rig.root)[kind, name]
    }

    /// Deleting an approved journey in a commit, removing its lock line, and writing it again uncommitted is an edit
    /// the user never approved.
    @Test func aRecreatedFileAfterAnUnapprovedDeletionIsChanged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try await rig.approve(.journey, "j")
        try rig.delete("xcdev/journeys/j.steps")
        try rig.writeLock(Self.header + "\n")
        try rig.commit()
        try rig.write("xcdev/journeys/j.steps", "expect id:c\n")
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .changed)
        #expect(review.flagged.isEmpty && review.added.isEmpty)
        let restored = try entry(.journey, "j", in: rig)
        #expect(restored?.state == .approved && restored?.fingerprint == LockReviewRig.fingerprint("expect id:b\n"))
        #expect(rig.log.records().count == 3)
    }

    @Test func aRecreatedFileAfterAnApprovedDeletionIsNew() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.delete("xcdev/journeys/j.steps")
        try rig.commit()
        try await rig.approveDeletion(.journey, "j")
        try rig.write("xcdev/journeys/j.steps", "expect id:c\n")
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .new)
        #expect(review.flagged.isEmpty && review.added.isEmpty)
    }

    /// An approved entry deleted by hand comes back approved, not as an unreviewed first version.
    @Test func aRemovedEntryComesBackFromItsNewestRecord() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try await rig.approve(.journey, "j")
        try rig.writeLock(Self.header + "\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .approved)
        #expect(review.added.isEmpty && review.flagged.isEmpty)
        #expect(try entry(.journey, "j", in: rig)?.state == .approved)
        #expect(rig.log.records().count == 3)
    }

    /// The user approved v2; writing v1 back and deleting the line must not make v1 run as unreviewed.
    @Test func aRevertedApprovedFileWithItsLineDeletedIsChanged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "tap id:a\nexpect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.write("xcdev/journeys/j.steps", "tap id:z\nexpect id:b\n")
        try rig.commit()
        try await rig.approve(.journey, "j")
        try rig.write("xcdev/journeys/j.steps", "tap id:a\nexpect id:b\n")
        try rig.writeLock(Self.header + "\n")
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .changed)
        #expect(review.flagged.isEmpty && review.added.isEmpty)
        let restored = try entry(.journey, "j", in: rig)
        #expect(restored?.state == .approved
                && restored?.fingerprint == LockReviewRig.fingerprint("tap id:z\nexpect id:b\n"))
    }

    @Test func aPathWithItsLineDeletedComesBackFromTheLog() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/home.steps", "wait id:home\n")
        try rig.commit()
        _ = try await rig.review()
        try await rig.approve(.path, "home")
        try rig.write("xcdev/paths/home.steps", "wait id:start\n")
        try rig.writeLock(Self.header + "\n")
        let review = try await rig.review()
        #expect(review.status(.path, "home")?.status == .changed)
        #expect(review.flagged.isEmpty && review.added.isEmpty)
        #expect(try entry(.path, "home", in: rig)?.state == .approved)
    }

    /// Another worktree reviewed the committed file and wrote its line, which was never committed.
    @Test func aLockLineNeverCommittedComesBackFromTheLog() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        let elsewhere = LockEntry(fingerprint: LockReviewRig.fingerprint("expect id:b\n"), state: .unreviewed,
                                  kind: .journey, name: "j")
        try await rig.log.append([elsewhere], now: LockReviewRig.when)
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .unreviewed)
        #expect(review.flagged.isEmpty && review.added.map(\.key) == ["hook:post-launch"])
        #expect(try entry(.journey, "j", in: rig) == elsewhere)
        #expect(rig.log.records().count == 2)
    }

    /// A rename deletes the old name, so removing the old name's line is a removal the user never approved.
    @Test func aRenamedJourneyWithItsOldLineDeletedIsFlagged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/old.steps", "tap id:a\nexpect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.project.git("mv", "xcdev/journeys/old.steps", "xcdev/journeys/new.steps")
        try rig.writeLock(Self.header + "\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.flagged == [
            "journey old was removed from xcdev/journeys.lock, but its deletion was never approved",
        ])
        #expect(review.status(.journey, "new")?.status == .unreviewed)
    }

    /// The recreation attack through a rename: the old name comes back from its record, and reads changed.
    @Test func aRenamedAwayNameWrittenAgainIsChanged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try await rig.approve(.journey, "j")
        try rig.project.git("mv", "xcdev/journeys/j.steps", "xcdev/journeys/k.steps")
        try rig.writeLock(Self.header + "\n")
        try rig.commit()
        try rig.write("xcdev/journeys/j.steps", "expect id:c\n")
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .changed)
        #expect(review.status(.journey, "k")?.status == .unreviewed)
        #expect(review.flagged.isEmpty && review.added.map(\.key) == ["journey:k"])
        #expect(try entry(.journey, "j", in: rig)?.state == .approved)
    }

    /// A record with no fingerprint can't give an entry back, so the removal stays flagged and the file waits. Adding
    /// an entry from its first version would clear the flag on the next review.
    @Test func aRecordWithoutAFingerprintLeavesTheRemovalFlagged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        let approved = LockEntry(fingerprint: LockReviewRig.fingerprint("expect id:b\n"), state: .approved,
                                 kind: .journey, name: "j")
        try await rig.log.append([approved], now: LockReviewRig.when)
        let text = try String(contentsOfFile: rig.log.file, encoding: .utf8)
        try text.replacingOccurrences(of: "\"\(approved.fingerprint)\"", with: "null")
            .write(toFile: rig.log.file, atomically: true, encoding: .utf8)
        let review = try await rig.review()
        #expect(review.flagged == [
            "journey j was removed from xcdev/journeys.lock, but its deletion was never approved",
        ])
        #expect(review.status(.journey, "j")?.status == .changed)
        #expect(review.added.map(\.key) == ["hook:post-launch"])
        #expect(try entry(.journey, "j", in: rig) == nil)
    }
}
