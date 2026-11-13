import ApplicationServices
import Foundation
import Synchronization
import XcdevKit

/// One element of a fake app's tree. Frames are screen coordinates, as the real API gives them.
public struct FakeNode: Sendable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var description: String?
    public var value: String?
    public var identifier: String?
    public var placeholder: String?
    public var frame: ScreenRect
    public var enabled = true
    public var selected = false
    public var focused = false
    public var actions: Set<String> = []
    public var children: [FakeNode] = []
    /// Set on a node that stands for an element already in the tree; the fake lists that element in its place.
    public var link: FakeLink?

    /// The application element itself, listed as a window or a child, as a locked screen's tree lists it.
    public static let application = FakeNode(linkingTo: .application)
    /// The node `levels` above the one that lists it; 0 is that node itself. A child that loops back up the tree.
    public static func ancestor(_ levels: Int) -> FakeNode { FakeNode(linkingTo: .ancestor(levels)) }

    init(linkingTo link: FakeLink) {
        self.init(role: "", frame: ScreenRect(x: 0, y: 0, w: 0, h: 0))
        self.link = link
    }

    public init(role: String, subrole: String? = nil, title: String? = nil, description: String? = nil,
                value: String? = nil, identifier: String? = nil, placeholder: String? = nil, frame: ScreenRect,
                enabled: Bool = true, selected: Bool = false, focused: Bool = false, actions: Set<String> = [],
                children: [FakeNode] = []) {
        self.role = role; self.subrole = subrole; self.title = title; self.description = description; self.value = value
        self.identifier = identifier; self.placeholder = placeholder; self.frame = frame; self.enabled = enabled
        self.selected = selected; self.focused = focused; self.actions = actions; self.children = children
    }
}

/// An element a `FakeNode` stands for instead of a new one.
public enum FakeLink: Sendable {
    case application
    case ancestor(Int)
}

public struct FakeApp: Sendable {
    public var windows: [FakeNode]
    /// Menus the application element lists among its own children, as a pop-up menu may be.
    public var menus: [FakeNode] = []
    /// The menu bar's items. The fake puts them under one `AXMenuBar` child of the application, as AX does.
    public var menuBar: [FakeNode] = []
    public var hidden = false
    /// `AXFrontmost`: false, as for an app xcd starts hidden.
    public var frontmost = false
    public var running = true
    public var scale: Double = 2

    public init(windows: [FakeNode], menus: [FakeNode] = [], menuBar: [FakeNode] = [], hidden: Bool = false,
                scale: Double = 2) {
        self.windows = windows; self.menus = menus; self.menuBar = menuBar; self.hidden = hidden; self.scale = scale
    }
}

/// `AccessibilityAPI` over a `FakeApp`. Token 0 is the application; its windows, its menus, and its menu bar get the
/// tokens that follow, depth first, so a node's token is stable for the life of the fake.
public final class FakeAccessibility: AccessibilityAPI, Sendable {
    struct State {
        var app: FakeApp
        var nodes: [Int: FakeNode] = [:]
        var parents: [Int: Int] = [:]
        /// Each token's children's tokens, in order.
        var children: [Int: [Int]] = [:]
        /// What `AXWindows` lists, in order.
        var windows: [Int] = []
        var events: [String] = []
        var failing: Set<String> = []
        var vanished: Set<String> = []
        /// How many more reads of the application's `AXWindows` throw `elementGone`.
        var windowListLosses = 0
        var trusted = true
        var capture = true
        /// The app quits after the next action it performs, as one that crashes on a press would.
        var exitAfterPress = false
        /// The prompts asked for, in order: "trust" (`requestTrust`) or "screen" (`requestScreenCapture`).
        var requests: [String] = []
        /// The read after a prompt at which both grants come on, as when the person turns the switch; nil never.
        var grantAfterReads: Int?
        /// Reads of a grant since the first prompt.
        var readsAfterRequest = 0

        /// Lists the node under `parent` and returns its token; a link lists the element it names instead.
        @discardableResult
        mutating func index(_ node: FakeNode, parent: Int) -> Int {
            if let link = node.link {
                let token = target(of: link, listedBy: parent)
                children[parent, default: []].append(token)
                return token
            }
            let token = nodes.count + 1
            nodes[token] = node
            parents[token] = parent
            children[parent, default: []].append(token)
            for child in node.children { index(child, parent: token) }
            return token
        }

        func target(of link: FakeLink, listedBy parent: Int) -> Int {
            guard case .ancestor(let levels) = link else { return 0 }
            var token = parent
            for _ in 0..<levels { token = parents[token] ?? 0 }
            return token
        }

