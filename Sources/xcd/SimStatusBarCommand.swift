import ArgumentParser
import XcdevKit

extension SimCommand {
    struct StatusBar: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "status-bar", abstract: "Override the status bar (time, battery, signal), or --clear it.")
        @Option(help: ArgumentHelp("Time text, e.g. 9:41 (an ISO 8601 date also sets the date). "
                                       + "A value starting with `-` is written `--time=-1`."))
        var time: String?
        @Option(help: "Battery level, 0-100.") var battery: Int?
        @Option(name: .customLong("battery-state"), help: "charged, charging, or discharging.",
                completion: .list(StatusBarOverrides.batteryStates)) var batteryState: String?
        @Option(help: "Wi-Fi bars, 0-3.") var wifi: Int?
        @Option(help: "Cellular bars, 0-4.") var cellular: Int?
        @Option(help: "Data network: hide, wifi, 3g, 4g, lte, lte-a, lte+, 5g, 5g+, 5g-uwb, or 5g-uc.",
                completion: .list(StatusBarOverrides.networks)) var network: String?
        @Option(name: .customLong("operator"),
                help: "Carrier name ('' for none). A value starting with `-` is written `--operator=-x`.")
        var operatorName: String?
        @Flag(help: "Remove every override.") var clear = false
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim status-bar", options) { services in
                let overrides = StatusBarOverrides(time: time, batteryLevel: battery, batteryState: batteryState,
                                                   wifiBars: wifi, cellularBars: cellular, network: network,
                                                   operatorName: operatorName)
                if clear, !overrides.isEmpty {
                    throw XcdError(.usage, "--clear can't be combined with values",
                                   next: "pass either --clear or the values to set")
                }
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.deviceState.statusBar(clear ? nil : overrides, device: target.device,
                                                                in: &ctx)
            }
        }
    }
}
