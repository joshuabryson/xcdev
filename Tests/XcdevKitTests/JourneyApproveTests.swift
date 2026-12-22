import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A terminal that answers `answers` in turn and keeps what was written. `beforeReading` runs before each answer is
/// read, as another xcd would while the user reads a diff.
final class ScriptedTerminal: Sendable {
    let written = Shared<[String]>([])
    let answers: Shared<[String]>
    let isInteractive: Bool
    let beforeReading: (@Sendable () -> Void)?

    init(_ answers: [String], interactive: Bool = true, beforeReading: (@Sendable () -> Void)? = nil) {
        self.answers = Shared(answers)
        isInteractive = interactive
        self.beforeReading = beforeReading
    }

    var terminal: ApproveTerminal {
        ApproveTerminal(interactive: { self.isInteractive }, write: { text in self.written.change { $0.append(text) } },
                        read: { self.next() })
    }

    /// Everything written, as one text.
    var text: String { written.value.joined() }

    /// How many times `text` was written.
    func count(_ text: String) -> Int { self.text.components(separatedBy: text).count - 1 }

    private func next() -> String? {
        beforeReading?()
        var answer: String?
        answers.change { if !$0.isEmpty { answer = $0.removeFirst() } }
        return answer
    }
}

/// `xcd journey approve` over `JourneyRig`: refused without a terminal on both sides, it shows each change as a diff,
/// asks y/N, and writes what the user approved to the lock and the approval log.
@Suite struct JourneyApproveTests {
    static let first = "tap id:gearButton\nexpect id:tapCount\n"
    static let second = "tap id:signInButton\nexpect id:tapCount\n"
    static let refusal = "xcd journey approve is the user's command: it runs only in their own terminal"
    /// What approve shows for journey `a` changed from `first` to `second`.
    static let changedA = "journey a: changed\n@@ 1,1 → 1,1\n- tap id:gearButton\n+ tap id:signInButton\n"

    func approve(_ rig: JourneyRig, _ names: [String] = [], all: Bool = false,
                 _ terminal: ScriptedTerminal) async throws -> ApproveReport {
        try await rig.service.approve(names, all: all, terminal: terminal.terminal, in: &rig.ctx)
    }

