/// What drives a simulator's UI for a `ui` command: the XCUITest runner, or the clone's sim agent.
public enum UIDriver: String, Sendable, CaseIterable {
    case runner, agent
}

/// Which driver a device gets: the agent where it can drive, the runner elsewhere, and the person's `--driver` over
/// both.
enum UIDriverChoice {
    /// The first iOS major the sim agent drives.
    static let minimumIOS = 27
    private static let runtimePrefix = "SimRuntime.iOS-"

    /// The iOS major of a runtime identifier such as `com.apple.CoreSimulator.SimRuntime.iOS-27-2`; nil for any
    /// other platform.
    static func iOSMajor(_ runtimeIdentifier: String) -> Int? {
        guard let range = runtimeIdentifier.range(of: runtimePrefix) else { return nil }
        return Int(runtimeIdentifier[range.upperBound...].prefix { $0.isNumber })
    }

    /// The driver for `device`. The agent drives iPhone and iPad on iOS 27 or later, not a foldable; asking for it
    /// anywhere else is `platform_unsupported`.
    static func resolve(requested: UIDriver?, device: ProvisionedDevice, name: String,
                        recipes: PostureRecipes) throws -> UIDriver {
        if requested == .runner { return .runner }
        let canDrive = (iOSMajor(device.runtimeIdentifier) ?? 0) >= minimumIOS
            && !recipes.isFoldable(deviceTypeIdentifier: device.deviceTypeIdentifier)
        if canDrive { return .agent }
        guard requested == .agent else { return .runner }
        throw XcdError(.platformUnsupported,
                       "the sim agent drives iPhone and iPad simulators on iOS 27 or later; '\(name)' is "
                           + "\(device.deviceType) on \(device.runtime)",
                       next: "use `--driver runner`")
    }
}
