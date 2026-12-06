import Foundation
import Testing
@testable import XcdevKit

/// The lock review for paths and journeys, on a real git repository.
@Suite struct LockReviewerTests {
    static let header =
        "# Written by xcd. Never edit it: changes need the user's approval (xcd journey approve)."

    /// A lock line for a file holding `text`.
    private func line(_ text: String, _ state: String, _ kind: String, _ name: String) -> String {
        let padded = state.padding(toLength: 10, withPad: " ", startingAt: 0)
        return "\(LockReviewRig.fingerprint(text))  \(padded)  \(kind) \(name)"
    }

    private func named(_ files: [ReviewedFile]) -> [String] {
        files.map { "\($0.kind.rawValue) \($0.name)" }
    }

    @Test func aCommittedJourneyGetsAnUnreviewedEntryOfItsFirstVersion() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "tap id:a\nexpect id:b\n")
        try rig.commit()
        try rig.write("xcdev/journeys/j.steps", "tap id:z\nexpect id:b\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .changed)
        #expect(review.added.map(\.key) == ["journey:j", "hook:post-launch"])
        #expect(review.added.first?.state == .unreviewed)
        #expect(try JourneyLock.load(worktreeRoot: rig.root)[.journey, "j"]?.fingerprint
                == Fingerprints.of(Data("tap id:a\nexpect id:b\n".utf8)))
        #expect(rig.log.matches(try #require(review.added.first), in: rig.log.records()))
    }

    @Test func aNewFileRunsAndIsNotLocked() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.commit()                               // the config only
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .new && review.added.isEmpty)
        #expect(!Disk.exists(rig.root + "/xcdev/journeys.lock"))
    }

    @Test func anUnchangedUnreviewedFileStaysUnreviewed() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        let first = try await rig.review()
        #expect(first.status(.journey, "j")?.status == .unreviewed)
        #expect(first.added.map(\.key) == ["journey:j", "hook:post-launch"])
        let lock = rig.lockText
        let second = try await rig.review()
        #expect(second.status(.journey, "j")?.status == .unreviewed)
        #expect(second.added.isEmpty && second.flagged.isEmpty)
        #expect(rig.lockText == lock && rig.log.records().count == 2)
    }

    @Test func anApprovedFileThatChangesIsChanged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/home.steps", "wait id:home\n")
        try rig.commit()
        try await rig.approve(.path, "home")
        let approved = try await rig.review()
        #expect(approved.status(.path, "home")?.status == .approved && approved.added.isEmpty)
        try rig.write("xcdev/paths/home.steps", "wait id:start\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.status(.path, "home")?.status == .changed)
        #expect(review.added.isEmpty && review.flagged.isEmpty)
        #expect(named(review.waiting(for: nil)) == ["path home"])
    }

    @Test func anUncommittedEditToACommittedFileIsChanged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.write("xcdev/journeys/j.steps", "expect id:c\n")
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .changed && review.added.isEmpty)
        let entry = try JourneyLock.load(worktreeRoot: rig.root)[.journey, "j"]
        #expect(entry?.fingerprint == LockReviewRig.fingerprint("expect id:b\n") && entry?.state == .unreviewed)
    }

    @Test func aDeletedFileIsDeletedUntilApproved() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.delete("xcdev/journeys/j.steps")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .deleted)
        #expect(named(review.waiting(for: nil)) == ["journey j"] && review.flagged.isEmpty)
        try await rig.approveDeletion(.journey, "j")
        let approved = try await rig.review()
        #expect(approved.files.isEmpty && approved.flagged.isEmpty && approved.waiting(for: nil).isEmpty)
    }

    /// Review Focus 1: a journey renamed with `git mv` and committed. The old name is deleted and waits for the
    /// user; the new name is a committed file without an entry, so it gets an unreviewed one.
    @Test func aRenamedJourneyIsADeletionAndAnUnreviewedFile() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/old.steps", "tap id:a\nexpect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.project.git("mv", "xcdev/journeys/old.steps", "xcdev/journeys/new.steps")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.status(.journey, "old")?.status == .deleted)
        #expect(review.status(.journey, "new")?.status == .unreviewed)
        #expect(review.added.map(\.key) == ["journey:new"])
        #expect(named(review.waiting(for: nil)) == ["journey old"])
        #expect(review.flagged.isEmpty)
    }

    /// Review Focus 3: before the first commit every file is new, nothing is written, and git's complaint about a
    /// missing HEAD never surfaces.
    @Test func aRepositoryWithNoCommitsHasOnlyNewFiles() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/home.steps", "wait id:home\n")
        try rig.write("xcdev/journeys/j.steps", "from home\nexpect id:b\n")
        let review = try await rig.review()
        #expect(named(review.files) == ["path home", "journey j"])
        #expect(review.files.map(\.status) == [.new, .new])
        #expect(review.added.isEmpty && review.flagged.isEmpty)
        #expect(described(review.subjects) == ["hook post-launch new"])
        #expect(rig.lockText == nil && rig.log.records().isEmpty)
    }

    @Test func aHandWrittenEntryIsFlagged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.writeLock(Self.header + "\n" + line("expect id:b\n", "approved", "journey", "j") + "\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.flagged == [
            "xcdev/journeys.lock has journey j as approved, and the user never approved that on this Mac",
        ])
    }

    @Test func aHandEditedStateIsFlagged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        let text = try #require(rig.lockText)
        try rig.writeLock(text.replacingOccurrences(of: "unreviewed  journey j", with: "approved    journey j"))
        let review = try await rig.review()
        #expect(review.flagged == [
            "xcdev/journeys.lock has journey j as approved, and the user never approved that on this Mac",
        ])
    }

    @Test func aRemovedEntryForADeletedFileIsFlagged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.delete("xcdev/journeys/j.steps")
        try rig.writeLock(Self.header + "\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.flagged == [
            "journey j was removed from xcdev/journeys.lock, but its deletion was never approved",
        ])
        #expect(review.files.isEmpty)
    }

    @Test func anUnreadableLineIsFlagged() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.writeLock(try #require(rig.lockText) + "<<<<<<< HEAD\n")
        let review = try await rig.review()
        #expect(review.flagged == ["xcdev/journeys.lock:4 is not a line xcd writes"])
        #expect(review.status(.journey, "j")?.status == .unreviewed)
    }

    /// Saving would drop the unreadable line, and the next review would no longer flag it. So nothing is written or
    /// restored, and each file that would get an entry takes the status that entry would give.
    @Test func anUnreadableLockIsNotRewritten() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.write("xcdev/journeys/k.steps", "tap id:a\nexpect id:b\n")
        try rig.write("xcdev/journeys/m.steps", "expect id:m\n")
        try rig.writeLock(Self.header + "\n<<<<<<< HEAD\n")
        try rig.commit()
        try rig.write("xcdev/journeys/k.steps", "tap id:z\nexpect id:b\n")
        let recorded = LockEntry(fingerprint: LockReviewRig.fingerprint("expect id:m\n"), state: .approved,
                                 kind: .journey, name: "m")
        try await rig.log.append([recorded], now: LockReviewRig.when)
        let before = try Data(contentsOf: URL(fileURLWithPath: rig.root + "/" + JourneyLock.file))
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .unreviewed)
        #expect(review.status(.journey, "k")?.status == .changed)
        #expect(review.status(.journey, "m")?.status == .approved)
        #expect(review.added.isEmpty && rig.log.records().count == 1)
        #expect(try Data(contentsOf: URL(fileURLWithPath: rig.root + "/" + JourneyLock.file)) == before)
        let again = try await rig.review()
        #expect(again.flagged == ["xcdev/journeys.lock:2 is not a line xcd writes"])
    }

    @Test func anEntryFromAnotherBranchIsNotFlaggedHere() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "expect id:b\n")
        try rig.commit()
        let other = LockEntry(fingerprint: LockReviewRig.fingerprint("expect id:o\n"), state: .approved,
                              kind: .journey, name: "other")
        try await rig.log.append([other], now: LockReviewRig.when)
        let review = try await rig.review()
        #expect(review.flagged.isEmpty && review.status(.journey, "other") == nil)
    }

    @Test func waitingForNamedJourneysNamesOnlyThose() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/a.steps", "expect id:a\n")
        try rig.write("xcdev/journeys/b.steps", "expect id:b\n")
        try rig.commit()
        try await rig.approve(.journey, "a")
        try await rig.approve(.journey, "b")
        try rig.write("xcdev/journeys/a.steps", "expect id:x\n")
        try rig.write("xcdev/journeys/b.steps", "expect id:y\n")
        let review = try await rig.review()
        #expect(named(review.waiting(for: nil)) == ["journey a", "journey b"])
        #expect(named(review.waiting(for: ["a"])) == ["journey a"])
        #expect(review.waiting(for: []).isEmpty)
    }

    /// The lock can't hold a name that isn't a step name: an entry for one would be a line xcd itself can't read.
    /// The run refuses such a file.
    @Test func aFileWhoseNameIsNotAStepNameIsLeftToTheRun() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/Cart Badge.steps", "expect id:b\n")
        try rig.write("xcdev/journeys/cart/badge.steps", "expect id:b\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(named(review.files) == ["journey cart/badge"])
        #expect(review.added.map(\.key) == ["journey:cart/badge", "hook:post-launch"])
        #expect(try JourneyLock.load(worktreeRoot: rig.root).unreadable.isEmpty)
    }

    @Test func aFileThatDoesNotParseIsFingerprintedByItsBytes() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/j.steps", "not a step\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.status(.journey, "j")?.status == .unreviewed)
        #expect(review.added.first?.fingerprint == LockReviewRig.fingerprint("not a step\n"))
    }
}
