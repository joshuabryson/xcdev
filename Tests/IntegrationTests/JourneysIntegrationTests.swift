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
            // `button home` from an app shows the Home Screen page that holds the app's icon (the last page for an
            // app just installed), not the page with Settings, so the wait looks for the Home Screen itself.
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
            wait "id:Home screen icons" --system --timeout 5s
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

    // MARK: Journeys

    /// A path and a journey from it, committed: the run passes, the journey is unreviewed, and `go` reaches the path.
    @Test(.timeLimit(.minutes(30))) func aPathAndAPassingJourney() async throws {
        try await withJourneys { project in
            try writeJourneys(project, paths: ["home": "wait id:tapCount\n"], journeys: [
                "taps": "from home\ntap id:gearButton\nexpect id:tapCount label \"taps: 1\"\n",
            ])
            try commit(project, "Add the journey")
            let run = try await idb.xcdOK(["journey", "run"], project, timeout: .seconds(1800))
            let taps = try #require(result("taps", in: run), "no result for taps\n\(run.said)")
            #expect(taps["result"] as? String == "passed" && taps["status"] as? String == "unreviewed", "\(run.said)")
            measure(run)
            let went = try await idb.xcdOK(["journey", "go", "home"], project, timeout: .seconds(600))
            #expect(went.exitCode == 0, "\(went.said)")
        }
    }

    /// A journey that fails shows the screen; a committed change waits for approval and its journey does not run, yet
    /// the failure keeps the code; once nothing fails, the change alone makes `approval_needed`.
    @Test(.timeLimit(.minutes(30))) func aFailingCheckAndAChangeWaitingForApproval() async throws {
        try await withJourneys { project in
            let taps = "from home\ntap id:gearButton\nexpect id:tapCount label \"taps: 1\"\n"
            try writeJourneys(project, paths: ["home": "wait id:tapCount\n"], journeys: [
                "taps": taps,
                "wrong": "from home\nexpect id:tapCount label \"taps: 9\" --timeout 1s\n",
            ])
            try commit(project, "Add the journeys")
            let failed = try await idb.xcd(["journey", "run"], project, timeout: .seconds(1800))
            #expect(failed.exitCode == 1 && failed.errorCode == "journey_failed", "\(failed.said)")
            let wrong = try #require(result("wrong", in: failed), "no result for wrong\n\(failed.said)")
            let shot = (wrong["failure"] as? [String: Any])?["screenshot"] as? String ?? ""
            let path = shot.hasPrefix("/") ? shot : project.root + "/" + shot
            #expect(!shot.isEmpty && FileManager.default.fileExists(atPath: path),
                    "the failure's screenshot is not on disk: \(shot)")

            // A committed edit to `taps` is a change nobody approved.
            try project.write(taps + "# edited\n", to: "xcdev/journeys/taps.steps")
            try commit(project, "Change the journey", paths: ["xcdev/journeys/taps.steps"])
            let changed = try await idb.xcd(["journey", "run", "--no-build"], project, timeout: .seconds(1800))
            let notRun = try #require(result("taps", in: changed), "no result for taps\n\(changed.said)")
            #expect(changed.exitCode == 1 && changed.errorCode == "journey_failed", "\(changed.said)")
            #expect(notRun["result"] as? String == "not_run" && notRun["status"] as? String == "changed",
                    "\(changed.said)")

            // Deleted, left uncommitted: `wrong` waits too, and nothing that ran fails now.
            try FileManager.default.removeItem(atPath: project.root + "/xcdev/journeys/wrong.steps")
            let waiting = try await idb.xcd(["journey", "run", "--no-build"], project, timeout: .seconds(1800))
            #expect(waiting.exitCode == 1 && waiting.errorCode == "approval_needed", "\(waiting.said)")
            #expect(waiting.errorMessage.contains("journey taps"), "\(waiting.said)")
            #expect(waiting.errorMessage.contains("journey wrong"), "\(waiting.said)")
        }
    }

    /// A journey stores one value in the app; run twice, it reads `stored: 1` both times, since each fresh start
    /// uninstalls the app and with it its UserDefaults.
    @Test(.timeLimit(.minutes(30))) func theFreshStartClearsTheAppsData() async throws {
        try await withJourneys { project in
            try writeJourneys(project, paths: [:], journeys: [
                "probe-store": """
                preset probe
                wait id:storeButton
                tap id:storeButton
                expect id:storedCount label "stored: 1"

                """,
            ])
            try commit(project, "Add the journey")
            let first = try await idb.xcdOK(["journey", "run"], project, timeout: .seconds(1800))
            measure(first, "first run")
            let second = try await idb.xcdOK(["journey", "run", "--no-build"], project, timeout: .seconds(1800))
            measure(second, "second run")
            for run in [first, second] {
                let stored = try #require(result("probe-store", in: run), "no result for probe-store\n\(run.said)")
                #expect(stored["result"] as? String == "passed", "\(run.said)")
            }
        }
    }

    /// One journey adds a keychain item; a second, run on its own after it, finds the item on launch without adding
    /// it, since the simulator keeps an app's keychain items when the app is removed (the note on every run report).
    /// The first needs the app signed: unsigned, every keychain call fails with -34018.
    @Test(.timeLimit(.minutes(30))) func keychainItemsSurviveAFreshStart() async throws {
        try await withJourneys { project in
            try writeJourneys(project, paths: [:], journeys: [
                "keychain-add": """
                preset probe
                wait id:keychainButton
                tap id:keychainButton
                expect id:keychainState label "keychain: yes"

                """,
                "keychain-kept": """
                preset probe
                wait id:keychainState
                expect id:keychainState label "keychain: yes"

                """,
            ])
            try commit(project, "Add the journeys")
            let added = try await idb.xcdOK(["journey", "run", "keychain-add"], project, timeout: .seconds(1800))
            let kept = try await idb.xcdOK(["journey", "run", "keychain-kept", "--no-build"], project,
                                           timeout: .seconds(1800))
            for (name, run) in [("keychain-add", added), ("keychain-kept", kept)] {
                let entry = try #require(result(name, in: run), "no result for \(name)\n\(run.said)")
                #expect(entry["result"] as? String == "passed", "\(run.said)")
            }
        }
    }

    /// With no terminal on stdin or stdout, `approve` refuses before reading anything. No simulator is needed.
    @Test(.timeLimit(.minutes(5))) func approveRefusesWithoutATerminal() async throws {
        let project = try Self.journeyProject()
        defer { project.remove() }
        let run = try await idb.xcd(["journey", "approve", "--all"], project)
        #expect(run.exitCode == 2 && run.errorCode == "usage", "\(run.said)")
        #expect(run.errorMessage == "xcd journey approve is the user's command: it runs only in their own terminal",
                "\(run.said)")
        #expect(run.errorNext == "ask the user to run `xcd journey approve --all` in their terminal",
                "\(run.said)")
    }

    // MARK: Helpers

    /// The project's `.xcdev.yml`: the sample app on an iPhone clone, with the presets the journeys name.
    static func journeyProject() throws -> TempProject {
        try TempProject.make(config: """
        version: 1
        project: SampleApp.xcodeproj
        schemes: { app: SampleApp, test: SampleApp }
        defaultDevice: iphone
        devices:
          iphone: { type: "\(TestDevice.iphone.type)", runtime: "\(TestDevice.iphone.runtime)" }
        presets:
          greeting: { env: { GREETING: preset } }
          probe: { args: [-dataProbe] }
        """, name: "Journey App \(UUID().uuidString.prefix(6))",
             fixture: repoRoot + "/Fixtures/SampleApp", parent: testsHome)
    }

    /// Runs `body` in a new journey project, then stops its companions and deletes its clones, even when `body` fails.
    private func withJourneys(_ body: (TempProject) async throws -> Void) async throws {
        let project = try Self.journeyProject()
        var failure: (any Error)?
        do { try await body(project) } catch { failure = error }
        await Task.detached { await IdbIntegrationTests.cleanUp(project) }.value
        if let failure { throw failure }
    }

    private func writeJourneys(_ project: TempProject, paths: [String: String], journeys: [String: String]) throws {
        for (name, text) in paths { try project.write(text, to: "xcdev/paths/\(name).steps") }
        for (name, text) in journeys { try project.write(text, to: "xcdev/journeys/\(name).steps") }
    }

    /// Commits the steps (or `paths`) inside the project's own repository.
    private func commit(_ project: TempProject, _ message: String,
                        paths: [String] = ["xcdev/paths", "xcdev/journeys"]) throws {
        let existing = paths.filter { FileManager.default.fileExists(atPath: project.root + "/" + $0) }
        try TempProject.git(["add"] + existing, in: project.root)
        try TempProject.git(["-c", "user.name=xcd", "-c", "user.email=xcd@example.com", "commit", "-q", "-m", message],
                            in: project.root)
    }

    private func result(_ name: String, in run: XcdRun) -> [String: Any]? {
        (run.data["results"] as? [[String: Any]])?.first { $0["name"] as? String == name }
    }

    /// Prints each journey's time from its fresh start to its last step as a `MEASURED` line.
    private func measure(_ run: XcdRun, _ label: String = "run") {
        for entry in run.data["results"] as? [[String: Any]] ?? [] {
            let name = entry["name"] as? String ?? "?"
            let took = (entry["ms"] as? Int).map(String.init) ?? "n/a"
            idb.measured("journey \(name), \(label): fresh start to last step \(took) ms; whole command "
                + "\(idb.number(run.milliseconds)) ms")
        }
    }

    /// A step file inside the project's XCDEV_HOME folder, which the clean-up deletes.
    private func writeSteps(_ text: String, in project: TempProject) throws -> String {
        let path = project.home + "/journey-\(UUID().uuidString.prefix(6)).steps"
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }
}
