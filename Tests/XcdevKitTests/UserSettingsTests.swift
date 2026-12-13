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
            user: user("xcode: latest\nsim: { idle: 30m }\n"
                           + "hooks: { pre-build: ./slim.sh, pre-worktree-remove: ./bye.sh }\n"))
        #expect(config.sim?.idle == "5m")
        #expect(config.xcode == "beta")
        #expect(config.hooks?.preBuild == "./gen.sh")
        #expect(config.hooks?.preWorktreeRemove == "./bye.sh")
        #expect(config.hooks?.fromUserFile == [.preWorktreeRemove])
    }

    // Review Focus 4
    @Test func aProjectSwitchesAUserHookOffWithAnEmptyValue() throws {
        let config = try ConfigLoader.parse(main: Self.project + "hooks: { pre-build: \"\" }\n",
                                            user: user("hooks: { pre-build: ./slim.sh }\n"))
        #expect(config.hooks?.preBuild == "")
        #expect(config.hooks?.fromUserFile == [])
    }

    // Review Focus 2, and a file holding only its version, which is removed before the merge
    @Test(arguments: ["", "# notes only\n", "version: 1\n"])
    func aUserFileWithNoSettingsChangesNothing(text: String) throws {
        #expect(try ConfigLoader.parse(main: Self.project, user: user(text)) == ConfigLoader.parse(main: Self.project))
    }

    @Test func theUserFilesVersionNeverStandsInForTheProjects() throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: "project: App.xcodeproj\n", user: user("version: 1\n"))
        }
        #expect(error.code == .configInvalid)
        #expect(error.message.hasPrefix(".xcdev.yml "))
        #expect(error.details.contains { $0.hasPrefix("version") })
    }

    static let postLaunchRefusal = "hooks.post-launch: can't be set in the user settings file; journeys fingerprint "
        + "it from the project's .xcdev.yml, so set it there"

    // Every fresh start runs post-launch, and the journeys lock reads it from .xcdev.yml alone.
    @Test(arguments: [
        "hooks: { post-launch: ./note.sh }\n", "hooks: { post-launch: \"\" }\n", "hooks:\n  post-launch:\n",
        "hooks:\n  \"post-launch\": ./note.sh\n", "hooks: { pre-build: ./slim.sh, post-launch: ./note.sh }\n",
    ])
    func aUserPostLaunchHookIsRefusedInAnyForm(text: String) throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project, user: user(text))
        }
        #expect(error.code == .configInvalid)
        #expect(error.message == Self.path + " is invalid (1 problem)")
        #expect(error.details == [Self.postLaunchRefusal])
        #expect(error.next == Self.next)
    }

    @Test func aUserPostLaunchHookIsRefusedWhenTheProjectSetsItToo() throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project + "hooks: { post-launch: ./mine.sh }\n",
                                   user: user("hooks: { post-launch: ./note.sh }\n"))
        }
        #expect(error.details == [Self.postLaunchRefusal])
    }

    // A hook added to xcd later fails here until someone decides whether the user file may set it.
    @Test(arguments: HookName.allCases.filter { $0 != .postLaunch })
    func theUserFileMaySetEveryOtherHook(hook: HookName) throws {
        let config = try ConfigLoader.parse(main: Self.project, user: user("hooks: { \(hook.rawValue): ./tool.sh }\n"))
        #expect(config.hooks?.fromUserFile == [hook])
    }

    @Test func theUserFileMayNameAPhone() throws {
        let config = try ConfigLoader.parse(main: Self.project + "devices:\n  iphone: { type: \"iPhone 18 Pro\" }\n",
                                            user: user("devices:\n  phone: { udid: 00008130-000A1B2C3D4E5F60 }\n"))
        #expect(config.allDevices.keys.sorted() == ["iphone", "phone"])
        #expect(config.allDevices["phone"]?.isPhone == true)
    }

    @Test(arguments: ["{ type: \"iPhone 18 Pro\" }", "{ platform: macOS }",
                      "{ udid: 00008130-000A1B2C3D4E5F60, type: \"iPhone 18 Pro\" }",
    ])
    func theUserFileTakesOnlyAPhone(entry: String) throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project, user: user("devices:\n  extra: \(entry)\n"))
        }
        #expect(error.message == Self.path + " is invalid (1 problem)")
        #expect(error.details == [
            "devices.extra: only a phone (udid alone) can be set in the user settings file; "
                + "set other devices in the project's .xcdev.yml",
        ])
        #expect(error.next == Self.next)
    }

    // An empty or bare udid is the user file's problem, not the project's.
    @Test(arguments: ["devices:\n  phone: { udid: \"\" }\n", "devices:\n  phone:\n    udid:\n"])
    func aPhoneInTheUserFileNeedsAUdid(text: String) throws {
        let empty = "devices.phone.udid: is empty; `xcrun devicectl list devices` prints the phone's UDID"
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project, user: user(text))
        }
        #expect(error.code == .configInvalid && error.details == [empty])
        #expect(error.message == Self.path + " is invalid (1 problem)" && error.next == Self.next)
    }

    @Test(arguments: [(".xcdev.yml", false), (".xcdev.local.yml", true)])
    func aDeviceNamedInBothTheUserFileAndAProjectFileIsRefused(file: String, inLocal: Bool) throws {
        let clash = "devices:\n  phone: { type: \"iPhone 18 Pro\" }\n"
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project + (inLocal ? "" : clash), local: inLocal ? clash : nil,
                                   user: user("devices:\n  phone: { udid: 00008130-000A1B2C3D4E5F60 }\n"))
        }
        #expect(error.message == Self.path + " is invalid (1 problem)")
        #expect(error.details == ["devices.phone: is also set in \(file)"])
        #expect(error.next == "rename the phone in \(Self.path), or remove devices.phone from \(file)")
    }

    @Test func aProjectSettingInTheUserFileIsRefusedNamingTheFile() throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: Self.project,
                                   user: user("devices:\n  iphone: { type: \"iPhone 18 Pro\" }\nlint: { path: /x }\n"))
        }
        #expect(error.code == .configInvalid)
        #expect(error.message == Self.path + " is invalid (2 problems)")
        #expect(error.details == [
            "devices.iphone: only a phone (udid alone) can be set in the user settings file; "
                + "set other devices in the project's .xcdev.yml",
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
            main: Self.project + "hooks: { pre-build: ./gen.sh }\n",
            local: "hooks: { post-worktree-create: ./mine.sh }\n",
            user: user("hooks: { pre-build: ./slim.sh, post-worktree-create: ./setup.sh, "
                           + "pre-worktree-remove: ./bye.sh }\n"),
            dropsProjectHooks: true)
        #expect(result.droppedHooks)
        #expect(result.config.hooks?.preBuild == nil)
        #expect(result.config.hooks?.postWorktreeCreate == nil)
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
