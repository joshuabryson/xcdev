import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Ruling P: a lock entry no record matches, for a name this Mac has records of, is walked as an item against the
/// newest recorded version, so the user sees the change before approving it. Only names this Mac never recorded go in
/// the trust question.
extension JourneyApproveTests {
    /// An agent edits journey `a` and sets its lock line to the new fingerprint.
    func handSetChange() async throws -> JourneyRig {
        let rig = try await changedJourney()
        try rig.lock(try rig.entry(journey: "a"))
        return rig
    }

    @Test func aHandSetFingerprintForARecordedNameIsWalkedWithItsDiff() async throws {
        let rig = try await handSetChange()
        defer { rig.remove() }
        let terminal = ScriptedTerminal(["y"])
        let report = try await approve(rig, all: true, terminal)
        #expect(!terminal.text.contains("trust these") && !terminal.text.contains("did not write"))
        #expect(terminal.text.hasPrefix(Self.changedA + "approve journey a? [y/N] "))
        let entry = try #require(try lock(rig)[.journey, "a"])
        #expect(entry == LockEntry(fingerprint: fingerprint(Self.second), state: .approved, kind: .journey, name: "a"))
        #expect(rig.log.matches(entry, in: rig.log.records()))
        #expect(report.text == "approved 1, left 1 as they were\n  approved journey a\n  left hook post-launch")
        #expect(try await list(rig).flagged.isEmpty)
    }

    @Test func aNoToAHandSetFingerprintPutsBackTheNewestRecord() async throws {
        let rig = try await handSetChange()
        defer { rig.remove() }
        let terminal = ScriptedTerminal(["n"])
        let report = try await approve(rig, ["journey:a"], terminal)
        #expect(!terminal.text.contains("trust these") && terminal.text.hasPrefix(Self.changedA))
        #expect(report.text == "approved 0, left 1 as they were\n  left journey a")
        #expect(try lock(rig)[.journey, "a"]
                == LockEntry(fingerprint: fingerprint(Self.first), state: .approved, kind: .journey, name: "a"))
        let after = try await list(rig)
        #expect(after.flagged.isEmpty && after.files.first { $0.name == "a" }?.status == .changed)
    }

    /// The lock line keeps the recorded fingerprint, and only its state is set to `approved`: approve shows the file
    /// as the unreviewed file it is.
    @Test func aHandSetStateShowsTheFileAsUnreviewed() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("b", Self.first)
        let commit = try await commit(rig)
        _ = try await list(rig)
        func handSet() throws {
            var lock = try lock(rig)
            lock[.journey, "b"]?.state = .approved
            try lock.save(worktreeRoot: rig.root)
        }
        let shown = "journey b: new file, unchanged since \(commit.prefix(7)) (unreviewed)\n"
            + "  tap id:gearButton\n  expect id:tapCount\napprove journey b? [y/N] "
        try handSet()
        let refused = ScriptedTerminal(["n"])
        _ = try await approve(rig, ["journey:b"], refused)
        #expect(refused.text == shown)
        #expect(try lock(rig)[.journey, "b"]?.state == .unreviewed)
        try handSet()
        let accepted = ScriptedTerminal(["y"])
        _ = try await approve(rig, ["journey:b"], accepted)
        #expect(accepted.text == shown)
        let entry = try #require(try lock(rig)[.journey, "b"])
        #expect(entry.state == .approved && rig.log.matches(entry, in: rig.log.records()))
    }

    /// Journey `b`'s line was written on another Mac (never recorded here): it alone is in the trust question, and
    /// journey `a`, recorded here, is walked with its diff.
    @Test func onlyANameThisMacNeverRecordedIsInTheTrustQuestion() async throws {
        let rig = try await handSetChange()
        defer { rig.remove() }
        try rig.journey("b", Self.first)
        try rig.lock(try rig.entry(journey: "b"))
        let terminal = ScriptedTerminal(["y", "n"])
        let report = try await approve(rig, all: true, terminal)
        let file = JourneyLock.file
        #expect(terminal.text.hasPrefix("\(file) has entries xcd did not write:\n"
            + "  \(file) has journey b as approved, and the user never approved that on this Mac\n"
            + "trust these 1 lock entries made elsewhere or by hand? [y/N] \n" + Self.changedA))
        #expect(report.text == "approved 0, left 2 as they were\n  trusted 1 lock entries made elsewhere or by hand\n"
                    + "  left journey a\n  left hook post-launch")
        #expect(try lock(rig)[.journey, "a"]?.fingerprint == fingerprint(Self.first))
        #expect(try lock(rig)[.journey, "b"] == rig.entry(journey: "b"))
    }
}
