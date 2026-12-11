import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Where `worktrees.root` puts new worktrees.
@Suite struct WorktreesRootTests {
    let worktree = FakeWorktree(prefix: "xcd root")
    var service: WorktreeService {
        WorktreeService(runner: worktree.runner, globalPaths: GlobalPaths(base: worktree.root + "/home"))
    }

    // Review Focus 1
    @Test func aWorktreesRootUnderTheHomeFolderIsExpanded() throws {
        defer { worktree.remove() }
        let ctx = try worktree.context(BuildServiceTests.config + "\nworktrees:\n  root: \"~/worktrees/{project}\"\n")
        #expect(service.worktreesDirectory(for: ctx) == NSHomeDirectory() + "/worktrees/" + ctx.location.projectName)
    }

    @Test func theDefaultRootStaysBesideTheProject() throws {
        defer { worktree.remove() }
        let ctx = try worktree.context(BuildServiceTests.config)
        let parent = (ctx.location.projectRoot as NSString).deletingLastPathComponent
        #expect(service.worktreesDirectory(for: ctx) == parent + "/" + ctx.location.projectName + ".worktrees")
    }
}
