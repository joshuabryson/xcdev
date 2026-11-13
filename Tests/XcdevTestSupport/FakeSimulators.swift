import Foundation
import Synchronization
import XcdevKit

/// Simulates `xcrun simctl` on a FakeProcessRunner. Device types and runtimes come from a
/// `simctl list -j` fixture; devices live in memory and change with create/clone/delete/boot.
public final class FakeSimulators: Sendable {
    public struct Device: Sendable, Equatable {
        public var udid: String
        public var name: String
        public var typeIdentifier: String
        public var runtimeIdentifier: String
        public var state: String
        public var isAvailable = true
        /// Reported as `dataPath`; defaults to `<devicesDirectory>/<udid>/data`, which doesn't exist unless a test
        /// makes it.
        public var dataPath: String?
        /// Reported as `dataPathSize`.
        public var dataPathSize: Int64 = 1_048_576
    }

    private struct State {
        var devices: [Device]
        var creates = 0
        var clones = 0
        var pairs: [[String]] = []
    }

    private let state: Mutex<State>
    private let baseCatalog: Data
    /// Where devices without a `dataPath` of their own report their folders.
    private let devicesDirectory: String

    public init(runner: FakeProcessRunner, catalogJSON: String, devicesDirectory: String = "/sims") throws {
        self.devicesDirectory = devicesDirectory
        var object = try JSONSerialization.jsonObject(with: Data(catalogJSON.utf8)) as? [String: Any] ?? [:]
        var initial: [Device] = []
        for (runtime, list) in object["devices"] as? [String: [[String: Any]]] ?? [:] {
            for entry in list {
                var device = Device(udid: entry["udid"] as? String ?? UUID().uuidString,
                                    name: entry["name"] as? String ?? "",
                                    typeIdentifier: entry["deviceTypeIdentifier"] as? String ?? "",
                                    runtimeIdentifier: runtime,
                                    state: entry["state"] as? String ?? "Shutdown")
                device.isAvailable = entry["isAvailable"] as? Bool ?? true
                device.dataPath = entry["dataPath"] as? String
                if let size = entry["dataPathSize"] as? Int64 { device.dataPathSize = size }
                initial.append(device)
            }
        }
        object["devices"] = [String: Any]()
        baseCatalog = try JSONSerialization.data(withJSONObject: object)
        state = Mutex(State(devices: initial))
        install(on: runner)
    }

    public var devices: [Device] { state.withLock { $0.devices } }
    public var createCount: Int { state.withLock { $0.creates } }
    public var cloneCount: Int { state.withLock { $0.clones } }
    public var pairs: [[String]] { state.withLock { $0.pairs } }
    public func device(named name: String) -> Device? { devices.first { $0.name == name } }
    public func deleteExternally(udid: String) { state.withLock { $0.devices.removeAll { $0.udid == udid } } }

    /// Adds a device as if something outside xcd made it (another run, a crash, a user). Returns its udid.
    @discardableResult
    public func add(name: String, typeIdentifier: String = "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
                    runtimeIdentifier: String = "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
                    state: String = "Shutdown", isAvailable: Bool = true, dataPath: String? = nil) -> String {
        let udid = UUID().uuidString
        var device = Device(udid: udid, name: name, typeIdentifier: typeIdentifier,
                            runtimeIdentifier: runtimeIdentifier, state: state)
        device.isAvailable = isAvailable
        device.dataPath = dataPath
        self.state.withLock { $0.devices.append(device) }
        return udid
    }

    /// Sets a device's state, e.g. to leave it stuck in "Booting".
    public func setState(_ value: String, udid: String) {
        state.withLock { state in
            if let index = state.devices.firstIndex(where: { $0.udid == udid }) {
                state.devices[index].state = value
            }
        }
    }

    /// `xcodebuild -showsdks -json` for an Xcode whose simulator SDKs are all 27.0 (matches simctl-list.json).
    public static let sdksJSON = #"[{"platform":"iphonesimulator","sdkVersion":"27.0"},"#
        + #"{"platform":"watchsimulator","sdkVersion":"27.0"},{"platform":"appletvsimulator","sdkVersion":"27.0"},"#
        + #"{"platform":"xrsimulator","sdkVersion":"27.0"}]"#

