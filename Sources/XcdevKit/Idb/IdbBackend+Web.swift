import Foundation

/// A web view's page in the read. The XCUITest-style read stops at a web view, so its page is read from the
/// accessibility bridge, whose read holds the page, and put under the web view where XCUITest has it. A screen with no
/// web view costs nothing more; one with a web view costs the bridge read (about 40 ms) and one point read per web view
/// (about 8 ms).
extension IdbBackend {
    /// `root` with each empty web view given its page from the bridge read. A web view the bridge read holds no page
    /// for (one that has none yet) stays empty.
    func mergingWebPages(into root: ScreenElement) throws -> ScreenElement {
        let holders = Self.emptyWebViews(in: root)
        guard !holders.isEmpty else { return root }
        let json = try call("read", deadline: Self.callDeadline) {
            try await $0.accessibilityInfo(Self.bridgeRequest, deadline: Self.callDeadline)
        }
        var pages = try IdbWebPages.pages(bridgeJSON: json, holders: holders)
        return try graft(root, pages: &pages, screen: root.node.frame)
    }

    /// The bridge's read: COMPLETE, with no client, which the companion serves from the bridge.
    static var bridgeRequest: Idb_AccessibilityInfoRequest {
        .with {
            $0.format = .complete
            $0.keys = keys
            $0.backend = .axbridgePersistent
        }
    }

    /// `element`, with each empty web view in it given the first unused page in a frame within half a point of its own.
    private func graft(_ element: ScreenElement, pages: inout [IdbWebPage], screen: ScreenRect) throws
        -> ScreenElement {
        var element = element
        guard Self.isEmptyWebView(element) else {
            element.children = try element.children.map { try graft($0, pages: &pages, screen: screen) }
            return element
        }
        guard let index = pages.firstIndex(where: { IdbWebPages.near($0.frame, element.node.frame) }) else {
            return element
        }
        let page = pages.remove(at: index)
        let pid = try webKitPid(in: element.node.frame, screen: screen)
        element.children = page.elements.map { IdbTranslation.translate(IdbWebPages.asXCUITestReads($0, pid: pid)) }
        return element
    }

    /// The process that serves the page in `frame`. The bridge read names the app's process on every element of a
    /// page, where a point read names WebKit's, so a point read inside the web view is asked; nil when it finds no web
    /// element there, or the web view is off the screen.
    private func webKitPid(in frame: ScreenRect, screen: ScreenRect) throws -> Int32? {
        let left = max(frame.x, screen.x)
        let top = max(frame.y, screen.y)
        let right = min(frame.x + frame.w, screen.x + screen.w)
        let bottom = min(frame.y + frame.h, screen.y + screen.h)
        guard right > left, bottom > top else { return nil }
        let point = ScreenPoint(x: (left + right) / 2, y: (top + bottom) / 2)
        guard let element = try pointRead(point, step: "read")?.header.elements.first,
              element.traits?.contains(IdbWebPages.webContent) == true else { return nil }
        return element.pid
    }

    /// A web view that the XCUITest-style read gave nothing under: the one that holds the page.
    private static func isEmptyWebView(_ element: ScreenElement) -> Bool {
        element.node.elementType == 58 && element.children.isEmpty
    }

    /// The frames of the empty web views in `element`, in the tree's order.
    private static func emptyWebViews(in element: ScreenElement) -> [ScreenRect] {
        isEmptyWebView(element) ? [element.node.frame] : element.children.flatMap(emptyWebViews)
    }
}

/// A page in the bridge read: the frame of the web view that holds it, and the elements under that web view.
struct IdbWebPage {
    let frame: ScreenRect
    let elements: [IdbElement]
}

/// Pages in a bridge read, and its page elements as the XCUITest-style read gives them.
enum IdbWebPages {
    static let webContent = "WebContent"

    /// The pages of a bridge read, each under the web view whose frame is one of `holders`, the XCUITest-style read's
    /// empty web views. A page is the elements with the trait `WebContent`. The bridge read names its web views by
    /// their classes, so the one that holds a page is found by its frame: the nearest above the page's top element.
    static func pages(bridgeJSON json: String, holders: [ScreenRect]) throws -> [IdbWebPage] {
        guard let reply = try? JSONDecoder().decode(IdbBridgeReply.self, from: Data(json.utf8)),
              let root = reply.elements.first else {
            throw BackendError(kind: .failed, step: "read", message: "idb's bridge read is not the accessibility JSON "
                + "xcd reads")
        }
        let tree = IdbTree(root: root)
        let elements = tree.elements
        var found: [Int] = []
        for index in elements.indices where isWeb(elements[index]) {
            guard let parent = tree.parents[index], !isWeb(elements[parent]) else { continue }
            var holder: Int? = parent
            while let above = holder, !holders.contains(where: { near($0, frame(elements[above])) }) {
                holder = tree.parents[above]
            }
            if let holder, !found.contains(holder) { found.append(holder) }
        }
        return found.map { IdbWebPage(frame: frame(elements[$0]), elements: elements[$0].children ?? []) }
    }

    /// `element` and everything under it as the XCUITest-style read gives a page's elements: a text field named
    /// `TextField` (the bridge names it by its class) and a link's own text `StaticText`, with the process `pid` when
    /// it is known.
    static func asXCUITestReads(_ element: IdbElement, pid: Int32?, inLink: Bool = false) -> IdbElement {
        var read = element
        let traits = element.traits ?? []
        if traits.contains(webContent) {
            if traits.contains("TextEntry") {
                read.type = "TextField"
            } else if inLink && traits.contains("StaticText") {
                read.type = "StaticText"
            }
            read.pid = pid ?? element.pid
        }
        read.children = element.children?.map { asXCUITestReads($0, pid: pid, inLink: element.type == "Link") }
        return read
    }

    static func near(_ one: ScreenRect, _ other: ScreenRect) -> Bool {
        [one.x - other.x, one.y - other.y, one.w - other.w, one.h - other.h].allSatisfy { abs($0) <= 0.5 }
    }

    private static func isWeb(_ element: IdbElement) -> Bool { element.traits?.contains(webContent) == true }

    private static func frame(_ element: IdbElement) -> ScreenRect {
        let frame = element.frame ?? IdbElement.Frame(x: 0, y: 0, width: 0, height: 0)
        return ScreenRect(x: frame.x, y: frame.y, w: frame.width, h: frame.height)
    }
}

/// The bridge read's reply, as far as the page needs it.
private struct IdbBridgeReply: Decodable {
    var elements: [IdbElement]
}
