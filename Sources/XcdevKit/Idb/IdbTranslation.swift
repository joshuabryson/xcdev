import Foundation

/// One element of idb's accessibility reply, in its COMPLETE shape. Any field may be missing or null.
struct IdbElement: Decodable, Equatable, Sendable {
    struct Frame: Decodable, Equatable, Sendable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    /// A string on most elements; a number on a slider (0 to 1), a tab button, and a segment (1 when selected).
    enum Value: Decodable, Equatable, Sendable {
        case text(String)
        case number(Double)
        case other

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                self = .text(text)
            } else if let number = try? container.decode(Double.self) {
                self = .number(number)
            } else {
                self = .other
            }
        }
    }

    var label: String?
    var identifier: String?
    var value: Value?
    var placeholder: String?
    var frame: Frame?
    var type: String?
    var subrole: String?
    var enabled: Bool?
    var traits: [String]?
    var pid: Int32?
    var children: [IdbElement]?
}

/// idb's tree in depth-first order, each element with the indices of its parent and its children.
struct IdbTree {
    private(set) var elements: [IdbElement] = []
    private(set) var parents: [Int?] = []
    private(set) var children: [[Int]] = []

    init(root: IdbElement) { add(root, parent: nil) }

    private mutating func add(_ element: IdbElement, parent: Int?) {
        let index = elements.count
        elements.append(element)
        parents.append(parent)
        children.append([])
        if let parent { children[parent].append(index) }
        for child in element.children ?? [] { add(child, parent: index) }
    }
}

/// The parts of idb's reply the translation uses.
private struct IdbReply: Decodable {
    struct Screen: Decodable {
        var width: Double
        var height: Double
        var display: IdbReplyDisplay?
    }

    var elements: [IdbElement]
    var screen: Screen?
}

/// Turns idb's accessibility JSON (the COMPLETE shape, which every read asks for) into xcd's elements, with the roles
/// and values the XCUITest runner gave the same elements.
enum IdbTranslation {
    /// The read's root, translated; throws BackendError(.failed, step: "read") for JSON xcd cannot read.
    static func root(fromJSON json: String) throws -> ScreenElement {
        let reply = try decode(json, step: "read")
        guard let first = reply.elements.first else {
            throw BackendError(kind: .failed, step: "read", message: "idb's reply holds no element")
        }
        var root = translate(first)
        // The open iPhone Duo's root reads turned (669×951) while the screen and every element are 951×669 points.
        if let screen = reply.screen, root.node.frame.w != screen.width || root.node.frame.h != screen.height {
            root.node.frame.w = screen.width
            root.node.frame.h = screen.height
        }
        return root
    }

    /// The read's root, from a read whose frames are on the display's upright panel, as SpringBoard's live tree on a
    /// foldable gives them: the screen is the panel turned by the reply's rotation, and the root takes its size.
    static func panelRoot(fromJSON json: String) throws -> ScreenElement {
        let reply = try decode(json, step: "read")
        guard let first = reply.elements.first, let screen = reply.screen, let rotation = screen.display?.rotation
        else {
            throw BackendError(kind: .failed, step: "read", message: "idb's reply does not give the screen's size "
                + "and rotation")
        }
        guard [0, 90, 180, 270].contains(rotation) else {
            throw BackendError(kind: .failed, step: "read", message: "idb's reply gives the screen a rotation of "
                + "\(rotation)°, which is no orientation")
        }
        var root = turned(translate(first), rotation: rotation, screen: screen)
        root.node.frame = ScreenRect(x: 0, y: 0, w: screen.width, h: screen.height)
        return root
    }

    /// `element` and everything under it, with each frame moved from the upright panel onto the screen.
    private static func turned(_ element: ScreenElement, rotation: Double, screen: IdbReply.Screen) -> ScreenElement {
        var element = element
        let frame = element.node.frame
        let (width, height) = (screen.width, screen.height)
        switch rotation {
        case 90: element.node.frame = ScreenRect(x: width - frame.y - frame.h, y: frame.x, w: frame.h, h: frame.w)
        case 180: element.node.frame = ScreenRect(x: width - frame.x - frame.w, y: height - frame.y - frame.h,
                                                  w: frame.w, h: frame.h)
        case 270: element.node.frame = ScreenRect(x: frame.y, y: height - frame.x - frame.w, w: frame.h, h: frame.w)
        default: break
        }
        element.children = element.children.map { turned($0, rotation: rotation, screen: screen) }
        return element
    }

    /// One element of a point read, translated the same way; nil for an empty answer.
    static func element(fromJSON json: String) throws -> ScreenElement? {
        try decode(json, step: "point read").elements.first.map(translate)
    }

    private static func decode(_ json: String, step: String) throws -> IdbReply {
        do {
            return try JSONDecoder().decode(IdbReply.self, from: Data(json.utf8))
        } catch {
            throw BackendError(kind: .failed, step: step, message: "idb's reply is not the accessibility JSON xcd "
                + "reads: \(reason(error))")
        }
    }

    private static func reason(_ error: any Error) -> String {
        switch error {
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
             DecodingError.keyNotFound(_, let context), DecodingError.dataCorrupted(let context):
            context.debugDescription
        default:
            error.localizedDescription
        }
    }

    /// `root` and everything under it, as a tree of its own.
    static func translate(_ root: IdbElement) -> ScreenElement {
        let tree = IdbTree(root: root)
        return build(0, in: tree, types: IdbRoles.elementTypes(in: tree), parentPid: 0)
    }

    /// An element that names no process belongs to its parent's. One with no traits does not have keyboard focus: idb
    /// marks focus only with `IsEditing`, and a focus left unknown would send the engine down its paste path, which
    /// this driver cannot take.
    private static func build(_ index: Int, in tree: IdbTree, types: [Int], parentPid: Int32) -> ScreenElement {
        let element = tree.elements[index]
        let traits = Set(element.traits ?? [])
        let frame = element.frame.map { ScreenRect(x: $0.x, y: $0.y, w: $0.width, h: $0.height) }
        let node = SnapshotNode(elementType: types[index], identifier: element.identifier ?? "",
                                label: element.label ?? "",
                                value: valueText(element.value, elementType: types[index], traits: traits,
                                                 placeholder: element.placeholder),
                                placeholder: element.placeholder, frame: frame ?? ScreenRect(x: 0, y: 0, w: 0, h: 0),
                                enabled: element.enabled ?? true, selected: traits.contains("Selected"), children: [],
                                focused: traits.contains("IsEditing"))
        let pid = element.pid ?? parentPid
        let children = tree.children[index].map { build($0, in: tree, types: types, parentPid: pid) }
        return ScreenElement(node: node, pid: pid, children: children)
    }

    /// The value as XCUITest writes it. idb gives an empty text field's placeholder as its value, where XCUITest gives
    /// none, so a native field's value equal to its placeholder has none (a web field keeps it, as XCUITest's does).
    /// A slider's number is a percentage; a tab button's has no text, and a segment's is empty.
    private static func valueText(_ value: IdbElement.Value?, elementType: Int, traits: Set<String>,
                                  placeholder: String?) -> String? {
        switch value {
        case .text(let text):
            let nativeField = traits.contains("TextEntry") && !traits.contains("WebContent")
            return nativeField && text == placeholder ? nil : text
        case .number(let number) where elementType == 33:
            return Int(exactly: (number * 100).rounded()).map { "\($0)%" }
        case .number where elementType == 9:
            return traits.contains("TabButton") ? nil : ""
        case .number, .other, nil:
            return nil
        }
    }
}
