import ArgumentParser
import XcdevKit

struct SimCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sim",
        abstract: "Control this worktree's simulator clones.",
        subcommands: [
            Boot.self, Shutdown.self, Erase.self, Open.self, OpenURL.self, Push.self, Privacy.self, StatusBar.self,
            Appearance.self, TextSize.self, Location.self, Pasteboard.self, AddMedia.self, Container.self, Fold.self,
            UICommand.Screenshot.self, UICommand.Record.self,
        ]
    )

    struct DeviceOption: ParsableArguments {
        @Option(help: "Device name from .xcdev.yml (default: defaultDevice).", completion: .devices) var device: String?
    }

    struct Boot: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Boot the device's clone, cloning it first if needed.")
        @OptionGroup var target: DeviceOption
        @Option(help: ArgumentHelp("Shut the clone down after this long with no xcd command, e.g. 5m, or off "
                                       + "(default: sim.idle, else 10m)."))
        var idle: String?
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim boot", options) { services in
                let threshold = try IdleThreshold.option(idle)
                var ctx = try await services.open(worktree: options.worktree, idle: threshold)
                await Recording.stopOverdue(services, ctx)
                return try await services.provisioner.bootReport(target.device, in: &ctx)
            }
        }
    }

    struct Shutdown: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Shut down the device's clone, or every clone with --all (no-op if never cloned).")
        @OptionGroup var target: DeviceOption
        @Flag(help: "Shut down every simulator clone of this worktree.") var all = false
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim shutdown", options) { services in
                let scope = try ShutdownScope.parse(all: all, device: target.device)
                let ctx = try await services.open(worktree: options.worktree, renewsLeases: false)
                return try await services.provisioner.shutdownResult(scope, in: ctx, detached: services.detached)
            }
        }
    }

    struct Erase: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Shut down and erase the device's clone (no-op if never cloned).")
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim erase", options) { services in
                let ctx = try await services.open(worktree: options.worktree, renewsLeases: false)
                return try await services.provisioner.eraseReport(target.device, in: ctx, detached: services.detached)
            }
        }
    }

    struct Open: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Boot the clone and show it in Device Hub (Simulator.app before Xcode 27) so a human can watch.")
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim open", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.provisioner.openReport(target.device, in: &ctx)
            }
        }
    }

    struct OpenURL: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "open-url", abstract: "Open a URL (deep link or universal link) on the device.",
            discussion: "The URL goes to whatever app takes it. For a link of this project's own app use `xcd open`: "
                + "it also starts the app, refuses a scheme the app does not register, and watches for a crash.")
        @Argument(help: "The URL, e.g. myapp://settings or https://example.com/item/1.")
        var url: String
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim open-url", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.deviceState.openURL(url, device: target.device, in: &ctx)
            }
        }
    }

    struct Push: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Send a push notification to the app.",
            discussion: "The app must be installed and have asked for notification permission.")
        @Option(help: "Alert text; xcd builds the payload. A value starting with `-` is written `--alert=-5`.")
        var alert: String?
        @Option(help: "A JSON payload file with an \"aps\" key.", completion: .file(extensions: ["json"]))
        var file: String?
        @Option(help: "Bundle id (default: the app of the last build for this device).") var bundle: String?
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim push", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.deviceState.push(alert: alert, file: file, bundle: bundle,
                                                           device: target.device, in: &ctx)
            }
        }
    }

    struct Privacy: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Grant, revoke, or reset a privacy permission without a prompt.")
        @Argument(help: "grant, revoke, or reset.", completion: .list(PrivacyAction.allCases.map(\.rawValue)))
        var action: String
        @Argument(help: "The service, e.g. photos, location, microphone, camera, or all.",
                  completion: .list(SimctlClient.privacyServices + ["camera"])) var service: String
        @Option(help: "Bundle id (default: the app of the last build for this device).") var bundle: String?
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim privacy", options) { services in
                guard let parsed = PrivacyAction(rawValue: action) else {
                    throw XcdError(.usage, "'\(action)' is not grant, revoke, or reset",
                                   next: "e.g. `xcd sim privacy grant photos`")
                }
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.deviceState.privacy(parsed, service: service, bundle: bundle,
                                                              device: target.device, in: &ctx)
            }
        }
    }

    struct Appearance: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Switch the device to light or dark mode.")
        @Argument(help: "light or dark.", completion: .list(XcdevKit.Appearance.allCases.map(\.rawValue)))
        var mode: String
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim appearance", options) { services in
                guard let value = XcdevKit.Appearance(rawValue: mode) else {
                    throw XcdError(.usage, "'\(mode)' is not light or dark", next: "e.g. `xcd sim appearance dark`")
                }
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.deviceState.appearance(value, device: target.device, in: &ctx)
            }
        }
    }

    struct Location: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Simulate a location (latitude,longitude), or --clear it.")
        @Argument(parsing: .allUnrecognized,
                  help: "e.g. 37.33,-122.03 or -33.86,151.2 (a negative latitude needs no `--`).")
        var coordinate: [String] = []
        @Flag(help: "Stop simulating a location.") var clear = false
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim location", options) { services in
                guard clear != (coordinate.count == 1) else {
                    throw XcdError(.usage, "pass one coordinate or --clear",
                                   next: "e.g. `xcd sim location 37.33,-122.03` or `xcd sim location -33.86,151.2`")
                }
                let parsed = try coordinate.first.map(Coordinate.parse)
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.deviceState.location(parsed, device: target.device, in: &ctx)
            }
        }
    }

    struct AddMedia: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "addmedia", abstract: "Add photos or videos to the device's Photos library.")
        @Argument(help: "Image or video files.", completion: .file()) var files: [String]
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim addmedia", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                let absolute = files.map { $0.hasPrefix("/") ? $0 : services.currentDirectory + "/" + $0 }
                return try await services.deviceState.addMedia(absolute, device: target.device, in: &ctx)
            }
        }
    }
}
