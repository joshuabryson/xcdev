import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RouteServiceTests {
    /// The system starts a cold app, so launch arguments cannot be passed: refused before the device is touched.
    @Test func coldWithAPresetIsRefusedOnASimulator() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [500])
        let svc = service()
        let flag = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(preset: "fresh", cold: true), in: &ctx)
        }
        #expect(flag?.code == .usage && flag?.next == "drop --cold or --preset")
        #expect(flag?.message == "--cold cannot be combined with the preset 'fresh' on a simulator: "
                + "the system starts the app, so launch arguments cannot be passed")
        let route = await #expect(throws: XcdError.self) {
            _ = try await svc.open(.route(name: "welcome", values: [:]), OpenOptions(cold: true), in: &ctx)
        }
        #expect(route?.code == .usage && route?.next == "run it without --cold: this route has a preset")
        // Dropping --preset would leave the route's own preset, so the way out is still to drop --cold.
        let both = await #expect(throws: XcdError.self) {
            _ = try await svc.open(.route(name: "welcome", values: [:]), OpenOptions(preset: "other", cold: true),
                                   in: &ctx)
        }
        #expect(both?.code == .usage && both?.next == "run it without --cold: this route has a preset")
        #expect(fake.calls.isEmpty)
    }

    @Test func aSchemeTheBuiltAppDoesNotRegisterIsRefusedBeforeAnythingIsSent() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        let app = worktree.root + "/Build/SampleApp.app"
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleURLTypes": [["CFBundleURLSchemes": ["SampleApp"]]]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            .write(to: URL(fileURLWithPath: app + "/Info.plist"))
        try setUp(ctx, product: AppProduct(path: app, bundleId: "dev.xcdev.SampleApp", executableName: "SampleApp",
                                           platform: "iphonesimulator"))
        let svc = service()
        let error = await #expect(throws: XcdError.self) {
            _ = try await svc.open(.url("other://x"), OpenOptions(), in: &ctx)
        }
        #expect(error?.code == .usage && error?.message == "dev.xcdev.SampleApp does not register the scheme 'other'")
        #expect(steps.isEmpty)
        // The app spells its scheme with capitals and the route does not: the system matches them, and so does xcd.
        _ = try await svc.open(item(), OpenOptions(), in: &ctx)
        #expect(call("spawn")?.arguments.contains("com.apple.CoreSimulator.CoreSimulatorBridge-->sampleapp") == true)
        _ = try await svc.open(.route(name: "web", values: [:]), OpenOptions(), in: &ctx)
        #expect(call("openurl")?.arguments.last == "https://example.com/item")
    }

    /// A watchOS simulator opens no custom-scheme link: `simctl openurl` fails there for a scheme the installed,
    /// running app registers, approved or not (seen on watchOS 11.5 and 27.0). The link is refused before the app
    /// is started or stopped for it. Launch routes and web links are not affected.
    @Test func aWatchAppIsNotSentACustomSchemeLink() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [500], product: AppProduct(path: "/dd/Watch.app", bundleId: "dev.xcdev.Watch",
                                                        executableName: "SampleApp", platform: "watchsimulator"))
        let svc = service()
        for options in [OpenOptions(), OpenOptions(cold: true), OpenOptions(preset: "fresh")] {
            let error = await #expect(throws: XcdError.self) { _ = try await svc.open(item(), options, in: &ctx) }
            #expect(error?.code == .platformUnsupported && error?.code.exitCode == 2)
            #expect(error?.message == "a watchOS simulator does not open custom-scheme links, "
                    + "so a sampleapp: link cannot reach dev.xcdev.Watch")
            #expect(error?.next == "reach this screen on the watch with a `launch` route or a `run` route, "
                    + "or open the link on another device with `--device <name>`")
        }
        #expect(steps.isEmpty)                                              // nothing was started, stopped, or approved
        #expect(try await svc.open(.route(name: "start", values: [:]), OpenOptions(), in: &ctx).app?.state
                == .restarted)
        #expect(try await svc.open(.route(name: "web", values: [:]), OpenOptions(), in: &ctx).linkSent == true)
    }

    @Test func anAppThatIsNotInstalledOrNotBuiltSaysWhatToRun() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        fake.stub(["xcrun", "simctl", "get_app_container"], exitCode: 2, stderr: LinkDeliveryTests.notInstalled)
        let svc = service()
        for request in [item(), .route(name: "start", values: [:])] {
            let error = await #expect(throws: XcdError.self) {
                _ = try await svc.open(request, OpenOptions(), in: &ctx)
            }
            #expect(error?.code == .simulatorFailed && error?.next == "install and start it with `xcd run`")
        }
        #expect(steps.isEmpty)
        try AppStateStore.save(AppState(), ctx.paths)
        let unbuilt = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(device: "iphone"), in: &ctx)
        }
        #expect(unbuilt?.code == .appNotBuilt
                && unbuilt?.next == "run `xcd build --device iphone` (or `xcd run --device iphone`)")
    }

    /// A dry run resolves the route, so every mistake still shows, and runs no process at all.
    @Test func aDryRunTouchesNothing() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        let svc = service()
        let report = try await svc.open(item("a b"), OpenOptions(dryRun: true), in: &ctx)
        #expect(report.text == "would open item  device=iphone\nurl: sampleapp://sample/item?id=a%20b")
        #expect(report.dryRun && report.app == nil)
        #expect(report.device == "iphone" && report.deviceSummary == nil)
        let launch = try await svc.open(.route(name: "start", values: [:]), OpenOptions(device: "mac", dryRun: true),
                                        in: &ctx)
        #expect(launch.text == "would open start  device=mac\nargs: -reset -startRoute onboarding/1\n"
                + "env: MODE=fresh STEP=1\npreset: fresh")
        let script = try await svc.open(.route(name: "seeded", values: [:]), OpenOptions(dryRun: true), in: &ctx)
        #expect(script.text == "would open seeded  device=iphone\nscript: ./seed.sh\nenv: XCD_ROUTE=seeded")
        let missing = await #expect(throws: XcdError.self) {
            _ = try await svc.open(.route(name: "item", values: [:]), OpenOptions(dryRun: true), in: &ctx)
        }
        #expect(missing?.code == .usage && missing?.message == "route 'item' needs id")
        let device = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(device: "ipad", dryRun: true), in: &ctx)
        }
        #expect(device?.code == .deviceUnknown)
        #expect(fake.calls.isEmpty && ctx.state.devices.isEmpty)
    }

    @Test func openRefusesAPhone() async throws {
        defer { worktree.remove() }
        var ctx = try worktree.context(DeviceProvisionerPhoneTests.withPhone(Self.config), container: "App.xcodeproj")
        try setUp(ctx, pids: [500])
        let svc = service()
        let error = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(device: "phone"), in: &ctx)
        }
        #expect(error?.code == .platformUnsupported && error?.message == DeviceProvisionerPhoneTests.refusal)
        #expect(fake.calls.isEmpty)
    }

    @Test func mistakesAreReportedBeforeTheDeviceIsTouched() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [500])
        let svc = service()
        for request in [OpenRequest.route(name: "nope", values: [:]), .route(name: "item", values: [:]), .list] {
            let error = await #expect(throws: XcdError.self) {
                _ = try await svc.open(request, OpenOptions(), in: &ctx)
            }
            #expect(error?.code == .usage)
        }
        #expect(fake.calls.isEmpty)
    }

    /// A script starts the app itself, so the flags that say how xcd starts it do not apply.
    @Test func aScriptRouteTakesNeitherFlag() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [500])
        let svc = service()
        for flags in [OpenOptions(preset: "fresh"), OpenOptions(cold: true)] {
            let refused = await #expect(throws: XcdError.self) {
                _ = try await svc.open(.route(name: "seeded", values: [:]), flags, in: &ctx)
            }
            #expect(refused?.code == .usage
                    && refused?.message.hasSuffix("does not apply to a script route: its script starts the app itself")
                    == true)
        }
    }
}
