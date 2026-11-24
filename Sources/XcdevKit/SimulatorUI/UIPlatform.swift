import Foundation

/// What UI driving runs on: the one check every simulator `ui` command and the arrival check make.
enum UIPlatform {
    /// The oldest iOS that idb's companion drives (R-T1-5).
    static let minimumIOS = 18

    /// UI driving works on iPhone and iPad simulators only, running iOS 18 or later.
    static func require(_ device: ProvisionedDevice, name: String) throws {
        let marker = "SimRuntime.iOS-"
        guard let found = device.runtimeIdentifier.range(of: marker) else {
            throw XcdError(.platformUnsupported,
                           "UI driving supports iPhone and iPad simulators; '\(name)' runs \(device.runtime)",
                           next: "use an iPhone or iPad device from .xcdev.yml with `--device <name>`")
        }
        // "…SimRuntime.iOS-17-5" is iOS 17.5. A version that can't be read is let through: the companion's start
        // reports what goes wrong.
        let major = Int(device.runtimeIdentifier[found.upperBound...].prefix { $0.isNumber })
        if let major, major < minimumIOS {
            throw XcdError(.platformUnsupported,
                           "UI driving needs iOS \(minimumIOS) or later; '\(name)' runs \(device.runtime)",
                           next: "give '\(name)' an iOS \(minimumIOS) or later runtime in .xcdev.yml, "
                               + "or pick another device with `--device <name>`")
        }
    }
}
