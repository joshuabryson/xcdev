import Foundation

/// ArgumentParser's zsh completion script offers an argument that may only follow `--` (`parsing: .postTerminator`, as
/// in `xcd run -- <args>`) right after its command, as it does any repeating argument. zsh then completes that
/// argument, which offers nothing, and lists none of the options, so `xcd run <Tab>` showed nothing. ArgumentParser
/// 1.8.2 knows the parsing (its command tree says it) but its zsh script does not use it.
public enum ZshCompletionScript {
    /// `script` without the spec of each argument that may only follow `--`, found in `commands`, the command tree as
    /// `_dumpHelp()` gives it. After `--` zsh then offers nothing, which suits arguments passed on untouched. Another
    /// shell's script, or a tree that can't be read, comes back unchanged.
    public static func fixed(_ script: String, commands: String) -> String {
        guard script.hasPrefix("#compdef "),
              let tree = try? JSONDecoder().decode(Tree.self, from: Data(commands.utf8)) else { return script }
        var lines = script.components(separatedBy: "\n")
        for (function, valueName) in tree.command.afterTerminator() {
            removeSpecs(startingWith: "'*:\(valueName):", in: function, from: &lines)
        }
        return lines.joined(separator: "\n")
    }

    /// Removes the lines of `function`'s body that start with `prefix`. A function ends at the first `}` line.
    static func removeSpecs(startingWith prefix: String, in function: String, from lines: inout [String]) {
        guard let start = lines.firstIndex(of: "\(function)() {"),
              let end = lines[start...].firstIndex(of: "}") else { return }
        let body = lines[start..<end].filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(prefix) }
        lines.replaceSubrange(start..<end, with: body)
    }

    struct Tree: Decodable {
        let command: Command
    }

    struct Command: Decodable {
        let commandName: String
        let superCommands: [String]?
        let subcommands: [Command]?
        let arguments: [Argument]?

        /// For this command and every subcommand, its zsh function (`_` and its path joined by `_`, as ArgumentParser
        /// names it) with the value name of each of its arguments that may only follow `--`.
        func afterTerminator() -> [(function: String, valueName: String)] {
            let function = "_" + ((superCommands ?? []) + [commandName]).joined(separator: "_")
            let own = (arguments ?? []).filter { $0.kind == "positional" && $0.parsingStrategy == "postTerminator" }
                .compactMap(\.valueName).map { (function: function, valueName: $0) }
            return own + (subcommands ?? []).flatMap { $0.afterTerminator() }
        }
    }

    struct Argument: Decodable {
        let kind: String
        let valueName: String?
        let parsingStrategy: String?
    }
}
