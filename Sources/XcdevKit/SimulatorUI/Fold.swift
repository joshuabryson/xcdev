/// The simulator device types that have a hinge, which only `xcd sim fold` drives.
enum Foldables {
    static let deviceTypes: Set<String> = ["com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"]

    static func isFoldable(deviceTypeIdentifier: String?) -> Bool {
        deviceTypeIdentifier.map(deviceTypes.contains) ?? false
    }
}
