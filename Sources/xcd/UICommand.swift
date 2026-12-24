import ArgumentParser
import XcdevKit

struct UICommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ui",
        abstract: "See and drive the simulator or a Mac app: the element tree, taps, typing, swipes, waits, "
            + "screenshots, and recordings.",
        discussion: """
        A target is one of: id:<identifier>, label:<text>, label~<part of the label>, ref:e<N> or just e<N> (from the \
        newest tree), or @x,y (points; tap and long-press only). The app is the one from the last build; --bundle \
        picks another, --system the Home Screen. Actions and wait act on the app and any system alert over it, so the \
        app must be running (in front on a simulator): start it with `xcd run` or `xcd launch` first (not needed with \
        --system, button, or rotate). Every action takes --tree, which prints the tree after it. Driving works on \
        iPhone and iPad simulators running iOS 18 or later, the iPhone Duo included (through idb's companion, \
        `idb_companion`, installed with Homebrew), and on Mac apps, \
        which run hidden; there, a point target, a long-press, a drag, a hardware button, rotation, and --system are \
        refused, and shortcuts go through ui menu. \
        No `ui` command takes focus on the Mac or opens a window; on a foldable, `xcd sim fold` goes \
        through idb's companion too and opens nothing. `xcd sim open` shows the simulator when a person \
        wants to watch. `xcd ui steps <file>` runs a file of these commands, and `expect` checks, in one process. \
        `xcd guide ui` has the whole loop.

        Captures go to ui.media.dir (default .xcdev-media/<worktree>/<branch> in the main checkout); each prints its \
        path.
        """,
        subcommands: [
            Tree.self, Tap.self, LongPress.self, TypeText.self, Swipe.self, ScrollTo.self, Wait.self, Steps.self,
            Button.self, Rotate.self, Menu.self, Screenshot.self, Record.self, Stop.self,
        ]
    )

    struct Screenshot: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Save a PNG of the device's screen and print its path, size, and scale.")
        @OptionGroup var target: SimCommand.DeviceOption
        @Option(help: "Write here instead of the media folder (must not exist).") var out: String?
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("ui screenshot", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.media.screenshot(device: target.device, out: out, in: &ctx)
            }
        }
    }

    struct Record: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Record the device's screen to an MP4: start, then stop.", subcommands: [Start.self, Stop.self])
    }
}

/// `xcd ui record start` and `stop`.
extension UICommand.Record {
    struct Start: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start recording in the background and return.")
        @OptionGroup var target: SimCommand.DeviceOption
        @Option(help: "Write here instead of the media folder (must not exist).") var out: String?
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("ui record start", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.media.startRecording(device: target.device, out: out, in: &ctx)
            }
        }
    }

    struct Stop: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Stop the recording, finish the file, and print its path.")
        @OptionGroup var target: SimCommand.DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("ui record stop", options) { services in
                let ctx = try await services.open(worktree: options.worktree)
                return try await services.media.stopRecording(device: target.device, in: ctx)
            }
        }
    }
}
