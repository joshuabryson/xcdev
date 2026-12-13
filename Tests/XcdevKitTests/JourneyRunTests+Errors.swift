import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What an error does to a run (Ruling S): the environment's error stops it, any other fails only its journey,
/// labelled by where it came from. Two runs in one worktree never interleave (Ruling T), and two guarantees: the fresh
/// start is the app's start for the steps, and a flagged lock fails a named run of another journey. An `.xcdev.yml`
/// that doesn't read alone is named as the cause.
extension JourneyRunTests {
    /// An error that is not an `XcdError`, as a bug in xcd would throw.
    struct Unexpected: Error {}

    /// A journey whose batch sends a link after a tap.
    static let opening = "tap id:gearButton\nopen item id=3\nexpect id:touchCanvas\n"
    static let settling = StepRunnerRig.yaml + "\nhooks:\n  post-launch: ./settle.sh\n"

    /// The build record is gone once journey `a` has started: its steps' leading `open` finds no build (exit 2), and
    /// journey `b` still runs, whose fresh start then finds none either. Each failure says where it came from.
    @Test func aRunnerErrorThatIsNotTheEnvironmentsFailsOnlyItsJourney() async throws {
        let rig = try JourneyRig(yaml: Self.settling)
        defer { rig.remove() }
        try rig.journey("a", "open item id=3\nexpect id:touchCanvas\n")
        try rig.journey("b", Self.passing)
        let paths = rig.ctx.paths
        rig.fake.stub(["sh", "-c", "./settle.sh"]) { _ in
            var state = try AppStateStore.load(paths)
            state.builds = [:]
            try AppStateStore.save(state, paths)
            return ProcessOutput()
        }
        let report = try await rig.run()
        #expect(report.failure?.code == .journeyFailed && report.failure?.message == "2 of 2 journeys failed")
        #expect(report.results.map(\.result) == [.failed, .failed])
        #expect(report.results.map(\.source) == ["the run", "the fresh start"])
        #expect(report.results.compactMap(\.failure?.error.code) == [.appNotBuilt, .appNotBuilt])
        #expect(report.results.allSatisfy { $0.failure?.kind == .startFailed && $0.failure?.line == nil })
        #expect(report.text.contains("\n  failed  a  new  ") && report.text.contains("\n      ✗ the run\n"))
        #expect(report.text.contains("\n  failed  b  new  ") && report.text.contains("\n      ✗ the fresh start\n"))
    }

