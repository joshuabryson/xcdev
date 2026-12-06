import Foundation

/// What git knows about files: which are committed, which were deleted along the way, and what a file held at a
/// commit. Read-only. Every path is relative to `root`. A repository with no commits answers empty or nil.
struct GitHistory: Sendable {
    let runner: any ProcessRunning
    let root: String

    /// Whether `HEAD` names a commit.
    func hasCommits() async throws -> Bool {
        let invocation = Invocation.git(["rev-parse", "--verify", "--quiet", "HEAD"], in: root)
        let output = try await runner.run(invocation)
        if output.exitCode == 1, output.stderr.isEmpty { return false }
        guard output.succeeded else { throw XcdError.subprocess(invocation, output) }
        return true
    }

    /// The files committed at `HEAD` under `folder`.
    func committed(under folder: String) async throws -> Set<String> {
        guard try await hasCommits() else { return [] }
        return Set(lines(try await succeed(["ls-tree", "-r", "--name-only", "HEAD", "--", folder])))
    }

    /// The files under `folder` that some commit reachable from `HEAD` deleted. A file deleted and added back is
    /// in the set too. A rename counts as deleting the old name, a merge is compared with each of its parents, and
    /// every branch is walked, even one that ends with nothing changed under `folder`. The repository's config can't
    /// change that: `log.follow` is turned off, and `--diff-merges=separate` is named, where `-m` would follow
    /// `log.diffMerges`. (`rev-list`, in the queries below, reads no `log.*` config.)
    func deletedInHistory(under folder: String) async throws -> Set<String> {
        guard try await hasCommits() else { return [] }
        let settings = ["-c", "log.follow=false"]
        let walk = ["log", "--format=", "--name-only", "--no-renames", "--diff-merges=separate", "--full-history"]
        let arguments = settings + walk + ["--diff-filter=D", "HEAD", "--", folder]
        return Set(lines(try await succeed(arguments)))
    }

    /// The oldest commit that touched any of `paths`, or nil when none did.
    func firstCommit(touching paths: [String]) async throws -> String? {
        guard try await hasCommits() else { return nil }
        return lines(try await succeed(["rev-list", "HEAD", "--"] + paths)).last
    }

    /// Up to `limit` commits that touched any of `paths`, newest first.
    func commits(touching paths: [String], limit: Int) async throws -> [String] {
        guard try await hasCommits() else { return [] }
        return lines(try await succeed(["rev-list", "-n", String(limit), "HEAD", "--"] + paths))
    }

    /// The bytes of `path` at `commit`, or nil when that commit has no such file.
    func file(_ path: String, at commit: String) async throws -> Data? {
        let invocation = Invocation.git(["show", commit + ":" + path], in: root)
        let output = try await runner.run(invocation)
        if output.exitCode == 128 { return nil }
        guard output.succeeded else { throw XcdError.subprocess(invocation, output) }
        return output.stdout
    }

    /// git's standard output; any failure is thrown.
    private func succeed(_ arguments: [String]) async throws -> String {
        let invocation = Invocation.git(arguments, in: root)
        let output = try await runner.run(invocation)
        guard output.succeeded else { throw XcdError.subprocess(invocation, output) }
        return output.stdoutString
    }

    private func lines(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
}
