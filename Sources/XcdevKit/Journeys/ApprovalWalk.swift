import Foundation

/// One thing approve asks about: a path, journey, preset, route or hook whose lock entry waits for the user.
struct ApprovalItem: Sendable {
    enum Change: Sendable { case changed, unreviewed, deleted, unlockable }

    let kind: LockEntry.Kind
    let name: String
    let change: Change
    /// The lock's entry for it; nil when the lock has none yet.
    let entry: LockEntry?
    /// What it holds now, read once, so a yes approves what was shown; nil when it is deleted or can't be approved.
    let current: CurrentVersion?
    /// Whether `--all` walks it: everything but a name the lock can't hold that nothing waits on.
    var waiting = true

    var key: String { "\(kind.rawValue):\(name)" }
    /// `<kind> <name>`, made visible: a preset's or route's name comes from `.xcdev.yml`.
    var label: String { "\(kind.rawValue) \(VisibleText.of(name))" }
}

/// What the user answered about an item, and the `approved` entry a yes writes; nil for a deletion, whose yes removes
/// the entry, and for an item that can't be approved.
struct ApprovalDecision: Sendable {
    let item: ApprovalItem
    let entry: LockEntry?
    let approved: Bool
}

/// The lock's entries xcd did not write, which approve asks the user once to trust, and its lines that are not lines
/// xcd writes, which saving removes whatever the answer (spec §9.5). An entry no record matches, for a name this Mac
/// has records of, is not in the question (Ruling P): it was not made elsewhere, so approve puts it back as its newest
/// record has it and walks it as an item, showing the change before any yes.
struct LockFlags: Sendable {
    /// Entries no record matches, for names this Mac never recorded: made on another Mac, or before a fresh clone.
    var unrecorded: [LockEntry]
    /// Definitions removed from the lock without an approved deletion.
    var removed: [(kind: LockEntry.Kind, name: String)]
    /// The lines xcd does not write, by number, with their text.
    var unreadable: [(number: Int, text: String)]
    /// For each entry no record matches whose name this Mac has records of, the entry its newest record that is not a
    /// deletion gives: what approve puts back, and walks the item against. A yes replaces it; anything else keeps it.
    var restored: [LockEntry] = []

    /// How many entries the trust question names.
    var count: Int { unrecorded.count + removed.count }
    var isEmpty: Bool { count == 0 && unreadable.isEmpty }
    var keys: Set<String> { Set(unrecorded.map(\.key) + removed.map { "\($0.kind.rawValue):\($0.name)" }) }

    /// Only the entries `keys` names, and no lines.
    func only(_ keys: [String]) -> LockFlags {
        LockFlags(unrecorded: unrecorded.filter { keys.contains($0.key) },
                  removed: removed.filter { keys.contains("\($0.kind.rawValue):\($0.name)") }, unreadable: [],
                  restored: restored.filter { keys.contains($0.key) })
    }

    /// Each flagged entry and line, under the flag's message, made visible: anyone can write the lock's lines.
    var listing: String {
        let file = JourneyLock.file
        let lines = ["\(file) has entries xcd did not write:"]
            + unrecorded.map {
                "  \(file) has \($0.kind.rawValue) \(VisibleText.of($0.name)) as \($0.state.rawValue), "
                    + "and the user never approved that on this Mac"
            }
            + removed.map {
                "  \($0.kind.rawValue) \(VisibleText.of($0.name)) was removed from \(file), "
                    + "but its deletion was never approved"
            }
            + unreadable.map {
                "  \(file):\($0.number) is not a line xcd writes, and will be removed: \(VisibleText.of($0.text))"
            }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A yes keeps each unrecorded entry as it is and records it, and records the deletion of each removed one. A no
    /// puts each unrecorded entry back as its newest record has it, or takes it out when that is a deletion or there
    /// is none, and puts each removed entry back from its newest record that is not a deletion. What the log needs:
    /// the entries to record, and the deletions.
    func apply(_ trusted: Bool, to lock: inout JourneyLock,
               records: [ApprovalRecord]) -> (entries: [LockEntry], deletions: [(kind: LockEntry.Kind, name: String)]) {
        guard !trusted else {
            for entry in unrecorded { lock[entry.kind, entry.name] = entry }
            for gone in removed { lock[gone.kind, gone.name] = nil }
            return (unrecorded, removed)
        }
        for entry in unrecorded {
            lock[entry.kind, entry.name] = Self.recorded(entry.kind, entry.name, in: records, pastDeletions: false)
        }
        for gone in removed {
            if let entry = Self.recorded(gone.kind, gone.name, in: records, pastDeletions: true) {
                lock[gone.kind, gone.name] = entry
            }
        }
        return ([], [])
    }

    /// The entry the newest record for that kind and name gives, or with `pastDeletions` the newest that is not a
    /// deletion; nil when there is none, it is a deletion, or it has no fingerprint.
    static func recorded(_ kind: LockEntry.Kind, _ name: String, in records: [ApprovalRecord],
                         pastDeletions: Bool) -> LockEntry? {
        let newest = records.last { $0.kind == kind && $0.name == name && (!pastDeletions || $0.state != .deleted) }
        guard let newest, newest.state != .deleted, let fingerprint = newest.fingerprint else { return nil }
        return LockEntry(fingerprint: fingerprint, state: newest.state == .approved ? .approved : .unreviewed,
                         kind: kind, name: name)
    }
}

extension LockFlags {
    /// The flags of `lock`: its entries no record in `records` matches, split by Ruling P, with what the review found
    /// removed and the lines xcd does not write.
    init(_ lock: JourneyLock, records: [ApprovalRecord], log: ApprovalLog,
         removed: [(kind: LockEntry.Kind, name: String)], unreadable: [(number: Int, text: String)]) {
        var unrecorded: [LockEntry] = []
        var restored: [LockEntry] = []
        for entry in lock.entries where !log.matches(entry, in: records) {
            if let newest = Self.recorded(entry.kind, entry.name, in: records, pastDeletions: true) {
                restored.append(newest)
            } else {
                unrecorded.append(entry)
            }
        }
        self.init(unrecorded: unrecorded, removed: removed, unreadable: unreadable, restored: restored)
    }
}

/// What approve walks through, from the lock review: the lock as the review left it, with each hand-set entry for a
/// recorded name put back (`LockFlags.restored`), its flags, and each item, with what it shows.
struct ApprovalWalk: Sendable {
    let review: LockReview
    let lock: JourneyLock
    let flags: LockFlags
    let tree: Set<StepFileID>
    let versions: ApprovalVersions

