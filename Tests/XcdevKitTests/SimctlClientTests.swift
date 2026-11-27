import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct SimctlClientTests {
    let fake = FakeProcessRunner()
    let noSleep: @Sendable (Duration) async throws -> Void = { _ in }

    @Test func passesDeveloperDirAndDecodesCatalog() async throws {
        _ = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        let client = SimctlClient(runner: fake, developerDir: "/X.app/Contents/Developer", sleep: noSleep)
        let catalog = try await client.catalog()
        #expect(catalog.devices.count == 1)
        #expect(fake.calls.last?.environment["DEVELOPER_DIR"] == "/X.app/Contents/Developer")
    }

    @Test func createCloneBootShutdownDelete() async throws {
        let sims = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        let catalog = try await client.catalog()
        let type = catalog.deviceTypes[0], runtime = catalog.runtimes[2]

        let template = try await client.create(name: "T", type: type, runtime: runtime)
        let clone = try await client.clone(udid: template, name: "C")
        #expect(sims.device(named: "C")?.runtimeIdentifier == runtime.identifier)

        #expect(try await client.boot(udid: clone) == 0)
        #expect(try await client.boot(udid: clone) == 0)            // already booted is fine
        #expect(fake.commandLines.contains("xcrun simctl bootstatus \(clone) -b"))
        #expect(try await client.shutdown(udid: clone) == 0)
        #expect(try await client.shutdown(udid: clone) == 0)        // already shut down is fine
        try await client.delete(udid: clone)
        try await client.delete(udid: clone)                        // already gone is fine
        #expect(sims.device(named: "C") == nil)
    }

    @Test func bootRetriesTransientStatesAndReportsCount() async throws {
        let attempts = Counter()
        fake.stub(["xcrun", "simctl", "boot"]) { _ in
            attempts.increment() <= 2
                ? ProcessOutput(exitCode: 149, stderr: "Unable to boot device in current state: Booting")
                : ProcessOutput()
        }
        fake.stub(["xcrun", "simctl", "bootstatus"])
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        #expect(try await client.boot(udid: "U") == 2)
    }

    @Test func bootGivesUpAfterThreeRetries() async throws {
        fake.stub(["xcrun", "simctl", "boot"], exitCode: 149,
                  stderr: "Unable to boot device in current state: Shutting Down")
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        let error = await #expect(throws: XcdError.self) { try await client.boot(udid: "U") }
        #expect(error?.code == .simulatorFailed)
        #expect(error?.next == "run `xcd doctor`")
        #expect(fake.calls.count == 4)
    }

    /// The three switches, then the notification that makes the system side load accessibility, so a clone booted with
    /// it off names its front app without a reboot (measured on iOS 27.2). Each step has the 10 s timeout.
    @Test func turningOnAccessibilityWritesThreeSwitchesThenTellsTheSystem() async throws {
        fake.stub(["xcrun", "simctl", "spawn"])
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        try await client.enableAccessibility(udid: "U1")
        #expect(fake.commandLines == [
            "xcrun simctl spawn U1 defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool true",
            "xcrun simctl spawn U1 defaults write com.apple.Accessibility AutomationEnabled -bool true",
            "xcrun simctl spawn U1 defaults write com.apple.Accessibility AccessibilityEnabled -bool true",
            "xcrun simctl spawn U1 notifyutil -p com.apple.accessibility.cache.ax",
        ])
        #expect(fake.calls.map(\.timeout) == Array(repeating: .seconds(10), count: 4))
        let recognised = fake.calls.allSatisfy(\.turnsOnAccessibility)
        #expect(recognised, "the test helper `turnsOnAccessibility` misses a step")
    }

    @Test func cloneFailureIsCloneFailed() async throws {
        fake.stub(["xcrun", "simctl", "clone"], exitCode: 1, stderr: "Failed to clone")
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        let error = await #expect(throws: XcdError.self) { try await client.clone(udid: "U", name: "N") }
        #expect(error?.code == .cloneFailed)
    }
}
