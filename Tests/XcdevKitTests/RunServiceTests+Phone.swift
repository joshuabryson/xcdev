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
}
