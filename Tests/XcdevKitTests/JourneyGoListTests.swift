import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd journey go` and `xcd journey list` over `JourneyRig`: `go` relaunches the app and runs a path that may run,
/// refusing one that waits for the user before it touches the simulator, and `list` shows every file's status.
@Suite struct JourneyGoListTests {
    static let steps = "tap id:gearButton\nexpect id:tapCount\n"
    static let flag = "xcdev/journeys.lock has entries xcd did not write; "
        + "ask the user to run `xcd journey approve --all`"

    private func go(_ rig: JourneyRig, _ name: String = "cart") async throws -> UIStepsReport {
        try await rig.service.go(name, device: nil, parse: StepTestParser.parse, in: &rig.ctx)
    }

    private func list(_ rig: JourneyRig) async throws -> JourneyListReport {
        try await rig.service.list(in: &rig.ctx)
    }

    private func commit(_ rig: JourneyRig) throws {
        try TempProject.git(["add", "-A"], in: rig.root)
        try TempProject.git(["-c", "user.name=xcd", "-c", "user.email=xcd@example.com", "commit", "-q", "-m", "Change"],
                            in: rig.root)
    }

    private func approve(_ rig: JourneyRig, path name: String) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: rig.root + "/xcdev/paths/\(name).steps"))
        let entry = LockEntry(fingerprint: Fingerprints.of(data), state: .approved, kind: .path, name: name)
        try await rig.log.append([entry], now: Date())
        try rig.lock(entry)
    }

    @Test func goRelaunchesAndRunsThePath() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", Self.steps)
        let report = try await go(rig)
        #expect(report.failure == nil && report.reached == "cart" && report.total == 2)
        #expect(rig.steps.launches.count == 1)
        #expect(report.outcome.done.map(\.text) == ["tap id:gearButton", "expect id:tapCount"])
        #expect(report.text.hasPrefix("reached cart on iphone in "))
        #expect(!report.text.contains("pass") && !report.text.contains("verif"))
        #expect(rig.xcodebuild.runs.isEmpty)
    }

    @Test func goRefusesAChangedPath() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", Self.steps)
        try await approve(rig, path: "cart")
        try rig.write("xcdev/paths/cart.steps", "# edited\n" + Self.steps)
        let next = "try your edit with `xcd ui steps xcdev/paths/cart.steps`, "
            + "and ask the user to run `xcd journey approve path:cart`"
        await #expect(throws: XcdError(.approvalNeeded, "path cart is changed", next: next)) {
            try await go(rig)
        }
        #expect(!rig.fake.commandLines.contains { $0.contains("simctl") })
    }

    /// Ruling Q: a path blocked by a changed preset names the preset, and its `next:` is the preset's approval.
    @Test func goOnABlockedPathNamesWhatBlocksItAndItsApproval() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", "preset seeded\n" + Self.steps)
        try commit(rig)
        _ = try await list(rig)
        let yaml = StepRunnerRig.yaml.replacingOccurrences(of: "[-seed]", with: "[-seed, -more]")
        try rig.write(ConfigLoader.fileName, yaml)
        rig.ctx = WorktreeContext(location: rig.ctx.location, config: try ConfigLoader.parse(main: yaml),
                                  state: rig.ctx.state)
        let blocked = XcdError(.approvalNeeded, "path cart is blocked: preset seeded (changed)",
                               next: "ask the user to run `xcd journey approve preset:seeded` in their own terminal")
        await #expect(throws: blocked) { try await go(rig) }
        #expect(!rig.fake.commandLines.contains { $0.contains("simctl") })
    }

    /// Ruling Q: a path whose preset `.xcdev.local.yml` redefines gets the run's overridden message and `next:`.
    @Test func goOnAnOverriddenPathGivesTheOverridesNext() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", "preset seeded\n" + Self.steps)
        let merged = try ConfigLoader.parse(main: StepRunnerRig.yaml, local: "presets:\n  seeded: { args: [-other] }\n")
        rig.ctx = WorktreeContext(location: rig.ctx.location, config: merged, state: rig.ctx.state)
        let message = "preset seeded is redefined in .xcdev.local.yml, so the journeys that use it can't run"
        let overridden = XcdError(.approvalNeeded, message,
                                  next: "remove the override from .xcdev.local.yml, or ask the user")
        await #expect(throws: overridden) { try await go(rig) }
        #expect(!rig.fake.commandLines.contains { $0.contains("simctl") })
    }

    @Test func goRunsWithAFlaggedLockAndSaysSo() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", Self.steps)
        let data = try Data(contentsOf: URL(fileURLWithPath: rig.root + "/xcdev/paths/cart.steps"))
        try rig.lock(LockEntry(fingerprint: Fingerprints.of(data), state: .approved, kind: .path, name: "cart"))
        let report = try await go(rig)
        #expect(report.failure == nil && report.reached == "cart" && rig.steps.launches.count == 1)
        #expect(report.notes == [Self.flag])
        #expect(report.text.hasSuffix("\nnote: " + Self.flag))
    }

    @Test func goNamesAPathThatIsNotThere() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", Self.steps)
        await #expect(throws: XcdError(.usage, "no path named 'cartt'", next: "did you mean 'cart'?")) {
            try await go(rig, "cartt")
        }
        #expect(rig.fake.commandLines.filter { $0.contains("simctl") }.isEmpty)
    }

    @Test func listShowsEveryStatusAndWhatToAsk() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/home.steps", "wait id:tapCount\n")
        try rig.write("xcdev/paths/login.steps", "wait id:tapCount\n")
        try rig.write("xcdev/journeys/u.steps", Self.steps)
        try rig.write("xcdev/journeys/b.steps", "from login\nexpect id:tapCount\n")
        try commit(rig)
        try await approve(rig, path: "home")
        try await approve(rig, path: "login")
        try rig.write("xcdev/paths/login.steps", "# edited\nwait id:tapCount\n")
        try rig.journey("n", Self.steps)
        let report = try await list(rig)
        #expect(report.failure == nil)
        let expected = [
            "path     home         approved",
            "path     login        changed",
            "journey  b            blocked: path login (changed)",
            "journey  n            new",
            "journey  u            unreviewed",
            "hook     post-launch  unreviewed",
            "3 journeys, 2 paths: 1 new, 2 unreviewed, 1 waiting for approval",
            "next: ask the user to run `xcd journey approve path:login` in their own terminal",
        ].joined(separator: "\n")
        #expect(report.text == expected)
    }

    @Test func listShowsAnEmptyProject() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        let report = try await list(rig)
        #expect(report.failure == nil)
        #expect(report.text.hasSuffix("0 journeys, 0 paths: 0 new, 0 unreviewed, 0 waiting for approval"))
    }

    /// A listing exits 0 with a flagged lock and a bad file name, and says both.
    @Test func listShowsFlagsAndBadNames() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/Bad Name.steps", Self.steps)
        try rig.journey("a", Self.steps)
        try rig.lock(try rig.entry(journey: "a"))
        let report = try await list(rig)
        #expect(report.failure == nil)
        let flag = "xcdev/journeys.lock has journey a as approved, and the user never approved that on this Mac"
        let issue = "xcdev/paths/Bad Name.steps: 'Bad Name' is not a step file name: use lower case letters, "
            + "digits, and -, with / between folders"
        let tail = ["flagged: " + flag, "invalid: " + issue,
                    "1 journeys, 0 paths: 1 new, 0 unreviewed, 0 waiting for approval",
                    "next: ask the user to run `xcd journey approve --all` in their own terminal",
        ]
        #expect(report.text.hasSuffix(tail.joined(separator: "\n")))
        #expect(report.text.hasPrefix("journey  a            approved\n"))
    }

    @Test func listAddsUnreviewedEntriesLikeEveryJourneyCommand() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.steps)
        try commit(rig)
        #expect(try JourneyLock.load(worktreeRoot: rig.root).entries.isEmpty)
        let report = try await list(rig)
        #expect(report.text.hasPrefix("journey  a            unreviewed\n"))
        let entries = try JourneyLock.load(worktreeRoot: rig.root).entries
        #expect(entries.map(\.key) == ["journey:a", "hook:post-launch"])
        #expect(entries.allSatisfy { $0.state == .unreviewed })
    }

    static let ignored = "git ignores xcdev/journeys.lock (.gitignore:1: xcdev/journeys.lock), so the approvals in it "
        + "are not committed: add !xcdev/journeys.lock after that line"

    @Test func goAndListCarryTheNoteWhenGitIgnoresTheLock() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", Self.steps)
        try rig.write(".gitignore", "xcdev/journeys.lock\n")
        let went = try await go(rig)
        #expect(went.notes == [Self.ignored] && went.text.hasSuffix("\nnote: " + Self.ignored))
        let listed = try await list(rig)
        #expect(listed.notes == [Self.ignored] && listed.text.hasSuffix("\nnote: " + Self.ignored))
        let json = Renderer.report(listed, command: "journey list", format: .json, notes: [])
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        #expect((object?["data"] as? [String: Any])?["notes"] as? [String] == [Self.ignored])
    }

    @Test func goAndListCarryNoNoteWhenTheLockIsNotIgnored() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", Self.steps)
        #expect(try await go(rig).notes.isEmpty)
        let listed = try await list(rig)
        #expect(listed.notes.isEmpty && !listed.text.contains("note:"))
    }
}
