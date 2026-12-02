import Darwin
import Foundation

/// What a capture makes: the word for it in a media folder's file names, and its file's extension.
enum MediaKind: String {
    case screenshot, recording

    var ext: String { self == .screenshot ? "png" : "mp4" }
}

/// `xcd ui screenshot` and `xcd ui record`; on a Mac, of the app's main window.
public struct MediaService: Sendable {
    public let provisioner: DeviceProvisioner
    public let detached: any DetachedProcessLaunching
    /// Where a relative `--out` starts.
    public let currentDirectory: String
    public let now: @Sendable () -> Date
    let sleep: @Sendable (Duration) async throws -> Void
    /// How long `record start` waits for the recorder to print "Recording started".
    let startTimeout: Duration
    /// ScreenCaptureKit, for a Mac device's window.
    let capture: any WindowCapturing
    /// The host app's grants, read for each Mac capture.
    let permissions: @Sendable () -> MacPermissions
    /// The Accessibility API, for the title of a Mac app's main window; made fresh for each use, as it holds CF
    /// objects.
    let accessibility: @Sendable () -> any AccessibilityAPI
    /// Whether the Mac's screen is locked, which makes every window read meaningless.
    let screenLocked: @Sendable () -> Bool
    /// The xcd that runs `_record-window` for a Mac recording: this binary, unless a test names the built one.
    let xcdExecutable: String
    /// The display a foldable shows, which its screenshots and recordings capture. `Services` gives its UI service;
    /// without it, a foldable's capture names no display.
    var folds: (any FoldDisplayReading)?

    /// How long a stop waits for simctl to exit after SIGINT before killing it. On a freshly booted simulator simctl
    /// sometimes takes well over 10 s to exit even though the video is already complete (measured: exits after 1 to
    /// about 14 s, once past 15 s), and a SIGKILL there risks an incomplete file, so this is generous.
    public static let stopTimeout: Duration = .seconds(45)

    public init(provisioner: DeviceProvisioner, detached: any DetachedProcessLaunching, currentDirectory: String,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                startTimeout: Duration = .seconds(10), capture: any WindowCapturing = ScreenCaptureKitCapture(),
                permissions: @escaping @Sendable () -> MacPermissions = {
                    MacPermissions.read(api: SystemAccessibility(), hostApp: MacHostApp.live())
                },
                accessibility: @escaping @Sendable () -> any AccessibilityAPI = { SystemAccessibility() },
                screenLocked: @escaping @Sendable () -> Bool = { MacScreenLock.isLocked() },
                xcdExecutable: String = Bundle.main.executablePath ?? CommandLine.arguments[0]) {
        self.provisioner = provisioner
        self.detached = detached
        self.currentDirectory = currentDirectory
        self.now = now
        self.sleep = sleep
        self.startTimeout = startTimeout
        self.capture = capture
        self.permissions = permissions
        self.accessibility = accessibility
        self.screenLocked = screenLocked
        self.xcdExecutable = xcdExecutable
    }

    public func screenshot(device requested: String?, out: String?,
                           in ctx: inout WorktreeContext) async throws -> ScreenshotReport {
        let name = try provisioner.deviceName(requested, config: ctx.config)
        if ctx.config.allDevices[name]?.isMac == true { return try await macScreenshot(name, out: out, in: ctx) }
        let (device, _) = try await provisioner.boot(name, in: &ctx)
        let display = try await shownDisplay(device, name, in: &ctx)
        let target = try destination(out, device: name, kind: .screenshot, in: ctx)
        let path = target.path
        let simctl = provisioner.simctl(for: ctx)
        try await simctl.screenshot(udid: device.udid, path: path, display: display)
        let size = PNGInfo.size(of: path)
        let types = (try? await simctl.catalog())?.deviceTypes ?? []
        let bundle = types.first { $0.identifier == device.deviceTypeIdentifier }?.bundlePath
        return ScreenshotReport(device: name, udid: device.udid, path: path, width: size?.width, height: size?.height,
                                scale: bundle.flatMap(DeviceTypeProfile.scale(bundlePath:)), worktree: ctx.state.name,
                                gitignoreAdded: target.gitignoreAdded, gitignoreWarning: target.gitignoreWarning,
                                mainCheckout: ctx.location.projectRoot)
    }

