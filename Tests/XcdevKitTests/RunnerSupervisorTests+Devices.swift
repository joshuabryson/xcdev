import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunnerSupervisorTests {
    /// Boots the clone before the command under test runs. `age` is how long ago its device folder was created; nil
    /// leaves the clone without a readable folder.
    func bootClone(age: TimeInterval?, in ctx: inout WorktreeContext) async throws {
        let udid = try await worktree.provisioner.boot("iphone", in: &ctx).device.udid
        guard let age else { return }
        let folder = worktree.root + "/sims/" + udid
        try FileManager.default.createDirectory(atPath: folder + "/data", withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.creationDate: Self.now.addingTimeInterval(-age)], ofItemAtPath: folder)
    }

    /// The timeout named by the error of a start that never becomes ready.
    func startTimeoutText(_ supervisor: RunnerSupervisor, _ ctx: inout WorktreeContext) async -> String? {
        var copy = ctx
        let error = await #expect(throws: XcdError.self) { _ = try await supervisor.session(device: nil, in: &copy) }
        ctx = copy
        return error?.message.components(separatedBy: "did not start within ").last
    }

    @Test func aCloneThisCommandBootedGetsTheLongTimeout() async throws {
        #expect(RunnerSupervisor.startTimeout(warm: true) == .seconds(120))
        #expect(RunnerSupervisor.startTimeout(warm: false) == .seconds(600))
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup(detached: FakeDetachedProcesses())            // never ready
        #expect(await startTimeoutText(supervisor, &ctx) == "10m00s")
    }

    @Test func aBootedCloneWithAnOldDeviceFolderGetsTheShortTimeout() async throws {
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup(detached: FakeDetachedProcesses())            // never ready
        try await bootClone(age: 16 * 60, in: &ctx)
        #expect(await startTimeoutText(supervisor, &ctx) == "2m00s")
    }

    /// `xcd run` boots a new clone before the first `xcd ui`, so "already booted" alone doesn't mean it has settled.
    @Test func aBootedCloneWithAFreshDeviceFolderGetsTheLongTimeout() async throws {
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup(detached: FakeDetachedProcesses())            // never ready
        try await bootClone(age: 14 * 60, in: &ctx)
        #expect(await startTimeoutText(supervisor, &ctx) == "10m00s")
    }

    @Test func aBootedCloneWhoseCreationDateCannotBeReadGetsTheLongTimeout() async throws {
        defer { worktree.remove() }
        var (supervisor, ctx) = try setup(detached: FakeDetachedProcesses())            // never ready
        try await bootClone(age: nil, in: &ctx)
        #expect(await startTimeoutText(supervisor, &ctx) == "10m00s")
    }

    @Test func aWatchIsRejectedBeforeItIsBooted() async throws {
        defer { worktree.remove() }
        let (supervisor, _) = try setup()
        var ctx = try worktree.context(Self.yaml
                                       + "\n  watch: { type: \"Apple Watch Series 11 (46mm)\", pairWith: iphone }")
        let error = await #expect(throws: XcdError.self) {
            _ = try await supervisor.session(device: "watch", in: &ctx)
        }
        #expect(error?.code == .platformUnsupported)
        #expect(!worktree.runner.commandLines.contains { $0.contains("simctl boot") })
    }

    @Test func onlyIOSClonesCanBeDriven() {
        let watch = ProvisionedDevice(udid: "W", deviceType: "Apple Watch Series 12 (46mm)", deviceTypeIdentifier: "t",
                                      runtime: "watchOS 27.0",
                                      runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.watchOS-27-0")
        let error = #expect(throws: XcdError.self) { try Runners.requireIOS(watch, name: "watch") }
        #expect(error?.code == .platformUnsupported)
        #expect(error?.next == "use an iPhone or iPad device from .xcdev.yml with `--device <name>`")
        let phone = ProvisionedDevice(udid: "P", deviceType: "iPhone 18 Pro", deviceTypeIdentifier: "t",
                                      runtime: "iOS 27.0",
                                      runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0")
        #expect(throws: Never.self) { try Runners.requireIOS(phone, name: "iphone") }
    }

    /// XCTest in this Xcode is built for iOS 17, so the runner would not load on an older runtime.
    @Test func anIOSRuntimeOlderThan17CannotBeDriven() {
        func phone(_ runtime: String, _ identifier: String) -> ProvisionedDevice {
            ProvisionedDevice(udid: "P", deviceType: "iPhone 15", deviceTypeIdentifier: "t", runtime: runtime,
                              runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime." + identifier)
        }
        let error = #expect(throws: XcdError.self) {
            try Runners.requireIOS(phone("iOS 16.4", "iOS-16-4"), name: "old")
        }
        #expect(error?.code == .platformUnsupported
                && error?.message == "the UI runner needs iOS 17 or later; 'old' runs iOS 16.4")
        #expect(error?.next == "give 'old' an iOS 17 or later runtime in .xcdev.yml, "
                + "or pick another device with `--device <name>`")
        #expect(throws: XcdError.self) { try Runners.requireIOS(phone("iOS 15.0", "iOS-15-0"), name: "older") }
        #expect(throws: Never.self) { try Runners.requireIOS(phone("iOS 17.0", "iOS-17-0"), name: "lowest") }
        #expect(throws: Never.self) { try Runners.requireIOS(phone("iOS 18.2", "iOS-18-2"), name: "newer") }
        // A version xcd can't read is not refused: the runner's own start reports what goes wrong.
        #expect(throws: Never.self) { try Runners.requireIOS(phone("iOS", "iOS-beta"), name: "odd") }
    }
}
