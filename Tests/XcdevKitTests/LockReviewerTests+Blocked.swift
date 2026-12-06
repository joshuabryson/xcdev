import Foundation
import Testing
@testable import XcdevKit

/// Files made blocked or overridden by what they use, through their `from` chain too; subject entries nothing uses;
/// and what a named run waits for.
extension LockReviewerTests {
    @Test func aPathsSubjectsBlockTheJourneysThatStartFromIt() async throws {
        let rig = try subjectsRig(journey: "from home\nexpect id:b\n")
        defer { rig.remove() }
        try rig.write("xcdev/paths/home.steps", "open item id=1\nwait id:home\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.editConfig("{ scheme: app }", "{ scheme: beta }")
        let review = try await rig.review()
        #expect(review.status(.path, "home")?.status == .blocked)
        #expect(review.status(.path, "home")?.because == ["route item (changed)"])
        #expect(review.status(.journey, "j")?.status == .blocked)
        #expect(review.status(.journey, "j")?.because == ["path home (blocked)", "route item (changed)"])
        #expect(described(review.waiting(for: ["j"])) == ["route item changed"])
    }

    @Test func aBlockedPathBlocksItsJourney() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/base.steps", "wait id:base\n")
        try rig.write("xcdev/paths/home.steps", "from base\nwait id:home\n")
        try rig.write("xcdev/journeys/j.steps", "from home\nexpect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.write("xcdev/paths/base.steps", "wait id:start\n")
        let review = try await rig.review()
        #expect(review.status(.path, "base")?.status == .changed)
        #expect(review.status(.path, "home")?.status == .blocked)
        #expect(review.status(.path, "home")?.because == ["path base (changed)"])
        #expect(review.status(.journey, "j")?.status == .blocked)
        #expect(review.status(.journey, "j")?.because == ["path base (changed)", "path home (blocked)"])
        #expect(described(review.waiting(for: ["j"])) == ["path base changed"])
    }

    @Test func aDeletedPathBlocksTheJourneysThatStartFromIt() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/home.steps", "wait id:home\n")
        try rig.write("xcdev/journeys/j.steps", "from home\nexpect id:b\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.delete("xcdev/paths/home.steps")
        let review = try await rig.review()
        #expect(review.status(.path, "home")?.status == .deleted)
        #expect(review.status(.journey, "j")?.status == .blocked)
        #expect(review.status(.journey, "j")?.because == ["path home (deleted)"])
        #expect(described(review.waiting(for: ["j"])) == ["path home deleted"])
    }

    /// The preset's entry stays in the lock once `j` stops using it, and even a change to it touches nothing.
    @Test func anEntryNothingUsesIsUnused() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        _ = try await rig.review()
        try rig.write("xcdev/journeys/j.steps", "open item id=1\nexpect id:x\n")
        try rig.commit()
        try await rig.approve(.journey, "j")
        try rig.editConfig("[-seed]", "[-other]")
        let review = try await rig.review()
        #expect(review.status(.preset, "seeded")?.status == .unused)
        #expect(review.status(.journey, "j")?.status == .approved)
        #expect(review.waiting(for: nil).isEmpty && review.flagged.isEmpty && review.added.isEmpty)
    }

    @Test func waitingForNamedJourneysCoversOnlyWhatTheyUse() async throws {
        let rig = try subjectsRig(journey: "open item id=1\nexpect id:x\n")
        defer { rig.remove() }
        try rig.write("xcdev/paths/home.steps", "wait id:home\n")
        try rig.write("xcdev/journeys/a.steps", "from home\npreset seeded\nexpect id:a\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.write("xcdev/paths/home.steps", "wait id:start\n")
        try rig.editConfig("[-seed]", "[-other]")
        try rig.editConfig("{ scheme: app }", "{ scheme: beta }")
        try rig.write("scripts/after.sh", "echo changed\n")
        let review = try await rig.review()
        #expect(described(review.waiting(for: nil))
                == ["path home changed", "preset seeded changed", "route item changed", "hook post-launch changed"])
        #expect(described(review.waiting(for: ["a"]))
                == ["path home changed", "preset seeded changed", "hook post-launch changed"])
        #expect(described(review.waiting(for: ["j"])) == ["route item changed", "hook post-launch changed"])
    }
}
