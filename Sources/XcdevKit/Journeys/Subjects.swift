import Foundation

/// What one step file names itself: the path it starts from, the presets it names (its own and its routes'), and the
/// routes it opens. Each list is sorted, without repeats.
struct Uses: Sendable, Equatable {
    var paths: [String]
    var presets: [String]
    var routes: [String]
}

/// A preset, a route or the hook: a definition in `.xcdev.yml` that paths and journeys use (spec §9.1).
struct SubjectID: Hashable, Comparable, Sendable {
    let kind: LockEntry.Kind
    let name: String

    static let hook = SubjectID(kind: .hook, name: HookName.postLaunch.rawValue)

    /// `<kind> <name>`, as `because` and the flags name it.
    var label: String { "\(kind.rawValue) \(name)" }

    /// `"<kind>:<name>"`, as `LockEntry.key` spells it.
    var key: String { "\(kind.rawValue):\(name)" }

    /// The lock holds a name as one field, so a name with a space or a line break can never have an entry.
    var lockable: Bool { !name.isEmpty && !name.contains(where: \.isWhitespace) }

    /// Its fingerprint as `config` defines it, the hook's script read from the worktree; nil when `config` doesn't
    /// define it.
    func fingerprint(in config: XcdevConfig, worktreeRoot: String) -> String? {
        switch kind {
        case .preset: return Fingerprints.preset(config.presets?[name])
        case .route: return Fingerprints.route(config.routes[name], vars: config.linkVars)
        case .hook: return Fingerprints.hook(command: config.hooks?.postLaunch, worktreeRoot: worktreeRoot)
        case .path, .journey: return nil
        }
    }

    /// Presets, then routes, then the hook, each by name, as the lock lists them.
    static func < (one: SubjectID, two: SubjectID) -> Bool {
        (one.kind.rank, one.name) < (two.kind.rank, two.name)
    }
}

extension LockEntry.Kind {
    /// The kind's place in the lock's order.
    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// What the step files in the working tree use, read from their lines.
struct Usage {
    /// The paths and journeys in the working tree whose names are step names.
    let tree: Set<StepFileID>
    /// What each file that reads as text names itself.
    let direct: [StepFileID: Uses]
    /// The files committed at `HEAD`.
    let committed: Set<StepFileID>
    /// Each used preset, route and hook, with the files that use it, through their `from` chain too. The hook is used
    /// by every journey.
    let users: [SubjectID: Set<StepFileID>]

    init(tree: Set<StepFileID>, direct: [StepFileID: Uses], committed: Set<StepFileID>) {
        self.tree = tree
        self.direct = direct
        self.committed = committed
        var users: [SubjectID: Set<StepFileID>] = [:]
        for file in tree {
            for subject in Self.subjects(of: file, direct: direct) { users[subject, default: []].insert(file) }
        }
        self.users = users
    }

    /// The paths `file` starts from, near and far, never `file` itself. A path that is not in the working tree, or
    /// not readable, still counts, and ends its branch of the chain.
    func chain(of file: StepFileID) -> [StepFileID] { Self.chain(of: file, direct: direct) }

    /// The presets and routes `file` and its chain use, and the hook when `file` is a journey.
    func subjects(of file: StepFileID) -> Set<SubjectID> { Self.subjects(of: file, direct: direct) }

    /// For each journey, the keys of the paths, presets, routes and hook it uses.
    var journeyKeys: [String: Set<String>] {
        var keys: [String: Set<String>] = [:]
        for journey in tree where journey.kind == .journey {
            keys[journey.name] = Set(chain(of: journey).map(\.key) + subjects(of: journey).map(\.key))
        }
        return keys
    }

    private static func chain(of file: StepFileID, direct: [StepFileID: Uses]) -> [StepFileID] {
        var found: [StepFileID] = []
        var next = direct[file]?.paths ?? []
        while !next.isEmpty {
            let name = next.removeFirst()
            guard let path = StepFileID(.path, name), path != file, !found.contains(path) else { continue }
            found.append(path)
            next += direct[path]?.paths ?? []
        }
        return found
    }

