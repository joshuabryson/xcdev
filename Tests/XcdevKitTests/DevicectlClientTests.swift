import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `devicectl`'s answers about a phone, from output recorded with Xcode 27.2 (devicectl 651.32). With
/// `--json-output -`, devicectl writes only the JSON to stdout and its own text to stderr; a failure exits 1.
@Suite struct DevicectlClientTests {
    static let udid = DeviceProvisionerPhoneTests.udid
    let fake = FakeProcessRunner()
    var client: DevicectlClient { DevicectlClient(runner: fake, developerDir: "/X.app/Contents/Developer") }

    @Test func aLockedPhoneIsLocked() async throws {
        fake.stub(["xcrun", "devicectl", "device", "info", "lockState"],
                  stdout: Fixture.string("devicectl-lockstate-locked.json"))
        #expect(try await client.isLocked(udid: Self.udid))
        #expect(fake.calls.last?.argv == [
            "xcrun", "devicectl", "device", "info", "lockState", "--device", Self.udid, "--json-output", "-",
        ])
        #expect(fake.calls.last?.environment["DEVELOPER_DIR"] == "/X.app/Contents/Developer")
        #expect(fake.calls.last?.timeout == .seconds(30))
    }

    /// The unlocked fixture is synthesized from the locked one; it is checked against a real phone in the run's
    /// by-hand step.
    @Test func anUnlockedPhoneIsNot() async throws {
        fake.stub(["xcrun", "devicectl", "device", "info", "lockState"],
                  stdout: Fixture.string("devicectl-lockstate-unlocked.json"))
        #expect(try await client.isLocked(udid: Self.udid) == false)
    }

    /// An answer without `passcodeRequired` reads as unlocked, so xcodebuild decides.
    @Test func anAnswerWithoutTheKeyReadsAsUnlocked() async throws {
        fake.stub(["xcrun", "devicectl", "device", "info", "lockState"], stdout: #"{"result":{}}"#)
        #expect(try await client.isLocked(udid: Self.udid) == false)
    }

    @Test func aMissingPhoneIsDeviceUnavailable() async throws {                     // Review Focus 5
        fake.stub(["xcrun", "devicectl"], exitCode: 1, stdout: Fixture.string("devicectl-device-not-found.json"),
                  stderr: "ERROR: The specified device was not found.")
        let error = await #expect(throws: XcdError.self) { try await client.isLocked(udid: Self.udid) }
        #expect(error?.code == .deviceUnavailable)
        #expect(error?.message == "no phone with UDID \(Self.udid) is connected to this Mac")
        #expect(error?.next == "connect the phone by cable or to this Mac's network and unlock it, then run it again; "
                    + "`xcrun devicectl list devices` lists the phones this Mac sees")
    }

    @Test func anyOtherFailureSaysWhatDevicectlSaid() async throws {
        let busy = #"{"error":{"code":3002,"domain":"com.apple.dt.CoreDeviceError","#
            + #""userInfo":{"NSLocalizedDescription":{"string":"The device is busy."}}}}"#
        fake.stub(["xcrun", "devicectl"], exitCode: 1, stdout: busy, stderr: "ERROR: The device is busy.")
        let error = await #expect(throws: XcdError.self) { try await client.isLocked(udid: Self.udid) }
        #expect(error?.code == .subprocessFailed)
        #expect(error?.message == "devicectl could not read the lock state: The device is busy.")
        #expect(error?.next == "fix what devicectl says, then run it again")

        fake.stub(["xcrun", "devicectl"], exitCode: 1, stderr: "\nERROR: Something else went wrong.\nmore detail\n")
        let bare = await #expect(throws: XcdError.self) { try await client.isLocked(udid: Self.udid) }
        #expect(bare?.code == .subprocessFailed)
        #expect(bare?.message == "devicectl could not read the lock state: ERROR: Something else went wrong.")
    }

    @Test func installAndUninstallPassTheAppAndTheBundleId() async throws {
        fake.stub(["xcrun", "devicectl", "device", "install", "app"], stdout: "{}")
        fake.stub(["xcrun", "devicectl", "device", "uninstall", "app"], stdout: "{}")
        try await client.install(udid: Self.udid, appPath: "/dd/Debug-iphoneos/SampleApp.app")
        try await client.uninstall(udid: Self.udid, bundleId: "dev.xcdev.SampleApp")
        #expect(fake.calls.map(\.argv) == [
            ["xcrun", "devicectl", "device", "install", "app", "--device", Self.udid, "--json-output", "-",
             "/dd/Debug-iphoneos/SampleApp.app",
            ],
            ["xcrun", "devicectl", "device", "uninstall", "app", "--device", Self.udid, "--json-output", "-",
             "dev.xcdev.SampleApp",
            ],
        ])
        #expect(fake.calls.map(\.timeout) == [.seconds(600), .seconds(120)])
    }

    @Test func helpErrorsListsTheCode() {
        let row = ErrorsReport().errors.first { $0.code == "device_unavailable" }
        #expect(row?.exitCode == 3 && row?.summary == "A phone xcd needs is not connected, not paired, or locked.")
    }
}
