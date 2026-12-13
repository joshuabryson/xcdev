/// Where a build, test, or run happens.
public struct BuildTarget: Sendable, Equatable {
    /// Target name for a Swift package built without any configured device.
    public static let hostName = "host"

    public let name: String
    public let destination: Destination
    /// The worktree's clone, for simulator targets. A phone and the Mac have none.
    public let device: ProvisionedDevice?

    public init(name: String, destination: Destination, device: ProvisionedDevice?) {
        self.name = name
        self.destination = destination
        self.device = device
    }

    /// The config device name, or nil for a package built for the host.
    public var configDevice: String? { name == Self.hostName ? nil : name }

    /// The phone's UDID, for a phone target.
    public var phoneUDID: String? {
        if case .device(let udid) = destination { return udid }
        return nil
    }

    public var summary: String {
        if let phoneUDID { return "\(name) (phone \(phoneUDID))" }
        guard let device else { return "\(name) (macOS)" }
        return "\(name) (\(device.deviceType), \(device.runtime))"
    }
}

extension DeviceProvisioner {
    /// The target's name without provisioning anything: `host` for a package with no device named, no
    /// `defaultDevice`, and no device a simulator or the Mac runs; else the device. A phone is refused unless
    /// `allowsPhone`.
    public func targetName(_ requested: String?, container: ProjectContainer, config: XcdevConfig,
                           allowsPhone: Bool = false) throws -> String {
        if requested == nil, config.defaultDevice == nil, config.devicesOnThisMac.isEmpty, container.isPackage {
            return BuildTarget.hostName
        }
        return try deviceName(requested, config: config, allowsPhone: allowsPhone)
    }

    /// The target as an xcodebuild destination, cloning its simulator on first use. A phone, where `allowsPhone`,
    /// is its UDID, with nothing cloned.
    public func buildTarget(_ requested: String?, container: ProjectContainer, allowsPhone: Bool = false,
                            in ctx: inout WorktreeContext) async throws -> BuildTarget {
        let name = try targetName(requested, container: container, config: ctx.config, allowsPhone: allowsPhone)
        if name == BuildTarget.hostName || ctx.config.allDevices[name]?.isMac == true {
            return BuildTarget(name: name, destination: .macOS, device: nil)
        }
        if allowsPhone, let udid = ctx.config.allDevices[name]?.udid {
            return BuildTarget(name: name, destination: .device(udid: udid), device: nil)
        }
        let device = try await ensure(name, in: &ctx)
        return BuildTarget(name: name, destination: .simulator(udid: device.udid), device: device)
    }
}
