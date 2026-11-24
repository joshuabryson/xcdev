import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunnerSupervisorTests {
    /// Boots the clone before the command under test runs. `age` is how long ago its device folder was created; nil
    /// leaves the clone without a readable folder.
    func bootClone(age: TimeInterval?, in ctx: inout WorktreeContext) async throws {
        let udid = try await worktree.provisioner.boot("iphone", in: &ctx).device.udid
        guard let age else { return }
        let folder = worktree.root + "/sims/" + udid
        try FileManager.default.createDirectory(atPath: folder + "/data", withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.creationDate: Self.now.addingTimeInterval(-age)], ofItemAtPath: folder)
    }

    /// The timeout named by the error of a start that never becomes ready.
    func startTimeoutText(_ supervisor: RunnerSupervisor, _ ctx: inout WorktreeContext) async -> String? {
        var copy = ctx
        let error = await #expect(throws: XcdError.self) { _ = try await supervisor.session(device: nil, in: &copy) }
        ctx = copy
        return error?.message.components(separatedBy: "did not start within ").last
    }

    @Test func aCloneThisCommandBootedGetsTheLongTimeout() async throws {
        #expect(RunnerSupervisor.startTimeout(warm: true) == .seconds(120))
        #expect(RunnerSupervisor.startTimeout(warm: false) == .seconds(600))
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup(detached: FakeDetachedProcesses())            // never ready
        #expect(await startTimeoutText(supervisor, &ctx) == "10m00s")
    }

    @Test func aBootedCloneWithAnOldDeviceFolderGetsTheShortTimeout() async throws {
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup(detached: FakeDetachedProcesses())            // never ready
        try await bootClone(age: 16 * 60, in: &ctx)
        #expect(await startTimeoutText(supervisor, &ctx) == "2m00s")
    }

    /// `xcd run` boots a new clone before the first `xcd ui`, so "already booted" alone doesn't mean it has settled.
    @Test func aBootedCloneWithAFreshDeviceFolderGetsTheLongTimeout() async throws {
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup(detached: FakeDetachedProcesses())            // never ready
        try await bootClone(age: 14 * 60, in: &ctx)
        #expect(await startTimeoutText(supervisor, &ctx) == "10m00s")
    }

    @Test func aBootedCloneWhoseCreationDateCannotBeReadGetsTheLongTimeout() async throws {
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup(detached: FakeDetachedProcesses())            // never ready
        try await bootClone(age: nil, in: &ctx)
        #expect(await startTimeoutText(supervisor, &ctx) == "10m00s")
    }

    @Test func aWatchIsRejectedBeforeItIsBooted() async throws {
        defer { worktree.remove() }
        let (supervisor, _) = try setup()
        var ctx = try worktree.context(Self.yaml
                                       + "\n  watch: { type: \"Apple Watch Series 11 (46mm)\", pairWith: iphone }")
        let error = await #expect(throws: XcdError.self) {
            _ = try await supervisor.session(device: "watch", in: &ctx)
        }
        #expect(error?.code == .platformUnsupported)
        #expect(!worktree.runner.commandLines.contains { $0.contains("simctl boot") })
    }
}
