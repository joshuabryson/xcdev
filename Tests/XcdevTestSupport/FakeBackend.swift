import Foundation
import XcdevKit

/// A `SimulatorBackend` that answers from queues and records the input it was sent.
///
/// Each queue gives its entries in order, and its last entry again and again after that, so a driver that polls sees a
/// settled screen. An empty `reads` queue is a failure the test should not reach; `front`, `elements`, and `pids`
/// answer nil when empty.
public final class FakeBackend: SimulatorBackend {
    /// One thing sent to the device, in the order it was sent.
    public enum Sent: Equatable, Sendable {
        case touch(Touch)
        case keys([KeyStroke])
        case button(HardwareButton)
        case orientation(DeviceOrientation)
    }

    /// The members that can be made to fail, named as `BackendError.step` names them.
    public enum Member: Sendable {
        case front, read, pointRead, appList, touch, keys, button, orientation, setOrientation
    }

    public let capabilities: BackendCapabilities
    public var reads: [ScreenRead] = []
    public var fronts: [FrontApp?] = []
    public var elements: [ScreenElement?] = []
    public var pids: [String: Int32] = [:]
    public var orientations: [DeviceOrientation?] = []
    public private(set) var sent: [Sent] = []
    /// How many times each member was called.
    public private(set) var calls: [Member: Int] = [:]
    /// Every member called, in the order of the calls.
    public private(set) var log: [Member] = []
    /// The lookup flag of each `readScreen`, in order.
    public private(set) var lookups: [Bool] = []
    /// Per member, what its next calls do: throw the error, or answer as usual where it is nil.
    private var failures: [Member: [BackendError?]] = [:]

    public init(capabilities: BackendCapabilities) {
        self.capabilities = capabilities
    }

    /// The next call of `member` throws `error`; several queued errors are thrown one per call.
    public func fail(_ member: Member, with error: BackendError) {
        failures[member, default: []].append(error)
    }

    /// The next call of `member` answers as usual, so an error queued after this is thrown by the call after it.
    public func pass(_ member: Member) {
        failures[member, default: []].append(nil)
    }

    public func front() throws -> FrontApp? {
        try enter(.front)
        return next(&fronts) ?? nil
    }

    public func readScreen(lookup: Bool) throws -> ScreenRead {
        try enter(.read)
        lookups.append(lookup)
        guard let read = next(&reads) else {
            throw BackendError(kind: .failed, step: "read", message: "the fake has no screen queued")
        }
        return read
    }

    public func element(at point: ScreenPoint) throws -> ScreenElement? {
        try enter(.pointRead)
        return next(&elements) ?? nil
    }

    public func appProcess(_ bundleId: String) throws -> Int32? {
        try enter(.appList)
        return pids[bundleId]
    }

    public func touch(_ touch: Touch) throws {
        try enter(.touch)
        sent.append(.touch(touch))
    }

    public func keys(_ strokes: [KeyStroke]) throws {
        try enter(.keys)
        sent.append(.keys(strokes))
    }

    public func press(_ button: HardwareButton) throws {
        try enter(.button)
        sent.append(.button(button))
    }

    public func deviceOrientation() throws -> DeviceOrientation? {
        try enter(.orientation)
        return next(&orientations) ?? nil
    }

    public func setOrientation(_ orientation: DeviceOrientation) throws {
        try enter(.setOrientation)
        sent.append(.orientation(orientation))
    }

    private func enter(_ member: Member) throws {
        calls[member, default: 0] += 1
        log.append(member)
        if var queued = failures[member], !queued.isEmpty {
            let error = queued.removeFirst()
            failures[member] = queued
            if let error { throw error }
        }
    }

    private func next<Element>(_ queue: inout [Element]) -> Element? {
        queue.count > 1 ? queue.removeFirst() : queue.first
    }
}
