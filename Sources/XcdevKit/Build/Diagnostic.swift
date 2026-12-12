import Foundation

/// A compiler or test diagnostic, passed through unchanged apart from formatting.
public struct Diagnostic: Codable, Sendable, Equatable {
    public enum Severity: String, Codable, Sendable { case error, warning }

    public let severity: Severity
    public let message: String
    public let file: String?
    public let line: Int?
    public let column: Int?
    /// True for a warning xcd kept from an earlier build of a file this build did not compile.
    public var earlier: Bool?

    public init(_ severity: Severity, _ message: String, file: String? = nil, line: Int? = nil, column: Int? = nil) {
        self.severity = severity
        self.message = message
        self.file = file
        self.line = line
        self.column = column
    }

    /// Compiler format, `path:line:col: error: message`. Extra message lines are indented under it.
    public var text: String {
        var location = ""
        if let file {
            location = file
            if let line {
                location += ":\(line)"
                if let column { location += ":\(column)" }
            }
            location += ": "
        }
        return location + "\(severity.rawValue): " + message.replacingOccurrences(of: "\n", with: "\n    ")
    }

    /// Xcode's refusal to build with a package macro nobody has enabled in Xcode, or one changed since it was.
    /// A build tool plugin's refusal begins "Plugin" instead, and `build.skipMacroValidation` doesn't skip it.
    var needsMacroApproval: Bool { message.hasPrefix("Macro ") && message.contains("must be enabled") }

    /// The `next:` for a build that failed with `errors`, ending with `command` to run it again. Only the user can
    /// approve a package's macros, so that refusal asks for them.
    static func next(after errors: [Diagnostic], rerun command: String) -> String {
        guard errors.contains(where: \.needsMacroApproval) else { return "fix the errors and re-run `\(command)`" }
        return "ask the user to enable the macro in Xcode, or to set `build: { skipMacroValidation: true }` in "
            + ".xcdev.yml (or in .xcdev.local.yml, for this Mac only) so builds skip Xcode's macro approval; "
            + "then re-run `\(command)`"
    }
}