    private static func subjects(of file: StepFileID, direct: [StepFileID: Uses]) -> Set<SubjectID> {
        let uses = ([file] + chain(of: file, direct: direct)).compactMap { direct[$0] }
        var found = Set(uses.flatMap { use in
            use.presets.map { SubjectID(kind: .preset, name: $0) }
                + use.routes.map { SubjectID(kind: .route, name: $0) }
        })
        if file.kind == .journey { found.insert(.hook) }
        return found
    }
}

/// What judging the presets, routes and hook needs from the review.
struct SubjectContext {
    let usage: Usage
    /// With the entries put back from the log.
    let lock: JourneyLock
    /// Used subjects whose removal from the lock is flagged.
    let removed: Set<SubjectID>
    let tracked: XcdevConfig?
    let merged: XcdevConfig
}

extension LockReviewer {
    /// The path a file starts from, the presets it names and its routes name, and the routes it opens. `config` gives
    /// each route's preset.
    static func uses(of file: StepFile, config: XcdevConfig) -> Uses {
        var presets = Set(file.preset.map { [$0.name] } ?? [])
        var routes = Set<String>()
        for line in file.lines {
            guard case .open(let route, _) = line.step else { continue }
            routes.insert(route)
            if let preset = config.routes[route]?.preset { presets.insert(preset) }
        }
        return Uses(paths: file.from.map { [$0.name] } ?? [], presets: presets.sorted(), routes: routes.sorted())
    }

    /// Reads each file in the working tree for what it uses, whether or not every line parses: a line that names a
    /// preset, a route or a path still names it. A file that can't be read as text uses nothing but the hook.
    func usage(of known: KnownFiles, config: XcdevConfig) async -> Usage {
        var direct: [StepFileID: Uses] = [:]
        for file in known.tree {
            let url = URL(fileURLWithPath: library.worktreeRoot + "/" + file.path)
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
                continue
            }
            let (read, _) = await StepFileReader.read(text, file: file.path, name: file.name,
                                                      kind: file.kind == .path ? .path : .journey,
                                                      parse: library.parse)
            direct[file] = Self.uses(of: read, config: config)
        }
        return Usage(tree: known.tree, direct: direct, committed: known.committed)
    }

    /// Each used subject's status, and each subject entry nothing uses as `unused`, sorted; with the `unreviewed`
    /// entries that used subjects get.
    func judgeSubjects(in context: SubjectContext) async throws -> (reviewed: [ReviewedFile], added: [LockEntry]) {
        var reviewed: [ReviewedFile] = []
        var added: [LockEntry] = []
        for subject in context.usage.users.keys.sorted() {
            let (status, entry) = try await status(of: subject, in: context)
            reviewed.append(ReviewedFile(kind: subject.kind, name: subject.name, status: status, because: []))
            if let entry { added.append(entry) }
        }
        let unused = context.lock.entries.filter { entry in
            [.preset, .route, .hook].contains(entry.kind)
                && context.usage.users[SubjectID(kind: entry.kind, name: entry.name)] == nil
        }
        reviewed += unused.map { ReviewedFile(kind: $0.kind, name: $0.name, status: .unused, because: []) }
        return (reviewed.sorted { ($0.kind.rank, $0.name) < ($1.kind.rank, $1.name) }, added)
    }

