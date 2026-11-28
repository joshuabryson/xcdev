import Foundation

/// `xcd sim fold`.
public struct PostureReport: Reportable {
    public let device: String
    public let udid: String
    /// `closed`, `half`, or `open`: the posture nearest the hinge angle (closed below 45°, open from 135°).
    public let posture: String
    /// The hinge angle idb's companion reports, in degrees: 0 closed, 180 open flat.
    public let angle: Double?
    /// The display the simulator lights: `cover` or `inner`.
    public let display: String
    /// The device orientation idb's companion reports; nil when the simulator does not know it yet, or it could not
    /// be read.
    public let orientation: String?
    /// `direct` when the hinge was sent; nil when nothing was sent.
    public let route: String?
    /// True when the simulator showed an angle within 5° of the one asked for and the display that angle lights, or
    /// when nothing was asked.
    public let verified: Bool
    /// True when the device already was as asked, so nothing was sent.
    public let already: Bool
    public let worktree: String

    public var text: String {
        var line = "posture: \(posture)"
        if let angle { line += " (\(Int(angle.rounded()))°)" }
        line += "  display: \(display)"
        if let orientation { line += "  orientation: \(orientation)" }
        if let route { line += "  route: \(route)" }
        if already { line += "  (already there, nothing sent)" }
        if !verified { line += "  unverified: the simulator did not report the requested angle within 5s" }
        return line
    }

    public var envelopeWorktree: String? { worktree }
}
