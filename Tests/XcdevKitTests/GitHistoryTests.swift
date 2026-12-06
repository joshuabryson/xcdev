import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What git knows about files: which are committed, which were deleted, and their first versions. Real git.
@Suite struct GitHistoryTests {
    func history(_ project: TempProject) -> GitHistory {
        GitHistory(runner: RoutingRunner(fake: FakeProcessRunner()), root: project.root)
    }

    @Test func theFirstVersionIsTheFirstCommitsNotHeads() async throws {
        let project = try TempProject.make(config: "version: 1\n")
        defer { project.remove() }
        try project.write("tap id:a\nexpect id:b\n", to: "xcdev/journeys/j.steps")
        let first = try project.commit("Add j")
        try project.write("tap id:z\nexpect id:b\n", to: "xcdev/journeys/j.steps")
        try project.commit("Edit j")
        let git = history(project)
        #expect(try await git.firstCommit(touching: ["xcdev/journeys/j.steps"]) == first)
        #expect(try await git.file("xcdev/journeys/j.steps", at: first) == Data("tap id:a\nexpect id:b\n".utf8))
        #expect(try await git.committed(under: "xcdev") == ["xcdev/journeys/j.steps"])
    }

    @Test func aRepositoryWithNoCommitsAnswersEmpty() async throws {
        let folder = NSTemporaryDirectory() + "GitHistoryTests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try TempProject.git(["init", "-q", "-b", "main"], in: folder)
        let git = GitHistory(runner: RoutingRunner(fake: FakeProcessRunner()), root: folder)
        #expect(try await git.hasCommits() == false)
        #expect(try await git.committed(under: "xcdev").isEmpty)
        #expect(try await git.deletedInHistory(under: "xcdev").isEmpty)
        #expect(try await git.firstCommit(touching: ["a"]) == nil)
        #expect(try await git.commits(touching: ["a"], limit: 3).isEmpty)
        #expect(try await git.file("a", at: "HEAD") == nil)
    }

    @Test func aDeletedFileIsInHistory() async throws {
        let project = try TempProject.make(config: "version: 1\n")
        defer { project.remove() }
        try project.write("x\n", to: "xcdev/journeys/gone.steps")
        try project.write("y\n", to: "xcdev/journeys/kept.steps")
        try project.commit("Add both")
        try FileManager.default.removeItem(atPath: project.root + "/xcdev/journeys/gone.steps")
        try project.commit("Remove gone")
        let git = history(project)
        #expect(try await git.deletedInHistory(under: "xcdev") == ["xcdev/journeys/gone.steps"])
        #expect(try await git.committed(under: "xcdev") == ["xcdev/journeys/kept.steps"])
    }

    @Test func aRenamedFileIsListedAsDeleted() async throws {
        let project = try TempProject.make(config: "version: 1\n")
        defer { project.remove() }
        try project.write("x\n", to: "xcdev/journeys/old.steps")
        try project.commit("Add old")
        try project.git("mv", "xcdev/journeys/old.steps", "xcdev/journeys/new.steps")
        try project.commit("Rename old")
        let git = history(project)
        #expect(try await git.deletedInHistory(under: "xcdev") == ["xcdev/journeys/old.steps"])
    }

    /// Both parents have the file, and the merge commit itself removes it.
    @Test func aFileDeletedInAMergeIsListed() async throws {
        let project = try TempProject.make(config: "version: 1\n")
        defer { project.remove() }
        try project.write("x\n", to: "xcdev/journeys/gone.steps")
        try project.commit("Add gone")
        try project.git("checkout", "-q", "-b", "side")
        try project.write("y\n", to: "side.txt")
        try project.commit("Side")
        try project.git("checkout", "-q", "main")
        try project.write("z\n", to: "main.txt")
        try project.commit("Main")
        try project.git("merge", "-q", "--no-ff", "--no-commit", "side")
        try project.git("rm", "-q", "xcdev/journeys/gone.steps")
        try project.commit("Merge side")
        let git = history(project)
        #expect(try await git.deletedInHistory(under: "xcdev") == ["xcdev/journeys/gone.steps"])
    }

