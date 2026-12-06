import ArgumentParser
import XcdevKit

/// `xcd journey`: end-to-end checks written as step files, which the user approves.
struct JourneyCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "journey",
        abstract: "Run the project's journeys: end-to-end checks written as step files, which the user approves.",
        discussion: """
        A journey is a step file in xcdev/journeys, which may start from a path in xcdev/paths: the same lines as \
        `xcd ui steps` takes. Once a journey is committed, only the user can approve a change to it, with \
        `xcd journey approve` in their own terminal. `xcd guide journeys` describes them.
        """,
        subcommands: [Run.self, GoToPath.self, List.self, Approve.self]
    )

    struct Approve: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "For the user, in their own terminal: review each change to a path, journey, preset, route, "
                + "or hook, and approve it.")
        @Argument(help: "What to approve: <kind>:<name>, or a name that only one waiting item has.")
        var names: [String] = []
        @Flag(help: "Walk everything changed, deleted, or unreviewed, and the lock entries xcd did not write.")
        var all = false
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("journey approve", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                return try await services.journeys.approve(names, all: all,
                                                           terminal: .live(json: services.output == .json), in: &ctx)
            }
        }
    }

    struct GoToPath: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "go",
            abstract: "Relaunch the app and run a path, leaving the app on its screen.")
        @Argument(help: "The path to run: a step file in xcdev/paths, by name.",
                  completion: .project { await $0.paths() }) var path: String
        @OptionGroup var target: SimCommand.DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("journey go", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.journeys.go(path, device: target.device, parse: StepCommands.parse,
                                                      in: &ctx)
            }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the paths and journeys, and what is waiting for the user's approval.")
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("journey list", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                return try await services.journeys.list(in: &ctx)
            }
        }
    }

    struct Run: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Build the app, then run every journey (or the ones named) from a fresh app, one at a time.")
        @Argument(help: "The journeys to run (default: every journey).",
                  completion: .project { await $0.journeys() }) var names: [String] = []
        @OptionGroup var target: SimCommand.DeviceOption
        @Flag(name: .customLong("no-build"), help: "Run the latest build without building first.") var noBuild = false
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("journey run", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.journeys.run(names, noBuild: noBuild, device: target.device,
                                                       parse: StepCommands.parse, in: &ctx)
            }
        }
    }
}