    public func startRecording(device requested: String?, out: String?,
                               in ctx: inout WorktreeContext) async throws -> RecordingReport {
        let name = try provisioner.deviceName(requested, config: ctx.config)
        let file = ctx.paths.recordingFile(device: name)
        if let existing = Recordings.load(file) {
            if detached.inspector.isRunning(existing.process, marker: existing.marker) {
                throw XcdError(.usage, "\(name) is already recording to \(existing.path)",
                               next: "stop it first with `xcd ui record stop --device \(name)`")
            }
            try? FileManager.default.removeItem(atPath: file)        // its recording ended without xcd
        }
        if ctx.config.allDevices[name]?.isMac == true {
            return try await macRecording(name, file: file, out: out, in: ctx)
        }
        let (device, _) = try await provisioner.boot(name, in: &ctx)
        let display = try await shownDisplay(device, name, in: &ctx)
        let target = try destination(out, device: name, kind: .recording, in: ctx)
        let log = ctx.paths.recordingLog(device: name)
        let offset = (try? Data(contentsOf: URL(fileURLWithPath: log)))?.count ?? 0
        let invocation = provisioner.simctl(for: ctx).recordVideoInvocation(udid: device.udid, path: target.path,
                                                                            display: display)
        let process = try detached.start(invocation, log: log)
        try await confirm(RecordingRecord(device: name, udid: device.udid, path: target.path, log: log,
                                          process: process, startedAt: now()),
                          file: file, logOffset: offset)
        return started(name, udid: device.udid, at: target, in: ctx)
    }

    /// The display a capture names: on a foldable, the one it shows, read through its companion; nil for any other
    /// device, which has one.
    func shownDisplay(_ device: ProvisionedDevice, _ name: String,
                      in ctx: inout WorktreeContext) async throws -> String? {
        guard Foldables.isFoldable(deviceTypeIdentifier: device.deviceTypeIdentifier), let folds else { return nil }
        return try await folds.foldDisplay(device: name, in: &ctx).screenName
    }

    /// Saves a recorder's record, then waits until it prints "Recording started" past `logOffset`. The record is saved
    /// first, so a recorder xcd can no longer see is never left running; one whose record can't be saved, or that
    /// never starts recording, is stopped.
    func confirm(_ record: RecordingRecord, file: String, logOffset offset: Int) async throws {
        do {
            try Recordings.save(record, to: file)
        } catch {
            _ = await detached.stop(record.process, marker: record.marker, signal: SIGINT, timeout: Self.stopTimeout)
            throw error
        }
        do {
            try await waitUntilRecording(record, logOffset: offset)
        } catch {
            _ = await Recordings.stop(record, file: file, detached: detached, now: now())
            throw error
        }
    }

    /// The report of a recording that has started.
    func started(_ name: String, udid: String?, at target: Destination, in ctx: WorktreeContext) -> RecordingReport {
        RecordingReport(action: .started, device: name, udid: udid, path: target.path, seconds: nil, bytes: nil,
                        outcome: nil, limit: DurationText.format(ctx.config.maxRecording), worktree: ctx.state.name,
                        gitignoreAdded: target.gitignoreAdded, gitignoreWarning: target.gitignoreWarning,
                        mainCheckout: ctx.location.projectRoot)
    }

    public func stopRecording(device requested: String?, in ctx: WorktreeContext) async throws -> RecordingReport {
        let name = try provisioner.deviceName(requested, config: ctx.config)
        let file = ctx.paths.recordingFile(device: name)
        guard let record = Recordings.load(file) else {
            return RecordingReport(action: .notRecording, device: name, udid: nil, path: nil, seconds: nil, bytes: nil,
                                   outcome: nil, limit: nil, worktree: ctx.state.name)
        }
        let stop = await Recordings.stop(record, file: file, detached: detached, now: now())
        // A Mac has no udid: the record's "mac" only fills the field.
        return RecordingReport(action: .stopped, device: name, udid: record.recorder == nil ? record.udid : nil,
                               path: record.path, seconds: stop.seconds, bytes: stop.bytes, outcome: stop.outcome,
                               limit: nil, worktree: ctx.state.name, recorder: record.recorder)
    }

