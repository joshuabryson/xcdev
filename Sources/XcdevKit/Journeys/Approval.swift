import Foundation

/// The user's terminal, which `xcd journey approve` shows each change on and reads each answer from.
public struct ApproveTerminal: Sendable {
    var interactive: @Sendable () -> Bool
    var write: @Sendable (String) -> Void
    var read: @Sendable () -> String?

    init(interactive: @escaping @Sendable () -> Bool, write: @escaping @Sendable (String) -> Void,
         read: @escaping @Sendable () -> String?) {
        self.interactive = interactive
        self.write = write
        self.read = read
    }

    /// Standard input and output; with `json`, what approve writes goes to standard error (`writer`).
    public static func live(json: Bool = false) -> ApproveTerminal {
        let toStandardOutput: @Sendable (String) -> Void = { text in
            fputs(text, stdout)
            fflush(stdout)
        }
        return ApproveTerminal(
            interactive: {
                ApproveTerminal.interactive(stdin: isatty(STDIN_FILENO) == 1, stdout: isatty(STDOUT_FILENO) == 1)
            },
            write: writer(json: json, stdout: toStandardOutput, stderr: { StandardError.write($0) }),
            read: { readLine() })
    }

    /// Where approve writes its prompts, diffs and listing: standard output, or with `--json` standard error, so
    /// standard output holds only the one JSON object the command prints (Ruling U).
    static func writer(json: Bool, stdout: @escaping @Sendable (String) -> Void,
                       stderr: @escaping @Sendable (String) -> Void) -> @Sendable (String) -> Void {
        json ? stderr : stdout
    }

    /// Approve asks only when standard input and standard output are both terminals, so an agent's shell can't answer
    /// it: `xcd journey approve --all | cat` has a terminal on stdin alone (Review Focus 5).
    static func interactive(stdin: Bool, stdout: Bool) -> Bool { stdin && stdout }

    /// `y` or `yes`, in any case, with spaces around it.
    static func isYes(_ answer: String?) -> Bool {
        guard let word = answer?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return word == "y" || word == "yes"
    }

    /// Writes the question and reads the answer. Anything but a yes is a no, the end of input too.
    func ask(_ question: String) -> Bool {
        write(question)
        guard let answer = read() else {
            write("\n")
            return false
        }
        return Self.isYes(answer)
    }
}

/// What `xcd journey approve` did: each item approved or left, each name with nothing waiting, the answer to the trust
/// question, and the lines xcd did not write that it removed. It is the user's own choice, so it never fails.
public struct ApproveReport: Reportable {
    enum Outcome: String, Codable, Sendable { case approved, left, nothingToApprove = "nothing_to_approve" }

    struct Item: Codable, Sendable, Equatable {
        let kind: LockEntry.Kind
        let name: String
        let outcome: Outcome
    }

    /// The trust question's answer: the flagged entries were trusted, or repaired.
    enum Trust: String, Codable, Sendable { case trusted, repaired }

    let items: [Item]
    /// Nil when the trust question was not asked.
    let trust: Trust?
    /// How many entries the trust question named.
    let flaggedEntries: Int
    /// How many lines xcd did not write were removed from the lock.
    let removedLines: Int
    /// Said after the rest: git ignores the lock.
    let notes: [String]
    let worktree: String

    private enum CodingKeys: String, CodingKey {
        case items, trust, flaggedEntries, removedLines, notes, worktree
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
        try container.encodeIfPresent(trust, forKey: .trust)
        try container.encode(flaggedEntries, forKey: .flaggedEntries)
        try container.encode(removedLines, forKey: .removedLines)
        if !notes.isEmpty { try container.encode(notes, forKey: .notes) }
        try container.encode(worktree, forKey: .worktree)
    }

    public var envelopeWorktree: String? { worktree }

