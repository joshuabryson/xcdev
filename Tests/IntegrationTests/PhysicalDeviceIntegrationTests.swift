import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

private let environment = ProcessInfo.processInfo.environment
/// The phone's hardware UDID, as `xcrun devicectl list devices` prints it.
private let phoneUDID = environment["XCD_PHONE_UDID"] ?? ""
/// The development team the sample app's copy is signed with.
private let phoneTeam = environment["XCD_PHONE_TEAM"] ?? ""
private let enabled = environment["XCD_INTEGRATION"] == "1" && !phoneUDID.isEmpty && !phoneTeam.isEmpty

/// The sample app on a real phone. It boots no simulator. The first run makes Xcode create the sample app's app ID
/// on the team's account.
@Suite(.enabled(if: enabled,
                Comment(rawValue: "set XCD_INTEGRATION=1, XCD_PHONE_UDID, and XCD_PHONE_TEAM to run "
                    + "(needs a paired, unlocked phone in Developer Mode); run by hand in the day")),
       .serialized)
struct PhysicalDeviceIntegrationTests {
    /// A copy of the sample app whose .xcdev.yml names no device. The phone is in the suite's user settings file, as
    /// a person would name it.
    func phoneProject() throws -> TempProject {
        let project = try TempProject.make(config: """
        version: 1
        project: SampleApp.xcodeproj
        schemes: { app: SampleApp, test: SampleApp }
        """, name: "Sample App \(UUID().uuidString.prefix(6))",
             fixture: repoRoot + "/Fixtures/SampleApp", parent: testsHome)
        try project.write("devices:\n  phone: { udid: \(phoneUDID) }\n", to: "config.yml", in: project.home)
        return project
    }

    @Test func buildsAndTestsTheSampleAppOnThePhone() async throws {
        let project = try phoneProject()
        try await withCleanup(project) { svc in
            try FixtureEdit.signForPhone(pbxproj: project.root + "/SampleApp.xcodeproj/project.pbxproj",
                                         team: phoneTeam)
            var ctx = try await svc.open(worktree: nil)
            let build = try await svc.builds.build(BuildOptions(device: "phone"), in: &ctx)
            #expect(build.succeeded, "\(build.text)")
            #expect(build.product?.platform == "iphoneos", "\(build.text)")

            // The sample app fails one test on purpose, so only the passing one runs.
            let test = try await svc.tests.test(TestOptions(device: "phone", only: ["SampleAppTests/passes()"]),
                                                in: &ctx)
            #expect(test.outcome == .passed && test.counts.passed >= 1, "\(test.text)")
        }
    }

    /// The bundle ids `devicectl` lists on the phone.
    func installedApps() async throws -> String {
        let output = try await SystemProcessRunner().run(Invocation.xcrun(
            ["devicectl", "device", "info", "apps", "--device", phoneUDID, "--include-all-apps"],
            developerDir: nil, timeout: .seconds(60)))
        return output.stdoutString
    }

    @Test func installsAndUninstallsTheSampleAppOnThePhone() async throws {
        let project = try phoneProject()
        try await withCleanup(project) { svc in
            try FixtureEdit.signForPhone(pbxproj: project.root + "/SampleApp.xcodeproj/project.pbxproj",
                                         team: phoneTeam)
            var ctx = try await svc.open(worktree: nil)
            let build = try await svc.builds.build(BuildOptions(device: "phone"), in: &ctx)
            #expect(build.succeeded, "\(build.text)")

            let install = try await svc.apps.install(device: "phone", in: &ctx)
            #expect(install.action == "installed", "\(install.text)")
            #expect(try await installedApps().contains("dev.xcdev.SampleApp"))

            let uninstall = try await svc.apps.uninstall(device: "phone", in: &ctx)
            #expect(uninstall.action == "uninstalled", "\(uninstall.text)")
            #expect(try await installedApps().contains("dev.xcdev.SampleApp") == false)
        }
    }
}
