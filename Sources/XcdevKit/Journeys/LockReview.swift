import Foundation

/// Where a path, journey, preset, route or hook stands against `xcdev/journeys.lock` (spec §9.3).
enum JourneyStatus: String, Codable, Sendable {
    case approved, unreviewed, new, changed, deleted, blocked, overridden, unused

    /// Approved, unreviewed and new files run. The rest wait for the user's approval or for a fix.
    var runs: Bool { self == .approved || self == .unreviewed || self == .new }
}

/// A path or journey file, or a preset, route or hook that one uses, with its status.
struct ReviewedFile: Codable, Sendable, Equatable {
    let kind: LockEntry.Kind
    let name: String
    var status: JourneyStatus
    /// What blocks or overrides it, as `<kind> <name> (<status>)`.
    var because: [String]

    /// `"<kind>:<name>"`, as `LockEntry.key` spells it.
    var key: String { kind.key(name) }

    /// `<kind> <name> (<status>)`, as another file's `because` names it.
    var cause: String { "\(kind.rawValue) \(name) (\(status.rawValue))" }
}

/// What the lock review found: each path and journey, and each preset, route and hook they use, with a status; the
/// lock's entries that xcd did not write; and the `unreviewed` entries the review added.
struct LockReview: Sendable {
    /// Sorted by kind, then name.
    var files: [ReviewedFile]
    var subjects: [ReviewedFile]
    var flagged: [String]
    var added: [LockEntry]
    /// For each journey, the keys (`<kind>:<name>`) of the paths, presets, routes and hook it uses, through its
    /// `from` chain too.
    var uses: [String: Set<String>] = [:]
    /// The paths, journeys, presets, routes and hook whose removal from the lock is flagged, files first, each sorted.
    var removed: [(kind: LockEntry.Kind, name: String)] = []
    /// `.xcdev.yml` alone is missing or does not read, so nothing can be fingerprinted from it and every subject in
    /// use is overridden.
    var trackedMissing = false
    /// The note for a lock that git ignores, whose approvals are then never committed; nil when it is not ignored.
    var ignoredNote: String?

    func status(_ kind: LockEntry.Kind, _ name: String) -> ReviewedFile? {
        (files + subjects).first { $0.kind == kind && $0.name == name }
    }

    /// The paths and subjects that block or override `file`: those its `because` names.
    func causes(of file: ReviewedFile) -> [ReviewedFile] {
        (files + subjects).filter { file.because.contains($0.cause) }
    }

    /// Everything changed or deleted, which only the user's approval lets run again. With names, only those
    /// journeys and what they use.
    func waiting(for journeys: [String]?) -> [ReviewedFile] {
        let waiting = (files + subjects).filter { $0.status == .changed || $0.status == .deleted }
        guard let journeys else { return waiting }
        let covered = journeys.reduce(into: Set<String>()) { keys, name in
            keys.insert(LockEntry.Kind.journey.key(name))
            keys.formUnion(uses[name] ?? [])
        }
        return waiting.filter { covered.contains($0.key) }
    }
}

/// What the review flags in `xcdev/journeys.lock`, and approve lists: the same words for both.
enum LockFlagText {
    static let heading = "\(JourneyLock.file) has entries xcd did not write"

    static func unreadable(line: Int) -> String { "\(JourneyLock.file):\(line) is not a line xcd writes" }

    /// `name` as the caller shows it: approve makes it visible first.
    static func unrecorded(_ kind: LockEntry.Kind, _ name: String, as state: LockEntry.State) -> String {
        "\(JourneyLock.file) has \(kind.rawValue) \(name) as \(state.rawValue), and the user never approved that on "
            + "this Mac"
    }

    /// `name` as the caller shows it: approve makes it visible first.
    static func removed(_ kind: LockEntry.Kind, _ name: String) -> String {
        "\(kind.rawValue) \(name) was removed from \(JourneyLock.file), but its deletion was never approved"
    }
}

/// The note every journey command carries when git ignores `xcdev/journeys.lock`.
enum LockIgnoredNote {
    static func text(_ rule: IgnoreRule) -> String {
        let located = "\(rule.source):\(rule.line): \(rule.pattern)"
        if rule.folderIgnored {
            return "git ignores the xcdev folder (\(located)), so \(JourneyLock.file) and the approvals in it are not "
                + "committed, and a file in an ignored folder can't be re-included: ignore the folder's contents "
                + "instead (xcdev/*), then add !\(JourneyLock.file) after that"
        }
        return "git ignores \(JourneyLock.file) (\(located)), so the approvals in it are not committed: add "
            + "!\(JourneyLock.file) after that line"
    }
}