    /// Another command holds the clone's `ui` lock: every journey would meet it, so the run stops at the first.
    @Test func aBusyCloneStopsTheRun() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.journey("b", Self.passing)
        _ = try await rig.steps.base.service.provisioner.ensure("iphone", in: &rig.ctx)
        try await FileLock.withLock(at: try rig.steps.base.files().uiLock) {
            _ = await #expect(throws: UIService.busy) { try await rig.run() }
        }
        #expect(UIService.busy.code.exitCode == 3)
        #expect(rig.steps.launches.count == 1)
    }

    /// An error that is not an `XcdError` fails its journey as the bug it is, and the next journey runs.
    @Test func anUnexpectedRunnerErrorFailsOnlyItsJourney() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.opening)
        try rig.journey("b", Self.passing)
        rig.fake.stub(["xcrun", "simctl", "openurl"]) { _ in throw Unexpected() }
        let report = try await rig.run()
        #expect(report.failure?.code == .journeyFailed && report.results.map(\.result) == [.failed, .passed])
        let failed = try #require(report.results.first)
        let stopped = try #require(failed.failure)
        #expect(stopped.kind == .startFailed && stopped.line == nil && failed.source == "the run")
        #expect(stopped.error == XcdError(.internalError, "\(Unexpected())",
                                          next: "this is a bug in xcd; please report it"))
        #expect(report.text.contains("\n      ✗ the run\n    failed (start_failed): \(Unexpected())\n"))
    }

    /// An install that fails is the simulator's (exit 3): the run stops there, and the next journey never starts.
    @Test func anEnvironmentErrorAtTheFreshStartStopsTheRun() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.journey("b", Self.passing)
        rig.fake.stub(["xcrun", "simctl", "install"], exitCode: 1, stderr: "Install failed\n")
        let thrown = await #expect(throws: XcdError.self) { try await rig.run() }
        #expect(thrown?.code == .simulatorFailed && thrown?.code.exitCode == 3)
        #expect(rig.simctlVerbs.filter { $0 == "install" }.count == 1 && rig.steps.launches.isEmpty)
    }

    /// Ruling T: while another run or go holds the worktree's run lock, a run is refused before it builds or touches
    /// the simulator.
    @Test func aSecondRunInTheWorktreeIsRefused() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.write("xcdev/paths/cart.steps", "wait id:tapCount\n")
        let busy = XcdError(.runnerFailed, "another xcd journey run or go is running in this worktree",
                            next: "wait for it to finish, then run again")
        try await FileLock.withLock(at: rig.root + "/.xcdev/journey-run.lock") {
            await #expect(throws: busy) { try await rig.run() }
            await #expect(throws: busy) {
                try await rig.service.go("cart", device: nil, parse: StepTestParser.parse, in: &rig.ctx)
            }
        }
        #expect(!rig.fake.commandLines.contains { $0.contains("xcodebuild") || $0.contains("simctl") })
        #expect(!Disk.exists(rig.root + "/" + JourneyLock.file) && !Disk.exists(rig.log.file))
    }

    /// The fresh start started the app, and the post-launch hook ended it after the crash watch saw it run: the plain
    /// first `open` finds it gone and does not start it again (`start: .started`, never `.none`).
    @Test func aPlainFirstOpenAfterTheFreshStartNeverStartsTheAppAgain() async throws {
        let rig = try JourneyRig(yaml: Self.settling, probe: FakeProbe())
        defer { rig.remove() }
        try rig.journey("a", "open item id=3\nexpect id:touchCanvas\n")
        let running = rig.steps.appRunning
        rig.fake.stub(["sh", "-c", "./settle.sh"]) { _ in
            running.set(false)
            return ProcessOutput()
        }
        let report = try await rig.run()
        #expect(report.failure?.code == .journeyFailed && report.results.map(\.result) == [.failed])
        let stopped = try #require(report.results.first?.failure)
        #expect(stopped.kind == .startFailed && stopped.line == 1 && stopped.error.code == .appCrashed)
        #expect(rig.steps.launches.count == 1)
        #expect(!rig.fake.commandLines.contains { $0.contains("simctl openurl ") })
    }

    /// `.xcdev.yml` alone is missing, so every subject in use is overridden: the run says to fix the file, not to
    /// remove an override that isn't there, and `go` says the same of a path that uses a preset.
    @Test func aTrackedConfigThatDoesNotReadAloneSaysToFixIt() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.write("xcdev/paths/cart.steps", "preset seeded\nwait id:tapCount\n")
        try FileManager.default.removeItem(atPath: rig.root + "/" + ConfigLoader.fileName)
        let missing = XcdError(.approvalNeeded, ".xcdev.yml is missing or invalid on its own, so the journeys that use "
                                   + "presets, routes, or the hook can't run",
                               next: "fix .xcdev.yml so it reads without .xcdev.local.yml")
        let report = try await rig.run()
        #expect(report.results.map(\.status) == [.overridden] && report.failure == missing)
        let before = rig.fake.commandLines.count
        await #expect(throws: missing) {
            try await rig.service.go("cart", device: nil, parse: StepTestParser.parse, in: &rig.ctx)
        }
        #expect(!rig.fake.commandLines.dropFirst(before).contains { $0.contains("simctl") })
    }

    /// idb drives simulators only: a journey on a phone is refused before anything is built or booted.
    @Test func aJourneyRefusesAPhone() async throws {
        let rig = try JourneyRig(yaml: DeviceProvisionerPhoneTests.withPhone(StepRunnerRig.yaml))
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        let before = rig.fake.calls.count
        let error = await #expect(throws: XcdError.self) { try await rig.run(device: "phone") }
        #expect(error?.code == .platformUnsupported && error?.message == DeviceProvisionerPhoneTests.refusal)
        #expect(rig.fake.calls.count == before)
    }

    /// A hand-written `approved` line for journey `a` fails a run that names only `b`.
    @Test func aFlaggedLockFailsANamedRunOfAnotherJourney() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.passing)
        try rig.journey("b", Self.passing)
        try rig.lock(try rig.entry(journey: "a"))
        let report = try await rig.run(["b"])
        #expect(report.results.map(\.name) == ["b"] && report.results.first?.result == .passed)
        let failure = try #require(report.failure)
        #expect(failure.code == .approvalNeeded)
        #expect(failure.message == "xcdev/journeys.lock has entries xcd did not write")
        #expect(failure.next == "ask the user to run `xcd journey approve --all` in their own terminal")
    }
}
