import Foundation

/// One line of `xcdev/journeys.lock`: what the user approved, or xcd recorded as waiting, for one definition.
struct LockEntry: Sendable, Hashable, Codable {
    /// The kinds, in the order the file lists them.
    enum Kind: String, Sendable, Codable, CaseIterable { case path, journey, preset, route, hook }

    enum State: String, Sendable, Codable { case approved, unreviewed }

    var fingerprint: String
    var state: State
    let kind: Kind
    let name: String

    /// `"<kind>:<name>"`, worked out from the kind and name so it can never drift from them.
    var key: String { kind.key(name) }

    init(fingerprint: String, state: State, kind: Kind, name: String) {
        self.fingerprint = fingerprint
        self.state = state
        self.kind = kind
        self.name = name
    }

    private enum CodingKeys: String, CodingKey { case fingerprint, state, kind, name }
}

extension LockEntry.Kind {
    /// The kind's place in the lock's order.
    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// `"<kind>:<name>"`: how the lock's entries, the review, approve's names and the approve commands xcd prints spell
    /// one definition.
    func key(_ name: String) -> String { "\(rawValue):\(name)" }

    /// The kind and name a key spells; nil when the text before its first `:` is not a kind.
    static func parse(key: String) -> (kind: LockEntry.Kind, name: String)? {
        guard let colon = key.firstIndex(of: ":"), let kind = Self(rawValue: String(key[..<colon])) else { return nil }
        return (kind, String(key[key.index(after: colon)...]))
    }
}

/// `xcdev/journeys.lock`: the fingerprint and approval state of every journey, path, preset, route and hook.
struct JourneyLock: Sendable, Equatable {
    static let file = "xcdev/journeys.lock"
    static let header = "# Written by xcd. Never edit it: changes need the user's approval (xcd journey approve)."

    /// The entries in the file's order.
    var entries: [LockEntry]
    /// The 1-based numbers of the lines that are not lines xcd writes.
    var unreadable: [Int]

    init(entries: [LockEntry], unreadable: [Int] = []) {
        self.entries = entries
        self.unreadable = unreadable
    }

    /// Reads a lock file. A line that is not one xcd writes (a conflict marker, a wrong field count, a bad
    /// fingerprint, state or kind, a second entry for a key already seen) is listed in `unreadable` and skipped.
    static func parse(_ text: String) -> JourneyLock {
        parse(lines: text.split(separator: "\n", omittingEmptySubsequences: false).map { (String($0), true) })
    }

    /// Reads a lock file's bytes as `parse(_:)` reads its text. A line that is not UTF-8 is unreadable too.
    static func parse(_ data: Data) -> JourneyLock { parse(lines: lines(of: data)) }

    /// The lines of a lock file's bytes, split at each newline. A line that is not UTF-8 has its bad bytes replaced,
    /// so it can be shown, and is marked as not UTF-8: decoding the whole file that way could turn a bad line into
    /// one that reads as an entry.
    static func lines(of data: Data) -> [(text: String, utf8: Bool)] {
        data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { bytes in
            String(bytes: bytes, encoding: .utf8).map { ($0, true) } ?? (String(decoding: bytes, as: UTF8.self), false)
        }
    }

    private static func parse(lines: [(text: String, utf8: Bool)]) -> JourneyLock {
        var lines = lines
        if let last = lines.last, last.utf8, last.text.isEmpty { lines.removeLast() }
        var lock = JourneyLock(entries: [])
        var seen = Set<String>()
        for (index, line) in lines.enumerated() {
            if index == 0, line.utf8, line.text == header { continue }
            guard line.utf8, let entry = entry(line.text), seen.insert(entry.key).inserted else {
                lock.unreadable.append(index + 1)
                continue
            }
            lock.entries.append(entry)
        }
        return lock
    }

    private static func entry(_ line: String) -> LockEntry? {
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count == 4,
              isFingerprint(fields[0]),
              let state = LockEntry.State(rawValue: fields[1]),
              let kind = LockEntry.Kind(rawValue: fields[2]) else { return nil }
        if kind == .path || kind == .journey, !StepLibrary.isName(fields[3]) { return nil }
        return LockEntry(fingerprint: fields[0], state: state, kind: kind, name: fields[3])
    }

    private static func isFingerprint(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// The file's text: the header, then the entries sorted by kind and name; the header alone when there are none
    /// (`save` removes the file then instead of writing it).
    var text: String {
        let lines = Self.sorted(entries).map { entry in
            let state = entry.state.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)
            return "\(entry.fingerprint)  \(state)  \(entry.kind.rawValue) \(entry.name)"
        }
        return ([Self.header] + lines).joined(separator: "\n") + "\n"
    }

    private static func sorted(_ entries: [LockEntry]) -> [LockEntry] {
        entries.sorted { ($0.kind.rank, $0.name) < ($1.kind.rank, $1.name) }
    }

    /// Setting keeps `entries` in the sorted order `text` writes.
    subscript(kind: LockEntry.Kind, name: String) -> LockEntry? {
        get { entries.first { $0.kind == kind && $0.name == name } }
        set {
            entries.removeAll { $0.kind == kind && $0.name == name }
            if let newValue { entries = Self.sorted(entries + [newValue]) }
        }
    }

    /// The file lock that every review and approve hold while they read the lock and write it back, so neither loses
    /// what the other wrote: `<worktree>/.xcdev/journeys-lock.lock`.
    static func fileLock(worktreeRoot: String) -> String {
        WorktreePaths(root: worktreeRoot).stateDirectory + "/journeys-lock.lock"
    }

    /// Reads the lock under a worktree; a missing file is an empty lock, and a line that is not UTF-8 is unreadable.
    static func load(worktreeRoot: String) throws -> JourneyLock {
        let path = worktreeRoot + "/" + file
        guard FileManager.default.fileExists(atPath: path) else { return JourneyLock(entries: []) }
        return parse(try Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// Writes the lock atomically, making `xcdev/` when needed. With no entries it removes the file instead.
    func save(worktreeRoot: String) throws {
        let path = worktreeRoot + "/" + Self.file
        let manager = FileManager.default
        if entries.isEmpty {
            if manager.fileExists(atPath: path) { try manager.removeItem(atPath: path) }
            return
        }
        try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                    withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
