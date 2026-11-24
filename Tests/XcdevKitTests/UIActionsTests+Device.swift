import Foundation
import GRPCCore
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui button` and `rotate`, the tree after them, and an image sent to the pasteboard.
extension UIActionsTests {
    /// The button presses that went out, by the button each one pressed.
    static func buttons(_ companion: ScriptedCompanion) -> [Idb_HIDEvent.HIDButtonType] {
        companion.hidStreams.compactMap { $0.first?.press.action.button.button }
    }

    @Test func buttonsAndRotationNeedNoApp() async throws {
        let turned = Shared(false)
        // Home sends the sample app away, and the device reports a turn once it is asked for one.
        let companion = try ScriptedCompanion(afterInput: "home") { call in
            switch call {
            case .setOrientation:
                turned.set(true)
                return nil
            case .getOrientation where turned.value:
                return .orientation(.landscapeLeft)
            default:
                return nil
            }
        }
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        #expect(try await rig.service.button("home", options, in: &rig.ctx).text.hasPrefix("pressed home  "))
        #expect(Self.buttons(companion) == [.home])
        #expect(try await rig.service.rotate("landscape-left", options, in: &rig.ctx).text
                    .hasPrefix("rotated to landscape-left  "))
        #expect(companion.calls.contains(.setOrientation(.landscapeLeft)))
        // With no build there is no app to name: the action still happens, reporting on the Home Screen.
        try AppStateStore.save(AppState(), rig.ctx.paths)
        #expect(rig.service.deviceScope(options, in: rig.ctx)
                == ActionScope(bundleId: nil, system: true, timeout: 2, tree: false))
        _ = try await rig.service.button("home", options, in: &rig.ctx)
        #expect(Self.buttons(companion) == [.home, .home])
        let button = await #expect(throws: XcdError.self) {
            _ = try await rig.service.button("volume-up", options, in: &rig.ctx)
        }
        #expect(button?.code == .usage && button?.next == "use one of: home, action, camera")
        let turn = await #expect(throws: XcdError.self) {
            _ = try await rig.service.rotate("sideways", options, in: &rig.ctx)
        }
        #expect(turn?.code == .usage
                && turn?.next == "use one of: portrait, portrait-upside-down, landscape-left, landscape-right")
        #expect(companion.hidStreams.count == 2)
    }

    /// The Duo's turn is the companion's like any device's: `ui rotate` has no pose-pipeline branch any more.
    @Test func rotateOnAFoldableGoesThroughTheService() async throws {
        let turned = Shared(false)
        let companion = try ScriptedCompanion("home") { call in
            switch call {
            case .setOrientation:
                turned.set(true)
                return nil
            case .getOrientation where turned.value:
                return .orientation(.landscapeLeft)
            default:
                return nil
            }
        }
        let yaml = """
        version: 1
        project: App.xcodeproj
        defaultDevice: duo
        devices:
          duo: { type: "iPhone Duo" }
        """
        let rig = try SimulatorUIRig([companion], yaml: yaml, catalog: PostureServiceTests.catalogJSON)
        defer { rig.remove() }
        let report = try await rig.service.rotate("landscape-left", options, in: &rig.ctx)
        #expect(report.device == "duo" && report.text.hasPrefix("rotated to landscape-left  "))
        #expect(report.notes.isEmpty)
        #expect(companion.calls.contains(.setOrientation(.landscapeLeft)))
    }

    @Test func treeAfterADeviceActionUsesTheHomeScreenAndNotesAFailedRead() async throws {
        let failing = Shared(false)
        let companion = try ScriptedCompanion("home") { call in
            guard failing.value, case .accessibilityInfo = call else { return nil }
            return .failure(RPCError(code: .internalError, message: "the read failed"))
        }
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        try AppStateStore.save(AppState(), rig.ctx.paths)
        var report = UIActionReport(action: "rotated to", target: "portrait", element: nil, x: nil, y: nil, ms: 1,
                                    restarted: false, device: "duo", udid: "U", worktree: "main")
        await rig.service.attachTreeAfterDeviceAction(to: &report, options, in: &rig.ctx)
        // SpringBoard is in front, so the Home Screen's own tree, with nothing to note.
        #expect(report.tree?.state == "system" && report.tree?.notes == nil && report.notes.isEmpty)
        #expect(report.tree?.elements.isEmpty == false)
        failing.set(true)
        var failed = report
        failed.tree = nil
        await rig.service.attachTreeAfterDeviceAction(to: &failed, options, in: &rig.ctx)
        #expect(failed.tree == nil)
        #expect(failed.notes == ["note: the tree could not be read after the action; run `xcd ui tree`"])
    }

    @Test func aButtonTheDeviceLacksIsUnsupported() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.button("action", options, in: &rig.ctx)
        }
        #expect(error?.code == .platformUnsupported && error?.code.exitCode == 2
                && error?.message == "this device has no action button")
        #expect(error?.next == "pick a device from .xcdev.yml that can do this with `--device <name>`, "
                + "or leave this step out")
        #expect(companion.hidStreams.isEmpty)
    }

    /// idb has no pasteboard call. The file is still checked first, and nothing reaches the companion.
    @Test func theImagePasteboardIsRefusedOnASimulator() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        func refusal(of path: String) async -> XcdError? {
            await #expect(throws: XcdError.self) {
                _ = try await rig.service.setPasteboardImage(file: path, device: nil, in: &rig.ctx)
            }
        }
        let file = rig.worktree.root + "/logo.png"
        try Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]).write(to: URL(fileURLWithPath: file))
        let refused = await refusal(of: file)
        #expect(refused?.code == .platformUnsupported && refused?.message
                    == "idb has no pasteboard call, so xcd cannot put an image on a simulator's pasteboard")
        #expect(refused?.next == "copy text with `xcd sim pasteboard set --text …`; images are not supported")
        let missing = await refusal(of: file + ".nope")
        #expect(missing?.code == .usage && missing?.message == "\(file).nope doesn't exist or is empty")
        try Data(count: 16 * 1024 * 1024 + 1).write(to: URL(fileURLWithPath: file))
        let huge = await refusal(of: file)
        #expect(huge?.code == .usage && huge?.message == "\(file) is larger than 16 MB, the most xcd can copy")
        #expect(companion.calls.isEmpty && rig.detached.starts.isEmpty)
    }
}
