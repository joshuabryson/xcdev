import Foundation

/// Runs a project's own command for a quality section, such as `lint.run` or `format.check`.
public struct CommandTool: Sendable {
    /// How the messages name a command: by what it is, and by the setting that holds it.
    struct Name {
        let section: String
        let key: String

        /// `lint command`, `format command`, `format check command`.
        var command: String { key == "run" ? "\(section) command" : "\(section) \(key) command" }
        /// `lint.run`, `format.check`.
        var setting: String { section + "." + key }
    }

    public static let timeout: Duration = .seconds(600)
    /// The longest file list handed to a command, in bytes. A command line holds about a megabyte, and the
    /// environment takes its share of that.
    public static let longestFileList = 250_000

    public struct Result: Sendable, Equatable {
        public let exitCode: Int32
        /// What the command printed, stdout and stderr in the order they came.
        public let output: String
        public let log: String
    }

    public let runner: any ProcessRunning
    /// Passed to the command as XCD_OUTPUT.
    public let output: OutputFormat
    public let timeout: Duration
    public let now: @Sendable () -> Date
    /// The key under the section that holds the command: `run`, or `check` for what `xcd format --check` runs.
    public var key = "run"

    public init(runner: any ProcessRunning, output: OutputFormat = .text, timeout: Duration = CommandTool.timeout,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.runner = runner
        self.output = output
        self.timeout = timeout
        self.now = now
    }

    /// Runs `/bin/sh -c '<command>' xcd-<section> <files…>` from the worktree root with the worktree's context
    /// variables. The files are the shell's arguments, and the command says where they go by naming `"$@"`, so a
    /// path with a space stays one argument. Nothing is added to the command: after it, the files would be arguments
    /// of whatever it ends with, which may be a command that writes its arguments. The command runs once. Its exit
    /// code is returned, not thrown, except 126 and 127: those are the shell saying it could not run the command,
    /// which is not a result. `section` is the config section, `lint` or `format`.
    public func run(_ command: String, section: String, files: [String],
                    in ctx: WorktreeContext) async throws -> Result {
        let name = Name(section: section, key: key)
        try Self.checkFits(files, name)
        let shown = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let log = ctx.paths.newArtifact(in: ctx.paths.logs, kind: section, ext: "log", now: now())
        let context = ContextInfo.build(ctx: ctx, device: nil, output: output)
        let invocation = Invocation("/bin/sh", ["-c", command, "xcd-" + section] + files,
                                    environment: context.environment, workingDirectory: ctx.location.worktreeRoot,
                                    timeout: timeout, outputFile: log)
        let exitCode: Int32
        do {
            exitCode = try await runner.run(invocation).exitCode
        } catch let error as XcdError where error.code == .timeout {
            throw timedOut(error, command: shown, name, log: log)
        }
        let printed = Self.text(of: log)
        if let next = Self.notRun(exitCode, setting: name.setting) {
            throw XcdError(.subprocessFailed, "the project's \(name.command) could not be run (exit \(exitCode))",
                           next: next,
                           details: ["command: \(shown)", "log: \(log)"]
                               + printed.split(separator: "\n").suffix(20).map(String.init))
        }
        return Result(exitCode: exitCode, output: printed, log: log)
    }

    /// Whether the command's text names the shell's arguments: `$@`, `$*`, or one by its number, with or without
    /// braces. Read from the text alone, so a `$1` inside single quotes counts too.
    static func namesItsFiles(_ command: String) -> Bool {
        let parts = command.split(separator: "$", omittingEmptySubsequences: false).dropFirst()
        return parts.contains { part in
            guard let named = part.first == "{" ? part.dropFirst().first : part.first else { return false }
            return named == "@" || named == "*" || ("1"..."9").contains(named)
        }
    }

    /// What the result says when files were in scope and the command names none of its arguments: it ran without
    /// them. That is right for a command that covers the project its own way, and wrong for one whose author expected
    /// the files after it. Nil when the command names them or there were none to hand over.
    /// `key` is `run`, or `check`.
    static func unnamedFilesNote(_ command: String, section: String, files: Int, key: String = "run") -> String? {
        guard files > 0, !namesItsFiles(command) else { return nil }
        return "\(section).\(key) has no \"$@\", so the command did not get the \(files) file\(files == 1 ? "" : "s") "
            + "in scope; write \"$@\" where the files go"
    }

    /// Throws when `files` take more than `longestFileList` bytes on the command line.
    private static func checkFits(_ files: [String], _ name: Name) throws {
        guard files.reduce(0, { $0 + $1.utf8.count + 1 }) <= longestFileList else {
            throw XcdError(.usage, "\(files.count) files are too many to hand to \(name.setting) on one command line",
                           next: "pass --all with no paths so the command covers the project its own way, "
                               + "or name fewer paths")
        }
    }

    /// The runner's timeout error, with this command's message and next step, and the command and the log as its
    /// details instead of the whole argument list.
    private func timedOut(_ error: XcdError, command: String, _ name: Name, log: String) -> XcdError {
        var error = error
        error.message = "the project's \(name.command) timed out after \(DurationText.format(timeout))"
        error.next = "make \(name.setting) finish sooner, or name paths to give it fewer files"
        error.details = ["command: \(command)", "log: \(log)"]
        return error
    }

    /// What the command printed, decoded leniently so a byte that is not UTF-8 does not hide the rest. A log that
    /// cannot be read is empty.
    private static func text(of log: String) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: log)) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// What to do about the shell's "not found" (127) and "not executable" (126). Nil for any other exit code.
    static func notRun(_ exitCode: Int32, setting: String) -> String? {
        switch exitCode {
        case 127:
            return "its command was not found; check \(setting) in .xcdev.yml (paths are relative to the worktree root)"
        case 126: return "its script is not executable; run `chmod +x` on it"
        default: return nil
        }
    }
}
