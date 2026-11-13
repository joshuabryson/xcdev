import AppKit
import Foundation
import ScreenCaptureKit

public struct CapturedWindow: Sendable, Equatable {
    public let id: UInt32
    public let title: String
    /// Screen points, top-left origin.
    public let frame: ScreenRect
    public init(id: UInt32, title: String, frame: ScreenRect) {
        self.id = id
        self.title = title
        self.frame = frame
    }
}

public struct ScreenshotInfo: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let scale: Double
    public init(width: Int, height: Int, scale: Double) {
        self.width = width
        self.height = height
        self.scale = scale
    }
}

/// The Accessibility main window as a capture looks for it: its title, and its frame when Accessibility gives one.
public struct WindowKey: Sendable, Equatable {
    public let title: String
    public let frame: ScreenRect?
    public init(title: String, frame: ScreenRect?) {
        self.title = title
        self.frame = frame
    }
}

/// A still of one window, hidden or covered. Needs Screen Recording for the host app.
public protocol WindowCapturing: Sendable {
    /// The app's window that is its Accessibility main window, the one with the content (`MacSnapshot.mainWindowKey`);
    /// nil when it lists none.
    func mainWindow(pid: Int32, key: WindowKey) async throws -> CapturedWindow?
    func screenshot(_ window: CapturedWindow, to path: String) async throws -> ScreenshotInfo
}

/// A window ScreenCaptureKit lists for the app, with its layer: what the pick chooses from.
struct WindowCandidate: Equatable {
    let window: CapturedWindow
    let layer: Int

    /// The window at the main window's place, since ScreenCaptureKit can spell its title differently: AppKit gives
    /// Accessibility a window's title and subtitle ("Today – Nov 13, 2026") and ScreenCaptureKit the title alone
    /// ("Today"). Of several there, the one with the main window's title, else the first. With none there, or no
    /// place to look, the title decides (`titled`).
    static func pick(_ candidates: [WindowCandidate], key: WindowKey) -> CapturedWindow? {
        let placed = candidates.filter { candidate in
            key.frame.map { candidate.window.frame.isSamePlace(as: $0) } ?? false
        }
        let match = placed.first { $0.window.title == key.title } ?? placed.first
        return match?.window ?? titled(candidates, title: key.title)
    }

    /// The window with the main window's title; of several, the largest at layer 0; of equals, the first. When an app
    /// hides, AppKit adds an untitled 500x500 window to its list, so "the first" alone is never the rule.
    static func titled(_ candidates: [WindowCandidate], title: String) -> CapturedWindow? {
        let titled = candidates.filter { $0.window.title == title }
        let normal = titled.filter { $0.layer == 0 }
        // `max(by:)` keeps the first of equal maxima.
        return (normal.isEmpty ? titled : normal).max {
            $0.window.frame.w * $0.window.frame.h < $1.window.frame.w * $1.window.frame.h
        }?.window
    }
}

extension ScreenRect {
    /// Within half a point on every side: one window, read through Accessibility and through ScreenCaptureKit.
    func isSamePlace(as other: ScreenRect) -> Bool {
        abs(x - other.x) <= 0.5 && abs(y - other.y) <= 0.5 && abs(w - other.w) <= 0.5 && abs(h - other.h) <= 0.5
    }
}

public struct ScreenCaptureKitCapture: WindowCapturing {
    public init() { /* nothing to hold: each call asks ScreenCaptureKit afresh */ }

    /// Every window, on screen or not: a hidden app's window is off screen and still captures in full.
    static func windows() async throws -> [SCWindow] {
        // ScreenCaptureKit aborts a process that has not connected to the window server yet ("Assertion failed:
        // (did_initialize), function CGS_REQUIRE_INIT", measured in `xcd _record-window`); asking for a display
        // connects it.
        _ = CGMainDisplayID()
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).windows
        } catch {
            throw XcdError(.runnerFailed, "ScreenCaptureKit could not list the windows: \(error.localizedDescription)",
                           next: "run `xcd ui tree` to check the app, then retry; `xcd doctor` if it keeps failing")
        }
    }

    public func mainWindow(pid: Int32, key: WindowKey) async throws -> CapturedWindow? {
        let listed = try await Self.windows().filter { $0.owningApplication?.processID == pid && $0.frame.width > 1 }
        let candidates = listed.map { window in
            let frame = ScreenRect(x: window.frame.minX, y: window.frame.minY, w: window.frame.width,
                                   h: window.frame.height)
            return WindowCandidate(window: CapturedWindow(id: window.windowID, title: window.title ?? "", frame: frame),
                                   layer: window.windowLayer)
        }
        return WindowCandidate.pick(candidates, key: key)
    }

    public func screenshot(_ window: CapturedWindow, to path: String) async throws -> ScreenshotInfo {
        guard let target = try await Self.windows().first(where: { $0.windowID == window.id }) else {
            throw XcdError(.elementNotFound, "the window is gone", next: "run `xcd ui tree`, then retry")
        }
        let scale = SystemAccessibility().screenScale(containing: window.frame)
        let image: CGImage
        do {
            let filter = SCContentFilter(desktopIndependentWindow: target)
            let configuration = Self.configuration(width: window.frame.w, height: window.frame.h, scale: scale)
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw XcdError(.runnerFailed,
                           "ScreenCaptureKit could not capture the window: \(error.localizedDescription)",
                           next: "run `xcd ui tree` to check the app, then retry; `xcd doctor` if it keeps failing")
        }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw XcdError(.internalError, "could not encode the screenshot as PNG",
                           next: "run `xcd ui screenshot` again; if it keeps failing, report it")
        }
        try png.write(to: URL(fileURLWithPath: path), options: .atomic)
        return ScreenshotInfo(width: image.width, height: image.height, scale: scale)
    }

    /// A window of `width` by `height` points at `scale` pixels per point, without the pointer: for a still or a
    /// recording.
    static func configuration(width: Double, height: Double, scale: Double) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = Int(width * scale)
        configuration.height = Int(height * scale)
        configuration.showsCursor = false
        return configuration
    }
}
