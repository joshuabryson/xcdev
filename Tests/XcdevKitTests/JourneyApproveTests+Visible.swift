import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Agent-written text reaches the user's terminal escaped, so no byte can move the cursor, clear what was shown, or
/// reorder what the user reads; the approved fingerprint is still the real bytes'.
extension JourneyApproveTests {
    static let escape = "\u{1B}"
    static let override = "\u{202E}"

    /// Whether anything written holds a control character other than a line break or tab, or a bidi override.
    func holdsRawControls(_ terminal: ScriptedTerminal) -> Bool {
        terminal.text.unicodeScalars.contains { scalar in
            let value = scalar.value
            return (value < 0x20 && value != 0x0A && value != 0x09) || (0x7F...0x9F).contains(value)
                || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
        }
    }

    /// A comment line that moves the cursor up two lines and clears the screen below would hide the real diff.
    @Test func controlCharactersInAStepFileAreShownEscaped() async throws {
        let rig = try await changedJourney()
        defer { rig.remove() }
        let text = Self.second + "# \(Self.escape)[2A\(Self.escape)[J\u{7}\u{9B}\n# \\e is two characters\n"
        try rig.journey("a", text)
        let terminal = ScriptedTerminal(["y"])
        _ = try await approve(rig, ["a"], terminal)
        #expect(terminal.text.contains("+ # \\e[2A\\e[J\\x07\\x9B\n+ # \\\\e is two characters\n"))
        #expect(!holdsRawControls(terminal))
        #expect(try lock(rig)[.journey, "a"]?.fingerprint == fingerprint(text))
    }

    @Test func aBidiOverrideInAPresetIsShownEscaped() async throws {
        let preset = "  \"mi\\u202Exed\": { args: [\"-a\\u202Eb\"] }\n"
        let yaml = StepRunnerRig.yaml.replacingOccurrences(of: "  empty:", with: preset + "  empty:")
        let rig = try JourneyRig(yaml: yaml)
        defer { rig.remove() }
        let name = "mi\(Self.override)xed"
        try rig.journey("a", "preset '\(name)'\n" + Self.first)
        try await commit(rig)
        _ = try await list(rig)
        try reconfigure(rig, yaml.replacingOccurrences(of: "\"-a\\u202Eb\"]", with: "\"-a\\u202Eb\", -c]"))
        let terminal = ScriptedTerminal(["y"])
        let report = try await approve(rig, ["preset:" + name], terminal)
        #expect(terminal.text.contains("preset mi\\u{202E}xed: changed\n"))
        #expect(terminal.text.contains("-     \"-a\\u{202E}b\"\n+     \"-a\\u{202E}b\",\n+     \"-c\"\n"))
        #expect(terminal.text.hasSuffix("approve preset mi\\u{202E}xed? [y/N] "))
        #expect(!holdsRawControls(terminal))
        #expect(report.text == "approved 1, left 0 as they were\n  approved preset mi\\u{202E}xed")
        let args = ["-a\(Self.override)b", "-c"]
        #expect(try lock(rig)[.preset, name]?.fingerprint == Fingerprints.preset(LaunchPreset(args: args, env: nil)))
    }

    @Test func aLockLineXcdDidNotWriteIsListedEscaped() async throws {
        let rig = try JourneyRig()
        defer { rig.remove() }
        try rig.journey("a", Self.first)
        try await rig.approve(journey: "a")
        let lockText = try String(contentsOfFile: rig.root + "/" + JourneyLock.file, encoding: .utf8)
        let hex = fingerprint("x")
        try rig.write(JourneyLock.file, lockText + "\(hex)  approved    preset se\(Self.escape)[2Ked\n"
                      + "<<<<<<< \(Self.escape)[2J\(Self.override)HEAD\n")
        let terminal = ScriptedTerminal(["n"])
        _ = try await approve(rig, all: true, terminal)
        let file = JourneyLock.file
        #expect(terminal.text.contains("  \(file) has preset se\\e[2Ked as approved, and the user never approved "
                                       + "that on this Mac\n"))
        #expect(terminal.text.contains("  \(file):4 is not a line xcd writes, and will be removed: "
                                       + "<<<<<<< \\e[2J\\u{202E}HEAD\n"))
        #expect(!holdsRawControls(terminal))
    }
}
