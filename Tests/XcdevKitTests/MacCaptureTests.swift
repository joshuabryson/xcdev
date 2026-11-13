import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui screenshot` and `record` on a Mac.
@Suite struct MacCaptureTests {
    let worktree = FakeWorktree(prefix: "xcd mac capture")
    static let window = CapturedWindow(id: 15610, title: "Probe", frame: ScreenRect(x: 2558, y: 249, w: 900, h: 552))
    var product: AppProduct {
        AppProduct(path: worktree.root + "/Build/Products/Debug/Mac.app", bundleId: "dev.x.Mac", executableName: "Mac",
                   platform: "macosx")
    }

    /// `api`: the app's Accessibility tree; `running`: the pids `ps` lists for the build's executable.
    func setup(_ capture: FakeWindowCapture, api: FakeAccessibility = FakeAccessibility(app: UIServiceMacTests.app),
               granted: Bool = true, locked: Bool = false, running: [Int32] = [7],
               detached: FakeDetachedProcesses = FakeDetachedProcesses(),
               sleep: @escaping @Sendable (Duration) async throws -> Void = Instant.sleep)
        throws -> (MediaService, WorktreeContext) {
        let ctx = try worktree.context(UIServiceMacTests.yaml, container: "App.xcodeproj")
        var state = AppState()
        state.builds["mac"] = BuildRecord(scheme: "App", configuration: nil, product: product, finishedAt: Date())
        try AppStateStore.save(state, ctx.paths)
        // SystemDetachedProcesses creates the log's folder; the fake only runs `onStart`, which writes the log.
        try FileManager.default.createDirectory(atPath: ctx.paths.logs, withIntermediateDirectories: true)
        let product = product
        worktree.runner.stub(["ps"]) { _ in
            ProcessOutput(stdout: running.map { "  \($0) \(product.executablePath)\n" }.joined())
        }
        let permissions = MacPermissions(accessibility: true, screenRecording: granted, hostApp: "iTerm")
        let service = MediaService(provisioner: worktree.provisioner, detached: detached,
                                   currentDirectory: worktree.root, sleep: sleep, capture: capture,
                                   permissions: { permissions }, accessibility: { api }, screenLocked: { locked },
                                   xcdExecutable: "/usr/local/bin/xcd")
        return (service, ctx)
    }

    @Test func aScreenshotCapturesTheMainWindowAtItsScale() async throws {
        defer { worktree.remove() }
        let capture = FakeWindowCapture(window: Self.window)
        var (service, ctx) = try setup(capture)
        let report = try await service.screenshot(device: "mac", out: worktree.root + "/shot.png", in: &ctx)
        #expect(report.width == 1800 && report.height == 1104 && report.scale == 2 && report.udid == nil)
        #expect(capture.captured == [worktree.root + "/shot.png"] && report.text.contains("1800x1104px  @2x"))
    }

    /// No window in the Accessibility tree: the error names the app's own New Window item when its menus have one, else
    /// says where to find one. Never `--show`, which puts the app in front and takes the person's focus.
    @Test func anAppWithNoWindowSaysToOpenOneFromItsMenusNotToShowIt() async throws {
        defer { worktree.remove() }
        // A hidden app with no window of its own still has AppKit's untitled one; it is never what is captured.
        let hideTime = CapturedWindow(id: 15611, title: "", frame: ScreenRect(x: 0, y: 0, w: 500, h: 500))
        let withItem = [MacMenuTests.bar("File", [MacMenuTests.item("New Routine"), MacMenuTests.item("New Window")])]
        let cases = [
            (withItem, "open one with `xcd ui menu \"File > New Window\"` or a link (`xcd open <route>`)"),
            (MacMenuTests.menuBar,
             "open one with its New Window menu item (`xcd ui menu` lists the menus) or a link (`xcd open <route>`)"),
        ]
        for (menuBar, next) in cases {
            let capture = FakeWindowCapture(window: hideTime)
            let api = FakeAccessibility(app: FakeApp(windows: [], menuBar: menuBar, hidden: true))
            var (service, ctx) = try setup(capture, api: api)
            let error = await #expect(throws: XcdError.self) {
                try await service.screenshot(device: "mac", out: nil, in: &ctx)
            }
            #expect(error?.code == .elementNotFound && error?.message == "the app has no window to capture")
            #expect(error?.next == next && capture.captured.isEmpty)
        }
    }

    /// A window the tree has and the capture cannot match is not called missing, which would send the reader to open
    /// a window it already has.
    @Test func aMainWindowTheCaptureCannotMatchIsNotCalledMissing() async throws {
        defer { worktree.remove() }
        let capture = FakeWindowCapture(window: nil)
        var (service, ctx) = try setup(capture)
        let error = await #expect(throws: XcdError.self) {
            try await service.screenshot(device: "mac", out: nil, in: &ctx)
        }
        #expect(error?.code == .elementNotFound
                && error?.message == "the capture found no window matching the main window 'Probe'")
        #expect(error?.next == "run `xcd ui tree` to check the app's windows, then retry" && capture.captured.isEmpty)
    }

    /// AppKit gives Accessibility a window's title and navigation subtitle ("Today – Nov 13, 2026") and
    /// ScreenCaptureKit the title alone ("Today"), so the capture finds the main window by its place (a SwiftUI
    /// window, measured 2026-11-13).
    @Test func aWindowWhoseTitleCarriesASubtitleIsFoundByItsPlace() async throws {
        defer { worktree.remove() }
        let window = MacSnapshotTests.window([MacSnapshotTests.button], title: "Today – Nov 13, 2026")
        let api = FakeAccessibility(app: FakeApp(windows: [window], hidden: true))
        let capture = FakeWindowCapture(window: CapturedWindow(id: 9049, title: "Today", frame: Self.window.frame))
        var (service, ctx) = try setup(capture, api: api)
        let report = try await service.screenshot(device: "mac", out: worktree.root + "/shot.png", in: &ctx)
        #expect(capture.captured == [report.path])
    }

    @Test func withoutScreenRecordingACaptureIsPermissionMissing() async throws {
        defer { worktree.remove() }
        var (service, ctx) = try setup(FakeWindowCapture(window: Self.window), granted: false)
        let error = await #expect(throws: XcdError.self) {
            try await service.screenshot(device: "mac", out: nil, in: &ctx)
        }
        #expect(error?.code == .permissionMissing && error?.message.contains("Screen Recording") == true)
    }

    /// The lock is checked before the grant and the app's process, with the words `ui` commands use.
    @Test func aLockedScreenRefusesAScreenshotBeforeTheGrantAndTheApp() async throws {
        defer { worktree.remove() }
        let capture = FakeWindowCapture(window: Self.window)
        var (service, ctx) = try setup(capture, granted: false, locked: true, running: [])
        let error = await #expect(throws: XcdError.self) {
            try await service.screenshot(device: "mac", out: nil, in: &ctx)
        }
        #expect(error == MacScreenLock.refusal && error?.code == .runnerFailed
                && error?.next?.contains("unlock") == true)
        #expect(capture.captured.isEmpty && !worktree.runner.calls.contains { $0.argv[0] == "ps" })
    }

    @Test func aLockedScreenRefusesARecordingStart() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses()
        var (service, ctx) = try setup(FakeWindowCapture(window: Self.window), granted: false, locked: true,
                                       running: [], detached: detached)
        let error = await #expect(throws: XcdError.self) {
            try await service.startRecording(device: "mac", out: nil, in: &ctx)
        }
        #expect(error == MacScreenLock.refusal && detached.starts.isEmpty)
        #expect(Recordings.load(ctx.paths.recordingFile(device: "mac")) == nil)
    }

    /// After a link, `AXMainWindow` can be an empty twin; the capture looks for the window with the content.
    @Test func theCaptureLooksForTheWindowWithContentNotAnEmptyTwin() async throws {
        defer { worktree.remove() }
        let chrome = FakeNode(role: "AXButton", subrole: "AXCloseButton",
                              frame: ScreenRect(x: 2566, y: 255, w: 14, h: 16), actions: ["AXPress"])
        let twin = MacSnapshotTests.window([chrome], title: "Twin")
        let windows = [twin, MacSnapshotTests.window([MacSnapshotTests.button], title: "Probe")]
        let capture = FakeWindowCapture(window: Self.window)
        var (service, ctx) = try setup(capture, api: FakeAccessibility(app: FakeApp(windows: windows, hidden: true)))
        let report = try await service.screenshot(device: "mac", out: worktree.root + "/shot.png", in: &ctx)
        #expect(report.path == worktree.root + "/shot.png" && capture.captured == [report.path])
    }

    /// Without the main window's place, or with no window there: by its title; of several, the largest at layer 0; of
    /// equals, the first.
    @Test func thePickTakesTheMainTitleThenTheLargestAtLayerZeroThenTheFirst() {
        func candidate(_ id: UInt32, _ title: String, width: Double, layer: Int = 0) -> WindowCandidate {
            let frame = ScreenRect(x: 0, y: 0, w: width, h: 500)
            return WindowCandidate(window: CapturedWindow(id: id, title: title, frame: frame), layer: layer)
        }
        func titled(_ title: String) -> WindowKey { WindowKey(title: title, frame: nil) }
        let hideTime = candidate(1, "", width: 500)                       // AppKit's untitled window of a hidden app
        #expect(WindowCandidate.pick([hideTime, candidate(2, "Probe", width: 900)], key: titled("Probe"))?.id == 2)
        let several = [
            candidate(3, "Probe", width: 1200, layer: 3), candidate(4, "Probe", width: 900),
            candidate(5, "Probe", width: 1000),
        ]
        #expect(WindowCandidate.pick(several, key: titled("Probe"))?.id == 5)
        let equals = [candidate(6, "Probe", width: 900), candidate(7, "Probe", width: 900)]
        #expect(WindowCandidate.pick(equals, key: titled("Probe"))?.id == 6)
        #expect(WindowCandidate.pick([candidate(8, "Probe", width: 900, layer: 3)], key: titled("Probe"))?.id == 8)
        #expect(WindowCandidate.pick([hideTime, candidate(9, "", width: 900)], key: titled(""))?.id == 9)
        #expect(WindowCandidate.pick([hideTime, candidate(10, "Twin", width: 900)], key: titled("Probe")) == nil)
        let elsewhere = WindowKey(title: "Probe", frame: ScreenRect(x: 9, y: 9, w: 9, h: 9))
        #expect(WindowCandidate.pick(several, key: elsewhere)?.id == 5)
    }

    /// The window at the main window's place comes first, whatever its title: what ScreenCaptureKit listed for a hidden
    /// SwiftUI app on 2026-11-13, two stale windows beside the one Accessibility calls "Today – Nov 13, 2026". Half a
    /// point apart is the same place; of two there, the one with the main window's title.
    @Test func thePickTakesTheWindowAtTheMainWindowsPlaceBeforeItsTitle() {
        func candidate(_ id: UInt32, _ title: String, _ frame: ScreenRect) -> WindowCandidate {
            WindowCandidate(window: CapturedWindow(id: id, title: title, frame: frame), layer: 0)
        }
        let place = ScreenRect(x: 2458, y: 165, w: 1100, h: 720)
        let listed = [
            candidate(9041, "", ScreenRect(x: 0, y: 33, w: 1728, h: 52)), candidate(9049, "Today", place),
            candidate(9040, "Archive", ScreenRect(x: 0, y: 33, w: 1728, h: 1084)),
        ]
        #expect(WindowCandidate.pick(listed, key: WindowKey(title: "Today – Nov 13, 2026", frame: place))?.id == 9049)
        let nudged = ScreenRect(x: 2458.5, y: 165, w: 1100, h: 719.5)
        #expect(WindowCandidate.pick([candidate(1, "Twin", place), candidate(2, "Today", place)],
                                     key: WindowKey(title: "Today", frame: nudged))?.id == 2)
        #expect(WindowCandidate.pick([candidate(3, "Twin", place), candidate(4, "Other", place)],
                                     key: WindowKey(title: "Today", frame: place))?.id == 3)
    }

    /// The recorder here is one that has to be killed, so the stop's warning shows whose it is.
    @Test func aRecordingStartsTheWindowRecorderAndStopsItByItsOwnMarker() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: { _, log in
            try "Recording started\n".write(toFile: log, atomically: true, encoding: .utf8)
        }, stopResult: .killed)
        var (service, ctx) = try setup(FakeWindowCapture(window: Self.window), detached: detached)
        let started = try await service.startRecording(device: "mac", out: worktree.root + "/clip.mp4", in: &ctx)
        let start = try #require(detached.starts.first)
        #expect(start.invocation.executable == "/usr/local/bin/xcd"
                && start.log == ctx.paths.logs + "/ui-record-mac.log")
        #expect(start.invocation.arguments
                == ["_record-window", "--window", "15610", "--out", worktree.root + "/clip.mp4", "--scale", "2.0"])
        #expect(started.action == .started && started.udid == nil && started.path == worktree.root + "/clip.mp4")
        let record = try #require(Recordings.load(ctx.paths.recordingFile(device: "mac")))
        #expect(record.recorder == MacWindowRecorder.marker && record.marker == MacWindowRecorder.marker)
        let stopped = try await service.stopRecording(device: "mac", in: ctx)
        #expect(stopped.action == .stopped && detached.stops.map(\.signal) == [SIGINT])
        #expect(stopped.udid == nil && !stopped.text.contains("simctl")
                && stopped.text.contains("warning: xcd _record-window didn't finish within 45.0s and was killed"))
        let note = RecordingStop(device: "mac", path: "/m/b.mp4", seconds: 3, bytes: 5, outcome: .killed,
                                 recorder: MacWindowRecorder.marker).note
        #expect(note == "stopped the mac recording after 3.0s: /m/b.mp4 "
                + "(xcd _record-window was killed, so the video may be incomplete)")
    }

    /// A window recorder that exits before "Recording started" is the recorder's failure, in its own words, not a
    /// simulator's.
    @Test func aRecorderThatExitsBeforeStartingIsARunnerFailureInItsOwnWords() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses(onStart: { _, log in
            let text = "error[runner_failed]: could not take a still of window 15610: the window is gone\n"
                + "next: check the app with `xcd ui tree`, then start the recording again\n"
            try text.write(toFile: log, atomically: true, encoding: .utf8)
        })
        var (service, ctx) = try setup(FakeWindowCapture(window: Self.window), detached: detached, sleep: { _ in
            if let pid = detached.starts.first?.identity.pid { detached.exit(pid: pid) }
        })
        let error = await #expect(throws: XcdError.self) {
            try await service.startRecording(device: "mac", out: nil, in: &ctx)
        }
        #expect(error?.code == .runnerFailed
                && error?.message == "xcd _record-window stopped before the recording started: "
                    + "could not take a still of window 15610: the window is gone")
        #expect(error?.next == "check the app with `xcd ui tree`, then start the recording again")
        #expect(Recordings.load(ctx.paths.recordingFile(device: "mac")) == nil)
    }

    /// One that keeps running without starting is stopped, and is the recorder's failure too.
    @Test func aRecorderThatNeverStartsIsARunnerFailureNamingIt() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses()
        var (service, ctx) = try setup(FakeWindowCapture(window: Self.window), detached: detached)
        let error = await #expect(throws: XcdError.self) {
            try await service.startRecording(device: "mac", out: nil, in: &ctx)
        }
        #expect(error?.code == .runnerFailed
                && error?.message.hasPrefix("xcd _record-window didn't start recording within 10") == true)
        #expect(error?.next != nil && detached.stops.map(\.signal) == [SIGINT])
    }

    /// A recording runs while its own recorder does, so a second start is refused, not a restart.
    @Test func aMacRecordingStillRunningIsRefusedNotStartedAgain() async throws {
        defer { worktree.remove() }
        let detached = FakeDetachedProcesses()
        var (service, ctx) = try setup(FakeWindowCapture(window: Self.window), detached: detached)
        let file = ctx.paths.recordingFile(device: "mac")
        let recorder = ProcessIdentity(pid: 4242, startTime: 1,
                                       arguments: ["/usr/local/bin/xcd", MacWindowRecorder.marker, "--window", "15610"])
        try Recordings.save(RecordingRecord(device: "mac", udid: "mac", path: worktree.root + "/old.mp4", log: "/l",
                                            process: recorder, startedAt: Date(), recorder: MacWindowRecorder.marker),
                            to: file)
        detached.adopt(recorder)
        let error = await #expect(throws: XcdError.self) {
            try await service.startRecording(device: "mac", out: nil, in: &ctx)
        }
        #expect(error?.code == .usage && error?.message == "mac is already recording to \(worktree.root)/old.mp4")
        #expect(detached.starts.isEmpty && Recordings.load(file)?.process == recorder)
        let record = RecordingRecord(device: "d", udid: "U", path: "/p", log: "/l", process: recorder,
                                     startedAt: Date())
        #expect(record.marker == Recordings.marker)
    }
}
