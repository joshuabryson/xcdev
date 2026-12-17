import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A build for a phone: xcodebuild's destination is the phone's UDID, and nothing is cloned.
extension BuildServiceTests {
    static let phoneUDID = DeviceProvisionerPhoneTests.udid
    static let lockState = ["xcrun", "devicectl", "device", "info", "lockState", "--device", phoneUDID]

    /// devicectl answers that the phone is connected, locked or not.
    func phoneIsConnected(locked: Bool = false) {
        fake.stub(Self.lockState, stdout: Fixture.string("devicectl-lockstate-\(locked ? "locked" : "unlocked").json"))
    }

    /// A build doesn't need the phone unlocked, so a locked one builds too.
    @Test(arguments: [false, true]) func aPhoneBuildsForItsUdidWithoutAClone(locked: Bool) async throws {
        defer { worktree.remove() }
        let (sims, xcodebuild) = try setUp()
        phoneIsConnected(locked: locked)
        xcodebuild.onRun(.init(buildResults: Fixture.string("build-results-succeeded.json")))
        xcodebuild.onBuildSettings(Fixture.string("build-settings.json"))
        var ctx = try context(DeviceProvisionerPhoneTests.withPhone(Self.config))
        let report = try await service().build(BuildOptions(device: "phone"), in: &ctx)

        #expect(report.succeeded && report.failure == nil)
        #expect(fake.calls.contains { $0.argv.starts(with: Self.lockState) })
        let args = try #require(xcodebuild.runs.first).arguments
        #expect(args.starts(with: [
            "xcodebuild", "build", "-project", dir + "/App.xcodeproj", "-scheme", "App",
            "-destination", "id=\(Self.phoneUDID)",
        ]))
        #expect(args.contains("-allowProvisioningUpdates"))
        #expect(sims.cloneCount == 0)
        #expect(!fake.calls.contains { $0.argv.contains("simctl") })
        #expect(report.targetSummary == "phone (phone \(Self.phoneUDID))")
        #expect(report.phoneUdid == Self.phoneUDID)
        let json = Renderer.report(report, command: "build", format: .json)
        #expect(json.contains(#""phoneUdid":"\#(Self.phoneUDID)""#))
        let record = try #require(try AppStateStore.load(ctx.paths).builds["phone"])
        #expect(record.product == report.product && report.product != nil)
    }

    @Test func aMissingPhoneIsRefusedBeforeTheBuild() async throws {
        defer { worktree.remove() }
        let (_, xcodebuild) = try setUp()
        fake.stub(["xcrun", "devicectl"], exitCode: 1, stdout: Fixture.string("devicectl-device-not-found.json"),
                  stderr: "ERROR: The specified device was not found.")
        var ctx = try context(DeviceProvisionerPhoneTests.withPhone(Self.config))
        let error = await #expect(throws: XcdError.self) {
            try await service().build(BuildOptions(device: "phone"), in: &ctx)
        }
        #expect(error?.code == .deviceUnavailable)
        #expect(error?.message == "no phone with UDID \(Self.phoneUDID) is connected to this Mac")
        #expect(xcodebuild.runs.isEmpty)
        #expect(!fake.calls.contains { $0.arguments.starts(with: ["xcodebuild", "build"]) })
    }

    static let pickATeam = "turn on automatic signing and pick a team for the app in Xcode's Signing & Capabilities "
        + "tab; then run `xcd build --device phone`"

    /// The fixture is the sample app as it is (the ad-hoc identity, manual style, no team), built for a phone by hand
    /// with Xcode 27.3.
    @Test func anAdHocPhoneBuildSaysToPickATeam() async throws {
        defer { worktree.remove() }
        let (_, xcodebuild) = try setUp()
        phoneIsConnected()
        xcodebuild.onRun(.init(exitCode: 65, buildResults: Fixture.string("build-results-signing-failed.json")))
        var ctx = try context(DeviceProvisionerPhoneTests.withPhone(Self.config))
        let report = try await service().build(BuildOptions(device: "phone"), in: &ctx)
        #expect(report.errors.map(\.message) == [
            "\"SampleApp\" requires a provisioning profile. "
                + "Enable development signing and select a provisioning profile in the Signing & Capabilities editor.",
        ])
        #expect(report.failure?.code == .buildFailed)
        #expect(report.failure?.next == Self.pickATeam)

        let simulator = try await service().build(BuildOptions(device: "iphone"), in: &ctx)
        #expect(simulator.phoneUdid == nil)
        #expect(simulator.failure?.next == "fix the errors and re-run `xcd build`")
    }

    /// Ad-hoc signing or no team needs a team picked in Xcode. Any other signing or provisioning error gets the advice
    /// for a phone the team hasn't registered, and any other error on a phone keeps today's. "signing" counts only as
    /// a whole word, so Swift's "assigning" and an identifier that holds it don't. The first two messages are Xcode
    /// 27.3's, for automatic signing with no team and for manual signing with a team and no profile.
    @Test func aPhoneBuildsOtherErrorsKeepTheirAdvice() {
        func next(_ message: String) -> String? {
            BuildReport(succeeded: false, scheme: "App", target: "phone", targetSummary: "phone", seconds: 1,
                        errors: [Diagnostic(.error, message)], warningCount: 0, warnings: nil, product: nil,
                        log: "/w/b.log", resultBundle: nil, logTail: nil, worktree: "feat", phoneUdid: Self.phoneUDID)
                .failure?.next
        }
        let noTeam = "Signing for \"SampleApp\" requires a development team. "
            + "Select a development team in the Signing & Capabilities editor."
        #expect(next(noTeam) == Self.pickATeam)
        let registerIt = "run the app on this phone from Xcode once, so the phone is registered and has a profile; "
            + "then run `xcd build --device phone`"
        let noProfile = "\"SampleApp\" requires a provisioning profile. "
            + "Select a provisioning profile in the Signing & Capabilities editor."
        #expect(next(noProfile) == registerIt)
        #expect(next("No PROVISIONING PROFILE for \"App\" was found") == registerIt)
        let generic = "fix the errors and re-run `xcd build`"
        #expect(next("Cannot find 'authModel' in scope") == generic)
        #expect(next("assigning a variable to itself") == generic)
        #expect(next("cannot find 'designingModes' in scope") == generic)
    }
}
