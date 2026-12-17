import ArgumentParser
import XcdevKit

struct WorktreeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "worktree",
        abstract: "Create, list, inspect, and remove isolated worktrees (one agent per worktree).",
        subcommands: [Create.self, List.self, Status.self, Remove.self],
        aliases: ["wt"]
    )

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a worktree with its own branch and build state. Simulators are cloned on first use.")
        @Argument(help: "Worktree name, also used as the branch name.") var name: String
        @Option(help: "Git ref to branch from (default: HEAD of the main checkout).") var from: String?
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("wt create", options) { services in
                let ctx = try await services.open(worktree: options.worktree, runsPendingHook: false)
                let made = try await services.worktrees.createRecordingBase(name: name, from: from, in: ctx)
                return WorktreeCreateReport(made)
            }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List this project's worktrees.")
        @Flag(help: "List worktrees of every project xcd knows about.") var all = false
        @Flag(help: "Add the size of each worktree's .xcdev folder. Measuring can take minutes on large build folders.")
        var sizes = false
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("wt list", options) { services in
                if all {
                    let worktrees = try await services.worktrees.listDetails(projectRoot: nil, sizes: sizes)
                    return WorktreeListReport(worktrees: worktrees, includeProject: true)
                }
                let ctx = try await services.open(worktree: options.worktree, runsPendingHook: false)
                let worktrees = try await services.worktrees.listDetails(projectRoot: ctx.location.projectRoot,
                                                                         sizes: sizes)
                return WorktreeListReport(worktrees: worktrees, includeProject: false)
            }
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the current worktree's branch, Xcode, and clones.")
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("wt status", options) { services in
                let ctx = try await services.open(worktree: options.worktree, runsPendingHook: false)
                return WorktreeStatusReport(worktree: ctx.state)
            }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete a worktree xcd made, with its simulators and build state; the branch is kept. "
                + "For a checkout xcd did not make, remove only xcd's part: its simulators, build state, "
                + "and registration.")
        @Argument(help: "Worktree name.", completion: .project { await $0.worktrees() }) var name: String
        @Flag(help: ArgumentHelp("Remove even if a worktree xcd made has uncommitted changes (they are lost). "
                                     + "A checkout xcd did not make is never deleted."))
        var force = false
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("wt remove", options) { services in
                let ctx = try await services.open(worktree: options.worktree, runsPendingHook: false,
                                                  renewsLeases: false)
                return try await services.worktrees.remove(name: name, force: force, in: ctx)
            }
        }
    }
}