    public var text: String {
        let approved = items.filter { $0.outcome == .approved }.count
        let left = items.filter { $0.outcome == .left }.count
        var lines = ["approved \(approved), left \(left) as they were"]
        if let trust { lines.append("  \(trust.rawValue) \(flaggedEntries) lock entries made elsewhere or by hand") }
        if removedLines > 0 {
            lines.append("  removed \(removedLines) \(removedLines == 1 ? "line" : "lines") xcd did not write from "
                         + JourneyLock.file)
        }
        lines += items.map { item in
            let label = "\(item.kind.rawValue) \(VisibleText.of(item.name))"
            switch item.outcome {
            case .approved: return "  approved \(label)"
            case .left: return "  left \(label)"
            case .nothingToApprove: return "  nothing to approve for \(label)"
            }
        }
        lines += notes.map { "note: " + $0 }
        return lines.joined(separator: "\n")
    }
}

/// `xcd journey approve`.
extension JourneyService {
    /// The user's command (spec §9.4): shows each change to a path, journey, preset, route or hook as a diff, asks
    /// y/N, and writes each `approved` entry to the lock and its record to the approval log. It is refused without a
    /// terminal on both sides, or with nothing named, before anything is read. `all` walks everything changed, deleted
    /// or unreviewed, after asking once whether to trust the lock's entries that xcd did not write. Every question is
    /// asked first; then, holding the lock every review holds, the lock as it is then gets the answers, so a review in
    /// between loses nothing.
    public func approve(_ names: [String], all: Bool, terminal: ApproveTerminal,
                        in ctx: inout WorktreeContext) async throws -> ApproveReport {
        guard terminal.interactive() else { throw Self.usersOnly(names, all: all) }
        guard all || !names.isEmpty else {
            throw XcdError(.usage, "name what to approve, or pass --all",
                           next: "see what is waiting with `xcd journey list`")
        }
        let root = ctx.location.worktreeRoot
        if !all, !(try JourneyLock.load(worktreeRoot: root)).unreadable.isEmpty { throw Self.unwrittenLines }
        let library = StepLibrary(worktreeRoot: root) { _ in
            throw XcdError(.internalError, "approving reads no step lines")
        }
        let review = try await review(library, in: ctx)
        let log = ApprovalLog.at(globalPaths: globalPaths, projectRoot: ctx.location.projectRoot)
        let walk = try Self.walk(review, library: library, log: log,
                                 versions: ApprovalVersions(root: root, tracked: Self.tracked(in: ctx),
                                                            git: GitHistory(runner: runner, root: root)))
        let named = try walk.resolve(names)
        let flags = all ? walk.flags : walk.flags.only(named)
        var answers = ApprovalAnswers(flags: flags)
        var lock = walk.lock
        if !flags.isEmpty { terminal.write(flags.listing) }
        if flags.count > 0 {
            let trusted = terminal.ask("trust these \(flags.count) lock entries made elsewhere or by hand? [y/N] ")
            answers.trust = trusted
            _ = flags.apply(trusted, to: &lock, records: log.records())
        }
        for item in walk.items(in: lock) where all ? item.waiting : named.contains(item.key) {
            let earlier = !flags.isEmpty || !answers.decisions.isEmpty
            answers.decisions.append(try await walk.ask(item, on: terminal, after: earlier))
        }
        try await write(answers, log: log, root: root)
        return answers.report(named: named, notes: review.ignoredNote.map { [$0] } ?? [], worktree: ctx.state.name)
    }

    /// What approve walks: the lock as the review left it, with its flags, and each hand-set entry for a name this
    /// Mac has records of put back as its newest record has it (Ruling P).
    private static func walk(_ review: LockReview, library: StepLibrary, log: ApprovalLog,
                             versions: ApprovalVersions) throws -> ApprovalWalk {
        var (lock, lines) = try lockLines(worktreeRoot: versions.root)
        let flags = LockFlags(lock, records: log.records(), log: log, removed: review.removed, unreadable: lines)
        for entry in flags.restored { lock[entry.kind, entry.name] = entry }
        let tree = [(StepFileKind.path, LockEntry.Kind.path), (.journey, .journey)].flatMap { fileKind, kind in
            library.names(fileKind).compactMap { StepFileID(kind, $0) }
        }
        return ApprovalWalk(review: review, lock: lock, flags: flags, tree: Set(tree), versions: versions)
    }