        /// One read of a grant. After a prompt it is counted, and from the `grantAfterReads`-th on both grants are on.
        mutating func readGrant() {
            guard !requests.isEmpty else { return }
            readsAfterRequest += 1
            if let after = grantAfterReads, readsAfterRequest >= after {
                trusted = true
                capture = true
            }
        }
    }
    let state: Mutex<State>

    public init(app: FakeApp) {
        var initial = State(app: app)
        for window in app.windows { initial.windows.append(initial.index(window, parent: 0)) }
        for menu in app.menus { initial.index(menu, parent: 0) }
        if !app.menuBar.isEmpty {
            initial.index(FakeNode(role: "AXMenuBar", frame: ScreenRect(x: 0, y: 0, w: 0, h: 0), children: app.menuBar),
                          parent: 0)
        }
        state = Mutex(initial)
    }

    /// Every set, action, and key, in order, e.g. "AXPress increment", "set AXFocused name bool(true)", "key \"h\"".
    public var events: [String] { state.withLock { $0.events } }
    /// Identifiers whose reads throw `cannotComplete`, as a busy app's would.
    public var failing: Set<String> {
        get { state.withLock { $0.failing } }
        set { state.withLock { $0.failing = newValue } }
    }
    /// Identifiers whose elements are gone: every read of one, its children included, throws `elementGone`, as the
    /// real API does for an element the app dropped while it rebuilt its content.
    public var vanished: Set<String> {
        get { state.withLock { $0.vanished } }
        set { state.withLock { $0.vanished = newValue } }
    }
    /// The next `reads` reads of the application's `AXWindows` throw `elementGone`.
    public func loseWindowList(forReads reads: Int) { state.withLock { $0.windowListLosses = reads } }
    /// The token of the first node with this identifier.
    public func token(of identifier: String) -> Int? {
        state.withLock { state in state.nodes.filter { $0.value.identifier == identifier }.keys.min() }
    }
    public func setRunning(_ running: Bool) { state.withLock { $0.app.running = running } }
    /// The Accessibility grant (`isTrusted`) and the Screen Recording grant (`screenCaptureAllowed`).
    public func setTrusted(_ trusted: Bool, capture: Bool) {
        state.withLock { state in
            state.trusted = trusted
            state.capture = capture
        }
    }
    /// The prompts shown, in order: "trust" for `requestTrust()`, "screen" for `requestScreenCapture()`.
    public var requests: [String] { state.withLock { $0.requests } }
    /// The read after a prompt at which both grants come on, as when the person turns the switch; nil never.
    public var grantAfterReads: Int? {
        get { state.withLock { $0.grantAfterReads } }
        set { state.withLock { $0.grantAfterReads = newValue } }
    }
    /// How many times a grant was read after the first prompt.
    public var reads: Int { state.withLock { $0.readsAfterRequest } }
    public func exitAfterNextPress() { state.withLock { $0.exitAfterPress = true } }
    /// Adds a node after the first window's other children, as a view that appears does; every token already given
    /// stays.
    public func addToFirstWindow(_ node: FakeNode) {
        state.withLock { state in
            guard let window = state.windows.first else { return }
            state.index(node, parent: window)
        }
    }

    func node(_ element: AXElement) throws -> FakeNode? {
        try state.withLock { state in
            guard let node = state.nodes[element.token] else { return nil }
            if let id = node.identifier, state.failing.contains(id) { throw MacAXError.cannotComplete(id) }
            if let id = node.identifier, state.vanished.contains(id) { throw MacAXError.elementGone(id) }
            return node
        }
    }
    func children(of parent: Int) throws -> [AXElement] {
        try state.withLock { state in
            if let id = state.nodes[parent]?.identifier, state.vanished.contains(id) {
                throw MacAXError.elementGone(id)
            }
            return (state.children[parent] ?? []).map(AXElement.init(token:))
        }
    }
    func windows() throws -> [AXElement] {
        try state.withLock { state in
            if state.windowListLosses > 0 {
                state.windowListLosses -= 1
                throw MacAXError.elementGone(kAXWindowsAttribute)
            }
            return state.windows.map(AXElement.init(token:))
        }
    }

    public var isTrusted: Bool {
        state.withLock { state in
            state.readGrant()
            return state.trusted
        }
    }
    public var screenCaptureAllowed: Bool {
        state.withLock { state in
            state.readGrant()
            return state.capture
        }
    }
    public func requestTrust() -> Bool {
        state.withLock { state in
            state.requests.append("trust")
            return state.trusted
        }
    }
    public func requestScreenCapture() -> Bool {
        state.withLock { state in
            state.requests.append("screen")
            return state.capture
        }
    }
    public func isRunning(pid: Int32) -> Bool { state.withLock { $0.app.running } }
    public func application(pid: Int32) -> AXElement { AXElement(token: 0) }

