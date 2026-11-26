import ArgumentParser
import XcdevKit

extension SimCommand {
    struct Pasteboard: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Set the device's pasteboard text, or read it.",
            subcommands: [Set.self, GetText.self])
    }
}

/// `xcd sim pasteboard set` and `get`.
extension SimCommand.Pasteboard {
    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Put text on the device's pasteboard.",
            discussion: """
            Text is read back, and text the simulator did not keep is an error: while Device Hub is open it syncs \
            the Mac's clipboard with the simulator's pasteboard, and the simulator then drops what xcd sends. An \
            image is refused on every device: idb's companion has no pasteboard call, and a Mac's pasteboard is the \
            person's.
            """
        )
        @Option(help: "The text. A value starting with `-` is written `--text=-n`.") var text: String?
        @Option(help: "A PNG or JPEG file; refused on every device, since idb's companion has no pasteboard call.",
                completion: .file()) var image: String?
        @OptionGroup var target: SimCommand.DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim pasteboard set", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                switch (text, image) {
                case (let text?, nil):
                    return try await services.deviceState.setPasteboard(text: text, device: target.device, in: &ctx)
                case (nil, let image?):
                    let file = image.hasPrefix("/") ? image : services.currentDirectory + "/" + image
                    return try await services.ui.setPasteboardImage(file: file, device: target.device, in: &ctx)
                default:
                    throw XcdError(.usage, "the pasteboard takes one thing",
                                   next: "pass either --text <text> or --image <file>")
                }
            }
        }
    }

    struct GetText: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "get", abstract: "Print the device's pasteboard text, and nothing else.")
        @OptionGroup var target: SimCommand.DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim pasteboard get", options) { services in
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.deviceState.pasteboard(device: target.device, in: &ctx)
            }
        }
    }
}
