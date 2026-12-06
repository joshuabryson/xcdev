import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

private let enabled = ProcessInfo.processInfo.environment["XCD_INTEGRATION"] == "1"

/// Step files end to end: `xcd ui steps` on the sample app, through the xcd built in `.build/debug/xcd` (or the one
/// `XCD_INTEGRATION_XCD` names). Run `swift build` first, and run the suite alone, only between 23:00 and 05:00 with
/// the Mac left alone. It borrows `IdbIntegrationTests`' way of making a project, building and running the app once
/// on a new clone, and cleaning up afterwards. Timings go to the test output as `MEASURED …` lines.
@Suite(.enabled(if: enabled, "set XCD_INTEGRATION=1 to run (needs idb_companion and an iOS 27 runtime)"),
       .serialized)
struct JourneysIntegrationTests {
    let idb = IdbIntegrationTests()

    /// Each `ui` line kind once, with its options: the check of `StepCommands.parse` against the real parsers.
    @Test(.timeLimit(.minutes(30))) func everyStepLineKindRuns() async throws {
        try await idb.withApp(.iphone) { project in
            let file = try writeSteps("""
            tap id:gearButton --timeout 3s
            expect id:tapCount label "taps: 1"
            long-press id:holdTarget --duration 0.5s
            type "a@b.c" --into id:emailField --submit
            expect id:submitted label "submitted: a@b.c"
            swipe up
            swipe down --on "label~Row " --index 0
            rotate landscape-left
            rotate portrait
            button home
            wait label:Settings --system --timeout 5s
            """, in: project)
            let run = try await idb.xcdOK(["ui", "steps", file], project)
            let steps = run.data["steps"] as? [Any] ?? []
            #expect(run.data["total"] as? Int == 11 && steps.count == 11, "ran \(steps.count) steps\n\(run.said)")
            #expect(run.data["failure"] == nil, "\(run.said)")
        }
    }

    /// A check that does not hold stops the run with the screen as it was: the tree and a screenshot on disk.
    @Test(.timeLimit(.minutes(30))) func aFailingCheckShowsTheScreen() async throws {
        try await idb.withApp(.iphone) { project in
            let file = try writeSteps("expect id:tapCount label \"taps: 9\" --timeout 1s\n", in: project)
            let run = try await idb.xcd(["ui", "steps", file], project)
            #expect(run.exitCode == 1 && run.errorCode == "check_failed", "\(run.said)")
            let failure = run.data["failure"] as? [String: Any] ?? [:]
            let tree = failure["tree"] as? String ?? ""
            #expect(tree.contains("id=tapCount") && tree.contains("\"taps: 0\""),
                    "the failure's tree lacks the counter row (id=tapCount, \"taps: 0\"): \(tree.prefix(800))")
            let shot = failure["screenshot"] as? String ?? ""
            let path = shot.hasPrefix("/") ? shot : project.root + "/" + shot
            #expect(!shot.isEmpty && FileManager.default.fileExists(atPath: path),
                    "the failure's screenshot is not on disk: \(shot)")
        }
    }

    /// Ten taps in one `ui steps` run take less time than ten `xcd ui tap` commands; both times are printed.
    @Test(.timeLimit(.minutes(30))) func aRunIsFasterThanSeparateCommands() async throws {
        try await idb.withApp(.iphone) { project in
            let file = try writeSteps(String(repeating: "tap id:gearButton\n", count: 10), in: project)
            let one = try await idb.xcdOK(["ui", "steps", file], project)
            var separate = 0.0
            for _ in 0..<10 {
                separate += try await idb.xcdOK(["ui", "tap", "id:gearButton"], project).seconds
            }
            idb.measured("ten taps in one ui steps run: \(idb.number(one.milliseconds)) ms; ten separate xcd ui tap "
                + "commands: \(idb.number(separate * 1000)) ms")
            #expect(one.seconds < separate, "one run \(one.seconds) s, ten commands \(separate) s")
        }
    }

    /// A step file inside the project's XCDEV_HOME folder, which the clean-up deletes.
    private func writeSteps(_ text: String, in project: TempProject) throws -> String {
        let path = project.home + "/journey-\(UUID().uuidString.prefix(6)).steps"
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }
}
