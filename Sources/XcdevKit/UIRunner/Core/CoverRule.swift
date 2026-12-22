import Foundation

/// Which app elements an overlay sits over. A sheet, dialog or popover puts a `PopoverDismissRegion` in the tree, and
/// the app's own alert is an `alert` element; the elements listed before the last such marker are beneath it, and a
/// tap on them would land on the overlay. Only app elements are marked: the keyboard and the system's own are not.
public enum CoverRule {
    /// The identifier of the view UIKit puts behind a sheet, dialog or popover.
    public static let dismissRegion = "PopoverDismissRegion"
    /// The cover clause for a sheet, dialog or popover.
    public static let sheetClause = "behind a sheet, dialog or popover"

    /// The cover clause for the app's own alert; `label` is the alert's.
    public static func alertClause(_ label: String) -> String {
        label.isEmpty ? "behind the app's alert" : "behind the app's alert \"\(label)\""
    }

    public struct Cover: Equatable, Sendable {
        /// Index of the last marker.
        public let marker: Int
        /// Indices of the elements beneath it.
        public let covered: Set<Int>
    }

    static func isMarker(_ node: FlatNode) -> Bool {
        node.source == .app && (node.identifier == dismissRegion || node.role == "alert")
    }

    /// The cover on screen; nil when the tree has no marker.
    public static func cover(in nodes: [FlatNode], screen: ScreenRect) -> Cover? {
        guard let marker = nodes.lastIndex(where: isMarker) else { return nil }
        let keyboard = TreeBuilder.keyboardContainer(in: nodes, screen: screen)
        let covered = (0..<marker).filter { index in
            let node = nodes[index]
            guard node.source == .app, !isMarker(node), !TreeBuilder.isInside(marker, index, in: nodes) else {
                return false
            }
            if node.inKeyboard || node.role == "keyboard" || node.role == "key" { return false }
            if let keyboard, TreeBuilder.isInside(index, keyboard, in: nodes) { return false }
            return true
        }
        return Cover(marker: marker, covered: Set(covered))
    }

    /// What covers: the last marker's alert, or a sheet, dialog or popover.
    public static func clause(_ cover: Cover, in nodes: [FlatNode]) -> String {
        let marker = nodes[cover.marker]
        return marker.role == "alert" ? alertClause(marker.label) : sheetClause
    }
}