    private func install(on runner: FakeProcessRunner) {
        runner.stub(["xcrun", "xcodebuild", "-showsdks", "-json"]) { _ in ProcessOutput(stdout: Self.sdksJSON) }
        runner.stub(["xcrun", "simctl", "list", "-j"]) { [self] _ in ProcessOutput(stdout: listJSON()) }

        runner.stub(["xcrun", "simctl", "create"]) { [self] inv in
            let args = inv.arguments                  // simctl create <name> <type> <runtime>
            let udid = UUID().uuidString
            state.withLock {
                $0.devices.append(Device(udid: udid, name: args[2], typeIdentifier: args[3],
                                         runtimeIdentifier: args[4], state: "Shutdown"))
                $0.creates += 1
            }
            return ProcessOutput(stdout: udid + "\n")
        }

        runner.stub(["xcrun", "simctl", "clone"]) { [self] inv in
            let args = inv.arguments                  // simctl clone <source> <name>
            return state.withLock { state in
                guard let source = state.devices.first(where: { $0.udid == args[2] }) else {
                    return ProcessOutput(exitCode: 148, stderr: "Invalid device: \(args[2])")
                }
                let udid = UUID().uuidString
                state.devices.append(Device(udid: udid, name: args[3], typeIdentifier: source.typeIdentifier,
                                         runtimeIdentifier: source.runtimeIdentifier, state: "Shutdown"))
                state.clones += 1
                return ProcessOutput(stdout: udid + "\n")
            }
        }

        runner.stub(["xcrun", "simctl", "delete"]) { [self] inv in
            let udid = inv.arguments[2]
            return state.withLock { state in
                guard state.devices.contains(where: { $0.udid == udid }) else {
                    return ProcessOutput(exitCode: 148, stderr: "Invalid device: \(udid)")
                }
                state.devices.removeAll { $0.udid == udid }
                return ProcessOutput()
            }
        }

        runner.stub(["xcrun", "simctl", "boot"]) { [self] inv in
            transition(inv.arguments[2], to: "Booted", verb: "boot")
        }
        runner.stub(["xcrun", "simctl", "shutdown"]) { [self] inv in
            transition(inv.arguments[2], to: "Shutdown", verb: "shutdown")
        }
        runner.stub(["xcrun", "simctl", "bootstatus"]) { _ in ProcessOutput() }
        runner.stub(["xcrun", "simctl", "erase"]) { _ in ProcessOutput() }
        runner.stub(["xcrun", "simctl", "pair"]) { [self] inv in
            state.withLock { $0.pairs.append([inv.arguments[2], inv.arguments[3]]) }
            return ProcessOutput(stdout: UUID().uuidString + "\n")
        }
        runner.stub(["open", "-a"]) { _ in ProcessOutput() }
    }

    private func transition(_ udid: String, to target: String, verb: String) -> ProcessOutput {
        state.withLock { state in
            guard let index = state.devices.firstIndex(where: { $0.udid == udid }) else {
                return ProcessOutput(exitCode: 148, stderr: "Invalid device: \(udid)")
            }
            if state.devices[index].state == target {
                return ProcessOutput(exitCode: 149, stderr: "Unable to \(verb) device in current state: \(target)")
            }
            state.devices[index].state = target
            return ProcessOutput()
        }
    }

    private func listJSON() -> String {
        var object = (try? JSONSerialization.jsonObject(with: baseCatalog) as? [String: Any]) ?? [:]
        var grouped: [String: [[String: Any]]] = [:]
        for device in devices {
            grouped[device.runtimeIdentifier, default: []].append([
                "udid": device.udid, "name": device.name, "state": device.state, "isAvailable": device.isAvailable,
                "deviceTypeIdentifier": device.typeIdentifier,
                "dataPath": device.dataPath ?? "\(devicesDirectory)/\(device.udid)/data",
                "dataPathSize": device.dataPathSize,
            ])
        }
        object["devices"] = grouped
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
