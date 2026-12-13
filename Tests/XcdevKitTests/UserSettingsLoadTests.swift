import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Every command reads the user settings file at `GlobalPaths.userSettingsFile`, under the project's files.
@Suite struct UserSettingsLoadTests {
    func service(_ project: TempProject) -> WorktreeService {
        WorktreeService(runner: RoutingRunner(fake: FakeProcessRunner()), globalPaths: GlobalPaths(base: project.home))
    }

    @Test func openingAWorktreeMergesTheUserFileAndListsTheFiles() async throws {
        let project = try TempProject.make(config: BorrowedConfigTests.config)
        defer { project.remove() }
        try project.write("hooks:\n  pre-worktree-remove: ./bye.sh\n", to: "config.yml", in: project.home)
        try project.write("xcode: beta\n", to: ".xcdev.local.yml")
        let ctx = try await service(project).open(from: project.root)
        #expect(ctx.config.hooks?.preWorktreeRemove == "./bye.sh")
        #expect(ctx.config.xcode == "beta")
        #expect(ctx.configSources == [
            project.home + "/config.yml", project.root + "/.xcdev.yml", project.root + "/.xcdev.local.yml",
        ])
    }

    @Test func withNoUserFileOnlyTheProjectsFilesAreListed() async throws {
        let project = try TempProject.make(config: BorrowedConfigTests.config)
        defer { project.remove() }
        let ctx = try await service(project).open(from: project.root)
        #expect(ctx.configSources == [project.root + "/.xcdev.yml"])
    }

    // Review Focus 3
    @Test(arguments: [false, true])
    func aUserFileThatCannotBeReadIsConfigInvalidNamingIt(isFolder: Bool) async throws {
        let project = try TempProject.make(config: BorrowedConfigTests.config)
        defer { project.remove() }
        let path = project.home + "/config.yml"
        if isFolder {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } else {
            try FileManager.default.createDirectory(atPath: project.home, withIntermediateDirectories: true)
            try Data([0xFF, 0xFE, 0x00]).write(to: URL(fileURLWithPath: path))
        }
        let error = try await #require(throws: XcdError.self) { try await service(project).open(from: project.root) }
        #expect(error.code == .configInvalid)
        #expect(error.message == path + " could not be read as UTF-8 text")
        #expect(error.next == UserSettings.next(path))
    }

    @Test func anInvalidUserFileInABranchWithoutConfigStillSaysItIsTheUsers() async throws {
        let project = try TempProject.make(config: BorrowedConfigTests.config)
        defer { project.remove() }
        try project.write("devices:\n  extra: { type: x }\n", to: "config.yml", in: project.home)
        let path = try BorrowedConfigTests.worktreeWithoutConfig(project)
        let error = try await #require(throws: XcdError.self) { try await service(project).open(from: path) }
        #expect(error.message == project.home + "/config.yml is invalid (1 problem)")
        #expect(error.next == UserSettings.next(project.home + "/config.yml"))
    }

    @Test func aBranchWithoutConfigRunsOnlyTheUserHooksTheProjectDoesNotSet() async throws {
        let project = try TempProject.make(config: BorrowedConfigTests.config)
        defer { project.remove() }
        try project.write("hooks: { pre-build: ./slim.sh, pre-worktree-remove: ./bye.sh }\n", to: "config.yml",
                          in: project.home)
        let path = try BorrowedConfigTests.worktreeWithoutConfig(project)
        let svc = service(project)
        let ctx = try await svc.open(from: path)
        #expect(ctx.config.hooks?.preBuild == nil)
        #expect(ctx.config.hooks?.preWorktreeRemove == "./bye.sh")
        #expect(ctx.configSources == [project.home + "/config.yml", project.root + "/.xcdev.yml"])
        #expect(svc.notes.all.first?.hasSuffix("its hooks don't run here until this branch has its own") == true)
    }

    @Test func aCheckoutWithItsOwnConfigGetsTheUsersPostCreateHook() async throws {
        let project = try TempProject.make(config: BorrowedConfigTests.config)
        defer { project.remove() }
        try project.write("hooks: { post-worktree-create: ./setup.sh }\n", to: "config.yml", in: project.home)
        let path = project.base + "/elsewhere/own"
        try TempProject.git(["worktree", "add", "-q", "-b", "own", path], in: project.root)
        let config = try service(project).hookConfig(worktree: Paths.canonical(path), projectRoot: project.root)
        #expect(config?.hooks?.postWorktreeCreate == "./setup.sh")
    }

    @Test func aBranchWithoutConfigLeavesTheUsersWorktreeHooksWaitingLikeTheProjects() async throws {
        let project = try TempProject.make(config: BorrowedConfigTests.config)
        defer { project.remove() }
        try project.write("hooks: { post-worktree-create: ./setup.sh }\n", to: "config.yml", in: project.home)
        let path = try BorrowedConfigTests.worktreeWithoutConfig(project)
        #expect(try service(project).hookConfig(worktree: path, projectRoot: project.root) == nil)
    }
}
