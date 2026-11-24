import Foundation

/// A system alert puts SpringBoard in front, and its read holds the alert with each button twice. The app behind it
/// cannot be read.
extension SimulatorDriver {
    static let alertType = 7
    static let buttonType = 9
    /// How far apart, in points, two buttons' frames may be and still be the same button.
    static let sameFrame = 0.5

    /// The alert in the read `appState` made, with each button once; nil unless SpringBoard is in front with an alert.
    func systemAlert() -> SnapshotNode? {
        guard let read = current, read.frontIsSystem, let alert = Self.alert(in: read.root) else { return nil }
        var kept: [SnapshotNode] = []
        return Self.eachButtonOnce([alert.snapshot], kept: &kept).first
    }

    /// Whether SpringBoard is in front with an alert.
    static func isAlert(_ read: ScreenRead) -> Bool {
        read.frontIsSystem && alert(in: read.root) != nil
    }

    /// The first alert in `element`, depth first.
    static func alert(in element: ScreenElement) -> ScreenElement? {
        if element.node.elementType == alertType { return element }
        for child in element.children {
            if let found = alert(in: child) { return found }
        }
        return nil
    }

    /// `nodes`, without any button that has the label and frame of a button before it. What was under a button left
    /// out takes its place.
    private static func eachButtonOnce(_ nodes: [SnapshotNode], kept: inout [SnapshotNode]) -> [SnapshotNode] {
        var result: [SnapshotNode] = []
        for var node in nodes {
            if node.elementType == buttonType {
                if kept.contains(where: { sameButton($0, node) }) {
                    result += eachButtonOnce(node.children, kept: &kept)
                    continue
                }
                kept.append(node)
            }
            node.children = eachButtonOnce(node.children, kept: &kept)
            result.append(node)
        }
        return result
    }

    private static func sameButton(_ one: SnapshotNode, _ other: SnapshotNode) -> Bool {
        let (mine, theirs) = (one.frame, other.frame)
        let gaps = [mine.x - theirs.x, mine.y - theirs.y, mine.w - theirs.w, mine.h - theirs.h]
        return one.label == other.label && gaps.allSatisfy { abs($0) <= sameFrame }
    }
}
