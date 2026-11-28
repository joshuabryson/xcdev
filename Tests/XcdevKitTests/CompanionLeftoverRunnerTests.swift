import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The UI runners a released xcd may have left on a clone (R5): found by their arguments, stopped, and the worktree's
/// record of them removed. A person's own `xcodebuild test-without-building` is never one.
@Suite struct CompanionLeftoverRunnerTests {
    static let udid = CompanionSupervisorTests.udid
    static let other = CompanionSupervisorTests.other
    static let xcodebuild = "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild"
    let rig = CompanionSupervisorTests()

    /// Where a released xcd built its runner for one Xcode, in the cache of the xcd home `paths`.
    static func build(in paths: GlobalPaths) -> String { paths.cacheDirectory + "/ui-runner/27C5-0a1b2c3d4e5f" }

    /// A runner's arguments, as a released xcd with the home `paths` started it on the clone `udid`.
    static func runner(udid: String, in paths: GlobalPaths) -> [String] {
        let build = build(in: paths)
        return [xcodebuild, "test-without-building", "-xctestrun",
                build + "/DerivedData/Build/Products/XcdRunner_iphonesimulator27.2-arm64.xctestrun",
                "-destination", "id=\(udid)", "-resultBundlePath", build + "/results/\(udid).xcresult",
        ]
    }

    /// A person's own test run on the clone `udid`.
    static func ownTestRun(udid: String, xctestrun: String = "/Users/me/App.xctestrun") -> [String] {
        [xcodebuild, "test-without-building", "-xctestrun", xctestrun, "-destination", "id=\(udid)"]
    }

    /// `ps -axo pid=,comm=`'s lines for xcodebuild processes with these pids.
    static func listing(_ pids: Int32...) -> String { pids.map { " \($0) \(xcodebuild)\n" }.joined() }

    /// The worktree's record of `device`'s runner, as a released xcd left it.
    @discardableResult
    static func record(in paths: WorktreePaths, device: String = "iphone") throws -> String {
        let file = paths.stateDirectory + "/ui-runner-\(device).json"
        try Disk.makeFolder(paths.stateDirectory)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: file))
        return file
    }

    @Test func aUsersOwnTestRunOnTheCloneIsLeftAlone() async throws {
        let fake = rig.setup(processList: Self.listing(901, 902, 903))
        defer { rig.remove(fake) }
        fake.detached.adopt(ProcessIdentity(pid: 901, startTime: 5, arguments: Self.ownTestRun(udid: Self.udid)))
        fake.detached.adopt(ProcessIdentity(pid: 902, startTime: 5,
                                            arguments: Self.runner(udid: Self.other, in: fake.paths)))
        // This clone's runner, so a start that reaped nothing at all would not pass.
        fake.detached.adopt(ProcessIdentity(pid: 903, startTime: 5,
                                            arguments: Self.runner(udid: Self.udid, in: fake.paths)))

        _ = try await fake.supervisor.companion(for: fake.target())

        #expect(fake.detached.stops == [.init(pid: 903, signal: SIGTERM)])
        #expect(fake.detached.inspector.identity(of: 901) != nil)              // the person's own run
        #expect(fake.detached.inspector.identity(of: 902) != nil)              // another clone's runner
    }

    /// Only an argument under xcd's own `<cache>/ui-runner/` makes a runner: a person's run from a folder of their own
    /// named `ui-runner` is touched by neither a companion start, nor `ui stop`, nor doctor.
    @Test func aUsersRunFromAFolderNamedUIRunnerIsNeverTouched() async throws {
        let own = { (udid: String) in Self.ownTestRun(udid: udid, xctestrun: "/Users/me/ui-runner/App.xctestrun") }
        let scene = try IdbCompanionCheckTests().scene(processList: Self.listing(905), named: true)
        defer { rig.remove(scene.fake) }
        let fake = scene.fake
        let process = ProcessIdentity(pid: 905, startTime: 5, arguments: own(scene.udid))
        fake.detached.adopt(process)
        #expect(await scene.check.detect(await scene.env()).isEmpty)
        _ = await scene.service.run(fix: true, checks: [IdbCompanionCheck()], from: nil, includeDisk: false)
        let stoppedByDoctor = fake.detached.stops.count
        #expect(stoppedByDoctor == 0)
        fake.detached.adopt(process)                       // back, had doctor stopped it, so the start is seen alone
        _ = try await fake.supervisor.companion(for: fake.target(scene.udid))
        #expect(fake.detached.stops.count == stoppedByDoctor && fake.detached.inspector.identity(of: 905) != nil)

        let ui = try await UIServiceTests().running()
        defer { ui.remove() }
        ui.worktree.runner.stub(["ps"], stdout: Self.listing(905))
        ui.detached.adopt(ProcessIdentity(pid: 905, startTime: 5, arguments: own(try ui.udid())))
        let report = try await ui.service.stop(device: nil, rebuild: false, in: &ui.ctx)
        #expect(report.stopped == ["stopped idb's companion", "forgot the refs of iphone"])
        #expect(!ui.detached.stops.contains { $0.pid == 905 } && ui.detached.inspector.identity(of: 905) != nil)
    }

    @Test func reapingSaysWhatItDid() async throws {
        let fake = rig.setup(processList: Self.listing(903))
        defer { rig.remove(fake) }
        let paths = fake.target().paths
        fake.detached.adopt(ProcessIdentity(pid: 903, startTime: 5,
                                            arguments: Self.runner(udid: Self.udid, in: fake.paths)))
        let record = try Self.record(in: paths)
        let another = try Self.record(in: paths, device: "ipad")
        // Finding stops nothing.
        #expect(await fake.supervisor.leftoverRunners(udid: nil).map(\.pid) == [903])
        #expect(fake.detached.stops.isEmpty)

        let notes = await fake.supervisor.reapLeftoverRunners(udid: Self.udid, device: "iphone", paths: paths)
        #expect(notes == ["stopped a leftover UI runner", "removed the leftover UI runner record"])
        #expect(fake.detached.stops == [.init(pid: 903, signal: SIGTERM)])
        #expect(!Disk.exists(record) && Disk.exists(another))
        // Neither is there any more.
        #expect(await fake.supervisor.reapLeftoverRunners(udid: Self.udid, device: "iphone", paths: paths) == [])
    }
}
