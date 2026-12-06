import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What approve shows for presets, routes and the hook, and the old version each diff is against.
extension JourneyApproveTests {
    @Test func aChangedPresetShowsBothDefinitions() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", "preset seeded\n" + Self.first)
        try await commit(rig)
        _ = try await list(rig)
        try reconfigure(rig, StepRunnerRig.yaml.replacingOccurrences(of: "[-seed]", with: "[-seed, -more]"))
        let terminal = ScriptedTerminal(["y"])
        _ = try await approve(rig, ["preset:seeded"], terminal)
        #expect(terminal.text.contains("preset seeded: changed\n@@ 3,1 → 3,2\n-     \"-seed\"\n"
                                       + "+     \"-seed\",\n+     \"-more\"\n"))
        let entry = try #require(try lock(rig)[.preset, "seeded"])
        #expect(entry.state == .approved
                && entry.fingerprint == Fingerprints.preset(LaunchPreset(args: ["-seed", "-more"], env: nil)))
        #expect(try await list(rig).subjects.first { $0.name == "seeded" }?.status == .approved)
    }

    @Test func aChangedHookShowsItsCommandAndScript() async throws {
        let yaml = StepRunnerRig.yaml + "\nhooks:\n  post-launch: ./scripts/after.sh\n"
        let rig = try JourneyRig(yaml: yaml)
        defer { rig.remove() }
        try rig.write("scripts/after.sh", "echo after\n")
        try rig.journey("a", Self.first)
        try await commit(rig)
        _ = try await list(rig)
        try reconfigure(rig, yaml.replacingOccurrences(of: "after.sh\n", with: "after.sh -v\n"))
        try rig.write("scripts/after.sh", "echo later\n")
        let terminal = ScriptedTerminal(["y"])
        _ = try await approve(rig, ["hook:post-launch"], terminal)
        #expect(terminal.text.contains("hook post-launch: changed\n@@ 1,1 → 1,1\n- ./scripts/after.sh\n"
                                       + "+ ./scripts/after.sh -v\nscript: scripts/after.sh\n@@ 1,1 → 1,1\n"
                                       + "- echo after\n+ echo later\n"))
        let entry = try #require(try lock(rig)[.hook, "post-launch"])
        #expect(entry.fingerprint == Fingerprints.hook(command: "./scripts/after.sh -v", worktreeRoot: rig.root))
    }

    /// The hook names its script by a path that leaves the worktree and comes back in, so approve shows no script
    /// while the review's fingerprint reads one. A yes approves only what was shown: the command, and no script.
    @Test func theHooksApprovalCoversOnlyWhatWasShown() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        let command = "'\(rig.root)/../\((rig.root as NSString).lastPathComponent)/scripts/after.sh'"
        try reconfigure(rig, StepRunnerRig.yaml + "\nhooks:\n  post-launch: \"\(command)\"\n")
        try rig.write("scripts/after.sh", "echo after\n")
        try rig.journey("a", Self.first)
        try await commit(rig)
        _ = try await list(rig)
        let terminal = ScriptedTerminal(["y"])
        _ = try await approve(rig, ["hook:post-launch"], terminal)
        #expect(terminal.count("approve hook post-launch? [y/N] ") == 1 && !terminal.text.contains("script:"))
        #expect(try lock(rig)[.hook, "post-launch"]?.fingerprint == Fingerprints.hook(command: command, script: nil))
    }

    /// The approved version was committed second of four, and the first is committed again third: the diff is
    /// against the newest commit that holds the approved version.
    @Test func theOldVersionIsTheNewestMatchingCommit() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        let texts = ["1", "2", "1", "4"].map { Self.first + "# version \($0)\n" }
        var commits: [String] = []
        for text in texts {
            try rig.journey("a", text)
            commits.append(try await commit(rig))
        }
        let git = GitHistory(runner: RoutingRunner(fake: rig.fake), root: rig.root)
        func old(_ text: String) async throws -> (commit: String, data: Data)? {
            let entry = LockEntry(fingerprint: fingerprint(text), state: .approved, kind: .journey, name: "a")
            return try await ApprovalDiff.old(for: entry, file: "xcdev/journeys/a.steps", git: git) {
                Fingerprints.of($0)
            }
        }
        let second = try await old(texts[1])
        #expect(second?.commit == commits[1] && second?.data == Data(texts[1].utf8))
        #expect(try await old(texts[0])?.commit == commits[2])
        let entry = LockEntry(fingerprint: fingerprint(texts[1]), state: .approved, kind: .journey, name: "a")
        try await rig.log.append([entry], now: Date())
        try rig.lock(entry)
        let terminal = ScriptedTerminal([])
        _ = try await approve(rig, ["a"], terminal)
        #expect(terminal.text.contains("journey a: changed\n@@ 3,1 → 3,1\n- # version 2\n+ # version 4\n"))
    }

    @Test func withNoMatchingVersionTheWholeFileIsShown() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.first)
        try await rig.approve(journey: "a")
        try rig.journey("a", Self.second)
        try await commit(rig)
        let terminal = ScriptedTerminal(["n"])
        _ = try await approve(rig, ["a"], terminal)
        #expect(terminal.text.contains("journey a: changed\nthe approved version is not in git history; "
                                       + "the whole file follows\n+ tap id:signInButton\n+ expect id:tapCount\n"))
        #expect(ApprovalDiff.text(old: nil, new: "x\n")
                == ["the approved version is not in git history; the whole file follows", "+ x"])
        #expect(ApprovalDiff.text(old: "a\nb\n", new: "a\nc\nd\n") == ["@@ 2,1 → 2,2", "- b", "+ c", "+ d"])
        #expect(ApprovalDiff.text(old: "a\nb\n", new: "a\nx\nb\n") == ["@@ 1,0 → 2,1", "+ x"])
    }

    @Test func aNameWithASpaceCantBeApproved() async throws {
        let seeded = "  seeded: { args: [-seed] }\n"
        let yaml = StepRunnerRig.yaml.replacingOccurrences(of: seeded,
                                                           with: seeded + "  \"my preset\": { args: [-mine] }\n")
        let rig = try JourneyRig(yaml: yaml)
        defer { rig.remove() }
        try rig.journey("a", "preset 'my preset'\n" + Self.first)
        try await commit(rig)
        let cant = "preset my preset can't be approved: the lock can't hold a name with a space; "
            + "rename it in .xcdev.yml\n"
        let terminal = ScriptedTerminal(["y", "y"])
        let report = try await approve(rig, all: true, terminal)
        #expect(terminal.text.contains(cant) && !terminal.text.contains("approve preset my preset?"))
        #expect(report.text == "approved 2, left 1 as they were\n  approved journey a\n  left preset my preset\n"
                    + "  approved hook post-launch")
        let named = ScriptedTerminal(["y"])
        _ = try await approve(rig, ["preset:my preset"], named)
        #expect(named.text.contains(cant))
        #expect(try lock(rig).entries.allSatisfy { $0.name != "my preset" })
    }
}
