import Foundation

/// Results and logs a worktree keeps beyond the newest `ArtifactRetention.keep` of each kind that are over a week
/// old: the backlog from before xcd deleted old ones, what a run could not delete, or a checkout no longer run in.
/// Counted by name; nothing is measured. The fix deletes every one beyond the newest of each kind, whatever its age.
public struct ResultsCheck: DoctorCheck {
    public let id = "results"
    /// Only what has waited this long is reported: a burst of runs leaves a surplus that later runs trim away.
    static let reportAfter: TimeInterval = 7 * 86_400

    public init() {}

    public func detect(_ env: DoctorEnvironment) -> [DoctorProblem] {
        env.registry.filter { env.states[$0.id] != nil }.compactMap { entry in
            let count = ArtifactRetention(paths: WorktreePaths(root: entry.path)).excess(now: env.now)
                .filter { Disk.modificationDate($0).map { env.now.timeIntervalSince($0) >= Self.reportAfter } == true }
                .count
            guard count > 0 else { return nil }
            return DoctorProblem(check: id,
                                 message: "\(entry.project)/\(entry.name) keeps \(count) results and logs over a "
                                     + "week old beyond the newest \(ArtifactRetention.keep) of each kind",
                                 action: .deleteOldResults,
                                 fix: "delete every one beyond the newest \(ArtifactRetention.keep) of each kind",
                                 subject: entry.path,
                                 projectRoot: entry.projectRoot)
        }
    }

    public func fix(_ problem: DoctorProblem, _ env: DoctorEnvironment) throws {
        guard let root = problem.subject else { return }
        let left = ArtifactRetention(paths: WorktreePaths(root: root)).trimAll(now: env.now)
        guard let first = left.first else { return }
        throw XcdError(.doctorProblems, "\(left.count) could not be deleted, such as \(first)",
                       next: "check that folder's permissions, then run `xcd prune` again")
    }
}
