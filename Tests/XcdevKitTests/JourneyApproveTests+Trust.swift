import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The lock's entries xcd did not write, which `--all` asks the user once to trust; lines xcd did not write; and
/// approvals that must survive another xcd changing the lock while the user reads.
extension JourneyApproveTests {
    static let conflict = "<<<<<<< HEAD"

    /// Journey `c` committed and approved, then deleted in a commit and its lock line taken out, as an agent would.
    func removeUnapproved(_ rig: JourneyRig) async throws {
        try rig.journey("c", Self.first)
        try await commit(rig)
        try await rig.approve(journey: "c")
        try FileManager.default.removeItem(atPath: rig.root + "/xcdev/journeys/c.steps")
        try await commit(rig)
        var lock = try lock(rig)
        lock[.journey, "c"] = nil
        try lock.save(worktreeRoot: rig.root)
    }

    /// Adds a line xcd does not write at the end of the lock.
    func addConflictLine(_ rig: JourneyRig) throws {
        let text = try String(contentsOfFile: rig.root + "/" + JourneyLock.file, encoding: .utf8)
        try rig.write(JourneyLock.file, text + Self.conflict + "\n")
    }

    @Test func allAsksOnceToTrustFlaggedEntries() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try await removeUnapproved(rig)
        try rig.journey("a", Self.first)
        try rig.journey("b", Self.second)
        try rig.lock(try rig.entry(journey: "a"))
        try rig.lock(try rig.entry(journey: "b"))
        try addConflictLine(rig)
        let terminal = ScriptedTerminal(["y"])
        let report = try await approve(rig, all: true, terminal)
        let file = JourneyLock.file
        #expect(terminal.text.hasPrefix("\(file) has entries xcd did not write:\n"
            + "  \(file) has journey a as approved, and the user never approved that on this Mac\n"
            + "  \(file) has journey b as approved, and the user never approved that on this Mac\n"
            + "  journey c was removed from \(file), but its deletion was never approved\n"
            + "  \(file):4 is not a line xcd writes, and will be removed: \(Self.conflict)\n"
            + "trust these 3 lock entries made elsewhere or by hand? [y/N] "))
        #expect(terminal.count("trust these") == 1)
        #expect(report.text == "approved 0, left 0 as they were\n  trusted 3 lock entries made elsewhere or by hand\n"
                    + "  removed 1 line xcd did not write from \(file)")
        let after = try await list(rig)
        #expect(after.flagged.isEmpty && after.waiting.isEmpty)
        #expect(try lock(rig).unreadable.isEmpty && lock(rig)[.journey, "a"] == rig.entry(journey: "a"))
        #expect(rig.log.records().last.map { [$0.name, $0.state.rawValue] } == ["c", "deleted"])
    }

    /// A no takes out an entry with no record; puts back an entry taken out, which then waits as deleted; and drops
    /// lines xcd did not write. Journey `a`'s hand-edited entry, for a name recorded here, is not in the question
    /// (Ruling P): it is put back as the user approved it and walked, so the diff shown is against that version.
    @Test func aNoToTrustRepairsTheLock() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try await removeUnapproved(rig)
        try rig.journey("a", Self.first)
        try await commit(rig)
        try await rig.approve(journey: "a")
        let approved = try rig.entry(journey: "a")
        try rig.journey("a", Self.second)
        try rig.lock(try rig.entry(journey: "a"))
        try rig.journey("b", Self.first)
        try rig.lock(try rig.entry(journey: "b"))
        try addConflictLine(rig)
        let terminal = ScriptedTerminal(["n"])
        let report = try await approve(rig, all: true, terminal)
        #expect(terminal.count("trust these 2 lock entries made elsewhere or by hand? [y/N] ") == 1)
        #expect(!terminal.text.contains("has journey a as approved"))
        #expect(terminal.text.contains(Self.changedA))
        #expect(terminal.text.contains("journey c: deleted; approving removes it from the lock\n"))
        #expect(report.text == "approved 0, left 3 as they were\n  repaired 2 lock entries made elsewhere or by hand\n"
                    + "  removed 1 line xcd did not write from \(JourneyLock.file)\n"
                    + "  left journey a\n  left journey c\n  left hook post-launch")
        let lock = try lock(rig)
        #expect(lock[.journey, "a"] == approved && lock[.journey, "b"] == nil && lock.unreadable.isEmpty)
        #expect(lock[.journey, "c"]?.state == .approved)
        let after = try await list(rig)
        #expect(after.flagged.isEmpty)
        #expect(after.files.map { "\($0.name) \($0.status.rawValue)" } == ["a changed", "b new", "c deleted"])
    }

    @Test func linesXcdDidNotWriteAreListedAndRemovedWithoutAQuestion() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.first)
        try await rig.approve(journey: "a")
        try addConflictLine(rig)
        let terminal = ScriptedTerminal([])
        let report = try await approve(rig, all: true, terminal)
        #expect(terminal.text == "\(JourneyLock.file) has entries xcd did not write:\n"
                    + "  \(JourneyLock.file):3 is not a line xcd writes, and will be removed: \(Self.conflict)\n")
        #expect(report.text == "approved 0, left 0 as they were\n"
                    + "  removed 1 line xcd did not write from \(JourneyLock.file)")
        #expect(try lock(rig) == JourneyLock(entries: [try rig.entry(journey: "a")]))
    }

    /// A lock line that is not UTF-8 is flagged on its line, listed with its bad bytes shown, and removed by `--all`.
    @Test func aLockLineThatIsNotUTF8IsFlaggedAndRemovedByAll() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.first)
        try await rig.approve(journey: "a")
        let url = URL(fileURLWithPath: rig.root + "/" + JourneyLock.file)
        let line = "\(fingerprint("x"))  approved    preset se"
        try (try Data(contentsOf: url) + Data(line.utf8) + Data([0xFF]) + Data("ed\n".utf8)).write(to: url)
        let flag = "\(JourneyLock.file):3 is not a line xcd writes"
        #expect(try await list(rig).flagged == [flag])
        let terminal = ScriptedTerminal([])
        let report = try await approve(rig, all: true, terminal)
        #expect(terminal.text.contains("  \(flag), and will be removed: \(line)\u{FFFD}ed\n"))
        #expect(report.text == "approved 0, left 0 as they were\n"
                    + "  removed 1 line xcd did not write from \(JourneyLock.file)")
        #expect(try lock(rig) == JourneyLock(entries: [try rig.entry(journey: "a")]))
    }

    /// Ruling N: a named approve would save the lock without lines the user has not seen.
    @Test func aNamedApproveRefusesWhileTheLockHasLinesXcdDidNotWrite() async throws {
        let rig = try await changedJourney()
        defer { rig.remove() }
        try addConflictLine(rig)
        let text = try String(contentsOfFile: rig.root + "/" + JourneyLock.file, encoding: .utf8)
        let terminal = ScriptedTerminal(["y"])
        let refusal = XcdError(.usage, "xcdev/journeys.lock has lines xcd did not write; review them first",
                               next: "ask the user to run `xcd journey approve --all` in their own terminal")
        await #expect(throws: refusal) { try await approve(rig, ["a"], terminal) }
        #expect(terminal.written.value.isEmpty)
        #expect(try String(contentsOfFile: rig.root + "/" + JourneyLock.file, encoding: .utf8) == text)
    }

    /// Ruling M: while the user reads the diff, another xcd's review adds an entry for a journey just committed,
    /// writing its record and then its lock line as the reviewer does. Approve holds no lock while it asks, and writes
    /// the approval to the lock as it is then, so neither is lost.
    @Test func anApprovalIsNotLostToAReviewInBetween() async throws {
        let rig = try await changedJourney()
        defer { rig.remove() }
        let (root, log) = (rig.root, rig.log)
        let added = LockEntry(fingerprint: fingerprint(Self.first), state: .unreviewed, kind: .journey, name: "b")
        let record = ApprovalRecord(when: Date(), fingerprint: added.fingerprint, kind: .journey, name: "b",
                                    project: log.project, state: .unreviewed)
        let held = Shared<Bool?>(nil)
        let terminal = ScriptedTerminal(["y"]) {
            held.set(FileLock.isHeld(at: JourneyLock.fileLock(worktreeRoot: root)))
            try? Self.first.write(toFile: root + "/xcdev/journeys/b.steps", atomically: true, encoding: .utf8)
            if let line = try? JSONCoding.encoder(pretty: false).encode(record),
               let handle = FileHandle(forWritingAtPath: log.file) {
                handle.seekToEndOfFile()
                handle.write(line + Data("\n".utf8))
                handle.closeFile()
            }
            guard var lock = try? JourneyLock.load(worktreeRoot: root) else { return }
            lock[.journey, "b"] = added
            try? lock.save(worktreeRoot: root)
        }
        _ = try await approve(rig, ["a"], terminal)
        #expect(held.value == false)
        let lock = try lock(rig)
        #expect(lock[.journey, "a"]?.state == .approved && lock[.journey, "a"]?.fingerprint == fingerprint(Self.second))
        #expect(lock[.journey, "b"] == added && rig.log.matches(added, in: rig.log.records()))
    }

    /// A line xcd did not write that turns up while the user reads would be dropped unseen by the save: nothing is
    /// written.
    @Test func aLineWrittenWhileAskingIsNeverDropped() async throws {
        let rig = try await changedJourney()
        defer { rig.remove() }
        let path = rig.root + "/" + JourneyLock.file
        let terminal = ScriptedTerminal(["y"]) {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
            try? (text + Self.conflict + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        let refusal = XcdError(.usage, "xcdev/journeys.lock has lines xcd did not write; review them first",
                               next: "ask the user to run `xcd journey approve --all` in their own terminal")
        await #expect(throws: refusal) { try await approve(rig, ["a"], terminal) }
        #expect(try String(contentsOfFile: path, encoding: .utf8).hasSuffix(Self.conflict + "\n"))
        #expect(try lock(rig)[.journey, "a"]?.fingerprint == fingerprint(Self.first))
        #expect(!rig.log.records().contains { $0.kind == .journey && $0.fingerprint == fingerprint(Self.second) })
    }
}
