import Foundation
import Testing
@testable import XcdevKit

/// The user's own settings file, merged under the project's `.xcdev.yml` and `.xcdev.local.yml`.
@Suite struct UserSettingsTests {
    static let project = "version: 1\nproject: App.xcodeproj\n"
    static let path = "/home/me/.config/xcdev/config.yml"
    static let next = "/home/me/.config/xcdev/config.yml is the user's own settings file: ask the user to fix it, "
        + "then run `xcd config show`"

    func user(_ text: String) -> UserSettingsFile { UserSettingsFile(path: Self.path, text: text) }

    @Test func theUserFileFillsWhatTheProjectLeavesOut() throws {
        let config = try ConfigLoader.parse(main: Self.project,
                                            user: user("sim: { idle: 30m }\nhooks: { pre-build: ./slim.sh }\n"))
        #expect(config.sim?.idle == "30m")
        #expect(config.hooks?.preBuild == "./slim.sh")
        #expect(config.hooks?.fromUserFile == [.preBuild])
        #expect(config.hooks?.userFile == Self.path)
    }

    @Test func theProjectWinsAndTheLocalFileWinsOverBoth() throws {
        let config = try ConfigLoader.parse(
            main: Self.project + "sim: { idle: 5m }\nhooks: { pre-build: ./gen.sh }\n", local: "xcode: beta\n",
            user: user("xcode: latest\nsim: { idle: 30m }\nhooks: { pre-build: ./slim.sh, post-launch: ./note.sh }\n"))
        #expect(config.sim?.idle == "5m")
        #expect(config.xcode == "beta")
        #expect(config.hooks?.preBuild == "./gen.sh")
        #expect(config.hooks?.postLaunch == "./note.sh")
        #expect(config.hooks?.fromUserFile == [.postLaunch])
    }

    // Review Focus 4
    @Test func aProjectSwitchesAUserHookOffWithAnEmptyValue() throws {
        let config = try ConfigLoader.parse(main: Self.project + "hooks: { pre-build: \"\" }\n",
                                            user: user("hooks: { pre-build: ./slim.sh }\n"))
        #expect(config.hooks?.preBuild == "")
        #expect(config.hooks?.fromUserFile == [])
    }

    // Review Focus 2
    @Test(arguments: ["", "# notes only\n"])
    func anEmptyOrCommentOnlyUserFileChangesNothing(text: String) throws {
        #expect(try ConfigLoader.parse(main: Self.project, user: user(text)) == ConfigLoader.parse(main: Self.project))
    }

    @Test func aProjectSettingInTheUserFileIsRefusedNamingTheFile() throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project,
                                   user: user("devices:\n  iphone: { type: \"iPhone 18 Pro\" }\nlint: { path: /x }\n"))
        }
        #expect(error.code == .configInvalid)
        #expect(error.message == Self.path + " is invalid (2 problems)")
        #expect(error.details == [
            "devices: can't be set in the user settings file; set it in the project's .xcdev.yml",
            "lint: can't be set in the user settings file; set it in the project's .xcdev.yml",
        ])
        #expect(error.next == Self.next)
    }

    @Test func aUserValueGetsTheSameChecksAsTheProjects() throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project, user: user("sim: { idle: soon }\n"))
        }
        #expect(error.message == Self.path + " is invalid (1 problem)")
        #expect(error.details == [#"sim.idle: 'soon' is not a duration like "30s", "5m", or "1h", or off"#])
    }

    @Test func aUserVersionOtherThanOneIsRefused() throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project, user: user("version: 2\n"))
        }
        #expect(error.details == ["version: unsupported version 2 (this xcd supports 1)"])
    }

    @Test func badYAMLInTheUserFileNamesIt() throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project, user: user("hooks: [\n"))
        }
        #expect(error.message == Self.path + " is not valid YAML")
        #expect(error.next == Self.next)
    }

    // Review Focus 5
    @Test func aBorrowedConfigDropsTheProjectsHooksAndTheUserHooksTheProjectSets() throws {
        let result = try ConfigLoader.layered(
            main: Self.project + "hooks: { pre-build: ./gen.sh }\n", local: "hooks: { post-launch: ./mine.sh }\n",
            user: user("hooks: { pre-build: ./slim.sh, post-launch: ./note.sh, pre-worktree-remove: ./bye.sh }\n"),
            dropsProjectHooks: true)
        #expect(result.droppedHooks)
        #expect(result.config.hooks?.preBuild == nil)
        #expect(result.config.hooks?.postLaunch == nil)
        #expect(result.config.hooks?.preWorktreeRemove == "./bye.sh")
        #expect(result.config.hooks?.fromUserFile == [.preWorktreeRemove])
    }

    @Test func aBorrowedConfigWithoutProjectHooksDropsNothing() throws {
        let result = try ConfigLoader.layered(main: Self.project, local: nil,
                                              user: user("hooks: { pre-build: ./slim.sh }\n"), dropsProjectHooks: true)
        #expect(!result.droppedHooks)
        #expect(result.config.hooks?.preBuild == "./slim.sh")
    }
}
