import Foundation

/// The version of a definition that a lock entry holds, found in git history, and the diff `xcd journey approve` shows
/// from it to what is there now. The lock holds only fingerprints, so the old version is the newest one git has whose
/// fingerprint matches the entry's (spec §9.4).
enum ApprovalDiff {
    /// How many commits are searched for the old version, newest first.
    static let searched = 50
    /// Shown in place of a diff when no version in git history has the entry's fingerprint.
    static let notInHistory = "the approved version is not in git history; the whole file follows"

    /// The newest of the last `searched` commits that touched `file` whose version of it has the entry's
    /// fingerprint, and that version; nil when none has, or there is no `file`.
    static func old(for entry: LockEntry, file: String?, git: GitHistory,
                    fingerprint: (Data) -> String?) async throws -> (commit: String, data: Data)? {
        try await old(for: entry, file: file, searching: [], git: git) { data, _ in fingerprint(data) }
    }

    /// The same, for a fingerprint that covers more than `file`, as the hook's covers its script: the commits that
    /// touched `file` or any of `more` are searched, and `fingerprint` gets each commit with its version of `file`.
    static func old(for entry: LockEntry, file: String?, searching more: [String], git: GitHistory,
                    fingerprint: (Data, String) async throws -> String?) async throws -> (commit: String, data: Data)? {
        guard let file else { return nil }
        for commit in try await git.commits(touching: [file] + more, limit: searched) {
            guard let data = try await git.file(file, at: commit) else { continue }
            if try await fingerprint(data, commit) == entry.fingerprint { return (commit, data) }
        }
        return nil
    }

    /// Each place the texts differ: `@@ <old line>,<count> → <new line>,<count>`, then `- ` and each old line, then
    /// `+ ` and each new one. A missing new text is empty. With no old text, the line `notInHistory`, then `+ ` and
    /// each line of the new text.
    static func text(old: String?, new: String?) -> [String] {
        let new = new ?? ""
        let after = LineDiff.lines(of: new)
        guard let old else { return [notInHistory] + after.map { "+ " + shown($0) } }
        let before = LineDiff.lines(of: old)
        return LineDiff(from: old, to: new).hunks.flatMap { hunk in
            let place = "\(line(hunk.oldStart, hunk.oldCount)),\(hunk.oldCount) → "
                + "\(line(hunk.newStart, hunk.newCount)),\(hunk.newCount)"
            return ["@@ " + place]
                + before[hunk.oldStart..<hunk.oldStart + hunk.oldCount].map { "- " + shown($0) }
                + after[hunk.newStart..<hunk.newStart + hunk.newCount].map { "+ " + shown($0) }
        }
    }

    /// A text's lines as approve shows them, each prefixed.
    static func lines(of text: String, prefix: String) -> [String] {
        LineDiff.lines(of: text).map { prefix + shown($0) }
    }

    /// A line without its line ending, made visible.
    private static func shown(_ line: ArraySlice<UInt8>) -> String {
        var text = String(decoding: line, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        if text.hasSuffix("\r") { text.removeLast() }
        return VisibleText.of(text)
    }

    /// Where a run of lines starts, numbered from 1; for a run of no lines, the line before it, as `diff -u` writes.
    private static func line(_ start: Int, _ count: Int) -> Int { count == 0 ? start : start + 1 }
}

/// Text an agent could have written, as approve writes it to the user's terminal: each control character (C0 but tab,
/// DEL, and C1) and each bidi override or isolate (U+202A–U+202E, U+2066–U+2069) is written as an escape, so no byte
/// can move the cursor, clear what was shown, or reorder what the user reads. ESC is `\e`, another control `\xNN`, a
/// bidi character `\u{NNNN}`. A backslash written before `\`, `e`, `x` or `u` is doubled, so each escape reads one way
/// only: `\\e` is a backslash and an `e`, `\e` is ESC. It changes only what is shown: fingerprints cover the real
/// bytes.
enum VisibleText {
    static func of(_ text: String) -> String {
        let pieces = text.unicodeScalars.map(piece)
        var shown = ""
        for (index, piece) in pieces.enumerated() {
            let next = pieces.indices.contains(index + 1) ? pieces[index + 1].first : nil
            shown += piece == "\\" && next.map("\\exu".contains) == true ? "\\\\" : piece
        }
        return shown
    }

    private static func piece(_ scalar: Unicode.Scalar) -> String {
        switch scalar.value {
        case 0x1B: return "\\e"
        case 0x09: return "\t"
        case 0x00...0x1F, 0x7F...0x9F: return String(format: "\\x%02X", scalar.value)
        case 0x202A...0x202E, 0x2066...0x2069: return String(format: "\\u{%04X}", scalar.value)
        default: return String(scalar)
        }
    }
}

/// A definition as approve shows it: a step file's text, a preset's or route's canonical text, or the hook's command
/// with its script.
struct ShownVersion: Sendable {
    let text: String
    var script: HookScript?
}

/// The script the hook's first word names: its path below the worktree root, and its text when the file is there.
struct HookScript: Sendable {
    let path: String
    let text: String?
}

/// What a definition holds now, as approve shows it, and the fingerprint a yes approves.
struct CurrentVersion: Sendable {
    let shown: ShownVersion
    let fingerprint: String
}

/// Reads the paths, journeys, presets, routes and hook that approve shows: as they are now, from the working tree and
/// `.xcdev.yml` alone (`tracked`), and as a lock entry holds them, from git history.
struct ApprovalVersions: Sendable {
    let root: String
    let tracked: XcdevConfig?
    let git: GitHistory

