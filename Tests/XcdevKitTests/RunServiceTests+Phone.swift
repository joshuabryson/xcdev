import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// What the app commands do with a phone.
extension RunServiceTests {
    /// A phone runs nothing yet: `run` refuses it before it builds, so not even the build's pre-build hook runs, and
    /// `launch` and `terminate` refuse it too.
    @Test func runRefusesAPhoneBeforeBuilding() async throws {
        defer { worktree.remove() }
        _ = try setUp()
        fake.stub(["sh"])
        var ctx = try context(DeviceProvisionerPhoneTests.withPhone(Self.config) + "\nhooks:\n  pre-build: ./gen.sh")
        let svc = service(hooks: HookRunner(runner: fake))
        let run = await #expect(throws: XcdError.self) {
            try await svc.run(BuildOptions(device: "phone"), noBuild: false, launch: LaunchOptions(), in: &ctx)
        }
        #expect(run?.code == .platformUnsupported && run?.message == DeviceProvisionerPhoneTests.refusal)
        #expect(!fake.calls.contains { $0.argv.contains("xcodebuild") || $0.argv.first == "sh" })
        let launch = await #expect(throws: XcdError.self) {
            try await svc.launch(device: "phone", options: LaunchOptions(), in: &ctx)
        }
        #expect(launch?.code == .platformUnsupported && launch?.message == DeviceProvisionerPhoneTests.refusal)
        let terminate = await #expect(throws: XcdError.self) { try await svc.terminate(device: "phone", in: &ctx) }
        #expect(terminate?.code == .platformUnsupported && terminate?.message == DeviceProvisionerPhoneTests.refusal)
    }

    static let phoneProduct = AppProduct(path: "/dd/Debug-iphoneos/SampleApp.app", bundleId: "dev.xcdev.SampleApp",
                                         executableName: "SampleApp", platform: "iphoneos")

    /// A context with the phone, and a build recorded for each of `targets`.
    func phoneContext(recording targets: [String: AppProduct]) throws -> WorktreeContext {
        let ctx = try context(DeviceProvisionerPhoneTests.withPhone(Self.config))
        var state = try AppStateStore.load(ctx.paths)
        for (name, product) in targets {
            state.builds[name] = BuildRecord(scheme: "App", configuration: nil, product: product,
                                             finishedAt: Date())
        }
        try AppStateStore.save(state, ctx.paths)
        return ctx
    }

    @Test func installAndUninstallUseThePhonesBuild() async throws {
        defer { worktree.remove() }
        var ctx = try phoneContext(recording: ["phone": Self.phoneProduct])
        fake.stub(["xcrun", "devicectl", "device"], stdout: "{}")
        let svc = service()
        #expect(try await svc.install(device: "phone", in: &ctx).text == "installed dev.xcdev.SampleApp  device=phone")
        #expect(try await svc.uninstall(device: "phone", in: &ctx).action == "uninstalled")
        let udid = DeviceProvisionerPhoneTests.udid
        #expect(fake.calls.map(\.argv) == [
            ["xcrun", "devicectl", "device", "install", "app", "--device", udid, "--timeout", "595",
             "--json-output", "-", "/dd/Debug-iphoneos/SampleApp.app",
            ],
            ["xcrun", "devicectl", "device", "uninstall", "app", "--device", udid, "--timeout", "115",
             "--json-output", "-", "dev.xcdev.SampleApp",
            ],
        ])
        let developerDir = "/Applications/Xcode.app/Contents/Developer"
        #expect(fake.calls.allSatisfy { $0.environment["DEVELOPER_DIR"] == developerDir })
    }

    @Test func installWithoutAPhoneBuildSaysToBuildForThePhone() async throws {
        defer { worktree.remove() }
        var ctx = try phoneContext(recording: [:])
        let error = await #expect(throws: XcdError.self) { try await service().install(device: "phone", in: &ctx) }
        #expect(error?.code == .appNotBuilt)
        #expect(error?.next == "run `xcd build --device phone`")
        #expect(fake.calls.isEmpty)
    }

    @Test func aPhoneBuildIsNeverInstalledOnTheSimulator() async throws {                // Review Focus 4
        defer { worktree.remove() }
        _ = try setUp()
        var ctx = try phoneContext(recording: ["phone": Self.phoneProduct])
        let error = await #expect(throws: XcdError.self) { try await service().install(device: "iphone", in: &ctx) }
        #expect(error?.code == .appNotBuilt && error?.message.contains("iphone") == true)
        #expect(!fake.calls.contains { $0.argv.contains("devicectl") })
    }

    @Test func installOnAMissingPhoneIsDeviceUnavailable() async throws {                // Review Focus 5
        defer { worktree.remove() }
        var ctx = try phoneContext(recording: ["phone": Self.phoneProduct])
        fake.stub(["xcrun", "devicectl", "device", "install"], exitCode: 1,
                  stdout: Fixture.string("devicectl-device-not-found.json"))
        let error = await #expect(throws: XcdError.self) { try await service().install(device: "phone", in: &ctx) }
        #expect(error?.code == .deviceUnavailable)
        #expect(!fake.calls.contains { $0.argv.contains("simctl") || $0.argv.contains("xcodebuild") })
    }
}
