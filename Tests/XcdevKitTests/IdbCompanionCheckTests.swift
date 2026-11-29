import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The doctor's `idb` row, over the companion supervisor's fakes: a record is "listening" when the test's socket set
/// holds its path, and `ps` lists what the test says it lists.
@Suite struct IdbCompanionCheckTests {
    static let udid = CompanionSupervisorTests.udid
    static let other = CompanionSupervisorTests.other
    static let binary = "/opt/test/bin/idb_companion"
    let rig = CompanionSupervisorTests()

    /// What a check run needs: the fakes, a doctor service over them, and its snapshot.
    struct Scene {
        let fake: CompanionSupervisorTests.Setup
        let service: DoctorService
        /// The clone the tests serve: one simulator doctor lists under `cloneName` when `named`, else only a udid.
        let udid: String

        static let cloneName = "xcd · App · feat · iphone"

        func env() async -> DoctorEnvironment { await service.environment(from: nil, fixing: true) }

        var check: IdbCompanionCheck { IdbCompanionCheck() }
    }

    func scene(installed: Bool = true, processList: String = "", named: Bool = false) throws -> Scene {
        let fake = rig.setup(installed: installed, processList: processList)
        let sims = try FakeSimulators(runner: fake.runner, catalogJSON: Fixture.string("simctl-list.json"))
        let udid = named ? sims.add(name: Scene.cloneName) : Self.udid
        var service = DoctorService(runner: fake.runner, globalPaths: fake.paths,
                                    discovery: XcodeDiscovery(runner: fake.runner, applicationsDirectories: []),
                                    detached: fake.detached, sleep: { _ in })
        service.companions = fake.supervisor
        return Scene(fake: fake, service: service, udid: udid)
    }

    /// A record whose process runs as a companion for `udid` (or does not run at all), with a listening socket.
    @discardableResult
    func place(_ fake: CompanionSupervisorTests.Setup, pid: Int32, udid: String = udid, running: Bool = true,
               listening: Bool = true, startedAt: Date = CompanionSupervisorTests.started,
               checked: Bool = false) throws -> CompanionRecord {
        let record = CompanionRecord(pid: pid, startTime: 9, executable: Self.binary, version: nil,
                                     socket: fake.socket(udid), bootedAt: 1, startedAt: startedAt,
                                     replyChecked: checked, springBoardPid: nil)
        try Disk.makeFolder(fake.files(udid).folder)
        try JSONCoding.encoder(pretty: true).encode(record).write(
            to: URL(fileURLWithPath: fake.files(udid).companionRecord))
        if running {
            let arguments = [Self.binary, "--udid", udid, "--grpc-domain-sock", fake.socket(udid)]
            fake.detached.adopt(ProcessIdentity(pid: pid, startTime: 9, arguments: arguments))
        }
        if listening { fake.listening.change { $0.insert(fake.socket(udid)) } }
        return record
    }

    // MARK: - The row

    @Test func theIdbRowSaysWhereAndWhetherChecked() async throws {
        let scene = try scene()
        defer { rig.remove(scene.fake) }
        let before = scene.check.summary(await scene.env())
        #expect(before == "idb_companion version unknown at \(Self.binary); not yet checked")

        // The last companion is the one with the latest start, whichever clone it serves.
        try place(scene.fake, pid: 41, udid: Self.udid, startedAt: CompanionSupervisorTests.started, checked: false)
        try place(scene.fake, pid: 42, udid: Self.other,
                  startedAt: CompanionSupervisorTests.started.addingTimeInterval(60), checked: true)
        let after = scene.check.summary(await scene.env())
        #expect(after == "idb_companion version unknown at \(Self.binary); its reply passed xcd's check")
    }

    @Test func theRowNamesTheVersionAHomebrewPathShows() async throws {
        let text = IdbCompanionCheck.summaryLine(path: Self.binary, version: "1.7.8", checked: true)
        #expect(text == "idb_companion 1.7.8 at \(Self.binary); its reply passed xcd's check")
    }

    // MARK: - Missing

