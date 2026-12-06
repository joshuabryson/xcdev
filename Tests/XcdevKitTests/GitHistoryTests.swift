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
