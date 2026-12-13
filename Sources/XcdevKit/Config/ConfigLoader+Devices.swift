import Foundation

extension ConfigLoader {
    static func deviceIssues(_ name: String, _ spec: DeviceSpec, among devices: [String: DeviceSpec]) -> [ConfigIssue] {
        if spec.isPhone { return phoneIssues(name, spec) }
        var issues: [ConfigIssue] = []
        if !spec.isMac && spec.type == nil {
            issues.append(ConfigIssue(path: "devices.\(name).type", message: "is required unless platform is macOS"))
        }
        if spec.isMac && spec.type != nil {
            issues.append(ConfigIssue(path: "devices.\(name)", message: "set either type or platform: macOS, not both"))
        }
        issues += isolationIssues(name, spec)
        guard let partner = spec.pairWith else { return issues }
        let path = "devices.\(name).pairWith"
        if let message = pairingProblem(name, partner, among: devices) {
            issues.append(ConfigIssue(path: path, message: message))
        }
        return issues
    }

    /// Why `partner` can't be the `name` watch's phone, if it can't.
    private static func pairingProblem(_ name: String, _ partner: String,
                                       among devices: [String: DeviceSpec]) -> String? {
        guard let spec = devices[partner], partner != name else { return "'\(partner)' is not a key under devices" }
        if spec.isMac { return "'\(partner)' is a macOS device and cannot be paired" }
        if spec.isPhone { return "'\(partner)' is a phone and cannot be paired" }
        // Covers cycles (a↔b) and chains; provisioning pairs one level only.
        if spec.pairWith != nil { return "'\(partner)' also has pairWith; pairing chains are not supported" }
        return nil
    }

    /// A phone holds a UDID and nothing else.
    private static func phoneIssues(_ name: String, _ spec: DeviceSpec) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        if spec.udid?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            issues.append(ConfigIssue(path: "devices.\(name).udid",
                                      message: "is empty; `xcrun devicectl list devices` prints the phone's UDID"))
        }
        let others: [(key: String, present: Bool)] = [
            ("type", spec.type != nil), ("runtime", spec.runtime != nil), ("platform", spec.platform != nil),
            ("pairWith", spec.pairWith != nil), ("isolation", spec.isolation != nil),
        ]
        for other in others where other.present {
            issues.append(ConfigIssue(path: "devices.\(name).\(other.key)",
                                      message: "is not for a phone (a device with udid)"))
        }
        return issues
    }

    /// `isolation` is a Mac device's key; an unknown value is the schema's error. A phone's rule says so already.
    static func isolationIssues(_ name: String, _ spec: DeviceSpec) -> [ConfigIssue] {
        guard spec.isolation != nil, !spec.isMac, !spec.isPhone else { return [] }
        return [ConfigIssue(path: "devices.\(name).isolation", message: "is only for a Mac device (platform: macOS)")]
    }
}
