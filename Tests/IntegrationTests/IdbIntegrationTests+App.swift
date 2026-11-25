import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The app's files and text size, read back through the driver, and an action that ends the app.
extension IdbIntegrationTests {
    /// `xcd sim container` and `xcd sim text-size` on the clone the app runs on; the app's field grows with the text
    /// size, as the driver reads it.
    func findsTheAppsFilesAndSetsTheTextSize(_ project: TempProject) async throws {
        let data = try await xcdOK(["sim", "container"], project)
        let path = data.data["path"] as? String ?? ""
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
                    && data.data["container"] as? String == "data"
                    && data.data["bundleId"] as? String == "dev.xcdev.SampleApp", "\(data.said)")
        let app = try await xcdOK(["sim", "container", "app"], project)
        #expect((app.data["path"] as? String)?.hasSuffix("/SampleApp.app") == true, "\(app.said)")
        let groups = try await xcdOK(["sim", "container", "groups"], project)
        #expect((groups.data["groups"] as? [String: Any])?.isEmpty == true, "\(groups.said)")
        let missing = try await xcd(["sim", "container", "--bundle", "dev.xcdev.NotInstalled"], project)
        #expect(!missing.ok && missing.errorCode == "simulator_failed" && missing.errorNext.contains("`xcd install`"),
                "\(missing.said)")

        let before = try await xcdOK(["sim", "text-size"], project)
        #expect(before.data["size"] as? String == "large" && before.data["changed"] as? Bool == false,
                "a new clone starts at large: \(before.said)")
        let height = try #require(try await tree(project).tree.element(id: "emailField"), "no email field").frame.h
        let set = try await xcdOK(["sim", "text-size", "accessibility-large"], project)
        #expect(set.data["size"] as? String == "accessibility-large" && set.data["changed"] as? Bool == true,
                "\(set.said)")
        // The running app is told at once: its field is taller.
        try await emailFieldHeight(project, "taller than \(height) pt") { $0 > height }
        // simctl prints this name back as `extra-Small`; the report has the name the command takes.
        let small = try await xcdOK(["sim", "text-size", "extra-small"], project)
        #expect(small.data["size"] as? String == "extra-small", "\(small.said)")
        try await xcdOK(["sim", "text-size", "large"], project)
        try await emailFieldHeight(project, "back to \(height) pt") { abs($0 - height) < 0.5 }
    }

    /// Waits up to 5 s for the email field's height to be as `wanted` says.
    func emailFieldHeight(_ project: TempProject, _ what: String, _ wanted: (Double) -> Bool) async throws {
        var seen = "nothing"
        let complaint = try await eventually(within: .seconds(5)) {
            let height = try await tree(project).tree.element(id: "emailField")?.frame.h
            seen = height.map { "\($0) pt" } ?? "no email field"
            return height.map(wanted) == true ? nil : seen
        }
        #expect(complaint == nil, "the email field is \(seen), not \(what)")
    }

    /// `xcd test` of unit tests runs beside the companion and leaves it running, since only UI tests would compete with
    /// it for the device; the same companion then drives the app launched again.
    @Test(.timeLimit(.minutes(45))) func unitTestsRunBesideTheCompanion() async throws {
        try await withApp { project in
            let udid = try await tree(project).run.udid
            let before = try #require(liveCompanion(udid, project), "no live companion is recorded for \(udid)")
            let tests = try await xcdOK(["test", "--only", "SampleAppTests/passes()"], project,
                                        timeout: .seconds(1800))
            #expect(tests.data["outcome"] as? String == "passed", "\(tests.said)")
            let during = liveCompanion(udid, project).map { "pid \($0.pid)" } ?? "not running"
            #expect(during == "pid \(before.pid)", "after unit tests the companion is \(during), was pid \(before.pid)")
            // The tests ran inside the app and closed it when they finished.
            let state = try await tree(project).tree.state
            #expect(state == "not_running", "after `xcd test` the app reads \(state)")
            try await xcdOK(["launch"], project, launchArguments: ["-probeScreens"])
            try await xcdOK(["ui", "wait", "id:gearButton", "--timeout", "60s"], project)
            let after = liveCompanion(udid, project).map { "pid \($0.pid)" } ?? "not running"
            #expect(after == "pid \(before.pid)", "after the relaunch the companion is \(after), was pid \(before.pid)")
        }
    }

    /// A tap that ends the app is reported as a crash, and the next read finds the app not running.
    @Test(.timeLimit(.minutes(30))) func anActionThatCrashesTheAppSaysSo() async throws {
        try await withApp { project in
            let shown = try await xcd(["ui", "wait", "id:crashButton", "--timeout", "5s"], project)
            try #require(shown.ok, "the crash button is not on screen: \(shown.said)")
            let crash = try await xcd(["ui", "tap", "id:crashButton"], project)
            #expect(!crash.ok && crash.errorCode == "app_crashed" && crash.errorMessage.hasPrefix("the app "),
                    "\(crash.said)")
            var state = ""
            let complaint = try await eventually(within: .seconds(5)) {
                state = try await tree(project).tree.state
                return state == "not_running" ? nil : state
            }
            #expect(complaint == nil, "after the crash the app reads \(state), not not_running")
        }
    }
}
