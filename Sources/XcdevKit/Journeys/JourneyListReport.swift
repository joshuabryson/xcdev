import Foundation

/// What `xcd journey list` found: each path and journey, the presets, routes and hook the lock holds, the lock's
/// flags, and what waits for the user's approval. It is a listing, so it never fails.
public struct JourneyListReport: Reportable {
    let files: [ReviewedFile]
    let subjects: [ReviewedFile]
    let flagged: [String]
    let waiting: [ReviewedFile]
    /// A file whose name is not a step name, as the issue `xcd journey run` gives for it.
    let invalid: [String]
    /// Said after the rest: git ignores the lock.
    let notes: [String]
    let worktree: String

    /// How many of each, for scripts.
    struct Counts: Encodable {
        let journeys: Int
        let paths: Int
        let new: Int
        let unreviewed: Int
        let waiting: Int
    }

    var counts: Counts {
        let all = files + subjects
        return Counts(journeys: files.filter { $0.kind == .journey }.count,
                      paths: files.filter { $0.kind == .path }.count,
                      new: all.filter { $0.status == .new }.count,
                      unreviewed: all.filter { $0.status == .unreviewed }.count, waiting: waiting.count)
    }

    private enum CodingKeys: String, CodingKey {
        case files, subjects, flagged, counts, invalid, notes, worktree
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(files, forKey: .files)
        try container.encode(subjects, forKey: .subjects)
        try container.encode(flagged, forKey: .flagged)
        try container.encode(counts, forKey: .counts)
        try container.encode(invalid, forKey: .invalid)
        if !notes.isEmpty { try container.encode(notes, forKey: .notes) }
        try container.encode(worktree, forKey: .worktree)
    }

    public var envelopeWorktree: String? { worktree }

    public var text: String {
        let rows = files + subjects
        let kindWidth = rows.map { $0.kind.rawValue.count }.max() ?? 0
        let nameWidth = rows.map(\.name.count).max() ?? 0
        var lines = rows.map { file in
            let kind = file.kind.rawValue.padding(toLength: kindWidth, withPad: " ", startingAt: 0)
            let name = file.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            let because = file.because.isEmpty ? "" : ": " + file.because.joined(separator: ", ")
            return "\(kind)  \(name)  \(file.status.rawValue)\(because)"
        }
        lines += flagged.map { "flagged: " + $0 }
        lines += invalid.map { "invalid: " + $0 }
        let count = counts
        lines.append("\(count.journeys) journeys, \(count.paths) paths: \(count.new) new, "
                     + "\(count.unreviewed) unreviewed, \(count.waiting) waiting for approval")
        if !flagged.isEmpty {
            lines.append("next: ask the user to run `xcd journey approve --all` in their own terminal")
        }
        if !waiting.isEmpty {
            let keys = waiting.map(\.key).joined(separator: " ")
            lines.append("next: ask the user to run `xcd journey approve \(keys)` in their own terminal")
        }
        lines += notes.map { "note: " + $0 }
        return lines.joined(separator: "\n")
    }
}
