import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// A foldable has two displays, and simctl captures neither unless one is named: a screenshot or recording of one
/// names the display it shows. Any other device's capture names none and reads no hinge.
@Suite struct MediaFoldableTests {
    let worktree = FakeWorktree(prefix: "xcd media fold")
    static let yaml = """
    version: 1
    project: App.xcodeproj
    defaultDevice: duo
    devices:
      duo: { type: "iPhone Duo" }
      iphone: { type: "iPhone 18 Pro" }
    """

    /// Shows `display`, and records the device each read names.
    final class FakeFoldDisplays: FoldDisplayReading {
        let display: FoldDisplay
        let asked = Shared<[String?]>([])

        init(_ display: FoldDisplay) { self.display = display }

        func foldDisplay(device: String?, in ctx: inout WorktreeContext) async throws -> FoldDisplay {
            asked.change { $0.append(device) }
            return display
        }
    }

    /// A media service, the foldable's fake displays, the fake launcher of recordings, and the worktree's context.
    struct Rig {
        let service: MediaService
        let folds: FakeFoldDisplays
        let detached: FakeDetachedProcesses
        var ctx: WorktreeContext
    }

    /// A media service over fake clones of the Duo catalog whose foldable shows `display`.
    func setup(_ display: FoldDisplay) throws -> Rig {
        _ = try FakeSimulators(runner: worktree.runner, catalogJSON: SimulatorUIRig.duoCatalog)
        worktree.runner.stub(["xcrun", "simctl", "io"]) { inv in
            FileManager.default.createFile(atPath: inv.arguments.last!, contents: Data())
            return ProcessOutput(stderr: "Wrote screenshot to: \(inv.arguments.last!)\n")
        }
        let detached = MediaServiceTests.startingAtOnce()
        var service = MediaService(provisioner: worktree.provisioner, detached: detached,
                                   currentDirectory: worktree.root, sleep: { _ in }, startTimeout: .milliseconds(300))
        let folds = FakeFoldDisplays(display)
        service.folds = folds
        let ctx = try worktree.context(Self.yaml)
        try FileManager.default.createDirectory(atPath: ctx.paths.logs, withIntermediateDirectories: true)
        return Rig(service: service, folds: folds, detached: detached, ctx: ctx)
    }

    /// The arguments of the `simctl io` screenshot the runner was given, from `io` on.
    func screenshotArguments() -> [String]? {
        let call = worktree.runner.calls.first { $0.arguments.contains("io") && $0.arguments.contains("screenshot") }
        return call.map { Array($0.arguments.drop { $0 != "io" }) }
    }

    @Test(arguments: zip([FoldDisplay.inner, .cover], ["LCD-1", "LCD"]))
    func aFoldableScreenshotCapturesTheDisplayItShows(display: FoldDisplay, name: String) async throws {
        defer { worktree.remove() }
        var rig = try setup(display)
        let report = try await rig.service.screenshot(device: nil, out: nil, in: &rig.ctx)
        let udid = try #require(rig.ctx.state.devices["duo"]?.udid)
        #expect(screenshotArguments() == ["io", udid, "screenshot", "--display=\(name)", report.path])
        #expect(rig.folds.asked.value == ["duo"])
    }

    @Test func anotherDevicesScreenshotNamesNoDisplayAndReadsNoHinge() async throws {
        defer { worktree.remove() }
        var rig = try setup(.inner)
        let report = try await rig.service.screenshot(device: "iphone", out: nil, in: &rig.ctx)
        let udid = try #require(rig.ctx.state.devices["iphone"]?.udid)
        #expect(screenshotArguments() == ["io", udid, "screenshot", report.path])
        #expect(rig.folds.asked.value.isEmpty)
    }

    @Test func aFoldableRecordingCapturesTheDisplayItShows() async throws {
        defer { worktree.remove() }
        var rig = try setup(.inner)
        let report = try await rig.service.startRecording(device: nil, out: nil, in: &rig.ctx)
        let udid = try #require(rig.ctx.state.devices["duo"]?.udid)
        let path = try #require(report.path)
        #expect(rig.detached.starts.map { Array($0.invocation.arguments.drop { $0 != "io" }) }
                == [["io", udid, "recordVideo", "--codec=h264", "--display=LCD-1", path]])
        #expect(rig.folds.asked.value == ["duo"])
    }
}