    /// Stops this worktree's recordings that have run longer than `ui.record.maxDuration`.
    public func stopOverdue(in ctx: WorktreeContext) async -> [RecordingStop] {
        let limit = DurationText.seconds(ctx.config.maxRecording)
        var stops: [RecordingStop] = []
        for file in ctx.paths.recordingFiles {
            guard let record = Recordings.load(file), now().timeIntervalSince(record.startedAt) > limit else {
                continue
            }
            stops.append(await Recordings.stop(record, file: file, detached: detached, now: now()))
        }
        return stops
    }

    /// Where a capture goes, and what happened to `.gitignore` getting there.
    struct Destination {
        let path: String
        var gitignoreAdded: String?
        var gitignoreWarning: String?
    }

    /// `--out` against the current directory (it must not exist; its folder is created), or a new file in the media
    /// folder, which is made git-ignored (a `.gitignore` that can't be written is a warning, not a failure).
    func destination(_ out: String?, device: String, kind: MediaKind, in ctx: WorktreeContext) throws -> Destination {
        guard let out else { return mediaDestination(device: device, kind: kind, in: ctx) }
        let expanded = (out as NSString).expandingTildeInPath
        let path = ((expanded.hasPrefix("/") ? expanded : currentDirectory + "/" + expanded) as NSString)
            .standardizingPath
        guard !FileManager.default.fileExists(atPath: path) else {
            throw XcdError(.usage, "\(path) already exists", next: "pick another --out, or delete it first")
        }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        return Destination(path: path)
    }

    /// A new file in the media folder, after making the folder git-ignored.
    private func mediaDestination(device: String, kind: MediaKind, in ctx: WorktreeContext) -> Destination {
        let folder = MediaFolder.resolve(template: ctx.config.mediaDirTemplate, location: ctx.location,
                                         worktreeName: ctx.state.name, device: device)
        var added: String?
        var warning: String?
        do {
            added = try folder.ensureIgnored()
        } catch {
            warning = "could not add \(folder.ignoreEntry ?? "an entry") to .gitignore: " + error.localizedDescription
        }
        return Destination(path: folder.newFile(device: device, kind: kind.rawValue, ext: kind.ext, now: now()),
                           gitignoreAdded: added, gitignoreWarning: warning)
    }

    /// simctl prints "Recording started" once it is writing frames, and so does the Mac's window
    /// recorder. Polls every 100ms, counted in attempts rather than clock time so tests with an instant `sleep` don't
    /// spin.
    func waitUntilRecording(_ record: RecordingRecord, logOffset: Int) async throws {
        let attempts = max(1, Int((DurationText.seconds(startTimeout) * 10).rounded()))
        for _ in 0..<attempts {
            if Self.text(of: record.log, from: logOffset).contains("Recording started") { return }
            guard detached.inspector.isRunning(record.process) else {
                throw startFailure(record,
                                   "\(Recordings.name(of: record.recorder)) stopped before the recording started",
                                   logOffset: logOffset)
            }
            try await sleep(.milliseconds(100))
        }
        let limit = DurationText.format(startTimeout)
        throw startFailure(record, record.recorder == nil ? "the recording didn't start within \(limit)"
                               : "\(Recordings.name(of: record.recorder)) didn't start recording within \(limit)",
                           logOffset: logOffset)
    }

    static func text(of log: String, from offset: Int) -> String {
        guard let data = FileManager.default.contents(atPath: log), data.count >= offset else { return "" }
        return String(decoding: data.dropFirst(offset), as: UTF8.self)
    }

    static func tail(_ log: String, from offset: Int) -> [String] {
        text(of: log, from: offset).split(separator: "\n").suffix(20).map(String.init)
    }
}

/// A Mac device's captures are of the app's main window through ScreenCaptureKit, hidden or covered. The recording is
/// `xcd _record-window`, started and stopped as simctl's is, with its own marker.
extension MediaService {
    func macScreenshot(_ name: String, out: String?, in ctx: WorktreeContext) async throws -> ScreenshotReport {
        let window = try await macWindow(name, in: ctx)
        let target = try destination(out, device: name, kind: .screenshot, in: ctx)
        let info = try await capture.screenshot(window, to: target.path)
        return ScreenshotReport(device: name, udid: nil, path: target.path, width: info.width, height: info.height,
                                scale: info.scale, worktree: ctx.state.name, gitignoreAdded: target.gitignoreAdded,
                                gitignoreWarning: target.gitignoreWarning, mainCheckout: ctx.location.projectRoot)
    }

