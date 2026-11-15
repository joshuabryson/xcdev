import Foundation
import Testing
@testable import XcdevKit

@Suite struct UIDriverChoiceTests {
    static let recipes = PostureRecipeStore.builtIn

    static func device(type: String = "iPhone-18-Pro", name: String = "iPhone 18 Pro", runtime: String = "iOS-27-2",
                       runtimeName: String = "iOS 27.2") -> ProvisionedDevice {
        ProvisionedDevice(udid: "U", deviceType: name,
                          deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.\(type)", runtime: runtimeName,
                          runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.\(runtime)")
    }

    static func resolve(_ requested: UIDriver?, _ device: ProvisionedDevice) throws -> UIDriver {
        try UIDriverChoice.resolve(requested: requested, device: device, name: "phone", recipes: recipes)
    }

    @Test func theAgentIsTheDefaultForAnIOS27IPhone() throws {
        #expect(try Self.resolve(nil, Self.device()) == .agent)
        #expect(try Self.resolve(nil, Self.device(runtime: "iOS-27-0", runtimeName: "iOS 27.0")) == .agent)
        #expect(try Self.resolve(nil, Self.device(runtime: "iOS-28-0", runtimeName: "iOS 28.0")) == .agent)
        #expect(try Self.resolve(.agent, Self.device()) == .agent)
        #expect(try Self.resolve(.runner, Self.device()) == .runner)
    }

    @Test func aFoldableOrAnOlderRuntimeUsesTheRunner() throws {
        let duo = Self.device(type: "iPhone-Duo", name: "iPhone Duo", runtime: "iOS-27-1", runtimeName: "iOS 27.1")
        #expect(try Self.resolve(nil, duo) == .runner)
        let older = Self.device(runtime: "iOS-26-2", runtimeName: "iOS 26.2")
        #expect(try Self.resolve(nil, older) == .runner)
        let watch = Self.device(type: "Apple-Watch", name: "Apple Watch", runtime: "watchOS-27-0",
                                runtimeName: "watchOS 27.0")
        #expect(try Self.resolve(nil, watch) == .runner)
        #expect(try Self.resolve(.runner, duo) == .runner)
    }

    @Test func askingForTheAgentWhereItCannotDriveSaysUseTheRunner() {
        let duo = Self.device(type: "iPhone-Duo", name: "iPhone Duo", runtime: "iOS-27-1", runtimeName: "iOS 27.1")
        let error = #expect(throws: XcdError.self) { _ = try Self.resolve(.agent, duo) }
        #expect(error?.code == .platformUnsupported)
        #expect(error?.message == "the sim agent drives iPhone and iPad simulators on iOS 27 or later; 'phone' is "
                + "iPhone Duo on iOS 27.1")
        #expect(error?.next == "use `--driver runner`")
        let older = Self.device(runtime: "iOS-26-2", runtimeName: "iOS 26.2")
        let olderError = #expect(throws: XcdError.self) { _ = try Self.resolve(.agent, older) }
        #expect(olderError?.message.hasSuffix("is iPhone 18 Pro on iOS 26.2") == true)
    }
}
