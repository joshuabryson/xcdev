import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A phone resolves only when it is named, and only where a command allows one. Nothing that falls back to the only
/// device counts it, and it never reaches the code that clones or boots a simulator.
@Suite struct DeviceProvisionerPhoneTests {
    static let udid = "00008130-000A1B2C3D4E5F60"
    static let refusal = "device 'phone' is a phone: xcd only builds, installs, uninstalls, and tests on a phone"
    static let refusalNext = "pass --device with a simulator or Mac device; to put the app on the phone, "
        + "run `xcd build --device phone`, then `xcd install --device phone`"
    static let iphone = "iphone: { type: \"iPhone 18 Pro\" }"
    static let mac = "mac: { platform: macOS }"
    static let phone = "phone: { udid: \(udid) }"

    /// `yaml` with the phone added to its `devices:`. A config without that line fails the test, which would otherwise
    /// pass without a phone in it.
    static func withPhone(_ yaml: String) throws -> String {
        let added = yaml.replacingOccurrences(of: "\ndevices:\n", with: "\ndevices:\n  \(phone)\n")
        try #require(added != yaml, "the config has no `devices:` line to add the phone under")
        return added
    }

    /// A config with `devices` (each one line under `devices:`) and, when given, `defaultDevice`.
    static func config(_ devices: [String], defaultDevice: String? = nil,
                       project: String = "App.xcodeproj") throws -> XcdevConfig {
        let preferred = defaultDevice.map { "defaultDevice: \($0)\n" } ?? ""
        return try ConfigLoader.parse(main: "version: 1\nproject: \(project)\n" + preferred + "devices:\n"
            + devices.map { "  \($0)\n" }.joined())
    }

    let fake = FakeProcessRunner()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xcd-phone-\(UUID().uuidString)").path
    let package = ProjectContainer.package(directory: "/p")
    /// A simulator, a Mac, and a phone, with no `defaultDevice`.
    let phoneConfig: XcdevConfig

    init() throws {
        phoneConfig = try Self.config([Self.iphone, Self.mac, Self.phone])
    }

    var provisioner: DeviceProvisioner {
        DeviceProvisioner(runner: fake, globalPaths: GlobalPaths(base: dir + "/home"), devicesDirectory: dir + "/sims")
    }

    /// A worktree context with `phoneConfig`.
    var ctx: WorktreeContext {
        let xcode = XcodeInstall(path: "/Applications/Xcode.app", version: "27.0", build: "27A266a")
        let state = WorktreeState(id: "id", name: "feat", project: "App", projectRoot: dir, path: dir, branch: "feat",
                                  xcode: xcode, devices: [:], status: .ready, createdAt: Date())
        return WorktreeContext(location: ProjectLocation(projectRoot: dir, worktreeRoot: dir), config: phoneConfig,
                               state: state)
    }

    @Test func aNamedPhoneResolvesOnlyWhereAPhoneIsAllowed() throws {
        #expect(try provisioner.deviceName("phone", config: phoneConfig, allowsPhone: true) == "phone")
        let error = try #require(throws: XcdError.self) { try provisioner.deviceName("phone", config: phoneConfig) }
        #expect(error.code == .platformUnsupported && error.message == Self.refusal && error.next == Self.refusalNext)
    }

    @Test func aPhoneIsNeverTheOnlyDevice() throws {
        let oneSimulator = try Self.config([Self.iphone, Self.phone])
        #expect(try provisioner.deviceName(nil, config: oneSimulator) == "iphone")
        #expect(try provisioner.deviceName(nil, config: oneSimulator, allowsPhone: true) == "iphone")
    }

    @Test func aDefaultDeviceThatIsAPhoneIsRefusedWhereASimulatorIsNeeded() throws {
        let config = try Self.config([Self.iphone, Self.mac, Self.phone], defaultDevice: "phone")
        let error = try #require(throws: XcdError.self) { try provisioner.deviceName(nil, config: config) }
        #expect(error.code == .platformUnsupported && error.message == Self.refusal && error.next == Self.refusalNext)
        #expect(try provisioner.deviceName(nil, config: config, allowsPhone: true) == "phone")
    }

    @Test func aPackageStillBuildsForTheHostBesideAPhone() throws {
        let onlyAPhone = try Self.config([Self.phone], project: "Package.swift")
        #expect(try provisioner.targetName(nil, container: package, config: onlyAPhone, allowsPhone: true) == "host")
        let named = try Self.config([Self.phone], defaultDevice: "phone", project: "Package.swift")
        #expect(try provisioner.targetName(nil, container: package, config: named, allowsPhone: true) == "phone")
    }

    @Test func theUnknownDeviceListShowsAPhoneOnlyWhereOneIsAllowed() throws {
        let refused = try #require(throws: XcdError.self) { try provisioner.deviceName("ipad", config: phoneConfig) }
        #expect(refused.next == "use one of: iphone, mac")
        let allowed = try #require(throws: XcdError.self) {
            try provisioner.deviceName("ipad", config: phoneConfig, allowsPhone: true)
        }
        #expect(allowed.next == "use one of: iphone, mac, phone")
    }

    @Test func aPhoneNeverReachesTheSimulatorCode() async throws {
        var ctx = ctx
        let error = await #expect(throws: XcdError.self) { try await provisioner.ensure("phone", in: &ctx) }
        #expect(error?.message == Self.refusal)
        #expect(!fake.calls.contains { $0.argv.contains("simctl") })
    }

    @Test func contextNamesAPhoneWithItsUdidAndNoRuntime() throws {
        let info = try ContextInfo.resolve(ctx: ctx, requestedDevice: "phone", provisioner: provisioner)
        #expect(info.device == "phone" && info.udid == Self.udid && info.runtime == nil)
    }
}
