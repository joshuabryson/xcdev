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

    static let accessibilityRead = "xcrun simctl spawn U1 defaults read com.apple.Accessibility"
    static let accessibilityWrites = [
        "xcrun simctl spawn U1 defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool true",
        "xcrun simctl spawn U1 defaults write com.apple.Accessibility AutomationEnabled -bool true",
        "xcrun simctl spawn U1 defaults write com.apple.Accessibility AccessibilityEnabled -bool true",
        "xcrun simctl spawn U1 notifyutil -p com.apple.accessibility.cache.ax",
    ]

    /// `defaults read com.apple.Accessibility` as the simulator prints it, with `on` set to 1 and the rest 0. A
    /// nested dictionary holds a switch of the same name set to 1, which is not the domain's own.
    static func accessibilityDomain(on: [String]) -> String {
        let keys = ["AccessibilityEnabled", "ApplicationAccessibilityEnabled", "AutomationEnabled"]
        return "{\n    AXSClassicInvertColorsPreference = 0;\n"
            + keys.map { "    \($0) = \(on.contains($0) ? 1 : 0);\n" }.joined()
            + "    KeyRepeatDelay = \"0.5\";\n    Nested =     {\n        AutomationEnabled = 1;\n    };\n}\n"
    }

    /// The domain is read first, in one spawn; then only the switches not on are written, in round 3's order, and
    /// the notification that makes the system side load accessibility is posted only when something was written, so
    /// a clone booted with it off names its front app without a reboot (measured on iOS 27.2). Each step gets 10 s.
    @Test(arguments: [
        (on: ["ApplicationAccessibilityEnabled", "AutomationEnabled", "AccessibilityEnabled"], writes: [Int]()),
        (on: [String](), writes: [0, 1, 2, 3]),
        (on: ["ApplicationAccessibilityEnabled", "AutomationEnabled"], writes: [2, 3]),
    ])
    func turningOnAccessibilityWritesOnlyTheSwitchesThatAreOff(on: [String], writes: [Int]) async throws {
        fake.stub(["xcrun", "simctl", "spawn"])
        fake.stub(["xcrun", "simctl", "spawn", "U1", "defaults", "read"], stdout: Self.accessibilityDomain(on: on))
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        try await client.enableAccessibility(udid: "U1")
        #expect(fake.commandLines == [Self.accessibilityRead] + writes.map { Self.accessibilityWrites[$0] })
        #expect(fake.calls.map(\.timeout) == Array(repeating: .seconds(10), count: writes.count + 1))
        let recognised = fake.calls.allSatisfy(\.turnsOnAccessibility)
        #expect(recognised, "the test helper `turnsOnAccessibility` misses a step")
    }

    /// At a companion start the system side is told whatever the read found: after a reboot every switch is on, yet
    /// no read names the front app on the Home Screen until it is told (night 3). The writes stay read-first, and the
    /// notification is posted once.
    @Test(arguments: [
        (on: ["ApplicationAccessibilityEnabled", "AutomationEnabled", "AccessibilityEnabled"], writes: [3]),
        (on: [String](), writes: [0, 1, 2, 3]),
        (on: ["ApplicationAccessibilityEnabled", "AutomationEnabled"], writes: [2, 3]),
    ])
    func alwaysTellingTheSystemStillWritesOnlyTheSwitchesThatAreOff(on: [String], writes: [Int]) async throws {
        fake.stub(["xcrun", "simctl", "spawn"])
        fake.stub(["xcrun", "simctl", "spawn", "U1", "defaults", "read"], stdout: Self.accessibilityDomain(on: on))
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        try await client.enableAccessibility(udid: "U1", alwaysTellTheSystem: true)
        #expect(fake.commandLines == [Self.accessibilityRead] + writes.map { Self.accessibilityWrites[$0] })
        #expect(fake.calls.map(\.timeout) == Array(repeating: .seconds(10), count: writes.count + 1))
    }

    /// A read that fails says nothing of the switches: all three are written and the system side told.
    @Test func aFailedAccessibilityReadWritesEverySwitch() async throws {
        fake.stub(["xcrun", "simctl", "spawn"])
        fake.stub(["xcrun", "simctl", "spawn", "U1", "defaults", "read"], exitCode: 1,
                  stderr: "Domain com.apple.Accessibility does not exist")
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        try await client.enableAccessibility(udid: "U1")
        #expect(fake.commandLines == [Self.accessibilityRead] + Self.accessibilityWrites)
    }

    // MARK: Typing corrections (R15)

    static let typingKeys = ["KeyboardAutocorrection", "KeyboardAutocapitalization"]

    /// The keyboard's settings file in the folder of device `udid` under `devices`, written from `settings` when
    /// given; a clone that has never booted has the folder and no file.
    static func keyboardFile(_ devices: String, udid: String = "U1", settings: [String: Any]? = nil) throws -> URL {
        let folder = devices + "/" + udid + "/data/Library/Preferences"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let file = URL(fileURLWithPath: folder + "/com.apple.keyboard.preferences.plist")
        if let settings {
            try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0).write(to: file)
        }
        return file
    }

    static func settings(in file: URL) throws -> [String: Any] {
        try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any] ?? [:]
    }

    static func temporaryDevices() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("xcd-devices-\(UUID().uuidString)").path
    }

    /// Both switches are written off in the keyboard's own domain, where Settings keeps them on iOS 27.2, whatever the
    /// file held before. It is written in the device's folder before a boot, so no process runs.
    @Test(arguments: [
        nil, ["KeyboardAutocorrection": true, "KeyboardAutocapitalization": true], ["KeyboardAutocorrection": false],
    ] as [[String: Bool]?])
    func turningOffTypingCorrectionsWritesBothSwitchesOff(before: [String: Bool]?) async throws {
        let devices = Self.temporaryDevices()
        defer { try? FileManager.default.removeItem(atPath: devices) }
        let file = try Self.keyboardFile(devices, settings: before)
        let client = SimctlClient(runner: fake, developerDir: nil, devicesDirectory: devices, sleep: noSleep)
        try await client.turnOffTypingCorrections(udid: "U1")
        let after = try Self.settings(in: file)
        #expect(Self.typingKeys.allSatisfy { after[$0] as? Bool == false }, "the keyboard's settings read \(after)")
        #expect(fake.calls.isEmpty, "a process ran: \(fake.commandLines)")
    }

    @Test func turningOffTypingCorrectionsKeepsTheDomainsOtherKeys() async throws {
        let devices = Self.temporaryDevices()
        defer { try? FileManager.default.removeItem(atPath: devices) }
        let others: [String: Any] = [
            "KeyboardsCurrentAndNext": ["en_US@sw=QWERTY;hw=Automatic", "emoji@sw=Emoji"],
            "DictationLanguagesEnabled": ["en_US": true], "IsMixmojiSuggestionsEnabled": false,
            "KeyboardPrediction": true, "KeyboardAutocorrection_changedAt": Date(timeIntervalSince1970: 1_800_000_000),
        ]
        let file = try Self.keyboardFile(devices, settings: others.merging(["KeyboardAutocorrection": true]) { $1 })
        let client = SimctlClient(runner: fake, developerDir: nil, devicesDirectory: devices, sleep: noSleep)
        try await client.turnOffTypingCorrections(udid: "U1")
        let after = try Self.settings(in: file)
        let kept = after.filter { !Self.typingKeys.contains($0.key) }
        #expect(NSDictionary(dictionary: kept).isEqual(to: others), "the other keys were \(others), now \(kept)")
        #expect(Self.typingKeys.allSatisfy { after[$0] as? Bool == false }, "the keyboard's settings read \(after)")
    }

    /// The file is read first: once both switches are off, a call leaves it as it is (a write would replace it).
    @Test func aSecondTurnOffWritesNothing() async throws {
        let devices = Self.temporaryDevices()
        defer { try? FileManager.default.removeItem(atPath: devices) }
        let file = try Self.keyboardFile(devices)
        let client = SimctlClient(runner: fake, developerDir: nil, devicesDirectory: devices, sleep: noSleep)
        try await client.turnOffTypingCorrections(udid: "U1")
        let first = try FileManager.default.attributesOfItem(atPath: file.path)
        try await client.turnOffTypingCorrections(udid: "U1")
        let second = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(first[.systemFileNumber] as? Int == second[.systemFileNumber] as? Int
                    && first[.modificationDate] as? Date == second[.modificationDate] as? Date,
                "the second call replaced the file")
        #expect(fake.calls.isEmpty, "a process ran: \(fake.commandLines)")
    }

    /// A device with no folder in the device set is not one this Mac's simulators have: nothing is made for it.
    @Test func aDeviceWithoutAFolderIsLeftAlone() async throws {
        let devices = Self.temporaryDevices()
        defer { try? FileManager.default.removeItem(atPath: devices) }
        let client = SimctlClient(runner: fake, developerDir: nil, devicesDirectory: devices, sleep: noSleep)
        try await client.turnOffTypingCorrections(udid: "U1")
        #expect(!FileManager.default.fileExists(atPath: devices), "a folder was made for a device that has none")
    }

    @Test func cloneFailureIsCloneFailed() async throws {
        fake.stub(["xcrun", "simctl", "clone"], exitCode: 1, stderr: "Failed to clone")
        let client = SimctlClient(runner: fake, developerDir: nil, sleep: noSleep)
        let error = await #expect(throws: XcdError.self) { try await client.clone(udid: "U", name: "N") }
        #expect(error?.code == .cloneFailed)
    }
}
