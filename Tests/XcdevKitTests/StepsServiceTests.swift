import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui steps` over the step runner's rig: the text is read and checked whole before anything runs, a Mac device is
/// refused, a `from` or `preset` relaunches the app first, and the report carries the step's own error.
@Suite struct StepsServiceTests {
    func run(_ rig: StepRunnerRig, _ text: String, device: String? = nil) async throws -> UIStepsReport {
        let service = StepsService(runner: rig.runner)
        return try await service.run(text: text, file: "<stdin>", device: device, parse: StepTestParser.parse,
                                     in: &rig.ctx)
    }

    @Test func aFileRunsAndReportsEachStep() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let report = try await run(rig, "tap id:gearButton\nexpect id:tapCount\n")
        #expect(report.failure == nil && report.outcome.failure == nil)
        #expect(report.outcome.done.map(\.line) == [1, 2] && report.total == 2)
        #expect(report.file == "<stdin>" && report.device == "iphone")
        #expect(report.text.hasPrefix("ran 2 steps on iphone in "))
    }

    @Test func aFailingCheckEndsWithItsCodeAndEvidence() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let report = try await run(rig, "expect id:rememberMe value \"1\" --timeout 300ms\ntap id:signInButton\n")
        let failure = try #require(report.failure)
        #expect(failure.code == .checkFailed && failure.message.hasPrefix("<stdin>:1: "))
        #expect(report.text.contains("failed (check_failed): "))
        #expect(report.text.contains("screenshot: ") && report.text.contains("tree:"))
        #expect(failure.code.exitCode == 1 && report.total == 2 && report.outcome.done.isEmpty)
    }

    @Test func aMacDeviceIsRefused() async throws {
        let yaml = StepRunnerRig.yaml.replacingOccurrences(of: "devices:\n",
                                                           with: "devices:\n  mac: { platform: macOS }\n")
        let rig = try StepRunnerRig(yaml: yaml)
        defer { rig.remove() }
        await #expect(throws: XcdError(.platformUnsupported, "step files run on iOS simulators only for now",
                                       next: "use a simulator device: --device <name>")) {
            try await run(rig, "tap id:gearButton\n", device: "mac")
        }
        #expect(rig.detached.starts.isEmpty && rig.launches.isEmpty)
    }

    @Test func invalidStepsTouchNothing() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let point = "'@1,2' is a point, which taps whatever is there: name an element with id:, label:, or label~"
        await #expect(throws: StepFileReader.invalid([StepIssue(file: "<stdin>", line: 1, message: point)])) {
            try await run(rig, "tap @1,2\n")
        }
        #expect(!rig.worktree.runner.commandLines.contains { $0.contains("simctl") })
        #expect(rig.detached.starts.isEmpty)
    }

    /// The file's own problems and those of the paths it starts from are listed together (spec §5.5).
    @Test func theFileAndItsPathsAreJudgedTogether() async throws {
        let rig = try StepRunnerRig()
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) { try await run(rig, "from nowhere\ntap @1,2\n") }
        #expect(error?.code == .stepsInvalid && error?.message == "the step files have 2 problems")
        #expect(error?.details.count == 2)
        #expect(error?.details.contains("<stdin>:1: from: no path named 'nowhere' in xcdev/paths") == true)
        #expect(error?.details.contains { $0.hasPrefix("<stdin>:2: '@1,2' is a point") } == true)
        #expect(rig.detached.starts.isEmpty)
    }

    /// `--device` names the clone that the relaunch and every step drive, though it is not the default one. The
    /// default one has no build, so a step that lost the device would find no app to drive.
    @Test func theDeviceOptionDrivesThatClone() async throws {
        let yaml = StepRunnerRig.yaml.replacingOccurrences(of: "defaultDevice: iphone", with: "defaultDevice: other")
            .replacingOccurrences(of: "devices:\n", with: "devices:\n  other: { type: \"iPhone 18 Pro\" }\n")
        let rig = try StepRunnerRig(yaml: yaml)
        defer { rig.remove() }
        let report = try await run(rig, "preset seeded\ntap id:gearButton\nexpect id:tapCount\n", device: "iphone")
        #expect(report.failure == nil && report.device == "iphone" && report.outcome.done.map(\.line) == [2, 3])
        let udid = try #require(rig.ctx.state.devices["iphone"]?.udid)
        #expect(rig.launches.count == 1 && rig.launches.allSatisfy { $0.contains(udid) })
        let started = rig.detached.starts.map(\.invocation.arguments)
        #expect(started.count == 1 && started.allSatisfy { $0.contains(udid) })
        #expect(rig.ctx.state.devices["other"] == nil)
    }

    @Test func fromRelaunchesFirst() async throws {
        // Each companion call notes how many launches had run by then.
        let launchesSeen = Shared<[Int]>([])
        let processes = Shared<FakeProcessRunner?>(nil)
        let companion = try ScriptedCompanion { _ in
            let launches = processes.value?.commandLines.filter { $0.contains("simctl launch ") }.count ?? -1
            launchesSeen.change { $0.append(launches) }
            return nil
        }
        let rig = try StepRunnerRig(companion: companion)
        defer { rig.remove() }
        processes.set(rig.worktree.runner)
        let paths = rig.ctx.location.worktreeRoot + "/xcdev/paths"
        try FileManager.default.createDirectory(atPath: paths, withIntermediateDirectories: true)
        try "wait id:tapCount\n".write(toFile: paths + "/home.steps", atomically: true, encoding: .utf8)

        let report = try await run(rig, "from home\nexpect id:tapCount\n")
        #expect(report.failure == nil && report.total == 2 && rig.launches.count == 1)
        #expect(launchesSeen.value.first == 1)
        // Without `from` or `preset`, nothing is launched; a `preset` relaunches.
        #expect(try await run(rig, "tap id:gearButton\n").failure == nil && rig.launches.count == 1)
        #expect(try await run(rig, "preset seeded\ntap id:gearButton\n").failure == nil && rig.launches.count == 2)
    }
}