    /// Writes the answers to the lock as it is now, holding the lock every review holds: the hand-set entries put back
    /// (Ruling P), the trust answer, then each yes by key. The log is appended first, then the lock saved, so a crash
    /// in between leaves a record with no entry, which is harmless. Saving drops the lines xcd did not write, so a line
    /// that turned up while the user read, which they have not seen, stops the write.
    private func write(_ answers: ApprovalAnswers, log: ApprovalLog, root: String) async throws {
        try await FileLock.withLock(at: JourneyLock.fileLock(worktreeRoot: root)) {
            let (fresh, lines) = try Self.lockLines(worktreeRoot: root)
            let seen = answers.flags.unreadable.map(\.text)
            guard lines.allSatisfy({ seen.contains($0.text) }) else { throw Self.unwrittenLines }
            var lock = fresh
            var entries: [LockEntry] = []
            var deletions: [(kind: LockEntry.Kind, name: String)] = []
            for entry in answers.flags.restored { lock[entry.kind, entry.name] = entry }
            if let trusted = answers.trust {
                (entries, deletions) = answers.flags.apply(trusted, to: &lock, records: log.records())
            }
            for decision in answers.decisions where decision.approved {
                let item = decision.item
                if item.change == .deleted {
                    lock[item.kind, item.name] = nil
                    deletions.append((item.kind, item.name))
                } else if let entry = decision.entry {
                    lock[item.kind, item.name] = entry
                    entries.append(entry)
                }
            }
            if !entries.isEmpty { try await log.append(entries, now: now()) }
            for gone in deletions { try await log.appendDeletion(kind: gone.kind, name: gone.name, now: now()) }
            if lock != fresh || !fresh.unreadable.isEmpty { try lock.save(worktreeRoot: root) }
        }
    }

    /// The lock, and the text of each line in it that xcd does not write, by number: a line that is not UTF-8 with its
    /// bad bytes replaced.
    private static func lockLines(worktreeRoot root: String) throws -> (JourneyLock, [(number: Int, text: String)]) {
        let path = root + "/" + JourneyLock.file
        guard FileManager.default.fileExists(atPath: path) else { return (JourneyLock(entries: []), []) }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let lock = JourneyLock.parse(data)
        let lines = JourneyLock.lines(of: data)
        return (lock, lock.unreadable.map { ($0, $0 <= lines.count ? lines[$0 - 1].text : "") })
    }

    /// Approve run without a terminal on both sides.
    private static func usersOnly(_ names: [String], all: Bool) -> XcdError {
        let words = names.map(Shell.quote) + (all ? ["--all"] : [])
        let command = "xcd journey approve " + (words.isEmpty ? "<names>" : words.joined(separator: " "))
        return XcdError(.usage, "xcd journey approve is the user's command: it runs only in their own terminal",
                        next: "ask the user to run `\(command)` in their terminal")
    }

    /// A named approve would save the lock without its lines xcd did not write, which the user has not seen.
    private static var unwrittenLines: XcdError {
        XcdError(.usage, "\(JourneyLock.file) has lines xcd did not write; review them first",
                 next: "ask the user to run `xcd journey approve --all` in their own terminal")
    }
}

/// What the user answered: the trust question, if it was asked, and each item.
private struct ApprovalAnswers: Sendable {
    /// The flags the trust question named.
    let flags: LockFlags
    var trust: Bool?
    var decisions: [ApprovalDecision] = []

    init(flags: LockFlags) { self.flags = flags }

    /// Each item approved or left, then each name with nothing waiting and nothing flagged.
    func report(named: [String], notes: [String], worktree: String) -> ApproveReport {
        var items = decisions.map { decision in
            ApproveReport.Item(kind: decision.item.kind, name: decision.item.name,
                               outcome: decision.approved ? .approved : .left)
        }
        let covered = Set(decisions.map(\.item.key)).union(flags.keys)
        for key in named where !covered.contains(key) {
            guard let (kind, name) = LockEntry.Kind.parse(key: key) else { continue }
            items.append(ApproveReport.Item(kind: kind, name: name, outcome: .nothingToApprove))
        }
        return ApproveReport(items: items, trust: trust.map { $0 ? .trusted : .repaired }, flaggedEntries: flags.count,
                             removedLines: flags.unreadable.count, notes: notes, worktree: worktree)
    }
}
