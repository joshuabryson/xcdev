import Foundation
import Synchronization
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui button` and `rotate`, the tree after them, and an image sent to the pasteboard.
extension UIActionsTests {
    @Test func buttonsAndRotationNeedNoApp() async throws {
        defer { base.worktree.remove() }
        let (fake, sent) = try setup(ActionResult(element: nil, x: nil, y: nil, ms: 310))
        var (service, ctx) = (fake.service, fake.ctx)
        #expect(try await service.button("home", options, in: &ctx).text == "pressed home  310ms")
        #expect(try sent.last(as: DeviceRequest.self) == ("/button", DeviceRequest(scope: Self.scope, name: "home")))
        #expect(try await service.rotate("landscape-left", options, in: &ctx).text
                == "rotated to landscape-left  310ms")
        #expect(try sent.last(as: DeviceRequest.self)
                == ("/rotate", DeviceRequest(scope: Self.scope, name: "landscape-left")))
        // With no build there is no app to name: the action still happens, reporting on the Home Screen.
        try AppStateStore.save(AppState(), ctx.paths)
        _ = try await service.button("home", options, in: &ctx)
        #expect(try sent.last(as: DeviceRequest.self).request.scope
                == ActionScope(bundleId: nil, system: true, timeout: 2, tree: false))
        let button = await #expect(throws: XcdError.self) {
            _ = try await service.button("volume-up", options, in: &ctx)
        }
        #expect(button?.code == .usage && button?.next == "use one of: home, action, camera")
        let turn = await #expect(throws: XcdError.self) { _ = try await service.rotate("sideways", options, in: &ctx) }
        #expect(turn?.code == .usage
                && turn?.next == "use one of: portrait, portrait-upside-down, landscape-left, landscape-right")
        #expect(sent.count == 3)
    }

    @Test func treeAfterADeviceActionUsesTheHomeScreenAndNotesAFailedRead() async throws {
        defer { base.worktree.remove() }
        let sent = SentRequests()
        let failing = Mutex(false)
        let fake = try base.setup { path, body in
            sent.add(path, body ?? Data())
            if failing.withLock({ $0 }) {
                return FakeRunnerTransport.reply(Result<TreeResult, RunnerFailure>.failure(
                    RunnerFailure(code: RunnerFailure.Code.internal, message: "the read failed")))
            }
            return FakeRunnerTransport.reply(Result<TreeResult, RunnerFailure>.success(UIServiceTests.tree))
        }
        var (service, ctx) = (fake.service, fake.ctx)
        try AppStateStore.save(AppState(), ctx.paths)
        var report = UIActionReport(action: "rotated to", target: "portrait", element: nil, x: nil, y: nil, ms: 1,
                                    restarted: false, device: "duo", udid: "U", worktree: "main")
        await service.attachTreeAfterDeviceAction(to: &report, options, in: &ctx)
        #expect(try sent.last(as: TreeRequest.self)
                == (RunnerProtocol.treePath, TreeRequest(bundleId: nil, system: true, all: false)))
        #expect(report.tree == UIServiceTests.tree && report.notes.isEmpty)
        failing.withLock { $0 = true }
        var failed = report
        failed.tree = nil
        await service.attachTreeAfterDeviceAction(to: &failed, options, in: &ctx)
        #expect(failed.tree == nil)
        #expect(failed.notes == ["note: the tree could not be read after the action; run `xcd ui tree`"])
    }

    @Test func aButtonTheDeviceLacksIsUnsupported() async throws {
        defer { base.worktree.remove() }
        let fake = try base.setup(answering: .failure(
            RunnerFailure(code: RunnerFailure.Code.unsupported, message: "this device has no action button")))
        var (service, ctx) = (fake.service, fake.ctx)
        let error = await #expect(throws: XcdError.self) { _ = try await service.button("action", options, in: &ctx) }
        #expect(error?.code == .platformUnsupported && error?.code.exitCode == 2
                && error?.message == "this device has no action button")
        #expect(error?.next == "pick a device from .xcdev.yml that can do this with `--device <name>`, "
                + "or leave this step out")
    }

    @Test func anImageIsSentToTheRunnersPasteboard() async throws {
        defer { base.worktree.remove() }
        let sent = Mutex<[PasteboardRequest]>([])
        let answer = Mutex<Result<PasteboardResult, RunnerFailure>>(.success(PasteboardResult(hasImages: true)))
        let fake = try base.setup { _, body in
            let request = try JSONDecoder().decode(PasteboardRequest.self, from: body ?? Data())
            sent.withLock { $0.append(request) }
            return FakeRunnerTransport.reply(answer.withLock { $0 })
        }
        var (service, ctx) = (fake.service, fake.ctx)
        func refusal(of path: String) async -> XcdError? {
            await #expect(throws: XcdError.self) {
                _ = try await service.setPasteboardImage(file: path, device: nil, in: &ctx)
            }
        }
        let file = base.worktree.root + "/logo.png"
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        try bytes.write(to: URL(fileURLWithPath: file))
        let report = try await service.setPasteboardImage(file: file, device: nil, in: &ctx)
        #expect(report.text.hasPrefix("set the pasteboard to the image logo.png (7 bytes)  device=iphone  udid="))
        #expect(sent.withLock { $0 } == [PasteboardRequest(image: bytes)] && fake.transport.calls.last == "/pasteboard")

        answer.withLock {
            $0 = .failure(RunnerFailure(code: RunnerFailure.Code.badRequest,
                                        message: "the data is not an image iOS can read"))
        }
        let notImage = await refusal(of: file)
        #expect(notImage?.code == .usage && notImage?.message == "\(file) is not an image iOS can read"
                && notImage?.next == "pass a PNG or JPEG file")
        // The refusal is known by its code and message, whatever else XCTest noted while the runner handled it.
        answer.withLock {
            $0 = .failure(RunnerFailure(code: RunnerFailure.Code.badRequest, message: PasteboardRequest.notAnImage,
                                        issues: ["an unrelated issue"]))
        }
        let noted = await refusal(of: file)
        #expect(noted?.code == .usage && noted?.message == "\(file) is not an image iOS can read")
        // Another refusal is not taken for it.
        answer.withLock {
            $0 = .failure(RunnerFailure(code: RunnerFailure.Code.badRequest, message: "the request has no image"))
        }
        let refused = await refusal(of: file)
        #expect(refused?.code == .runnerFailed
                && refused?.message == "the UI runner refused the request: the request has no image")
        answer.withLock { $0 = .failure(RunnerFailure(code: RunnerFailure.Code.internal, message: "boom")) }
        let broken = await refusal(of: file)
        #expect(broken?.code == .runnerFailed && broken?.message == "boom")
        let missing = await refusal(of: file + ".nope")
        #expect(missing?.code == .usage && missing?.next == "pass a PNG or JPEG file")
        // One byte over the limit is refused before anything is sent.
        try Data(count: 16 * 1024 * 1024 + 1).write(to: URL(fileURLWithPath: file))
        let huge = await refusal(of: file)
        #expect(huge?.code == .usage && huge?.message == "\(file) is larger than 16 MB, the most xcd can copy"
                && sent.withLock { $0.count } == 5)
    }
}
