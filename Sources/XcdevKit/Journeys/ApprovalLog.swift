import Foundation

/// One line of the approval log: what the user approved, or xcd recorded as waiting or deleted, for one definition.
struct ApprovalRecord: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable { case approved, unreviewed, deleted }

    /// Written to the file as `at`.
    let when: Date
    /// Nil for a deletion.
    let fingerprint: String?
    let kind: LockEntry.Kind
    let name: String
    let project: String
    let state: State

    private enum CodingKeys: String, CodingKey {
        case when = "at", fingerprint, kind, name, project, state
    }

    /// Writes `fingerprint` as `null` for a deletion, so every line carries all six keys.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(when, forKey: .when)
        try container.encode(fingerprint, forKey: .fingerprint)
        try container.encode(kind, forKey: .kind)
        try container.encode(name, forKey: .name)
        try container.encode(project, forKey: .project)
        try container.encode(state, forKey: .state)
    }
}

/// The user's record of approvals, kept under `XCDEV_HOME` and never in the repo: a lock entry counts only when
/// this log has a matching record. One JSON object per line, appended under a file lock.
struct ApprovalLog: Sendable {
    let file: String
    let project: String

    /// `<base>/approvals/<first 16 hex of the SHA-256 of projectRoot>.jsonl`.
    static func at(globalPaths: GlobalPaths, projectRoot: String) -> ApprovalLog {
        let name = String(Fingerprints.of(Data(projectRoot.utf8)).prefix(16))
        return ApprovalLog(file: globalPaths.base + "/approvals/" + name + ".jsonl", project: projectRoot)
    }

    /// Every line that decodes, in file order. A missing file gives none; a line that doesn't decode is skipped.
    func records() -> [ApprovalRecord] {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        let decoder = JSONCoding.decoder
        return text.split(separator: "\n").compactMap { line in
            try? decoder.decode(ApprovalRecord.self, from: Data(line.utf8))
        }
    }

    func append(_ entries: [LockEntry], now: Date) async throws {
        let records = entries.map { entry in
            ApprovalRecord(when: now, fingerprint: entry.fingerprint, kind: entry.kind, name: entry.name,
                           project: project, state: entry.state == .approved ? .approved : .unreviewed)
        }
        try await write(records)
    }

    func appendDeletion(kind: LockEntry.Kind, name: String, now: Date) async throws {
        let record = ApprovalRecord(when: now, fingerprint: nil, kind: kind, name: name, project: project,
                                    state: .deleted)
        try await write([record])
    }

    /// True when any record, not only the newest, has the entry's kind, name, fingerprint and state.
    func matches(_ entry: LockEntry, in records: [ApprovalRecord]) -> Bool {
        let state: ApprovalRecord.State = entry.state == .approved ? .approved : .unreviewed
        return records.contains {
            $0.kind == entry.kind && $0.name == entry.name && $0.fingerprint == entry.fingerprint && $0.state == state
        }
    }

    /// The entry the newest record for that kind and name gives, or with `pastDeletions` the newest that is not a
    /// deletion; nil when there is none, it is a deletion, or it has no fingerprint. The review puts a missing entry
    /// back from it, and approve a hand-set one.
    static func newestEntry(_ kind: LockEntry.Kind, _ name: String, in records: [ApprovalRecord],
                            pastDeletions: Bool) -> LockEntry? {
        let newest = records.last { $0.kind == kind && $0.name == name && (!pastDeletions || $0.state != .deleted) }
        guard let newest, newest.state != .deleted, let fingerprint = newest.fingerprint else { return nil }
        return LockEntry(fingerprint: fingerprint, state: newest.state == .approved ? .approved : .unreviewed,
                         kind: kind, name: name)
    }

    /// True when the newest record for that kind and name is a deletion.
    func deletionApproved(kind: LockEntry.Kind, name: String, in records: [ApprovalRecord]) -> Bool {
        records.last { $0.kind == kind && $0.name == name }?.state == .deleted
    }

    private func write(_ records: [ApprovalRecord]) async throws {
        guard !records.isEmpty else { return }
        let encoder = JSONCoding.encoder(pretty: false)
        var data = Data()
        for record in records {
            data.append(try encoder.encode(record))
            data.append(UInt8(ascii: "\n"))
        }
        let path = file
        try await FileLock.withLock(at: path + ".lock") {
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        }
    }
}
