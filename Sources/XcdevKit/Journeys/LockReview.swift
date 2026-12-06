import Foundation

/// Where a path, journey, preset, route or hook stands against `xcdev/journeys.lock` (spec §9.3).
public enum JourneyStatus: String, Codable, Sendable {
    case approved, unreviewed, new, changed, deleted, blocked, overridden, unused

    /// Approved, unreviewed and new files run. The rest wait for the user's approval or for a fix.
    public var runs: Bool { self == .approved || self == .unreviewed || self == .new }
}

/// A path or journey file, or a preset, route or hook that one uses, with its status.
public struct ReviewedFile: Codable, Sendable, Equatable {
    public let kind: LockEntry.Kind
    public let name: String
    public var status: JourneyStatus
    /// What blocks or overrides it, as `<kind> <name> (<status>)`.
    public var because: [String]

    /// `"<kind>:<name>"`, as `LockEntry.key` spells it.
    var key: String { "\(kind.rawValue):\(name)" }

    /// `<kind> <name> (<status>)`, as another file's `because` names it.
    var cause: String { "\(kind.rawValue) \(name) (\(status.rawValue))" }
}

/// What the lock review found: each path and journey, and each preset, route and hook they use, with a status; the
/// lock's entries that xcd did not write; and the `unreviewed` entries the review added.
public struct LockReview: Sendable {
    /// Sorted by kind, then name.
    public var files: [ReviewedFile]
    public var subjects: [ReviewedFile]
    public var flagged: [String]
    public var added: [LockEntry]
    /// For each journey, the keys (`<kind>:<name>`) of the paths, presets, routes and hook it uses, through its
    /// `from` chain too.
    var uses: [String: Set<String>] = [:]
    /// The paths, journeys, presets, routes and hook whose removal from the lock is flagged, files first, each sorted.
    var removed: [(kind: LockEntry.Kind, name: String)] = []
    /// `.xcdev.yml` alone is missing or does not read, so nothing can be fingerprinted from it and every subject in
    /// use is overridden.
    var trackedMissing = false

    public func status(_ kind: LockEntry.Kind, _ name: String) -> ReviewedFile? {
        (files + subjects).first { $0.kind == kind && $0.name == name }
    }

    /// The paths and subjects that block or override `file`: those its `because` names.
    func causes(of file: ReviewedFile) -> [ReviewedFile] {
        (files + subjects).filter { file.because.contains($0.cause) }
    }

    /// Everything changed or deleted, which only the user's approval lets run again. With names, only those
    /// journeys and what they use.
    public func waiting(for journeys: [String]?) -> [ReviewedFile] {
        let waiting = (files + subjects).filter { $0.status == .changed || $0.status == .deleted }
        guard let journeys else { return waiting }
        let covered = journeys.reduce(into: Set<String>()) { keys, name in
            keys.insert(LockEntry.Kind.journey.rawValue + ":" + name)
            keys.formUnion(uses[name] ?? [])
        }
        return waiting.filter { covered.contains($0.key) }
    }
}
