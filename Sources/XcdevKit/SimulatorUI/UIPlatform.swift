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

extension DeviceProvisioner {
    /// The clone a `ui` command drives, booted and leased, and the worktree's Xcode. It is cloned first and its
    /// platform checked, so a watch or TV device is rejected without being booted.
    func uiClone(_ name: String,
                 in ctx: inout WorktreeContext) async throws -> (device: ProvisionedDevice, xcode: XcodeInstall) {
        let (device, shutDown) = try await provision(name, in: &ctx)
        try UIPlatform.require(device, name: name)
        _ = try await bootClone(device, shutDown: shutDown, in: ctx)
        await leased(name, device, in: ctx)
        return (device, try await ensureXcode(&ctx))
    }
}
