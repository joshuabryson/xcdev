import Foundation

extension AXReader {
    /// The tree below `root`, with the pages of its web views joined in. A web view's page is another process's, so its
    /// own tree has no children; `remote` names the root of the page at the view's frame, and that root itself becomes
    /// the view's only child. Every node of it reads as grafted. A `remote` naming nothing leaves the view as it is.
    func read(_ root: any AXElementHandle, attributes: [Int],
              remote: (ScreenRect) -> (any AXElementHandle)?) throws -> SnapshotNode {
        try readTree(root, attributes: attributes, grafted: false, remote: remote)
    }

    /// The page to join under `node`: nil unless it is a web view the page can be found for.
    func webRoot(for node: SnapshotNode, remote: (ScreenRect) -> (any AXElementHandle)?) -> (any AXElementHandle)? {
        node.elementType == AXAttributes.webView ? remote(node.frame) : nil
    }
}
