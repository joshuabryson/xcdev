import Foundation

/// A system alert, put together as the XCUITest runner reports it: one node of type alert over its parts.
enum SystemOverlay {
    private static let alert = 7
    private static let other = 1
    private static let gridStep = 50.0

    // MARK: - From hit tests

    /// The alert over the app, found by hit tests; nil when the app (or its web content) is what the screen shows.
    /// `hit` takes interface points. It tests the centre first: an answer from another process says something is over
    /// the app, and a grid of points over `screen` then collects what that process shows.
    static func collect(appPid: Int32, contentPids: Set<Int32>, screen: ScreenRect,
                        hit: (Double, Double) -> AXHit?) -> SnapshotNode? {
        guard let centre = hit(screen.midX, screen.midY),
              centre.pid != appPid, !contentPids.contains(centre.pid) else { return nil }
        var found: [AXHit] = []
        for (x, y) in [(screen.midX, screen.midY)] + gridPoints(over: screen) {
            // An extension's frames are relative to its own window; a frame that misses its point is one of those.
            guard let answer = hit(x, y), answer.pid == centre.pid, answer.frame.contains(x: x, y: y),
                  !found.contains(where: { sameElement($0, answer) }) else { continue }
            found.append(answer)
        }
        return overlay(of: found)
    }

    /// The centres of the cells of a 50 pt grid over `screen`.
    private static func gridPoints(over screen: ScreenRect) -> [(Double, Double)] {
        let columns = stride(from: screen.x + gridStep / 2, to: screen.x + screen.w, by: gridStep)
        let rows = stride(from: screen.y + gridStep / 2, to: screen.y + screen.h, by: gridStep)
        return rows.flatMap { y in columns.map { x in (x, y) } }
    }

    private static func sameElement(_ first: AXHit, _ second: AXHit) -> Bool {
        first.elementType == second.elementType && first.identifier == second.identifier
            && first.label == second.label && first.frame == second.frame
    }

    /// One alert framed as the union of the hits' frames, with the hits as children in reading order.
    private static func overlay(of hits: [AXHit]) -> SnapshotNode? {
        guard let first = hits.first else { return nil }
        let minX = hits.map(\.frame.x).min() ?? first.frame.x
        let minY = hits.map(\.frame.y).min() ?? first.frame.y
        let maxX = hits.map { $0.frame.x + $0.frame.w }.max() ?? 0
        let maxY = hits.map { $0.frame.y + $0.frame.h }.max() ?? 0
        let ordered = hits.sorted { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }
        return node(type: alert, identifier: "", label: "", frame: ScreenRect(x: minX, y: minY, w: maxX - minX,
                                                                              h: maxY - minY),
                    children: ordered.map {
                        node(type: $0.elementType, identifier: $0.identifier, label: $0.label, frame: $0.frame)
                    })
    }

    /// A node of the alert. None has keyboard focus; saying so keeps the engine from pasting into an alert.
    private static func node(type: Int, identifier: String, label: String, frame: ScreenRect,
                             children: [SnapshotNode] = []) -> SnapshotNode {
        SnapshotNode(elementType: type, identifier: identifier, label: label, value: nil, placeholder: nil,
                     frame: frame, enabled: true, selected: false, children: children, focused: false)
    }

    // MARK: - From SpringBoard's tree

    /// The alert in SpringBoard's own tree: its first node of type alert, with the content of an extension joined in.
    /// A childless node of type other inside it stands for the extension's window; `resolve` names that window's
    /// content for the node's frame, and nil leaves the node as it is. Nil when the tree holds no alert.
    static func fromSpringBoard(_ tree: SnapshotNode, resolve: (ScreenRect) -> SnapshotNode?) -> SnapshotNode? {
        guard let found = firstAlert(in: tree) else { return nil }
        return filled(found, resolve: resolve)
    }

    private static func firstAlert(in node: SnapshotNode) -> SnapshotNode? {
        if node.elementType == alert { return node }
        for child in node.children {
            if let found = firstAlert(in: child) { return found }
        }
        return nil
    }

    private static func filled(_ node: SnapshotNode, resolve: (ScreenRect) -> SnapshotNode?) -> SnapshotNode {
        var node = node
        if node.children.isEmpty, node.elementType == other, let content = resolve(node.frame) {
            node.children = [content]
        } else {
            node.children = node.children.map { filled($0, resolve: resolve) }
        }
        return node
    }
}