    public func string(_ attribute: String, of element: AXElement) throws -> String? {
        if element.token == 0 { return attribute == kAXRoleAttribute ? "AXApplication" : nil }
        guard let node = try node(element) else { return nil }
        switch attribute {
        case kAXRoleAttribute: return node.role
        case kAXSubroleAttribute: return node.subrole
        case kAXTitleAttribute: return node.title
        case kAXDescriptionAttribute: return node.description
        case kAXValueAttribute: return node.value
        case kAXIdentifierAttribute: return node.identifier
        case kAXPlaceholderValueAttribute: return node.placeholder
        default: return nil
        }
    }

    public func bool(_ attribute: String, of element: AXElement) throws -> Bool? {
        if element.token == 0 {
            switch attribute {
            case kAXHiddenAttribute: return state.withLock { $0.app.hidden }
            case kAXFrontmostAttribute: return state.withLock { $0.app.frontmost }
            default: return nil
            }
        }
        guard let node = try node(element) else { return nil }
        switch attribute {
        case kAXEnabledAttribute: return node.enabled
        case kAXSelectedAttribute: return node.selected
        case kAXFocusedAttribute: return node.focused
        default: return nil
        }
    }

    public func number(_ attribute: String, of element: AXElement) throws -> Double? {
        attribute == kAXValueAttribute ? try node(element)?.value.flatMap { Double($0) } : nil
    }

    public func rect(of element: AXElement) throws -> ScreenRect? { try node(element)?.frame }

    public func element(_ attribute: String, of element: AXElement) throws -> AXElement? {
        switch attribute {
        case kAXMainWindowAttribute:
            return element.token == 0 ? state.withLock { $0.windows.first }.map(AXElement.init(token:)) : nil
        case kAXMenuBarAttribute:
            return element.token == 0 ? try children(of: 0).first { try node($0)?.role == "AXMenuBar" } : nil
        case kAXParentAttribute: return state.withLock { $0.parents[element.token] }.map(AXElement.init(token:))
        case kAXFocusedUIElementAttribute:
            return state.withLock { $0.nodes.first { $0.value.focused }?.key }.map(AXElement.init(token:))
        case kAXVerticalScrollBarAttribute, kAXHorizontalScrollBarAttribute:
            let wanted = attribute == kAXVerticalScrollBarAttribute ? "AXVerticalScrollBar" : "AXHorizontalScrollBar"
            return try children(of: element.token).first {
                try node($0)?.role == "AXScrollBar" && node($0)?.subrole == wanted
            }
        default: return nil
        }
    }

    public func elements(_ attribute: String, of element: AXElement) throws -> [AXElement] {
        switch (attribute, element.token) {
        case (kAXWindowsAttribute, 0): return try windows()
        case (kAXChildrenAttribute, _): return try children(of: element.token)
        default: return []
        }
    }

    public func set(_ attribute: String, of element: AXElement, to value: AXSettable) -> Bool {
        state.withLock { state in
            guard var node = state.nodes[element.token] else { return false }
            state.events.append("set \(attribute) \(node.identifier ?? node.title ?? "?") \(value)")
            switch (attribute, value) {
            case (kAXFocusedAttribute, .bool(let flag)):
                let elementType = MacRoles.elementType(role: node.role, subrole: node.subrole)
                guard MacRoles.textEntry.contains(elementType) || !flag else { return false }
                for key in state.nodes.keys { state.nodes[key]?.focused = false }
                node.focused = flag
            case (kAXValueAttribute, .string(let text)): node.value = text
            case (kAXValueAttribute, .number(let number)): node.value = String(number)
            default: return false
            }
            state.nodes[element.token] = node
            return true
        }
    }

    public func actions(of element: AXElement) -> [String] { ((try? node(element))?.actions).map(Array.init) ?? [] }

    public func perform(_ action: String, on element: AXElement) -> Bool {
        state.withLock { state in
            guard let node = state.nodes[element.token], node.actions.contains(action) else { return false }
            state.events.append("\(action) \(node.identifier ?? node.title ?? "?")")
            if state.exitAfterPress { state.app.running = false }
            // the real AXShowMenu answers cannotComplete after ~1.5 s though the menu opens
            return action != "AXShowMenu"
        }
    }

    public func postKey(_ key: MacKey, to pid: Int32) {
        state.withLock { state in
            state.events.append("key \(key.text.map { $0.debugDescription } ?? String(key.code))")
            guard let focused = state.nodes.first(where: { $0.value.focused })?.key else { return }
            let current = state.nodes[focused]?.value ?? ""
            switch key.code {
            case 51: state.nodes[focused]?.value = String(current.dropLast())
            case 36: break
            default: state.nodes[focused]?.value = current + (key.text ?? "")
            }
        }
    }

    public func screenScale(containing rect: ScreenRect) -> Double { state.withLock { $0.app.scale } }
}