    /// The paths, journeys and subjects whose entry waits for the user in `lock`, sorted by kind, then name: changed,
    /// deleted or unreviewed against the files and `.xcdev.yml` as they are now. A definition with no entry yet waits
    /// as the review judged it.
    func items(in lock: JourneyLock) -> [ApprovalItem] {
        let files = Set(review.files.compactMap { StepFileID($0.kind, $0.name) }
            + lock.entries.compactMap { StepFileID($0.kind, $0.name) })
        let subjects = review.subjects.filter { $0.status != .unused && $0.status != .overridden }
        return files.sorted().compactMap { item(file: $0, in: lock) }
            + subjects.compactMap { item(subject: $0, in: lock) }
    }

    private func item(file: StepFileID, in lock: JourneyLock) -> ApprovalItem? {
        let entry = lock[file.kind, file.name]
        guard tree.contains(file) else {
            guard let entry else { return nil }
            return ApprovalItem(kind: file.kind, name: file.name, change: .deleted, entry: entry, current: nil)
        }
        return compared(file.kind, file.name, entry: entry, current: versions.current(file.kind, file.name))
    }

    private func item(subject reviewed: ReviewedFile, in lock: JourneyLock) -> ApprovalItem? {
        guard SubjectID(kind: reviewed.kind, name: reviewed.name).lockable else {
            return ApprovalItem(kind: reviewed.kind, name: reviewed.name, change: .unlockable, entry: nil, current: nil,
                                waiting: reviewed.status == .changed)
        }
        return compared(reviewed.kind, reviewed.name, entry: lock[reviewed.kind, reviewed.name],
                        current: versions.current(reviewed.kind, reviewed.name))
    }

    /// Changed when the entry's fingerprint is not the current one, unreviewed when it is and the entry is
    /// unreviewed. With no entry, as the review judged it: a line xcd did not write kept the review from adding the
    /// entry, a no to the trust question took out a hand-made one, or the first `.xcdev.yml` with a file that uses a
    /// subject didn't define it.
    private func compared(_ kind: LockEntry.Kind, _ name: String, entry: LockEntry?,
                          current: CurrentVersion?) -> ApprovalItem? {
        guard let current else { return nil }
        let change: ApprovalItem.Change
        if let entry {
            guard entry.fingerprint == current.fingerprint else {
                return ApprovalItem(kind: kind, name: name, change: .changed, entry: entry, current: current)
            }
            guard entry.state == .unreviewed else { return nil }
            change = .unreviewed
        } else {
            switch review.status(kind, name)?.status {
            case .changed: change = .changed
            case .unreviewed: change = .unreviewed
            default: return nil
            }
        }
        return ApprovalItem(kind: kind, name: name, change: change, entry: entry, current: current)
    }

    /// The keys the names give, each once, in order. `<kind>:<name>` must be something the review or the lock knows;
    /// a bare name must be exactly one item waiting or one entry flagged.
    func resolve(_ names: [String]) throws -> [String] {
        var waiting: [(kind: LockEntry.Kind, name: String)] = []
        for item in items(in: lock).filter(\.waiting) { waiting.append((item.kind, item.name)) }
        waiting += flags.unrecorded.map { ($0.kind, $0.name) } + flags.removed
        var keys: [String] = []
        for name in names {
            let key = try resolve(name, waiting: waiting)
            if !keys.contains(key) { keys.append(key) }
        }
        return keys
    }