    /// Stages everything and commits it; the commit.
    @discardableResult
    func commit(_ rig: JourneyRig) async throws -> String {
        try TempProject.git(["add", "-A"], in: rig.root)
        try TempProject.git(["-c", "user.name=xcd", "-c", "user.email=xcd@example.com", "commit", "-q", "-m", "Change"],
                            in: rig.root)
        let head = try await RoutingRunner(fake: rig.fake).run(Invocation.git(["rev-parse", "HEAD"], in: rig.root))
        return head.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func lock(_ rig: JourneyRig) throws -> JourneyLock { try JourneyLock.load(worktreeRoot: rig.root) }

    func list(_ rig: JourneyRig) async throws -> JourneyListReport { try await rig.service.list(in: &rig.ctx) }

    func fingerprint(_ text: String) -> String { Fingerprints.of(Data(text.utf8)) }

    /// Writes `.xcdev.yml` and gives the context the config it holds, as the next command would load it.
    func reconfigure(_ rig: JourneyRig, _ yaml: String) throws {
        try rig.write(ConfigLoader.fileName, yaml)
        rig.ctx = WorktreeContext(location: rig.ctx.location, config: try ConfigLoader.parse(main: yaml),
                                  state: rig.ctx.state)
    }

    /// Journey `a` committed and approved as `first`, then edited to `second`.
    func changedJourney() async throws -> JourneyRig {
        let rig = try JourneyRig()
        try rig.journey("a", Self.first)
        try await commit(rig)
        try await rig.approve(journey: "a")
        try rig.journey("a", Self.second)
        return rig
    }

    /// Review Focus 5: `xcd journey approve --all | cat` has a terminal on stdin only, and is refused as with none,
    /// before the lock is reviewed or anything is written.
    @Test func refusedWithoutATerminalOnEitherSide() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.first)
        try await commit(rig)
        let terminal = ScriptedTerminal(["y"], interactive: false)
        let named = XcdError(.usage, Self.refusal,
                             next: "ask the user to run `xcd journey approve journey:a` in their terminal")
        await #expect(throws: named) { try await approve(rig, ["journey:a"], terminal) }
        let all = XcdError(.usage, Self.refusal,
                           next: "ask the user to run `xcd journey approve --all` in their terminal")
        await #expect(throws: all) { try await approve(rig, all: true, terminal) }
        #expect(terminal.written.value.isEmpty && terminal.answers.value == ["y"])
        #expect(!Disk.exists(rig.root + "/" + JourneyLock.file) && rig.log.records().isEmpty)
        #expect(!ApproveTerminal.interactive(stdin: true, stdout: false))
        #expect(!ApproveTerminal.interactive(stdin: false, stdout: true))
        #expect(ApproveTerminal.interactive(stdin: true, stdout: true))
    }

    @Test func nothingNamedIsRefused() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        let terminal = ScriptedTerminal([])
        let refusal = XcdError(.usage, "name what to approve, or pass --all",
                               next: "see what is waiting with `xcd journey list`")
        await #expect(throws: refusal) { try await approve(rig, [], terminal) }
        #expect(terminal.written.value.isEmpty)
    }

    @Test func aYesApprovesAChangeAndShowsTheDiff() async throws {
        let rig = try await changedJourney()
        defer { rig.remove() }
        let terminal = ScriptedTerminal(["y"])
        let report = try await approve(rig, ["a"], terminal)
        #expect(terminal.text.contains(Self.changedA))
        #expect(terminal.count("approve journey a? [y/N] ") == 1)
        let entry = try #require(try lock(rig)[.journey, "a"])
        #expect(entry.state == .approved && entry.fingerprint == fingerprint(Self.second))
        #expect(rig.log.matches(entry, in: rig.log.records()))
        #expect(report.text == "approved 1, left 0 as they were\n  approved journey a")
        let run = try await rig.run(["a"])
        #expect(run.failure == nil && run.results.map(\.result) == [.passed])
        #expect(run.results.map(\.status) == [.approved])
    }

    @Test func aNoLeavesItWaiting() async throws {
        let rig = try await changedJourney()
        defer { rig.remove() }
        let records = rig.log.records()
        let report = try await approve(rig, ["journey:a"], ScriptedTerminal(["n"]))
        #expect(report.text == "approved 0, left 1 as they were\n  left journey a")
        // The end of input is a no too.
        let ended = try await approve(rig, ["journey:a"], ScriptedTerminal([]))
        #expect(ended.text == report.text)
        #expect(try lock(rig)[.journey, "a"]?.fingerprint == fingerprint(Self.first))
        #expect(rig.log.records().filter { $0.kind == .journey } == records)
        #expect(try await list(rig).files.first { $0.name == "a" }?.status == .changed)
    }

    /// Ruling U: with `--json` the prompts and diffs go to standard error, so standard output holds only the one JSON
    /// object the command prints after them.
    @Test func withJSONStandardOutputHoldsOneObject() async throws {
        let rig = try await changedJourney()
        defer { rig.remove() }
        let (out, err) = (Shared(""), Shared(""))
        let write = ApproveTerminal.writer(json: true, stdout: { text in out.change { $0 += text } },
                                           stderr: { text in err.change { $0 += text } })
        let scripted = ScriptedTerminal(["y"]).terminal
        let terminal = ApproveTerminal(interactive: { true }, write: write, read: scripted.read)
        let report = try await rig.service.approve(["a"], all: false, terminal: terminal, in: &rig.ctx)
        out.change { $0 += Renderer.report(report, command: "journey approve", format: .json, notes: []) + "\n" }
        let object = try JSONSerialization.jsonObject(with: Data(out.value.utf8))
        #expect((object as? [String: Any])?["ok"] as? Bool == true)
        #expect(err.value.hasPrefix(Self.changedA) && err.value.hasSuffix("approve journey a? [y/N] "))
    }

    @Test func onlyYOrYesIsYes() {
        #expect(["y", "Y", "yes", " YES ", "Yes\t"].allSatisfy(ApproveTerminal.isYes))
        #expect(!["", "n", "no", "yep", "y es", "ye", "yes please"].contains(where: ApproveTerminal.isYes))
        #expect(!ApproveTerminal.isYes(nil))
    }

    @Test func anUnreviewedFileShowsItsContents() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("b", Self.first)
        let commit = try await commit(rig)
        let terminal = ScriptedTerminal(["yes"])
        let report = try await approve(rig, ["b"], terminal)
        #expect(terminal.text.contains("journey b: new file, unchanged since \(commit.prefix(7)) (unreviewed)\n"
                                       + "  tap id:gearButton\n  expect id:tapCount\n"))
        #expect(terminal.text.hasSuffix("approve journey b? [y/N] "))
        let entry = try #require(try lock(rig)[.journey, "b"])
        #expect(entry.state == .approved && entry.fingerprint == fingerprint(Self.first))
        #expect(report.text == "approved 1, left 0 as they were\n  approved journey b")
    }

    @Test func aDeletionYesRemovesTheEntry() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.first)
        try await commit(rig)
        try await rig.approve(journey: "a")
        try FileManager.default.removeItem(atPath: rig.root + "/xcdev/journeys/a.steps")
        try await commit(rig)
        let terminal = ScriptedTerminal(["y"])
        let report = try await approve(rig, ["a"], terminal)
        #expect(terminal.text.contains("journey a: deleted; approving removes it from the lock\n@@ 1,2 → 0,0\n"
                                       + "- tap id:gearButton\n- expect id:tapCount\n"))
        #expect(try lock(rig)[.journey, "a"] == nil)
        #expect(rig.log.records().last.map { [$0.kind.rawValue, $0.name, $0.state.rawValue] }
                == ["journey", "a", "deleted"])
        #expect(report.text == "approved 1, left 0 as they were\n  approved journey a")
        let later = try await list(rig)
        #expect(later.flagged.isEmpty && !later.files.contains { $0.name == "a" })
    }

    @Test func allWalksEverythingWaitingInOrder() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/p.steps", Self.first)
        try rig.journey("a", Self.first)
        try rig.journey("b", "preset seeded\n" + Self.first)
        try await commit(rig)
        _ = try await list(rig)
        try rig.write("xcdev/paths/p.steps", Self.second)
        try rig.journey("b", "preset seeded\n" + Self.second)
        try reconfigure(rig, StepRunnerRig.yaml.replacingOccurrences(of: "[-seed]", with: "[-seed, -more]"))
        let terminal = ScriptedTerminal(["y", "n", "y", "y"])
        let report = try await approve(rig, all: true, terminal)
        let headers = [
            "path p: changed", "journey a: new file", "journey b: changed", "preset seeded: changed",
            "hook post-launch: new file",
        ]
        let places = headers.map { terminal.text.range(of: $0)?.lowerBound }
        #expect(places.allSatisfy { $0 != nil } && places.compactMap { $0 } == places.compactMap { $0 }.sorted())
        #expect(!terminal.text.contains("trust these"))
        #expect(report.text == "approved 3, left 2 as they were\n  approved path p\n  left journey a\n"
                    + "  approved journey b\n  approved preset seeded\n  left hook post-launch")
        let after = try await list(rig)
        #expect(after.waiting.isEmpty && after.flagged.isEmpty)
    }

    @Test func aNamedItemWithNothingWaitingSaysSo() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.first)
        try await rig.approve(journey: "a")
        let terminal = ScriptedTerminal(["y"])
        let report = try await approve(rig, ["journey:a"], terminal)
        #expect(report.text == "approved 0, left 0 as they were\n  nothing to approve for journey a")
        #expect(terminal.written.value.isEmpty)
    }

    @Test func anAmbiguousBareNameAsksForTheKind() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.write("xcdev/paths/cart.steps", Self.first)
        try rig.journey("cart", Self.first)
        try await commit(rig)
        let terminal = ScriptedTerminal(["y"])
        let ambiguous = XcdError(.usage, "'cart' is more than one thing", next: "name one: path:cart, journey:cart")
        await #expect(throws: ambiguous) { try await approve(rig, ["cart"], terminal) }
        #expect(terminal.written.value.isEmpty)
        _ = try await approve(rig, ["journey:cart"], terminal)
        #expect(try lock(rig)[.journey, "cart"]?.state == .approved && lock(rig)[.path, "cart"]?.state == .unreviewed)
    }

    @Test func anUnknownNameSuggestsOne() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("cart", Self.first)
        try await commit(rig)
        let terminal = ScriptedTerminal(["y"])
        await #expect(throws: XcdError(.usage, "nothing named 'crat' is waiting for approval",
                                       next: "did you mean 'cart'?")) {
            try await approve(rig, ["crat"], terminal)
        }
        await #expect(throws: XcdError(.usage, "no journey named 'crt'", next: "did you mean 'journey:cart'?")) {
            try await approve(rig, ["journey:crt"], terminal)
        }
        #expect(terminal.written.value.isEmpty)
    }

    @Test func approveCarriesTheNoteWhenGitIgnoresTheLock() async throws {
        let rig = try await changedJourney()
        defer { rig.remove() }
        let note = "git ignores xcdev/journeys.lock (.gitignore:1: xcdev/journeys.lock), so the approvals in it are "
            + "not committed: add !xcdev/journeys.lock after that line"
        let plain = try await approve(rig, ["journey:a"], ScriptedTerminal(["n"]))
        #expect(plain.notes.isEmpty && !plain.text.contains("note:"))
        try rig.write(".gitignore", "xcdev/journeys.lock\n")
        let report = try await approve(rig, ["journey:a"], ScriptedTerminal(["n"]))
        #expect(report.notes == [note] && report.text.hasSuffix("\nnote: " + note))
    }
}
