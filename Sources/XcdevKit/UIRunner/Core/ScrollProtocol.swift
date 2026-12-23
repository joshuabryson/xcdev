import Foundation

/// Where the element a scroll-to looks for is: `down` towards the end of a list, `up` back towards its top, `right`
/// towards the end of a carousel, `left` back. Unlike a swipe's word, it is not the way the finger moves.
public enum ScrollDirection: String, Codable, Sendable, CaseIterable {
    case down, up, right, left
}

/// A scroll-to: drag a list until the target's element is where a tap would land.
public struct ScrollRequest: Codable, Sendable, Equatable {
    public var scope: ActionScope
    public var target: ElementQuery
    public var direction: ScrollDirection
    /// The list to drag, or any element inside it; nil drags the list under the middle of the screen.
    public var within: ElementQuery?

    public init(scope: ActionScope, target: ElementQuery, direction: ScrollDirection, within: ElementQuery?) {
        self.scope = scope
        self.target = target
        self.direction = direction
        self.within = within
    }
}

/// Why a scroll-to stopped without its element, and after how many drags.
public struct ScrollStop: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// Two drags in a row moved nothing: the list ended in that direction.
        case ended
        /// The first two drags moved nothing.
        case stuck
        /// No list is where the drags would start.
        case noList
        /// The element is in the tree, on the side of the list the direction leads away from.
        case otherSide
        /// The time ran out before the list ended.
        case timedOut
    }

    public var kind: Kind
    public var drags: Int

    public init(kind: Kind, drags: Int) {
        self.kind = kind
        self.drags = drags
    }
}