    /// A used subject's status, and the `unreviewed` entry it gets when committed files use it and it has no entry.
    /// It is `overridden` when `.xcdev.local.yml` changes it, or `.xcdev.yml` alone is missing or invalid; otherwise
    /// its entry's fingerprint is compared with the one `tracked` gives.
    private func status(of subject: SubjectID,
                        in context: SubjectContext) async throws -> (JourneyStatus, LockEntry?) {
        let root = library.worktreeRoot
        let current = context.tracked.flatMap { subject.fingerprint(in: $0, worktreeRoot: root) }
        let local = subject.fingerprint(in: context.merged, worktreeRoot: root)
        let overridden = context.tracked == nil || current != local
        func status(_ entry: LockEntry?) -> JourneyStatus {
            if overridden { return .overridden }
            guard let entry, entry.fingerprint == current else { return .changed }
            return entry.state == .approved ? .approved : .unreviewed
        }
        if let entry = context.lock[subject.kind, subject.name] { return (status(entry), nil) }
        if context.removed.contains(subject) { return (status(nil), nil) }
        let committed = (context.usage.users[subject] ?? []).intersection(context.usage.committed)
        guard !committed.isEmpty else { return (overridden ? .overridden : .new, nil) }
        guard subject.lockable, let fingerprint = try await firstFingerprint(of: subject, users: committed) else {
            return (status(nil), nil)
        }
        let entry = LockEntry(fingerprint: fingerprint, state: .unreviewed, kind: subject.kind, name: subject.name)
        return (status(entry), entry)
    }

    /// The subject's fingerprint from the oldest commit that first committed one of `users`: its `.xcdev.yml` and, for
    /// the hook, its script. Nil when that `.xcdev.yml` is missing or invalid, or doesn't define the subject, so the
    /// subject reads changed until the user approves it.
    private func firstFingerprint(of subject: SubjectID, users: Set<StepFileID>) async throws -> String? {
        guard let commit = try await git.firstCommit(touching: users.sorted().map(\.path)),
              let data = try await git.file(ConfigLoader.fileName, at: commit),
              let config = try? ConfigLoader.parse(main: String(decoding: data, as: UTF8.self)) else { return nil }
        guard subject.kind == .hook else { return subject.fingerprint(in: config, worktreeRoot: library.worktreeRoot) }
        let command = config.hooks?.postLaunch
        var script: Data?
        if let path = Fingerprints.scriptPath(command: command, worktreeRoot: library.worktreeRoot) {
            script = try await git.file(path, at: commit)
        }
        return Fingerprints.hook(command: command, script: script)
    }

    /// Each file whose own status runs becomes `overridden` when a subject it uses, through its `from` chain too, is
    /// overridden; or `blocked` when one is changed, or a path in its chain doesn't run. `because` names each.
    func settle(_ files: [ReviewedFile], usage: Usage, subjects: [ReviewedFile]) -> [ReviewedFile] {
        var subjectStatus: [SubjectID: JourneyStatus] = [:]
        for subject in subjects { subjectStatus[SubjectID(kind: subject.kind, name: subject.name)] = subject.status }
        var own: [StepFileID: JourneyStatus] = [:]
        for file in files { if let id = StepFileID(file.kind, file.name) { own[id] = file.status } }
        let statuses = settled(own, usage: usage, subjects: subjectStatus)
        return files.map { file in
            guard let id = StepFileID(file.kind, file.name), let status = statuses[id], status != file.status else {
                return file
            }
            let named: JourneyStatus = status == .overridden ? .overridden : .changed
            let paths = status == .overridden ? [] : usage.chain(of: id).sorted().compactMap { path in
                statuses[path].flatMap { $0.runs ? nil : "path \(path.name) (\($0.rawValue))" }
            }
            let used = usage.subjects(of: id).sorted().filter { subjectStatus[$0] == named }
            return ReviewedFile(kind: file.kind, name: file.name, status: status,
                                because: paths + used.map { "\($0.label) (\(named.rawValue))" })
        }
    }

    /// Each file's status after what it uses. A path in a file's chain stops through its own status, or through a
    /// subject that the file uses too, so these causes settle every status before any `because` is written.
    private func settled(_ own: [StepFileID: JourneyStatus], usage: Usage,
                         subjects: [SubjectID: JourneyStatus]) -> [StepFileID: JourneyStatus] {
        var statuses = own
        for (id, status) in own where status.runs {
            let used = usage.subjects(of: id).compactMap { subjects[$0] }
            if used.contains(.overridden) {
                statuses[id] = .overridden
            } else if used.contains(.changed) || usage.chain(of: id).contains(where: { own[$0]?.runs == false }) {
                statuses[id] = .blocked
            }
        }
        return statuses
    }
}
