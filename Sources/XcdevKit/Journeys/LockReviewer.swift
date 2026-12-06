import Foundation

/// Compares the step files in the working tree, and the presets, routes and hook they use, with `xcdev/journeys.lock`,
/// git history and the user's approval log (spec §9). It gives each a status, flags the lock's entries that xcd did
/// not write, puts back the entry of a recorded definition whose line is gone, and adds an `unreviewed` entry for each
/// committed file, and each subject a committed file uses, that has no record. Presets, routes and the hook are
/// fingerprinted from `tracked` (`.xcdev.yml` alone, nil when it is missing or invalid alone). `git.root` is
/// `library.worktreeRoot`.
struct LockReviewer: Sendable {
    let git: GitHistory
    let log: ApprovalLog
    let library: StepLibrary
    let now: @Sendable () -> Date

    /// Reads the lock, reviews it, and writes what changed. The entries it adds go to the log and then to the lock,
    /// so a crash between the two leaves a record without an entry, which is harmless. The entries it puts back go to
    /// the lock only, since the log already has their records. A lock with a line xcd did not write is never written:
    /// saving drops that line, and the next review would no longer flag it. It holds `JourneyLock.fileLock` from
    /// reading the lock to writing it, as approve does for its write, so neither loses what the other wrote.
    func review(tracked: XcdevConfig?, merged: XcdevConfig) async throws -> LockReview {
        try await FileLock.withLock(at: JourneyLock.fileLock(worktreeRoot: library.worktreeRoot)) {
            try await reviewHoldingTheLock(tracked: tracked, merged: merged)
        }
    }

    private func reviewHoldingTheLock(tracked: XcdevConfig?, merged: XcdevConfig) async throws -> LockReview {
        let read = try JourneyLock.load(worktreeRoot: library.worktreeRoot)
        let records = log.records()
        let known = try await knownFiles()
        let usage = await usage(of: known, config: merged)
        let missing = missingEntries(read, records: records, known: known, used: Set(usage.users.keys))
        var lock = read
        for entry in missing.restored { lock[entry.kind, entry.name] = entry }
        var review = LockReview(files: [], subjects: [],
                                flagged: flags(read, records: records, removed: missing.labels), added: [])
        review.removed = missing.removed.map { (kind: $0.kind, name: $0.name) }
            + missing.removedSubjects.map { (kind: $0.kind, name: $0.name) }
        let locked = lock.entries.compactMap { StepFileID($0.kind, $0.name) }
        let removed = Set(missing.removed)
        for file in known.tree.union(locked).sorted() {
            let (status, entry) = try await judge(file, lock: lock, known: known, removed: removed)
            review.files.append(ReviewedFile(kind: file.kind, name: file.name, status: status, because: []))
            if let entry { review.added.append(entry) }
        }
        let context = SubjectContext(usage: usage, lock: lock, removed: Set(missing.removedSubjects),
                                     tracked: tracked, merged: merged)
        let subjects = try await judgeSubjects(in: context)
        review.subjects = subjects.reviewed
        review.added += subjects.added
        review.files = settle(review.files, usage: usage, subjects: review.subjects)
        review.uses = usage.journeyKeys
        review.trackedMissing = tracked == nil
        guard read.unreadable.isEmpty else {
            review.added = []
            return review
        }
        if !review.added.isEmpty { try await log.append(review.added, now: now()) }
        if !review.added.isEmpty || !missing.restored.isEmpty {
            for entry in review.added { lock[entry.kind, entry.name] = entry }
            try lock.save(worktreeRoot: library.worktreeRoot)
        }
        return review
    }

    private func knownFiles() async throws -> KnownFiles {
        let tree = [(StepFileKind.path, LockEntry.Kind.path), (.journey, .journey)].flatMap { fileKind, kind in
            library.names(fileKind).compactMap { StepFileID(kind, $0) }
        }
        let committed = try await git.committed(under: StepLibrary.folder).compactMap(StepFileID.init(path:))
        let deleted = try await git.deletedInHistory(under: StepLibrary.folder).compactMap(StepFileID.init(path:))
        return KnownFiles(tree: Set(tree), committed: Set(committed), inHistory: Set(committed + deleted))
    }

    /// Recorded definitions missing from the lock with no deletion approved: the paths and journeys this checkout's
    /// history knows, and the presets, routes and hook in use. A file in the working tree, or a subject in use, gets
    /// its entry back from its newest record that is not a deletion, never from a first version, so an edit or a
    /// return to an older version still reads changed. A file gone from the working tree, or a definition whose record
    /// has no fingerprint to put back, was removed without the user's approval.
    private func missingEntries(_ lock: JourneyLock, records: [ApprovalRecord], known: KnownFiles,
                                used: Set<SubjectID>) -> MissingEntries {
        func missing(_ kind: LockEntry.Kind, _ name: String) -> Bool {
            lock[kind, name] == nil && records.contains { $0.kind == kind && $0.name == name }
                && !log.deletionApproved(kind: kind, name: name, in: records)
        }
        var found = MissingEntries()
        let files = Set(records.compactMap { StepFileID($0.kind, $0.name) }).filter {
            known.inHistory.contains($0) && missing($0.kind, $0.name)
        }
        for file in files.sorted() {
            if known.tree.contains(file), let entry = newestEntry(file.kind, file.name, in: records) {
                found.restored.append(entry)
            } else {
                found.removed.append(file)
            }
        }
        for subject in used.filter({ missing($0.kind, $0.name) }).sorted() {
            if let entry = newestEntry(subject.kind, subject.name, in: records) {
                found.restored.append(entry)
            } else {
                found.removedSubjects.append(subject)
            }
        }
        return found
    }

