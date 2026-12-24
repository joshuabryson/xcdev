import ArgumentParser
import Foundation
import XcdevKit

/// `xcd ui steps`: runs a file of `ui` lines and `expect` checks in one process.
extension UICommand {
    struct Steps: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Run a file of ui steps and expect checks in one process, stopping at the first failure.",
            discussion: """
            Each line is one step: an `xcd ui` command without the `xcd ui`, or an `expect`, `pause`, `open`, \
            `preset`, or `from` line. `xcd guide ui` describes the line format and the checks. Every line is checked \
            before anything runs.
            """
        )
        @Argument(help: "The step file, or - to read the steps from stdin.") var file: String
        @OptionGroup var target: SimCommand.DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("ui steps", options) { services in
                let text = try Self.text(of: file)
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.steps.run(text: text, file: Self.name(of: file), device: target.device,
                                                    parse: StepCommands.parse, in: &ctx)
            }
        }

        /// How the report and each problem name the file: the path as given, or `<stdin>` for `-`.
        static func name(of file: String) -> String { file == "-" ? "<stdin>" : file }

        /// The file's text, or `standardInput`'s for `-`. A file that is missing, can't be read, or isn't UTF-8 text is
        /// a step file problem.
        static func text(of file: String, standardInput: () throws -> Data? = {
            try FileHandle.standardInput.readToEnd()
        }) throws -> String {
            func refused(_ message: String) -> XcdError {
                StepFileReader.invalid([StepIssue(file: name(of: file), line: nil, message: message)])
            }
            if file != "-", !FileManager.default.fileExists(atPath: file) { throw refused("no such file") }
            let data: Data
            do {
                data = file == "-" ? try standardInput() ?? Data() : try Data(contentsOf: URL(fileURLWithPath: file))
            } catch {
                throw refused("could not be read")
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw refused("could not be read as UTF-8 text")
            }
            return text
        }
    }
}

/// A `ui` command that a step line can be. Its own parser reads the line, so a step accepts what the command does.
protocol StepCommand: AsyncParsableCommand {
    /// What `run()` would do, built by the same builders (`resolvedOptions()` and the like), so the two never differ.
    func stepAction() throws -> StepAction
}

/// Reads a step file's `ui` lines for XcdevKit's `StepFileReader`.
enum StepCommands {
    static var commands: [any StepCommand.Type] {
        [
            UICommand.Tap.self, UICommand.LongPress.self, UICommand.TypeText.self, UICommand.Swipe.self,
            UICommand.ScrollTo.self,
            UICommand.Button.self, UICommand.Rotate.self, UICommand.Wait.self,
        ]
    }

    /// The line's words, the first being the command's name, as the action that command would perform. Whatever the
    /// command refuses is thrown as a `steps_invalid` error of one line.
    static let parse: StepCommandParser = { words in
        let name = words.first ?? ""
        guard let command = commands.first(where: { $0._commandName == name }) else {
            throw XcdError(.stepsInvalid, "'\(name)' is not a ui command a step can be")
        }
        return try await action(command, Array(words.dropFirst()))
    }

    /// `asyncParse`, because the commands' completions are async: ArgumentParser stops a debug build that parses them
    /// with `parse`.
    private static func action<Command: StepCommand>(_ command: Command.Type, _ arguments: [String])
        async throws -> StepAction {
        let parsed: Command
        do {
            parsed = try await command.asyncParse(arguments)
        } catch {
            throw XcdError(.stepsInvalid, firstLine(of: command.message(for: error)))
        }
        do {
            return try parsed.stepAction()
        } catch let refusal as XcdError {
            // A value the command reads itself, such as --duration.
            throw XcdError(.stepsInvalid, refusal.message)
        }
    }

    private static func firstLine(of message: String) -> String {
        let lines = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var first = lines.first { !$0.isEmpty } ?? "the line can't be read"
        if first.hasPrefix("Error: ") { first.removeFirst("Error: ".count) }
        return first
    }
}

extension UICommand.Tap: StepCommand {
    func stepAction() throws -> StepAction {
        .tap(target: target, options: try resolvedOptions())
    }
}

extension UICommand.LongPress: StepCommand {
    func stepAction() throws -> StepAction {
        let options = try resolvedOptions()
        return .longPress(target: target, duration: try heldDuration(), options: options)
    }
}

extension UICommand.TypeText: StepCommand {
    func stepAction() throws -> StepAction {
        .type(text: text, typing: typeOptions, options: try resolvedOptions())
    }
}

extension UICommand.Swipe: StepCommand {
    func stepAction() throws -> StepAction {
        .swipe(swipeOptions, options: try resolvedOptions())
    }
}

extension UICommand.ScrollTo: StepCommand {
    func stepAction() throws -> StepAction {
        .scrollTo(target: target, scroll: scrollOptions, options: try resolvedOptions())
    }
}

extension UICommand.Button: StepCommand {
    func stepAction() throws -> StepAction {
        .button(button, options: try resolvedOptions())
    }
}

extension UICommand.Rotate: StepCommand {
    func stepAction() throws -> StepAction {
        .rotate(orientation, options: try resolvedOptions())
    }
}

extension UICommand.Wait: StepCommand {
    func stepAction() throws -> StepAction {
        .wait(target: target, gone: gone, options: try resolvedOptions())
    }
}
