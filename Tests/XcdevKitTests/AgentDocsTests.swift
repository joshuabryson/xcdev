import Foundation
import Testing
@testable import XcdevKit

@Suite struct AgentDocsTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().path

    /// Every `xcd <command>` the agent-facing docs mention is a real command, so they can't drift from the CLI.
    @Test(arguments: [
        "docs/agents/AGENTS-snippet.md", "skills/xcdev/SKILL.md", "README.md", "docs/agents/guides/setup.md",
        "docs/agents/guides/ui.md", "docs/agents/guides/deeplinks.md", "docs/agents/guides/quality.md",
        "docs/agents/guides/start.md",
    ])
    func docsOnlyNameRealCommands(_ file: String) throws {
        let text = try String(contentsOfFile: Self.repo + "/" + file, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: "`xcd ([a-z-]+)")
        let names = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
        #expect(!names.isEmpty)
        let unknown = Set(names).subtracting(BuiltinCommands.reservedNames)
        #expect(unknown.isEmpty, "\(file) mentions unknown commands: \(unknown.sorted())")
    }

    /// An agent that has never seen the project finds `xcd open` from each of these.
    @Test(arguments: ["docs/agents/guides/start.md", "README.md", "docs/agents/guides/ui.md"])
    func theDocsPointAtRoutes(_ file: String) throws {
        let text = try String(contentsOfFile: Self.repo + "/" + file, encoding: .utf8)
        #expect(text.contains("`xcd open") && text.contains("`xcd guide deeplinks`"),
                "\(file) doesn't mention xcd open and its guide")
    }

    /// An agent that has never seen the project finds `xcd lint` from each of these.
    @Test(arguments: ["docs/agents/guides/start.md", "README.md"])
    func theDocsPointAtLint(_ file: String) throws {
        let text = try String(contentsOfFile: Self.repo + "/" + file, encoding: .utf8)
        #expect(text.contains("`xcd lint") && text.contains("`xcd guide quality`"),
                "\(file) doesn't mention xcd lint and its guide")
    }

    /// An agent that has never seen the project finds `xcd format` from each of these, before `xcd lint`.
    @Test(arguments: ["docs/agents/guides/start.md", "README.md", "docs/agents/guides/quality.md"])
    func theDocsPointAtFormatBeforeLint(_ file: String) throws {
        let text = try String(contentsOfFile: Self.repo + "/" + file, encoding: .utf8)
        let format = try #require(text.range(of: "xcd format"), "\(file) doesn't mention xcd format")
        let lint = try #require(text.range(of: "xcd lint"))
        #expect(format.lowerBound < lint.lowerBound, "\(file) names xcd lint before xcd format")
    }

    /// The block and the skill say the same few rules, and send the agent to `xcd guide start` for the rest.
    @Test(arguments: ["docs/agents/AGENTS-snippet.md", "skills/xcdev/SKILL.md"])
    func theBlockAndTheSkillPointAtTheStartGuide(_ file: String) throws {
        let text = try String(contentsOfFile: Self.repo + "/" + file, encoding: .utf8)
        for rule in [
            "Work in the checkout you are in", "`xcd guide start`", "when it says to ask the user, ask",
            "`xcd doctor --restart-simulators` shuts down every agent's simulators: ask the user first",
            "`xcd guide setup`", "If xcd says the project has no `.xcdev.yml`",
        ] {
            #expect(text.contains(rule), "\(file) doesn't say \(rule)")
        }
        #expect(!text.contains("`xcd wt create"), "\(file) still tells the agent to make a worktree")
    }

    /// The block and the skill both send the agent to check its work with a journey run.
    @Test(arguments: ["docs/agents/AGENTS-snippet.md", "skills/xcdev/SKILL.md"])
    func theBlockAndTheSkillAskForAJourneyRun(_ file: String) throws {
        let text = try String(contentsOfFile: Self.repo + "/" + file, encoding: .utf8)
        #expect(text.contains("Before you say an app change is done, check it with `xcd journey run` "
                                  + "(see `xcd guide journeys`)."), "\(file) doesn't ask for a journey run")
    }

    /// A doc's text with every run of whitespace as one space, so a phrase matches wherever the lines wrap.
    static func prose(_ file: String) throws -> String {
        try String(contentsOfFile: repo + "/" + file, encoding: .utf8)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    /// Each command that acts outside the agent's own work carries its guardrail in the same sentence of the skill.
    @Test func theSkillKeepsEachGuardrailBesideItsCommand() throws {
        let text = try Self.prose("skills/xcdev/SKILL.md")
        for line in [
            "`xcd worktree create <name>` makes another worktree, only when the user asks",
            "`xcd worktree remove <name>` deletes one, only when the user asks",
            "take their focus: use them only when the user asks to watch",
            "`xcd launch` launches the installed app, without building or installing",
        ] {
            #expect(text.contains(line), "SKILL.md doesn't say \(line)")
        }
    }

    /// A Mac device takes the container and capture commands, and only driving refuses watch, TV, and Vision.
    @Test(arguments: ["skills/xcdev/SKILL.md", "docs/agents/guides/start.md"])
    func theDevicesSectionSaysWhatEachDeviceTakes(_ file: String) throws {
        let text = try Self.prose(file)
        for line in [
            "On a Mac device, `xcd sim container`, `xcd sim screenshot`, and `xcd sim record` work",
            "They refuse Apple Watch, Apple TV, and Apple Vision Pro simulators",
        ] {
            #expect(text.contains(line), "\(file) doesn't say \(line)")
        }
    }

    @Test func theSkillHasFrontMatter() throws {
        let text = try String(contentsOfFile: Self.repo + "/skills/xcdev/SKILL.md", encoding: .utf8)
        #expect(text.hasPrefix("---\nname: xcdev\ndescription: "))
    }

    @Test func theFormulaTemplateInstallsTheAlias() throws {
        let text = try String(contentsOfFile: Self.repo + "/packaging/homebrew/xcdev.rb.template", encoding: .utf8)
        for placeholder in ["@VERSION@", "@SHA256@", "@REPOSITORY@"] { #expect(text.contains(placeholder)) }
        #expect(text.contains(#"bin.install_symlink "xcd" => "xcdev""#))
        #expect(text.contains(##"shell_output("#{bin}/xcd --version").start_with?("@VERSION@")"##))
    }

    /// The adapted idb code's licence travels with every copy of the binary.
    @Test func theReleaseShipsTheThirdPartyNotices() throws {
        let notices = try String(contentsOfFile: Self.repo + "/THIRD_PARTY_NOTICES", encoding: .utf8)
        #expect(notices.contains("MIT License"))
        #expect(notices.contains("Copyright (c) Meta Platforms, Inc. and affiliates."))
        let formula = try String(contentsOfFile: Self.repo + "/packaging/homebrew/xcdev.rb.template", encoding: .utf8)
        #expect(formula.contains(#"prefix.install "THIRD_PARTY_NOTICES""#))
        let release = try String(contentsOfFile: Self.repo + "/scripts/release.sh", encoding: .utf8)
        #expect(release.contains(#"cp "$bin/xcd" LICENSE THIRD_PARTY_NOTICES README.md "$stage/""#))
        #expect(release.contains("xcd LICENSE THIRD_PARTY_NOTICES README.md\n"))
    }
}