    /// The entry the newest record that is not a deletion gives; nil when there is none, or it has no fingerprint.
    private func newestEntry(_ kind: LockEntry.Kind, _ name: String, in records: [ApprovalRecord]) -> LockEntry? {
        guard let newest = records.last(where: { $0.kind == kind && $0.name == name && $0.state != .deleted }),
              let fingerprint = newest.fingerprint else { return nil }
        return LockEntry(fingerprint: fingerprint, state: newest.state == .approved ? .approved : .unreviewed,
                         kind: kind, name: name)
    }

    /// Lines that are not lines xcd writes, entries no record matches, and entries removed without approval, each
    /// removal named `<kind> <name>`.
    private func flags(_ lock: JourneyLock, records: [ApprovalRecord], removed: [String]) -> [String] {
        let file = JourneyLock.file
        let unreadable = lock.unreadable.map { "\(file):\($0) is not a line xcd writes" }
        let unrecorded = lock.entries.filter { !log.matches($0, in: records) }.map {
            "\(file) has \($0.kind.rawValue) \($0.name) as \($0.state.rawValue), "
                + "and the user never approved that on this Mac"
        }
        return unreadable + unrecorded + removed.map {
            "\($0) was removed from \(file), but its deletion was never approved"
        }
    }

    /// The file's status, and the `unreviewed` entry it gets when it is committed with no entry and no record. A file
    /// whose removal is flagged gets no entry, which would clear the flag on the next review, and waits.
    private func judge(_ file: StepFileID, lock: JourneyLock, known: KnownFiles,
                       removed: Set<StepFileID>) async throws -> (JourneyStatus, LockEntry?) {
        let present = known.tree.contains(file)
        let current = present ? fingerprint(of: file) : nil
        if let entry = lock[file.kind, file.name] {
            guard present else { return (.deleted, nil) }
            guard current == entry.fingerprint else { return (.changed, nil) }
            return (entry.state == .approved ? .approved : .unreviewed, nil)
        }
        if removed.contains(file) { return (.changed, nil) }
        guard known.committed.contains(file) else { return (.new, nil) }
        let entry = LockEntry(fingerprint: try await firstVersion(of: file), state: .unreviewed, kind: file.kind,
                              name: file.name)
        return (current == entry.fingerprint ? .unreviewed : .changed, entry)
    }

    /// The fingerprint of the file's bytes, whether or not it parses; nil when it can't be read, which matches no
    /// entry.
    private func fingerprint(of file: StepFileID) -> String? {
        let url = URL(fileURLWithPath: library.worktreeRoot + "/" + file.path)
        return (try? Data(contentsOf: url)).map(Fingerprints.of)
    }

    /// The fingerprint of the file as its first commit holds it, so an edit committed afterwards is still caught.
    private func firstVersion(of file: StepFileID) async throws -> String {
        guard let commit = try await git.firstCommit(touching: [file.path]),
              let data = try await git.file(file.path, at: commit) else {
            throw XcdError(.internalError, "git has \(file.path) at HEAD but shows no first version of it",
                           next: "check its history with `git log --oneline -- \(file.path)`: if that lists a "
                               + "commit, this is a bug in xcd; please report it")
        }
        return Fingerprints.of(data)
    }
}

/// A path or journey file, by kind and name.
struct StepFileID: Hashable, Comparable {
    let kind: LockEntry.Kind
    let name: String

    /// Nil unless the kind is a path or a journey and the name is a step name, which a lock entry can hold.
    init?(_ kind: LockEntry.Kind, _ name: String) {
        guard kind == .path || kind == .journey, StepLibrary.isName(name) else { return nil }
        self.kind = kind
        self.name = name
    }

    /// The file a path below the worktree root names: `xcdev/paths/<name>.steps` or `xcdev/journeys/<name>.steps`.
    init?(path: String) {
        guard path.hasSuffix(".steps"),
              let kind = [LockEntry.Kind.path, .journey].first(where: { path.hasPrefix(Self.folder($0) + "/") })
        else { return nil }
        self.init(kind, String(path.dropFirst(Self.folder(kind).count + 1).dropLast(".steps".count)))
    }

    /// The file below the worktree root.
    var path: String { "\(Self.folder(kind))/\(name).steps" }

    /// `"<kind>:<name>"`, as `LockEntry.key` spells it.
    var key: String { "\(kind.rawValue):\(name)" }

    private static func folder(_ kind: LockEntry.Kind) -> String {
        StepLibrary.folder + (kind == .path ? "/paths" : "/journeys")
    }

    /// Paths first, then journeys, each by name, as the lock lists them.
    static func < (one: StepFileID, two: StepFileID) -> Bool {
        (one.kind.rank, one.name) < (two.kind.rank, two.name)
    }
}

/// What the working tree and git hold of the step files.
struct KnownFiles {
    let tree: Set<StepFileID>
    /// Committed at `HEAD`.
    let committed: Set<StepFileID>
    /// Committed at `HEAD` or deleted along the way: the files this checkout's history knows.
    let inHistory: Set<StepFileID>
}

/// Recorded definitions missing from the lock with no deletion approved.
private struct MissingEntries {
    /// Entries put back from the log, for files in the working tree and subjects in use.
    var restored: [LockEntry] = []
    /// Files whose removal is flagged, sorted.
    var removed: [StepFileID] = []
    /// Subjects in use whose removal is flagged, sorted.
    var removedSubjects: [SubjectID] = []

    /// `<kind> <name>` of each removal flagged, files first.
    var labels: [String] { removed.map { "\($0.kind.rawValue) \($0.name)" } + removedSubjects.map(\.label) }
}