    private func resolve(_ name: String, waiting: [(kind: LockEntry.Kind, name: String)]) throws -> String {
        func key(_ kind: LockEntry.Kind, _ name: String) -> String { "\(kind.rawValue):\(name)" }
        if let colon = name.firstIndex(of: ":"), let kind = LockEntry.Kind(rawValue: String(name[..<colon])) {
            let rest = String(name[name.index(after: colon)...])
            let known = Set(waiting.map { key($0.kind, $0.name) } + review.files.map(\.key) + review.subjects.map(\.key)
                + lock.entries.map(\.key))
            guard known.contains(key(kind, rest)) else {
                throw XcdError(.usage, "no \(kind.rawValue) named '\(VisibleText.of(rest))'",
                               next: Self.next(name, in: known.sorted()))
            }
            return key(kind, rest)
        }
        var matches: [String] = []
        for match in waiting.filter({ $0.name == name }).sorted(by: { $0.kind.rank < $1.kind.rank })
        where !matches.contains(key(match.kind, match.name)) {
            matches.append(key(match.kind, match.name))
        }
        guard matches.count <= 1 else {
            throw XcdError(.usage, "'\(VisibleText.of(name))' is more than one thing",
                           next: "name one: " + matches.map(VisibleText.of).joined(separator: ", "))
        }
        guard let match = matches.first else {
            throw XcdError(.usage, "nothing named '\(VisibleText.of(name))' is waiting for approval",
                           next: Self.next(name, in: Set(waiting.map(\.name)).sorted()))
        }
        return match
    }

    /// `did you mean` the candidate closest to `name`, or where to see what waits.
    private static func next(_ name: String, in candidates: [String]) -> String {
        Suggest.closest(to: name, in: candidates, limit: 1).first.map { "did you mean '\(VisibleText.of($0))'?" }
            ?? "see what is waiting with `xcd journey list`"
    }

    /// Shows the item and asks about it, unless it can't be approved.
    func ask(_ item: ApprovalItem, on terminal: ApproveTerminal, after earlier: Bool) async throws -> ApprovalDecision {
        let lines = try await shown(item)
        terminal.write((earlier ? "\n" : "") + lines.joined(separator: "\n") + "\n")
        guard item.change != .unlockable else { return ApprovalDecision(item: item, entry: nil, approved: false) }
        let approved = terminal.ask("approve \(item.label)? [y/N] ")
        let entry = item.current.map {
            LockEntry(fingerprint: $0.fingerprint, state: .approved, kind: item.kind, name: item.name)
        }
        return ApprovalDecision(item: item, entry: entry, approved: approved)
    }

    /// The header, then the diff from the entry's version to the current one, the contents of an unreviewed file, or
    /// what a deletion takes out.
    private func shown(_ item: ApprovalItem) async throws -> [String] {
        guard item.change != .unlockable else {
            return ["\(item.label) can't be approved: the lock can't hold a name with a space; rename it in .xcdev.yml"]
        }
        // An unreviewed definition with no entry yet is unchanged since the commit that holds it as it is now.
        var held = item.entry
        if held == nil, item.change == .unreviewed, let current = item.current {
            held = LockEntry(fingerprint: current.fingerprint, state: .unreviewed, kind: item.kind, name: item.name)
        }
        var old: (commit: String, shown: ShownVersion)?
        if let held { old = try await versions.old(held) }
        switch item.change {
        case .deleted:
            return ["\(item.label): deleted; approving removes it from the lock"]
                + (old.map { Self.diff(from: $0.shown, to: nil) } ?? [])
        case .changed:
            return ["\(item.label): changed"] + Self.diff(from: old?.shown, to: item.current?.shown)
        case .unreviewed, .unlockable:
            let since = old.map { ", unchanged since \($0.commit.prefix(7))" } ?? ""
            return ["\(item.label): new file\(since) (unreviewed)"] + Self.contents(item.current?.shown)
        }
    }

    /// The diff of the texts, then for the hook `script: <path>` and the diff of its script.
    private static func diff(from old: ShownVersion?, to new: ShownVersion?) -> [String] {
        var lines = ApprovalDiff.text(old: old?.text, new: new?.text)
        let scripts = [old?.script, new?.script].compactMap { $0 }
        if let path = new?.script?.path ?? old?.script?.path, scripts.contains(where: { $0.text != nil }) {
            // An old version with no script had an empty one.
            let before = old.map { $0.script?.text ?? "" }
            lines += ["script: \(VisibleText.of(path))"] + ApprovalDiff.text(old: before, new: new?.script?.text)
        }
        return lines
    }

    /// Each line, indented, then for the hook `script: <path>` and its script's lines.
    private static func contents(_ shown: ShownVersion?) -> [String] {
        guard let shown else { return [] }
        var lines = ApprovalDiff.lines(of: shown.text, prefix: "  ")
        if let script = shown.script, let text = script.text {
            lines += ["script: \(VisibleText.of(script.path))"] + ApprovalDiff.lines(of: text, prefix: "  ")
        }
        return lines
    }
}
