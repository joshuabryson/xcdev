import Foundation

// RunnerCore: these files hold the UI driver's request model and engine.

/// A rectangle in screen points, in the current interface orientation.
public struct ScreenRect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w width: Double, h height: Double) {
        self.x = x
        self.y = y
        self.w = width
        self.h = height
    }

    public var midX: Double { x + w / 2 }
    public var midY: Double { y + h / 2 }
    public var isEmpty: Bool { w <= 0 || h <= 0 }

    public func contains(x pointX: Double, y pointY: Double) -> Bool {
        pointX >= x && pointX < x + w && pointY >= y && pointY < y + h
    }

    /// "24,700 354x50": whole numbers without a decimal, others with one.
    public var text: String { "\(Self.number(x)),\(Self.number(y)) \(Self.number(w))x\(Self.number(h))" }

    static func number(_ value: Double) -> String {
        guard value.isFinite && value.magnitude < 1e15 else { return "?" }
        return value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}

/// One element of an XCUITest snapshot, as the UI driver reads it.
public struct SnapshotNode: Codable, Sendable, Equatable {
    public var elementType: Int
    public var identifier: String
    public var label: String
    public var value: String?
    public var placeholder: String?
    public var frame: ScreenRect
    public var enabled: Bool
    public var selected: Bool
    /// Whether it has keyboard focus; nil when the device can't say.
    public var focused: Bool?
    public var children: [SnapshotNode]
    /// The driver's own name for the element, so it can act on it; nil from the simulator driver.
    public var handle: String?

    public init(elementType: Int, identifier: String, label: String, value: String?, placeholder: String?,
                frame: ScreenRect, enabled: Bool, selected: Bool, children: [SnapshotNode], focused: Bool? = nil,
                handle: String? = nil) {
        self.focused = focused
        self.elementType = elementType
        self.identifier = identifier
        self.label = label
        self.value = value
        self.placeholder = placeholder
        self.frame = frame
        self.enabled = enabled
        self.selected = selected
        self.children = children
        self.handle = handle
    }
}

/// Where an element comes from: the target app, or Springboard (system alerts, the Home Screen).
public enum ElementSource: String, Codable, Sendable {
    case app, system
}

/// One row of `xcd ui tree`.
public struct TreeElement: Codable, Sendable, Equatable {
    /// "e3"; nil for an element that wasn't given a ref.
    public var ref: String?
    public var role: String
    public var label: String
    public var identifier: String
    public var value: String?
    public var placeholder: String?
    public var frame: ScreenRect
    public var depth: Int
    public var enabled: Bool
    public var selected: Bool
    public var source: ElementSource
    public var offscreen: Bool
    /// Whether an overlay (a sheet, dialog, popover or the app's alert) sits over it, so a tap would miss it.
    public var covered = false
    public var window: Int
}

extension TreeElement {
    /// A row without `covered` (a saved tree from before the key) reads as uncovered.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        ref = try values.decodeIfPresent(String.self, forKey: .ref)
        role = try values.decode(String.self, forKey: .role)
        label = try values.decode(String.self, forKey: .label)
        identifier = try values.decode(String.self, forKey: .identifier)
        value = try values.decodeIfPresent(String.self, forKey: .value)
        placeholder = try values.decodeIfPresent(String.self, forKey: .placeholder)
        frame = try values.decode(ScreenRect.self, forKey: .frame)
        depth = try values.decode(Int.self, forKey: .depth)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        selected = try values.decode(Bool.self, forKey: .selected)
        source = try values.decode(ElementSource.self, forKey: .source)
        offscreen = try values.decode(Bool.self, forKey: .offscreen)
        covered = try values.decodeIfPresent(Bool.self, forKey: .covered) ?? false
        window = try values.decode(Int.self, forKey: .window)
    }
}
