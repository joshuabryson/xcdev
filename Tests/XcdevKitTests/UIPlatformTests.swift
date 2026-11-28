import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The one check every simulator `ui` command, and the arrival check, makes before it boots a clone.
@Suite struct UIPlatformTests {
    static func device(_ runtime: String, _ identifier: String) -> ProvisionedDevice {
        ProvisionedDevice(udid: "P", deviceType: "iPhone 15", deviceTypeIdentifier: "t", runtime: runtime,
                          runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime." + identifier)
    }

    @Test func iOSBelowTheFloorIsRefused() {
        let error = #expect(throws: XcdError.self) {
            try UIPlatform.require(Self.device("iOS 17.5", "iOS-17-5"), name: "old")
        }
        #expect(UIPlatform.minimumIOS == 18)
        #expect(error?.code == .platformUnsupported
                && error?.message == "UI driving needs iOS 18 or later; 'old' runs iOS 17.5")
        #expect(error?.next == "give 'old' an iOS 18 or later runtime in .xcdev.yml, "
                + "or pick another device with `--device <name>`")
        #expect(throws: Never.self) { try UIPlatform.require(Self.device("iOS 18.0", "iOS-18-0"), name: "lowest") }
        #expect(throws: Never.self) { try UIPlatform.require(Self.device("iOS 27.2", "iOS-27-2"), name: "newer") }
    }

    @Test func aWatchIsRefused() {
        let watch = ProvisionedDevice(udid: "W", deviceType: "Apple Watch Series 12 (46mm)", deviceTypeIdentifier: "t",
                                      runtime: "watchOS 27.0",
                                      runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.watchOS-27-0")
        let error = #expect(throws: XcdError.self) { try UIPlatform.require(watch, name: "watch") }
        #expect(error?.code == .platformUnsupported
                && error?.message == "UI driving supports iPhone and iPad simulators; 'watch' runs watchOS 27.0")
        #expect(error?.next == "use an iPhone or iPad device from .xcdev.yml with `--device <name>`")
    }

    /// A version xcd cannot read is not refused: the companion's own start reports what goes wrong.
    @Test func anUnreadableVersionIsLetThrough() {
        #expect(throws: Never.self) { try UIPlatform.require(Self.device("iOS", "iOS-beta"), name: "odd") }
    }
}

/// `--driver` is gone: the built xcd answers it with ArgumentParser's unknown-option error.
@Suite struct NoDriverOptionTests {
    /// The xcd next to the test bundle, which `swift test` builds with the package.
    static var xcd: URL {
        Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent("xcd")
    }

    private final class Anchor {}

    /// Starts xcd with `arguments`, its output going to one pipe.
    static func start(_ arguments: [String]) throws -> (process: Process, output: Pipe) {
        let process = Process()
        process.executableURL = xcd
        process.arguments = arguments
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        return (process, pipe)
    }

    /// The four run together, so the test takes as long as the slowest start.
    @Test func noCommandTakesDriver() throws {
        let commands = [
            ["ui", "tap", "--driver", "runner", "id:x"], ["ui", "tree", "--driver", "agent"],
            ["ui", "stop", "--driver", "runner"], ["open", "--driver", "runner", "item"],
        ]
        let started = try commands.map { try Self.start($0) }
        for (arguments, run) in zip(commands, started) {
            let output = String(decoding: run.output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            run.process.waitUntilExit()
            #expect(run.process.terminationStatus != 0 && output.contains("Unknown option '--driver'"),
                    "\(arguments): \(output)")
        }
    }

    @Test func uiStopTakesNoRebuild() throws {
        let run = try Self.start(["ui", "stop", "--rebuild"])
        let output = String(decoding: run.output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        run.process.waitUntilExit()
        #expect(run.process.terminationStatus != 0 && output.contains("Unknown option '--rebuild'"), "\(output)")
    }
}
