/// A simulator backend's failure, in xcd's terms: what kind of failure it is, the step it happened in, and the tool's
/// own words for it.
public struct BackendError: Error, Equatable, CustomStringConvertible {
    public enum Kind: Equatable, Sendable {
        /// The tool names no frontmost application yet; the read is tried again.
        case nothingInFront
        /// The tool's server did not take the connection, or dropped it.
        case unreachable
        /// A call missed its deadline.
        case deadline
        /// The tool's reply shows it predates what xcd needs.
        case tooOld
        /// Anything else; `message` is the tool's own, for details only.
        case failed
    }

    public let kind: Kind
    /// What was being done: "read", "front", "point read", "app list", "tap", "hold", "drag", "keys", "button",
    /// "orientation", "set orientation", or "describe".
    public let step: String
    public let message: String

    public init(kind: Kind, step: String, message: String) {
        self.kind = kind
        self.step = step
        self.message = message
    }

    public var description: String { "\(step): \(message)" }
}
