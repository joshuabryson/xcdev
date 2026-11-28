import Foundation
@testable import XcdevKit

/// Answers each hingeAngle() with the next of `angles` and each activeDisplay() with the next of `displays`; the last
/// of each repeats. Records every member called, in order, and every angle set. A step's queued error is thrown by that
/// member.
public final class FakeFoldable: FoldableBackend {
    private var angles: [Double]
    private var displays: [FoldDisplay?]
    private let orientation: DeviceOrientation?
    private var failures: [String: [BackendError]] = [:]
    public private(set) var sent: [Double] = []
    /// "hinge angle", "hinge", "describe", "orientation", in the order of the calls.
    public private(set) var calls: [String] = []

    public init(angles: [Double], displays: [FoldDisplay?], orientation: DeviceOrientation? = nil) {
        self.angles = angles
        self.displays = displays
        self.orientation = orientation
    }

    /// The next call of the step throws `error`; several queued errors are thrown one per call.
    public func fail(_ step: String, with error: BackendError) {
        failures[step, default: []].append(error)
    }

    public func hingeAngle() throws -> Double {
        try enter("hinge angle")
        return angles.count > 1 ? angles.removeFirst() : (angles.first ?? 0)
    }

    public func setHinge(_ degrees: Double) throws {
        try enter("hinge")
        sent.append(degrees)
    }

    public func activeDisplay() throws -> FoldDisplay? {
        try enter("describe")
        return (displays.count > 1 ? displays.removeFirst() : displays.first) ?? nil
    }

    public func deviceOrientation() throws -> DeviceOrientation? {
        try enter("orientation")
        return orientation
    }

    private func enter(_ step: String) throws {
        calls.append(step)
        if var queued = failures[step], !queued.isEmpty {
            let error = queued.removeFirst()
            failures[step] = queued
            throw error
        }
    }
}