    /// A branch that added and removed a file merges with no change under the folder, which git's default
    /// history simplification would skip.
    @Test func aFileDeletedOnAMergedBranchIsListed() async throws {
        let project = try TempProject.make(config: "version: 1\n")
        defer { project.remove() }
        try project.git("checkout", "-q", "-b", "side")
        try project.write("x\n", to: "xcdev/journeys/brief.steps")
        try project.commit("Add brief")
        try FileManager().removeItem(atPath: project.root + "/xcdev/journeys/brief.steps")
        try project.commit("Remove brief")
        try project.git("checkout", "-q", "main")
        try project.write("z\n", to: "main.txt")
        try project.commit("Main")
        try project.git("merge", "-q", "--no-ff", "--no-commit", "side")
        try project.commit("Merge side")
        let git = history(project)
        #expect(try await git.deletedInHistory(under: "xcdev") == ["xcdev/journeys/brief.steps"])
    }

    /// The repository's own config can't change the walk: with `log.follow` on and merges compared with their first
    /// parent only, a rename and a file that only the merged branch had, dropped by the merge, are still listed. The
    /// rev-list queries read no `log.*` config either.
    @Test func gitConfigCantChangeTheHistoryQueries() async throws {
        let project = try TempProject.make(config: "version: 1\n")
        defer { project.remove() }
        try project.git("config", "log.follow", "true")
        try project.git("config", "log.diffMerges", "first-parent")
        try project.write("x\n", to: "xcdev/journeys/old.steps")
        let added = try project.commit("Add old")
        try project.git("mv", "xcdev/journeys/old.steps", "xcdev/journeys/new.steps")
        let renamed = try project.commit("Rename old")
        try project.git("checkout", "-q", "-b", "side")
        try project.write("s\n", to: "xcdev/journeys/side.steps")
        try project.commit("Add side")
        try project.git("checkout", "-q", "main")
        try project.write("m\n", to: "main.txt")
        try project.commit("Main")
        try project.git("merge", "-q", "--no-ff", "--no-commit", "side")
        try project.git("rm", "-q", "-f", "xcdev/journeys/side.steps")
        try project.commit("Merge side")
        let git = history(project)
        let deleted = try await git.deletedInHistory(under: "xcdev")
        #expect(deleted == ["xcdev/journeys/old.steps", "xcdev/journeys/side.steps"])
        #expect(try await git.firstCommit(touching: ["xcdev/journeys/new.steps"]) == renamed)
        #expect(try await git.commits(touching: ["xcdev/journeys/old.steps"], limit: 5) == [renamed, added])
    }

    @Test func commitsAreNewestFirstAndCapped() async throws {
        let project = try TempProject.make(config: "version: 1\n")
        defer { project.remove() }
        try project.write("1\n", to: "f.txt")
        let one = try project.commit("One")
        try project.write("2\n", to: "f.txt")
        let two = try project.commit("Two")
        try project.write("3\n", to: "f.txt")
        let three = try project.commit("Three")
        let git = history(project)
        #expect(try await git.commits(touching: ["f.txt"], limit: 10) == [three, two, one])
        #expect(try await git.commits(touching: ["f.txt"], limit: 2) == [three, two])
    }

    @Test func aFileNotInTheCommitIsNil() async throws {
        let project = try TempProject.make(config: "version: 1\n")
        defer { project.remove() }
        let before = try project.rev("HEAD")
        try project.write("x\n", to: "later.txt")
        try project.commit("Later")
        let git = history(project)
        #expect(try await git.file("later.txt", at: before) == nil)
        #expect(try await git.file("nosuch.txt", at: "HEAD") == nil)
        #expect(try await git.firstCommit(touching: ["nosuch.txt"]) == nil)
    }
}
