import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension IdbCompanionCheckTests.Scene {
    /// The same snapshot as if doctor ran in a project whose `.xcdev.yml` configures `devices`.
    func env(devices: [String: DeviceSpec]) async -> DoctorEnvironment {
        let base = await env()
        var config = XcdevConfig(version: 1, project: "App.xcodeproj")
        config.devices = devices
        let project = DoctorProject(location: ProjectLocation(projectRoot: "/p", worktreeRoot: "/p"),
                                    config: config, configError: nil, state: nil)
        var env = DoctorEnvironment(runner: base.runner, globalPaths: base.globalPaths, catalog: base.catalog,
                                    catalogFailure: base.catalogFailure, registry: base.registry,
                                    registryError: base.registryError, states: base.states, project: project,
                                    projectFailure: nil, discovery: base.discovery, now: base.now,
                                    sleep: base.sleep, fixing: true)
        env.companions = base.companions
        env.useProcesses(detached: base.detached)
        return env
    }
}

/// A missing companion is a problem only when the project has an iPhone or iPad device (ruling R14).
extension IdbCompanionCheckTests {
    @Test func missingIdbIsAProblemWithAnIPhoneDevice() async throws {
        let scene = try scene(installed: false)
        defer { rig.remove(scene.fake) }
        let problems = await scene.check.detect(await scene.env(devices: ["phone": DeviceSpec(type: "iPhone 18 Pro")]))
        #expect(problems.map(\.message) == ["idb's companion (idb_companion) is not installed"])
    }

    @Test func missingIdbIsAProblemWithAnIPadDevice() async throws {
        let scene = try scene(installed: false)
        defer { rig.remove(scene.fake) }
        let problems = await scene.check.detect(
            await scene.env(devices: ["tablet": DeviceSpec(type: "iPad Pro 13-inch (M5)")]))
        #expect(problems.map(\.message) == ["idb's companion (idb_companion) is not installed"])
        #expect(problems.first?.next?.hasPrefix("ask the user to install idb's companion (") == true)
    }

    @Test func missingIdbIsANoteWithOnlyAMacDevice() async throws {
        let scene = try scene(installed: false)
        defer { rig.remove(scene.fake) }
        let env = await scene.env(devices: ["mac": DeviceSpec(platform: "macOS")])
        #expect(await scene.check.detect(env).isEmpty)
        #expect(scene.check.summary(env)
                == "idb_companion is not installed; only `xcd ui` on iPhone and iPad simulators needs it")
    }

    @Test func missingIdbIsANoteOutsideAProject() async throws {
        let scene = try scene(installed: false)
        defer { rig.remove(scene.fake) }
        let env = await scene.env()
        #expect(env.project == nil)
        #expect(await scene.check.detect(env).isEmpty)
        #expect(scene.check.summary(env)
                == "idb_companion is not installed; only `xcd ui` on iPhone and iPad simulators needs it")
    }

    @Test func aCatalogFamilyDecidesWhichDevicesNeedIdb() async throws {
        let scene = try scene(installed: false)
        defer { rig.remove(scene.fake) }
        let watch = await scene.env(devices: ["watch": DeviceSpec(type: "Apple Watch Series 11 (46mm)")])
        let vision = await scene.env(devices: ["v": DeviceSpec(type: "Apple Vision Pro")])
        let mixed = await scene.env(devices: ["mac": DeviceSpec(platform: "macOS"),
                                              "phone": DeviceSpec(type: "iphone 16"),
                                              ])
        #expect(!IdbCompanionCheck.needsIdb(watch) && !IdbCompanionCheck.needsIdb(vision))
        #expect(IdbCompanionCheck.needsIdb(mixed))
    }
}