    /// The definition now; nil when the file is not there, or `.xcdev.yml` alone doesn't define it.
    func current(_ kind: LockEntry.Kind, _ name: String) -> CurrentVersion? {
        switch kind {
        case .path, .journey:
            guard let file = StepFileID(kind, name),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: root + "/" + file.path)) else { return nil }
            return CurrentVersion(shown: ShownVersion(text: String(decoding: data, as: UTF8.self)),
                                  fingerprint: Fingerprints.of(data))
        case .preset, .route:
            guard let tracked, let text = Self.text(kind, name, in: tracked),
                  let fingerprint = SubjectID(kind: kind, name: name).fingerprint(in: tracked, worktreeRoot: root)
            else { return nil }
            return CurrentVersion(shown: ShownVersion(text: text), fingerprint: fingerprint)
        case .hook:
            // The script is read once: the fingerprint a yes approves covers the bytes shown, and no others.
            guard let tracked else { return nil }
            let command = tracked.hooks?.postLaunch
            let path = Fingerprints.scriptPath(command: command, worktreeRoot: root)
            let bytes = path.flatMap { try? Data(contentsOf: URL(fileURLWithPath: root + "/" + $0)) }
            let script = path.map { HookScript(path: $0, text: bytes.map { String(decoding: $0, as: UTF8.self) }) }
            return CurrentVersion(shown: ShownVersion(text: command ?? "", script: script),
                                  fingerprint: Fingerprints.hook(command: command, script: bytes))
        }
    }

    /// The newest version in git history with the entry's fingerprint, and its commit; nil when there is none.
    func old(_ entry: LockEntry) async throws -> (commit: String, shown: ShownVersion)? {
        switch entry.kind {
        case .path, .journey:
            let file = StepFileID(entry.kind, entry.name)?.path
            let found = try await ApprovalDiff.old(for: entry, file: file, git: git) { Fingerprints.of($0) }
            return found.map { ($0.commit, ShownVersion(text: String(decoding: $0.data, as: UTF8.self))) }
        case .preset, .route:
            let (subject, root) = (SubjectID(kind: entry.kind, name: entry.name), root)
            let found = try await ApprovalDiff.old(for: entry, file: ConfigLoader.fileName, git: git) { data in
                Self.config(data).flatMap { subject.fingerprint(in: $0, worktreeRoot: root) }
            }
            guard let found, let config = Self.config(found.data),
                  let text = Self.text(entry.kind, entry.name, in: config) else { return nil }
            return (found.commit, ShownVersion(text: text))
        case .hook:
            return try await oldHook(entry)
        }
    }

    /// The hook's old version: the commits that touched `.xcdev.yml` or the script the hook names now are searched,
    /// and each one's fingerprint covers its command and the script that command names in that commit.
    private func oldHook(_ entry: LockEntry) async throws -> (commit: String, shown: ShownVersion)? {
        let named = Fingerprints.scriptPath(command: tracked?.hooks?.postLaunch, worktreeRoot: root).map { [$0] } ?? []
        let found = try await ApprovalDiff.old(for: entry, file: ConfigLoader.fileName, searching: named,
                                               git: git) { data, commit in
            guard let config = Self.config(data) else { return nil }
            let command = config.hooks?.postLaunch
            return Fingerprints.hook(command: command, script: try await script(of: command, at: commit)?.data)
        }
        guard let found, let config = Self.config(found.data) else { return nil }
        let command = config.hooks?.postLaunch
        let script = try await script(of: command, at: found.commit).map {
            HookScript(path: $0.path, text: String(decoding: $0.data, as: UTF8.self))
        }
        return (found.commit, ShownVersion(text: command ?? "", script: script))
    }

    /// The script the command's first word names, as the commit holds it; nil when it names none, or the commit has
    /// no such file.
    private func script(of command: String?, at commit: String) async throws -> (path: String, data: Data)? {
        guard let path = Fingerprints.scriptPath(command: command, worktreeRoot: root),
              let data = try await git.file(path, at: commit) else { return nil }
        return (path, data)
    }

    private static func config(_ data: Data) -> XcdevConfig? {
        try? ConfigLoader.parse(main: String(decoding: data, as: UTF8.self))
    }

    /// A preset's or route's canonical text, as its fingerprint covers it.
    private static func text(_ kind: LockEntry.Kind, _ name: String, in config: XcdevConfig) -> String? {
        switch kind {
        case .preset: return Fingerprints.presetText(config.presets?[name])
        case .route: return Fingerprints.routeText(config.routes[name], vars: config.linkVars)
        case .path, .journey, .hook: return nil
        }
    }
}
