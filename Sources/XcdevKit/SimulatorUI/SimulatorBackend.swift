/// One element of a backend's read, in xcd's terms: the engine's fields, and the process it belongs to.
public struct ScreenElement: Codable, Equatable, Sendable {
    /// Its `children` is always empty; the tree is `children` below.
    public var node: SnapshotNode
    public var pid: Int32
    public var children: [ScreenElement]

    public init(node: SnapshotNode, pid: Int32, children: [ScreenElement]) {
        self.node = node
        self.pid = pid
        self.children = children
    }

    /// `node` with every child's snapshot as its children.
    public var snapshot: SnapshotNode {
        var snapshot = node
        snapshot.children = children.map(\.snapshot)
        return snapshot
    }
}

/// The frontmost application's tree, as one read gives it.
public struct ScreenRead: Codable, Equatable, Sendable {
    /// The frontmost application; its frame is the screen in points.
    public var root: ScreenElement
    /// SpringBoard is the frontmost application.
    public var frontIsSystem: Bool
    public var scale: Double
    /// The interface's turn, which is not the device's.
    public var interfaceOrientation: DeviceOrientation

    public init(root: ScreenElement, frontIsSystem: Bool, scale: Double, interfaceOrientation: DeviceOrientation) {
        self.root = root
        self.frontIsSystem = frontIsSystem
        self.scale = scale
        self.interfaceOrientation = interfaceOrientation
    }
}

/// Which application is in front, from the cheapest read the tool has.
public struct FrontApp: Equatable, Sendable {
    public var pid: Int32
    public var isSystem: Bool

    public init(pid: Int32, isSystem: Bool) {
        self.pid = pid
        self.isSystem = isSystem
    }
}

/// What a tool can do beyond reading the screen and touching it.
public struct BackendCapabilities: Equatable, Sendable {
    public var buttons: Set<HardwareButton>
    public var rotates: Bool
    public var readsAppBehindAlerts: Bool
    public var imagePasteboard: Bool

    public init(buttons: Set<HardwareButton>, rotates: Bool, readsAppBehindAlerts: Bool, imagePasteboard: Bool) {
        self.buttons = buttons
        self.rotates = rotates
        self.readsAppBehindAlerts = readsAppBehindAlerts
        self.imagePasteboard = imagePasteboard
    }
}

public enum Touch: Equatable, Sendable {
    case tap(ScreenPoint)
    case hold(ScreenPoint, seconds: Double)
    case drag(from: ScreenPoint, to: ScreenPoint, seconds: Double)
    /// A drag whose last 30 points move slowly, so content stops where the finger lifts. `seconds` is the time of the
    /// part before that slow finish, which adds 0.15 s.
    case stoppingDrag(from: ScreenPoint, to: ScreenPoint, seconds: Double)
}

/// What xcd's UI engine needs from a simulator tool. The engine and the driver know only this; one type per tool
/// implements it.
public protocol SimulatorBackend: AnyObject {
    var capabilities: BackendCapabilities { get }
    /// The application in front; nil when nothing is in front yet.
    func front() throws -> FrontApp?
    func readScreen(lookup: Bool) throws -> ScreenRead
    func element(at point: ScreenPoint) throws -> ScreenElement?
    func appProcess(_ bundleId: String) throws -> Int32?
    func touch(_ touch: Touch) throws
    func keys(_ strokes: [KeyStroke]) throws
    func press(_ button: HardwareButton) throws
    /// The physical orientation; nil for face up, face down, and unknown.
    func deviceOrientation() throws -> DeviceOrientation?
    func setOrientation(_ orientation: DeviceOrientation) throws
}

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
    /// For a missed deadline, the time the call was given; nil when it is not known, and for any other failure.
    public var deadline: Duration?

    public init(kind: Kind, step: String, message: String, deadline: Duration? = nil) {
        self.kind = kind
        self.step = step
        self.message = message
        self.deadline = deadline
    }

    public var description: String { "\(step): \(message)" }
}
