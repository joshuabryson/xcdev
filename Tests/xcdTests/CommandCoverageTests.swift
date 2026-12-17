import ArgumentParser
import Foundation
import Testing
@testable import xcd
@testable import XcdevKit

/// A command as the words that reach it, one element per level: the name first, then its aliases.
typealias CommandPath = [[String]]

enum CommandCoverage {
    /// Every command under `root` that has no subcommands, leaving out the hidden ones and everything under them.
    static func visiblePaths(of root: ParsableCommand.Type) -> [CommandPath] {
        root.configuration.subcommands.filter { $0.configuration.shouldDisplay }.flatMap { command in
            let level = [command._commandName] + command.configuration.aliases
            let below = visiblePaths(of: command)
            return below.isEmpty ? [[level]] : below.map { [level] + $0 }
        }
    }

    /// Whether `text` holds `xcd`, then one of each level's names, separated by single spaces, ending where no
    /// letter, digit, or `-` follows: `xcd sim open-url` doesn't name `xcd sim open`.
    static func names(_ path: CommandPath, in text: String) -> Bool {
        let words = path.map { "(?:" + $0.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")" }
        let pattern = "xcd " + words.joined(separator: " ") + "(?![A-Za-z0-9-])"
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}

/// The skill an agent loads names every command xcd shows, so a new command can't be left out of it.
@Suite struct CommandCoverageTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().path

    static func spelled(_ path: CommandPath) -> String { path.map { $0[0] }.joined(separator: " ") }

    @Test func visibleCommandsLeaveOutTheHiddenHelpers() {
        let paths = CommandCoverage.visiblePaths(of: Xcd.self).map(Self.spelled)
        for leaf in ["build", "ui record start", "sim pasteboard get", "worktree remove"] {
            #expect(paths.contains(leaf), "\(leaf) is not a visible command")
        }
        #expect(!paths.contains { $0.hasPrefix("_") })
        #expect(!paths.contains("sim") && !paths.contains("sim pasteboard") && !paths.contains("ui record"))
    }

    @Test func aLongerCommandDoesNotNameAShorterOne() {
        #expect(!CommandCoverage.names([["sim"], ["open"]], in: "run `xcd sim open-url <url>`"))
        #expect(CommandCoverage.names([["sim"], ["open"]], in: "`xcd sim open` shows it"))
        #expect(CommandCoverage.names([["worktree", "wt"], ["list"]], in: "`xcd wt list`"))
    }

    @Test func theSkillNamesEveryCommand() throws {
        let skill = try String(contentsOfFile: Self.repo + "/skills/xcdev/SKILL.md", encoding: .utf8)
        let missing = CommandCoverage.visiblePaths(of: Xcd.self).filter { !CommandCoverage.names($0, in: skill) }
        #expect(missing.isEmpty, "SKILL.md doesn't name: \(missing.map(Self.spelled))")
    }

    /// The guides the binary carries, read together, name every command too, by its name or an alias.
    @Test func theGuidesNameEveryCommand() {
        let guides = Guides.all.map(\.markdown).joined(separator: "\n")
        let missing = CommandCoverage.visiblePaths(of: Xcd.self).filter { !CommandCoverage.names($0, in: guides) }
        #expect(missing.isEmpty, "no guide names: \(missing.map(Self.spelled))")
    }

    /// The options most commands share, which devices do what, and where every option is listed.
    @Test func theStartGuideCoversTheSharedOptions() throws {
        let guide = try Guides.guide("start").markdown
        for text in [
            "`--worktree <name>`", "`--xcode <", "`--configuration", "`--timeout", "`xcd run --no-build`",
            "`--env KEY=VALUE`", "`XCD_TIMEOUT_SCALE", "`xcd help <command>`", "## Devices",
        ] {
            #expect(guide.contains(text), "the start guide doesn't say \(text)")
        }
    }

    /// How a project adds its own commands, what a plugin is, and what a failing hook does.
    @Test func theSetupGuideCoversCommandsAndPlugins() throws {
        let guide = try Guides.guide("setup").markdown
        for text in ["`needs:", "`xcd-<name>`", "`--xcd-describe`", "`hook_failed`", "rolled back", "`pairWith`"] {
            #expect(guide.contains(text), "the setup guide doesn't say \(text)")
        }
    }
}
