import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The worktree hooks set in the user settings file: their failures keep the user-hook advice, and the remove hook
/// runs in a checkout whose branch has no .xcdev.yml.
@Suite struct UserWorktreeHookTests {
    let fake = FakeProcessRunner()

    /// A project with no hooks of its own, the user settings file holding `user`, and its main checkout's context.
    func setup(user: String) async throws -> WorktreeHookTests.HookedProject {
        let project = try TempProject.make(config: WorktreeServiceTests.config)
        try project.write(user, to: "config.yml", in: project.home)
        let runner = RoutingRunner(fake: fake, realExecutables: ["git", "cp", "mv", "sh"])
        let svc = WorktreeService(runner: runner, globalPaths: GlobalPaths(base: project.home),
                                  hooks: HookRunner(runner: runner))
        return .init(project: project, svc: svc, main: try await svc.open(from: project.root))
    }

    func userNext(_ hook: HookName, _ project: TempProject) -> String {
        HookRunner.userNext(for: hook, userFile: project.home + "/config.yml")
    }

    @Test func aFailingUserCreateHookKeepsTheUsersAdvice() async throws {
        let hooked = try await setup(user: "hooks: { post-worktree-create: 'exit 3' }\n")
        defer { hooked.project.remove() }
        let error = await #expect(throws: XcdError.self) { try await hooked.svc.create(name: "feat", in: hooked.main) }
        #expect(error?.code == .hookFailed)
        #expect(error?.next == userNext(.postWorktreeCreate, hooked.project) + ", then re-run `xcd wt create feat`")
    }

    @Test func aFailingUserRemoveHookKeepsTheUsersAdvice() async throws {
        let hooked = try await setup(user: "hooks: { pre-worktree-remove: 'exit 3' }\n")
        defer { hooked.project.remove() }
        _ = try await hooked.svc.create(name: "feat", in: hooked.main)
        let error = await #expect(throws: XcdError.self) { try await hooked.svc.remove(name: "feat", in: hooked.main) }
        #expect(error?.code == .hookFailed)
        #expect(error?.next == userNext(.preWorktreeRemove, hooked.project) + ", then re-run `xcd wt remove feat`; "
                    + "`--force` removes it without the hook succeeding, discarding any uncommitted changes")
    }

    @Test func aFailingUserPendingHookKeepsTheUsersAdvice() async throws {
        let hooked = try await setup(user: "hooks: { post-worktree-create: 'exit 3' }\n")
        defer { hooked.project.remove() }
        let path = try FirstUseTests().plainWorktree(hooked.project, at: "wt/feature")
        let error = await #expect(throws: XcdError.self) { try await hooked.svc.open(from: path) }
        #expect(error?.code == .hookFailed)
        #expect(error?.next == userNext(.postWorktreeCreate, hooked.project)
                    + ". The next xcd command at which the worktree has no uncommitted changes runs it again")
    }

    @Test func theUsersRemoveHookRunsOnABranchWithoutConfig() async throws {
        let hooked = try await setup(user: #"hooks: { pre-worktree-remove: 'echo "$XCD_WORKTREE_NAME" >> "#
                                     + #""$XCD_PROJECT_ROOT/../removed.txt"' }"# + "\n")
        defer { hooked.project.remove() }
        try WorktreeHookTests().makeBranch("bare", config: nil, in: hooked.project)
        _ = try await hooked.svc.create(name: "bare", in: hooked.main)
        _ = try await hooked.svc.remove(name: "bare", in: hooked.main)
        #expect(try String(contentsOfFile: hooked.project.base + "/removed.txt", encoding: .utf8) == "bare\n")
    }
}
