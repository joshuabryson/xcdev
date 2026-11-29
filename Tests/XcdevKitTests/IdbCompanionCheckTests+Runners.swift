import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The `idb` row's leftovers of a released xcd's UI runner (R5): a runner still running on a clone, and the runner's
/// build cache.
extension IdbCompanionCheckTests {
    typealias Leftover = CompanionLeftoverRunnerTests

    static let cacheInUse = "the UI runner's build cache is in use by an older xcd; left alone"

    /// The runner's build cache a released xcd left in the scene's home, with a build in it.
    func runnerCache(_ scene: Scene) throws -> String {
        let cache = scene.fake.paths.cacheDirectory + "/ui-runner"
        try Disk.makeFolder(cache + "/27C5-0a1b2c3d4e5f/DerivedData")
        return cache
    }

    /// `xcd doctor --fix` with the `idb` row alone.
    func fixRun(_ scene: Scene) async -> DoctorReport {
        await scene.service.run(fix: true, checks: [IdbCompanionCheck()], from: nil, includeDisk: false)
    }

    /// A released xcd's runner on the clone `udid`, built in the scene's own cache.
    func runnerArguments(_ scene: Scene, udid: String) -> [String] { Leftover.runner(udid: udid, in: scene.fake.paths) }

    @Test func aLeftoverRunnerIsAProblemThatStopsIt() async throws {
        let scene = try scene(processList: Leftover.listing(901, 902, 903), named: true)
        defer { rig.remove(scene.fake) }
        let fake = scene.fake
        let runner = ProcessIdentity(pid: 901, startTime: 5, arguments: runnerArguments(scene, udid: scene.udid))
        fake.detached.adopt(runner)
        // The person's own test run, and a released xcd building its runner: neither is a runner.
        let own = ProcessIdentity(pid: 902, startTime: 5, arguments: Leftover.ownTestRun(udid: scene.udid))
        fake.detached.adopt(own)
        let build = Leftover.build(in: fake.paths)
        fake.detached.adopt(ProcessIdentity(pid: 903, startTime: 5, arguments: [
            Leftover.xcodebuild, "build-for-testing", "-project", build + "/project/XcdRunner.xcodeproj",
            "-scheme", "XcdRunner", "-destination", "generic/platform=iOS Simulator",
            "-derivedDataPath", build + "/DerivedData",
        ]))
        let env = await scene.env()
        let problems = await scene.check.detect(env)
        let problem = try #require(problems.first)
        #expect(problems.count == 1)
        #expect(problem.message == "a UI runner from an older xcd is still running (pid 901 for \(Scene.cloneName))")
        #expect(problem.action == .stopRunner && problem.fix == "stop it" && problem.subject == "901")
        #expect(fake.detached.stops.isEmpty)                                    // detecting stops nothing

        // The fix looks again: the pid now belongs to the person's own run, which is left alone.
        fake.detached.adopt(ProcessIdentity(pid: 901, startTime: 6, arguments: own.arguments))
        try await scene.check.fix(problem, env)
        #expect(fake.detached.stops.isEmpty)

        fake.detached.adopt(runner)
        try await scene.check.fix(problem, env)
        #expect(fake.detached.stops == [.init(pid: 901, signal: SIGTERM)])
    }

    @Test func theRunnerCacheIsAProblemThatDeletesIt() async throws {
        let scene = try scene()
        defer { rig.remove(scene.fake) }
        let cache = try runnerCache(scene)
        scene.fake.runner.stub(["du"], stdout: "2048\t\(cache)\n")
        let problems = await scene.check.detect(await scene.env())
        let problem = try #require(problems.first)
        #expect(problems.count == 1)
        #expect(problem.message == "the UI runner's build cache from an older xcd uses 2.0MB in \(cache)")
        #expect(problem.action == .deleteRunnerCache && problem.fix == "delete it" && problem.subject == cache)
        #expect(Disk.exists(cache))                                             // detecting deletes nothing

        let row = try #require(await fixRun(scene).checks.first)
        #expect(row.problems.map(\.fixed) == [true] && row.inProgress.isEmpty)
        #expect(!Disk.exists(cache) && Disk.exists(scene.fake.paths.cacheDirectory))
        #expect(await scene.check.detect(await scene.env()).isEmpty)
    }

    @Test func theRunnerCacheIsLeftAloneWhileItsBuildLockIsHeld() async throws {
        let scene = try scene()
        defer { rig.remove(scene.fake) }
        let cache = try runnerCache(scene)
        // A released xcd building its runner holds the lock.
        let lock = scene.fake.paths.locksDirectory + "/ui-runner-build.lock"
        let report: DoctorReport? = try await FileLock.withLockIfFree(at: lock) { await fixRun(scene) }
        let row = try #require(report?.checks.first)
        #expect(row.problems.isEmpty && row.inProgress == [Self.cacheInUse])
        #expect(Disk.exists(cache + "/27C5-0a1b2c3d4e5f/DerivedData"))
    }

    @Test func theRunnerCacheIsLeftAloneWhileALeftoverRunnerRuns() async throws {
        let scene = try scene(processList: Leftover.listing(901))
        defer { rig.remove(scene.fake) }
        let cache = try runnerCache(scene)
        let env = await scene.env()
        let problem = try #require(await scene.check.detect(env).first)
        // A runner on any clone may still read its build, so the cache stays while one runs.
        scene.fake.detached.adopt(ProcessIdentity(pid: 901, startTime: 5,
                                                  arguments: runnerArguments(scene, udid: Self.other)))
        await #expect(throws: DoctorLeftAlone(note: Self.cacheInUse)) { try await scene.check.fix(problem, env) }
        #expect(Disk.exists(cache) && scene.fake.detached.stops.isEmpty)
    }

    @Test func leftoversAreFoundWithoutTheCompanionInstalled() async throws {
        let scene = try scene(installed: false, processList: Leftover.listing(901))
        defer { rig.remove(scene.fake) }
        scene.fake.detached.adopt(ProcessIdentity(pid: 901, startTime: 5,
                                                  arguments: runnerArguments(scene, udid: Self.udid)))
        let cache = try runnerCache(scene)
        let env = await scene.env(devices: ["phone": DeviceSpec(type: "iPhone 18 Pro")])
        let problems = await scene.check.detect(env)
        #expect(problems.map(\.action) == [nil, .stopRunner, .deleteRunnerCache])
        #expect(problems.first?.message == "idb's companion (idb_companion) is not installed")
        // The clone is not in the catalog, so the runner's own `id=` names it; `du` could not measure the cache.
        #expect(problems.dropFirst().map(\.message) == [
            "a UI runner from an older xcd is still running (pid 901 for \(Self.udid))",
            "the UI runner's build cache from an older xcd uses an unknown amount of space in \(cache)",
        ])
    }
}