    @Test func aMissingCompanionIsAProblemWithTheInstallLines() async throws {
        let scene = try scene(installed: false)
        defer { rig.remove(scene.fake) }
        let env = await scene.env(devices: ["phone": DeviceSpec(type: "iPhone 18 Pro")])
        let problems = await scene.check.detect(env)
        let problem = try #require(problems.first)
        #expect(problems.count == 1 && problem.action == nil && problem.fix == nil)
        #expect(problem.message == "idb's companion (idb_companion) is not installed")
        #expect(problem.next == "ask the user to install idb's companion (brew tap meta/fb; brew trust meta/fb; "
                + "brew install meta/fb/idb-companion), then run `xcd doctor` again")
        #expect(scene.check.summary(env) == nil)
        #expect(scene.fake.detached.starts.isEmpty && scene.fake.detached.stops.isEmpty)
    }

    // MARK: - Records and sockets

    @Test func aDeadRecordOfAGoneCloneIsRemoved() async throws {
        let scene = try scene()                                                  // Self.udid is not in the catalog
        defer { rig.remove(scene.fake) }
        let fake = scene.fake
        try place(fake, pid: 31, udid: Self.udid, running: false, listening: false)   // its process is gone
        try place(fake, pid: 32, udid: Self.other)                                // a live one
        FileManager.default.createFile(atPath: fake.socket(Self.udid), contents: Data())
        let env = await scene.env()
        let problems = await scene.check.detect(env)
        let problem = try #require(problems.first)
        #expect(problems.count == 1 && problem.action == .forgetCompanion && problem.fix != nil)
        #expect(problem.message.contains(Self.udid) && problem.subject == Self.udid)

        try await scene.check.fix(problem, env)
        #expect(!Disk.exists(fake.files(Self.udid).companionRecord) && !Disk.exists(fake.socket(Self.udid)))
        #expect(Disk.exists(fake.files(Self.other).companionRecord))
        #expect(fake.detached.stops.isEmpty)
        try await scene.check.fix(problem, env)                                  // already gone: done, not an error
    }

    @Test func aDeadRecordOfALiveCloneIsNotAProblem() async throws {
        let scene = try scene(named: true)
        defer { rig.remove(scene.fake) }
        try place(scene.fake, pid: 31, udid: scene.udid, running: false, listening: false)
        let env = await scene.env()
        #expect(await scene.check.detect(env).isEmpty)
        #expect(scene.check.summary(env)
                == "idb_companion version unknown at \(Self.binary); not yet checked; "
                + "1 record of companions that have exited")
    }

    @Test func nothingIsLeftoverWhenTheCatalogCannotBeRead() async throws {
        let scene = try scene()
        defer { rig.remove(scene.fake) }
        scene.fake.runner.stub(["xcrun", "simctl", "list"], exitCode: 1, stderr: "no CoreSimulator")
        try place(scene.fake, pid: 31, udid: Self.udid, running: false, listening: false)
        FileManager.default.createFile(atPath: scene.fake.socket(Self.other), contents: Data())
        let env = await scene.env()
        #expect(env.catalog == nil)
        #expect(await scene.check.detect(env).isEmpty)
    }

    @Test func aDoctorWithoutASupervisorLooksAtNothing() async throws {
        let fake = rig.setup(installed: false)
        defer { rig.remove(fake) }
        let service = DoctorService(runner: fake.runner, globalPaths: fake.paths,
                                    discovery: XcodeDiscovery(runner: fake.runner, applicationsDirectories: []),
                                    detached: fake.detached, sleep: { _ in })
        let env = await service.environment(from: nil, fixing: true)
        #expect(env.companions == nil)
        #expect(await IdbCompanionCheck().detect(env).isEmpty && IdbCompanionCheck().summary(env) == nil)
    }

    @Test func aRecordWhoseProcessCameBackIsLeftAlone() async throws {
        let scene = try scene()
        defer { rig.remove(scene.fake) }
        let fake = scene.fake
        try place(fake, pid: 31, running: false)
        let env = await scene.env()
        let problem = try #require(await scene.check.detect(env).first)
        fake.detached.adopt(ProcessIdentity(pid: 31, startTime: 9,
                                            arguments: [Self.binary, "--udid", Self.udid]))
        await #expect(throws: DoctorLeftAlone.self) { try await scene.check.fix(problem, env) }
        #expect(Disk.exists(fake.files().companionRecord))
    }

    @Test func aProcessThatIsNotThatCompanionCountsAsGone() async throws {
        let scene = try scene()
        defer { rig.remove(scene.fake) }
        let fake = scene.fake
        try place(fake, pid: 31, running: false)
        // The pid now belongs to another program.
        fake.detached.adopt(ProcessIdentity(pid: 31, startTime: 9, arguments: ["/usr/bin/vim"]))
        let problem = try #require(await scene.check.detect(await scene.env()).first)
        #expect(problem.action == .forgetCompanion)
    }

    @Test func aSocketSomethingListensOnIsLeftAlone() async throws {
        let scene = try scene()
        defer { rig.remove(scene.fake) }
        let fake = scene.fake
        // Another XCDEV_HOME's companion: its socket is in the shared temp folder, with no record here.
        FileManager.default.createFile(atPath: fake.socket(), contents: Data())
        fake.listening.change { $0.insert(fake.socket()) }
        let env = await scene.env()
        #expect(await scene.check.detect(env).isEmpty)

        // Nothing listens: an orphan, removed by the fix. If something listens by then, the fix leaves it.
        fake.listening.change { $0.remove(fake.socket()) }
        let problem = try #require(await scene.check.detect(env).first)
        #expect(problem.action == .forgetCompanion && problem.subject == Self.udid)
        fake.listening.change { $0.insert(fake.socket()) }
        await #expect(throws: DoctorLeftAlone.self) { try await scene.check.fix(problem, env) }
        #expect(Disk.exists(fake.socket()))

        fake.listening.change { $0.remove(fake.socket()) }
        try await scene.check.fix(problem, env)
        #expect(!Disk.exists(fake.socket()))
    }

    @Test func anOrphanSocketOfALiveCloneIsNotAProblem() async throws {
        let scene = try scene(named: true)
        defer { rig.remove(scene.fake) }
        FileManager.default.createFile(atPath: scene.fake.socket(scene.udid), contents: Data())
        #expect(await scene.check.detect(await scene.env()).isEmpty)
        #expect(Disk.exists(scene.fake.socket(scene.udid)))
    }

    @Test func aHungCompanionIsAProblemWithNoFix() async throws {
        let scene = try scene(named: true)
        defer { rig.remove(scene.fake) }
        try place(scene.fake, pid: 31, udid: scene.udid, listening: false)       // running, but nothing accepts
        let problems = await scene.check.detect(await scene.env())
        let problem = try #require(problems.first)
        #expect(problems.count == 1 && problem.action == nil && problem.fix == nil)
        #expect(problem.message.contains("not answering") && problem.message.contains(Scene.cloneName))
        #expect(problem.next == "run `xcd ui stop`, then retry")
        #expect(scene.fake.detached.stops.isEmpty)
    }

    // MARK: - Another companion, leftover agents

    @Test func anotherCompanionForTheSameCloneIsReported() async throws {
        let list = " 31 \(Self.binary)\n 61 \(Self.binary)\n 62 \(Self.binary)\n"
        let scene = try scene(processList: list, named: true)
        defer { rig.remove(scene.fake) }
        let fake = scene.fake
        try place(fake, pid: 31, udid: scene.udid)
        // Not recorded by xcd, for this clone (reported) and for a clone with no record (not our business).
        fake.detached.adopt(ProcessIdentity(pid: 61, startTime: 3, arguments: [Self.binary, "--udid", scene.udid]))
        fake.detached.adopt(ProcessIdentity(pid: 62, startTime: 3, arguments: [Self.binary, "--udid", Self.other]))
        let problems = await scene.check.detect(await scene.env())
        let problem = try #require(problems.first)
        #expect(problems.count == 1 && problem.action == nil && problem.fix == nil)
        #expect(problem.message == "another idb_companion also serves \(Scene.cloneName) (pid 61)")
        #expect(problem.next != nil)
        #expect(fake.detached.stops.isEmpty)
    }

    @Test func leftoverAgentsAreStopped() async throws {
        let scene = try scene(processList: " 777 /opt/xcd/bin/xcd\n 778 /opt/xcd/bin/xcd\n")
        defer { rig.remove(scene.fake) }
        let fake = scene.fake
        fake.detached.adopt(ProcessIdentity(pid: 777, startTime: 5, arguments: ["xcd", "_sim-agent", Self.udid]))
        fake.detached.adopt(ProcessIdentity(pid: 778, startTime: 5, arguments: ["xcd", "ui", "tree"]))
        let env = await scene.env()
        let problems = await scene.check.detect(env)
        let problem = try #require(problems.first)
        #expect(problems.count == 1 && problem.action == .stopSimAgent && problem.subject == "777")
        #expect(fake.detached.stops.isEmpty)                                    // detecting stops nothing

        try await scene.check.fix(problem, env)
        #expect(fake.detached.stops == [.init(pid: 777, signal: SIGTERM)])
    }

    @Test func anAgentThatEndedBeforeTheFixIsLeftAlone() async throws {
        let scene = try scene(processList: " 777 /opt/xcd/bin/xcd\n")
        defer { rig.remove(scene.fake) }
        scene.fake.detached.adopt(ProcessIdentity(pid: 777, startTime: 5, arguments: ["xcd", "_sim-agent", Self.udid]))
        let env = await scene.env()
        let problem = try #require(await scene.check.detect(env).first)
        scene.fake.detached.exit(pid: 777)
        try await scene.check.fix(problem, env)
        #expect(scene.fake.detached.stops.isEmpty)
    }

    // MARK: - Errors

    @Test func theSummariesNameIdb() {
        #expect(ErrorCode.platformUnsupported.summary.contains("(iOS 18+)"))
        #expect(!ErrorCode.platformUnsupported.summary.contains("iOS 17"))
        #expect(ErrorCode.runnerFailed.summary
                == "The UI driver (idb's companion) or the Mac driver could not be started, or stopped answering.")
        #expect(ErrorCode.toolMissing.summary == "The linter or formatter that .xcdev.yml names, or idb's companion, "
                + "is not installed (or the companion is older than xcd needs), or a `path` names nothing.")
    }
}