    func macRecording(_ name: String, file: String, out: String?,
                      in ctx: WorktreeContext) async throws -> RecordingReport {
        let window = try await macWindow(name, in: ctx)
        let target = try destination(out, device: name, kind: .recording, in: ctx)
        let log = ctx.paths.recordingLog(device: name)
        let offset = (try? Data(contentsOf: URL(fileURLWithPath: log)))?.count ?? 0
        let scale = accessibility().screenScale(containing: window.frame)
        let arguments = [
            MacWindowRecorder.marker, "--window", String(window.id), "--out", target.path, "--scale", String(scale),
        ]
        let process = try detached.start(Invocation(xcdExecutable, arguments), log: log)
        try await confirm(RecordingRecord(device: name, udid: "mac", path: target.path, log: log, process: process,
                                          startedAt: now(), recorder: MacWindowRecorder.marker),
                          file: file, logOffset: offset)
        return started(name, udid: nil, at: target, in: ctx)
    }

    /// The lock first (a locked screen's windows read as garbage, granted or not), then the Screen Recording grant,
    /// the app's process, and its window: the one ScreenCaptureKit lists where the window the tree calls main is.
    func macWindow(_ name: String, in ctx: WorktreeContext) async throws -> CapturedWindow {
        if screenLocked() { throw MacScreenLock.refusal }
        try permissions().require(screenRecording: true)
        let pid = try await MacAppLookup.runningPid(device: name, runner: provisioner.runner, in: ctx)
        guard let key = try mainWindowKey(pid: pid) else {
            throw XcdError(.elementNotFound, "the app has no window to capture",
                           next: UIText.openWindowNext(newWindow: newWindowItem(pid: pid)))
        }
        guard let window = try await capture.mainWindow(pid: pid, key: key) else {
            throw XcdError(.elementNotFound, "the capture found no window matching the main window '\(key.title)'",
                           next: "run `xcd ui tree` to check the app's windows, then retry")
        }
        return window
    }

    /// The title and frame of the app's main window as `xcd ui tree` picks it (the one with content, past an empty
    /// twin), or nil when it has no window. A read the app does not answer is `runner_failed`, as in a `ui` command.
    func mainWindowKey(pid: Int32) throws -> WindowKey? {
        let api = accessibility()
        do {
            return try MacSnapshot(api: api).mainWindowKey(app: api.application(pid: pid))
        } catch let error as MacAXError {
            let failure = MacDriver.failure(for: error, during: "reading the main window's title")
            throw XcdError(.runnerFailed, failure.message,
                           next: "ask the user whether a system prompt is up, then run the command again",
                           details: failure.issues)
        }
    }

    /// The path of the app's New Window item, or nil when its menus have none or cannot be read: only a hint is lost.
    func newWindowItem(pid: Int32) -> String? {
        let api = accessibility()
        return try? MacMenu(api: api, app: api.application(pid: pid)).newWindowItem()
    }

    /// A recorder that did not start. simctl's is the simulator's failure. The window recorder's is `runner_failed`,
    /// with the error it last wrote to its log (the line itself when it wrote no `error[…]` line) and its own `next:`.
    func startFailure(_ record: RecordingRecord, _ message: String, logOffset: Int) -> XcdError {
        let tail = Self.tail(record.log, from: logOffset)
        let details = ["log: \(record.log)"] + tail
        guard record.recorder != nil else {
            return XcdError(.simulatorFailed, message, next: "run `xcd doctor`", details: details)
        }
        let said = (tail.last { $0.hasPrefix("error[") } ?? tail.last { !$0.hasPrefix("next: ") })?
            .replacingOccurrences(of: #"^error\[[a-z_]+\]: "#, with: "", options: .regularExpression)
        let next = tail.last { $0.hasPrefix("next: ") }.map { String($0.dropFirst("next: ".count)) }
        return XcdError(.runnerFailed, message + (said.map { ": \($0)" } ?? ""),
                        next: next ?? "check the app with `xcd ui tree`, then start the recording again",
                        details: details)
    }
}
