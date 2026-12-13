import Foundation
import Testing
@testable import XcdevKit

/// `xcd sim` drives simulators only, so a phone named with --device is refused before simctl runs.
extension SimActionsTests {
    @Test func bootAndOpenRefuseAPhone() async throws {
        defer { worktree.remove() }
        var ctx = try context(DeviceProvisionerPhoneTests.withPhone("""
        version: 1
        project: App.xcodeproj
        defaultDevice: iphone
        devices:
          iphone: { type: "iPhone 18 Pro" }
        """))
        let boot = await #expect(throws: XcdError.self) { try await provisioner.bootReport("phone", in: &ctx) }
        let open = await #expect(throws: XcdError.self) { try await provisioner.openReport("phone", in: &ctx) }
        for error in [boot, open] {
            #expect(error?.code == .platformUnsupported)
            #expect(error?.message == DeviceProvisionerPhoneTests.refusal)
            #expect(error?.next == DeviceProvisionerPhoneTests.refusalNext)
        }
        #expect(fake.calls.isEmpty)
    }
}
