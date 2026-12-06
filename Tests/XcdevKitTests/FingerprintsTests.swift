import Foundation
import Testing
@testable import XcdevKit

@Suite struct FingerprintsTests {
    @Test func aFileIsItsBytes() {
        #expect(Fingerprints.of(Data("tap id:x\n".utf8)) == Fingerprints.of(Data("tap id:x\n".utf8)))
        #expect(Fingerprints.of(Data("tap id:x\n".utf8)) != Fingerprints.of(Data("tap id:x  # same\n".utf8)))
        #expect(Fingerprints.of(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func aPresetIgnoresTheOrderOfItsEnvironmentButNotOfItsArguments() {
        let one = Fingerprints.preset(LaunchPreset(args: ["-a", "-b"], env: ["X": "1", "Y": "2"]))
        let reordered = Fingerprints.preset(LaunchPreset(args: ["-a", "-b"], env: ["Y": "2", "X": "1"]))
        let swapped = Fingerprints.preset(LaunchPreset(args: ["-b", "-a"], env: ["X": "1", "Y": "2"]))
        #expect(one == reordered)
        #expect(one != swapped)
        let missing = Fingerprints.preset(LaunchPreset(args: nil, env: nil))
        #expect(missing == Fingerprints.preset(LaunchPreset(args: [], env: [:])))
        #expect(Fingerprints.preset(nil) == nil)
    }

    @Test func aRouteCoversOnlyTheVarsItNames() {
        let route = RouteSpec(description: "Item", url: "{scheme}://item/{id}", params: ["id": RouteParam()])
        let base = Fingerprints.route(route, vars: ["scheme": "app", "host": "a"])
        #expect(base == Fingerprints.route(route, vars: ["scheme": "app", "host": "b"]))
        #expect(base != Fingerprints.route(route, vars: ["scheme": "beta", "host": "a"]))
        #expect(Fingerprints.route(nil, vars: [:]) == nil)
    }

    @Test func aRouteCoversVarsNamedInItsLaunchAndItsDescription() {
        let route = RouteSpec(description: "Item", launch: .init(args: ["-x", "{a}"], env: ["K": "{b}"]))
        let base = Fingerprints.route(route, vars: ["a": "1", "b": "2"])
        #expect(base != Fingerprints.route(route, vars: ["a": "9", "b": "2"]))
        #expect(base != Fingerprints.route(route, vars: ["a": "1", "b": "9"]))
        var renamed = route
        renamed.description = "Other"
        #expect(base != Fingerprints.route(renamed, vars: ["a": "1", "b": "2"]))
    }

    @Test func aUnreadableTemplateNamesNoVars() {
        let route = RouteSpec(description: "Bad", url: "app://{oops")
        #expect(Fingerprints.route(route, vars: ["oops": "1"]) == Fingerprints.route(route, vars: [:]))
    }

    @Test func aUrlKeepsItsSlashesLiteral() throws {
        let route = RouteSpec(description: "Item", url: "app://item/1")
        let text = try #require(Fingerprints.routeText(route, vars: [:]))
        #expect(text.contains("app://item/1"))
        #expect(!text.contains("\\/"))
    }

    @Test func theHookCoversItsScriptInsideTheRepo() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(atPath: (root as NSString).deletingLastPathComponent) }
        let script = root + "/scripts/after.sh"
        try FileManager.default.createDirectory(atPath: root + "/scripts", withIntermediateDirectories: true)
        try Data("echo one\n".utf8).write(to: URL(fileURLWithPath: script))
        let before = Fingerprints.hook(command: "./scripts/after.sh --quiet", worktreeRoot: root)
        try Data("echo two\n".utf8).write(to: URL(fileURLWithPath: script))
        #expect(before != Fingerprints.hook(command: "./scripts/after.sh --quiet", worktreeRoot: root))

        let outsidePath = (root as NSString).deletingLastPathComponent + "/outside.sh"
        try Data("a".utf8).write(to: URL(fileURLWithPath: outsidePath))
        let escaped = Fingerprints.hook(command: "../outside.sh", worktreeRoot: root)
        try Data("b".utf8).write(to: URL(fileURLWithPath: outsidePath))
        #expect(escaped == Fingerprints.hook(command: "../outside.sh", worktreeRoot: root))

        #expect(Fingerprints.hook(command: nil, worktreeRoot: root)
            == Fingerprints.of(Data("command:\n\nscript:\nnone\n".utf8)))
        #expect(Fingerprints.hook(command: "/usr/bin/true", worktreeRoot: root)
            == Fingerprints.of(Data("command:\n/usr/bin/true\nscript:\nnone\n".utf8)))
    }

    /// For the hook as a commit holds it, the script is named from the command's first word alone, below the root.
    @Test func theHooksScriptPathComesFromItsFirstWord() {
        let root = "/work/app"
        #expect(Fingerprints.scriptPath(command: "./scripts/after.sh -q", worktreeRoot: root) == "scripts/after.sh")
        #expect(Fingerprints.scriptPath(command: "scripts/../tools/run.sh", worktreeRoot: root) == "tools/run.sh")
        #expect(Fingerprints.scriptPath(command: "/work/app/scripts/a.sh", worktreeRoot: root) == "scripts/a.sh")
        #expect(Fingerprints.scriptPath(command: "../outside.sh", worktreeRoot: root) == nil)
        #expect(Fingerprints.scriptPath(command: "/usr/bin/true", worktreeRoot: root) == nil)
        #expect(Fingerprints.scriptPath(command: nil, worktreeRoot: root) == nil)
        let none = Fingerprints.of(Data("command:\nx\nscript:\nnone\n".utf8))
        #expect(Fingerprints.hook(command: "x", script: nil) == none)
    }

    @Test func aSymlinkOutOfTheRepoIsNotRead() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(atPath: (root as NSString).deletingLastPathComponent) }
        let outsidePath = (root as NSString).deletingLastPathComponent + "/target.sh"
        try Data("a".utf8).write(to: URL(fileURLWithPath: outsidePath))
        try FileManager.default.createSymbolicLink(atPath: root + "/link.sh", withDestinationPath: outsidePath)
        let first = Fingerprints.hook(command: "./link.sh", worktreeRoot: root)
        try Data("b".utf8).write(to: URL(fileURLWithPath: outsidePath))
        #expect(first == Fingerprints.hook(command: "./link.sh", worktreeRoot: root))
    }

    @Test func theCanonicalTextsArePrettySortedJSON() {
        let text = Fingerprints.presetText(LaunchPreset(args: ["-a"], env: ["B": "2", "A": "1"]))
        let expected = "{\n  \"args\" : [\n    \"-a\"\n  ],\n"
            + "  \"env\" : {\n    \"A\" : \"1\",\n    \"B\" : \"2\"\n  }\n}"
        #expect(text == expected)
        #expect(Fingerprints.presetText(nil) == nil)
    }

    private func makeRoot() throws -> String {
        let root = NSTemporaryDirectory() + "fp-\(UUID().uuidString)/root"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        return root
    }
}
