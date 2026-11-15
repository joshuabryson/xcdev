import ArgumentParser
import XcdevKit

/// `xcd ui tree`, `tap`, `wait`, and `stop`: the commands that talk to the clone's UI runner.
extension UICommand {
    struct DrivingOptions: ParsableArguments {
        @Option(help: "Device name from .xcdev.yml (default: defaultDevice).", completion: .devices) var device: String?
        @Option(help: "Bundle id of the app to drive (default: the app of the last build for this device).")
        var bundle: String?
        @Flag(help: "Drive Springboard (the Home Screen) instead of an app.") var system = false
        @Option(help: ArgumentHelp("What drives the simulator: agent (xcd's own, the default for iOS 27 and later on "
                                       + "an iPhone or iPad) or runner (XCUITest, the default for the iPhone Duo and "
                                       + "older runtimes)."))
        var driver: UIDriver?

        func options(role: String? = nil, index: Int? = nil, timeout: String? = nil,
                     defaultTimeout: Duration) throws -> UIOptions {
            if system, bundle != nil {
                throw XcdError(.usage, "--system and --bundle can't be combined", next: "pass one of them")
            }
            var options = UIOptions(device: device, bundle: bundle, system: system, role: role, index: index,
                                    timeout: try DurationText.option(timeout, flag: "--timeout") ?? defaultTimeout)
            options.driver = driver
            return options
        }
    }

    struct MatchOptions: ParsableArguments {
        @Option(help: "Only match elements with this role, e.g. button, textField, text, cell.",
                completion: .list(ElementRole.all))
        var role: String?
        @Option(help: "Pick one of several matches: 0 is the first.") var index: Int?
    }

    /// What every action takes besides its own arguments.
    struct ActionOptions: ParsableArguments {
        @Flag(help: "Also print the tree as it is after the action. An element it lists keeps the ref it had.")
        var tree = false
        @Option(help: ArgumentHelp("How long to keep looking for the element, when the action names one, "
                                       + "at most 120s (default: 2s)."))
        var timeout: String?
        @OptionGroup var driving: DrivingOptions

        func options(_ match: MatchOptions? = nil) throws -> UIOptions {
            var options = try driving.options(role: match?.role, index: match?.index, timeout: timeout,
                                              defaultTimeout: .seconds(2))
            options.tree = tree
            return options
        }
    }

    /// Opens the worktree, stops an overdue recording, and runs one action.
    static func act(_ command: String, _ options: GlobalOptions,
                    _ body: @escaping (UIService, inout WorktreeContext) async throws -> UIActionReport) async throws {
        try await actWithServices(command, options) { services, ctx in try await body(services.ui, &ctx) }
    }

    /// Like `act`, for an action that needs more than the UI service: `ui rotate` chooses the pose pipeline on a
    /// foldable.
    static func actWithServices(
        _ command: String, _ options: GlobalOptions,
        _ body: @escaping (Services, inout WorktreeContext) async throws -> UIActionReport
    ) async throws {
        try await Emit.run(command, options) { services in
            var ctx = try await services.open(worktree: options.worktree)
            await Recording.stopOverdue(services, ctx)
            return try await body(services, &ctx)
        }
    }

    struct Tree: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the elements on screen, each with a ref (e1, e2, …) to act on.",
            discussion: """
            An element keeps its ref from one listing to the next for as long as each lists it. A ref whose element \
            the newest listing leaves out is refused (stale_ref), and its number is not used again. An app that isn't \
            in front is reported as such, with Springboard's elements.
            """
        )
        @Flag(help: "Include containers, keyboard keys, and off-screen elements.") var all = false
        @OptionGroup var driving: DrivingOptions
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("ui tree", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.ui.tree(all: all, try driving.options(defaultTimeout: .seconds(2)), in: &ctx)
            }
        }
    }

    struct Tap: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Tap an element or a point.",
            discussion: """
            The app must be running in front (`xcd run` or `xcd launch`; not needed with --system); a system alert \
            over it can be tapped too. While a system alert is up nothing in the app is tapped, and neither is an \
            element under the keyboard. When several elements match, the failure lists them with their refs, so `e<N>` \
            (or --index) picks one. A tap that succeeds says where it landed, not what it did: check with --tree, \
            `xcd ui wait`, or `xcd ui tree`.
            """
        )
        @Argument(help: ArgumentHelp("What to tap, e.g. id:signInButton, \"label:Sign In\", "
                                         + "e4 (a ref from the tree; ref:e4 too), or @120,300."))
        var target: String
        @OptionGroup var match: MatchOptions
        @OptionGroup var action: ActionOptions
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            let (target, uiOptions) = (target, try action.options(match))
            try await UICommand.act("ui tap", options) { service, ctx in
                try await service.tap(target, uiOptions, in: &ctx)
            }
        }
    }

    struct Wait: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Wait for an element to be on screen, or with --gone, to be gone.",
            discussion: "The app must be running in front (`xcd run` or `xcd launch`; not needed with --system). "
                + "A point (@x,y) can't be waited for."
        )
        @Argument(help: "What to wait for, e.g. id:welcome or \"label~Welcome\".") var target: String
        @Flag(help: "Wait for it to go away instead.") var gone = false
        @OptionGroup var match: MatchOptions
        @Option(help: "How long to wait, at most 120s (default: 10s).") var timeout: String?
        @OptionGroup var driving: DrivingOptions
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("ui wait", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                let uiOptions = try driving.options(role: match.role, index: match.index, timeout: timeout,
                                                    defaultTimeout: .seconds(10))
                return try await services.ui.wait(target, gone: gone, uiOptions, in: &ctx)
            }
        }
    }

    struct Stop: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Stop this clone's UI runner and sim agent (they start again on the next ui command); "
                + "on a Mac, forget the refs.")
        @Flag(help: "Also discard the cached runner build, so it is built again on next use.") var rebuild = false
        @Option(help: "Stop only this driver: agent or runner.") var driver: UIDriver?
        @OptionGroup var target: SimCommand.DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("ui stop", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                return try await services.ui.stop(device: target.device, driver: driver, rebuild: rebuild, in: &ctx)
            }
        }
    }
}

extension UIDriver: ExpressibleByArgument {}
