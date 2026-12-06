import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What the review says when git's answers don't fit together.
extension LockReviewerTests {
    /// git lists the journey at `HEAD`, but no commit touching it: the error says what to check, as every failure must.
    @Test func aCommittedFileWithNoFirstVersionSaysWhatToDo() async throws {
        let rig = try LockReviewRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/a.steps", "tap id:a\nexpect id:b\n")
        let fake = FakeProcessRunner()
        let git = ["git", "-C", rig.root]
        fake.stub(git + ["rev-parse"])
        fake.stub(git + ["ls-tree"], stdout: "xcdev/journeys/a.steps\n")
        fake.stub(git + ["-c", "log.follow=false", "log"])
        fake.stub(git + ["rev-list"])
        let reviewer = LockReviewer(git: GitHistory(runner: fake, root: rig.root), log: rig.log,
                                    library: StepLibrary(worktreeRoot: rig.root, parse: StepTestParser.parse),
                                    now: { LockReviewRig.when })
        let config = try ConfigLoader.parse(main: "version: 1\nproject: App.xcodeproj\n")
        let unexplained = XcdError(.internalError,
                                   "git has xcdev/journeys/a.steps at HEAD but shows no first version of it",
                                   next: "check its history with `git log --oneline -- xcdev/journeys/a.steps`: if "
                                       + "that lists a commit, this is a bug in xcd; please report it")
        await #expect(throws: unexplained) { try await reviewer.review(tracked: config, merged: config) }
    }
}
