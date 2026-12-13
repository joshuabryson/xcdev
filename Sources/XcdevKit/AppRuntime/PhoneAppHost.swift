import Foundation

/// A phone: xcd installs and uninstalls the app there, through devicectl, and does nothing else with it. The commands
/// that would launch, stop, or open the app refuse a phone before they get a host, so those calls are refused again
/// here and never reached.
struct PhoneAppHost: AppHost {
    let devicectl: DevicectlClient
    let udid: String
    /// The device's name in `.xcdev.yml`, for the refusal.
    let name: String

    func install(_ product: AppProduct) async throws {
        try await devicectl.install(udid: udid, appPath: product.path)
    }

    func uninstall(_ product: AppProduct) async throws {
        try await devicectl.uninstall(udid: udid, bundleId: product.bundleId)
    }

    func launch(_ product: AppProduct, arguments: [String], environment: [String: String],
                logFile: String) async throws -> Int32? {
        throw DeviceResolver.phoneRefused(name)
    }

    func terminate(_ product: AppProduct) async throws -> Bool {
        throw DeviceResolver.phoneRefused(name)
    }

    func runningPid(_ product: AppProduct) async throws -> Int32? {
        throw DeviceResolver.phoneRefused(name)
    }

    func open(_ url: String, in product: AppProduct) async throws {
        throw DeviceResolver.phoneRefused(name)
    }

    func launching(with url: String) -> (any AppHost)? { nil }
}
