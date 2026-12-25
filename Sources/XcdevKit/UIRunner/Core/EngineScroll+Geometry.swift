import Foundation

/// A stretch of one axis of the screen, from `start` up to, not including, `end`.
struct ScrollSpan: Equatable {
    var start: Double
    var end: Double

    var length: Double { max(0, end - start) }
    var middle: Double { (start + end) / 2 }

    func contains(_ value: Double) -> Bool { value >= start && value < end }

    func overlaps(_ other: ScrollSpan) -> Bool { other.start < end && other.end > start }

    /// The part of it inside `other`; empty when they don't overlap.
    func clipped(to other: ScrollSpan) -> ScrollSpan {
        let start = max(self.start, other.start)
        return ScrollSpan(start: start, end: max(start, min(end, other.end)))
    }
}

extension ScreenRect {
    /// Its extent along the vertical axis, or along the horizontal one.
    func span(vertical: Bool) -> ScrollSpan {
        vertical ? ScrollSpan(start: y, end: y + h) : ScrollSpan(start: x, end: x + w)
    }

    /// The same rectangle with its extent along that axis replaced.
    func with(_ span: ScrollSpan, vertical: Bool) -> ScreenRect {
        vertical ? ScreenRect(x: x, y: span.start, w: w, h: span.length)
            : ScreenRect(x: span.start, y: y, w: span.length, h: h)
    }

    /// The part of it inside `other`.
    func clipped(to other: ScreenRect) -> ScreenRect {
        with(span(vertical: true).clipped(to: other.span(vertical: true)), vertical: true)
            .with(span(vertical: false).clipped(to: other.span(vertical: false)), vertical: false)
    }

    /// Whether `other` lies wholly inside it, give or take half a point: the tree's frames carry float noise, such as
    /// a list that ends at 874.0000000000002 on an 874 pt screen.
    func holds(_ other: ScreenRect) -> Bool {
        let slack = 0.5
        return x - slack <= other.x && y - slack <= other.y && x + w + slack >= other.x + other.w
            && y + h + slack >= other.y + other.h
    }
}

extension ScrollDirection {
    /// Whether the list it scrolls moves up and down.
    var vertical: Bool { self == .down || self == .up }
    /// Whether the element lies towards larger coordinates: below, or to the right.
    var forward: Bool { self == .down || self == .right }
}

/// The list a scroll-to drags, the part of it a person can see and a tap reaches, and the way it scrolls.
struct ScrollPlace {
    var area: Int
    var visible: ScreenRect
    var direction: ScrollDirection

    var span: ScrollSpan { visible.span(vertical: direction.vertical) }

    /// How far past the edge of the visible part the direction leads to an element's centre lies: 0 or more when a
    /// drag must still bring it in, below 0 when it is within the visible part's span, and nil when it lies past the
    /// other edge, which the direction leads away from.
    func past(_ frame: ScreenRect) -> Double? {
        let centre = direction.vertical ? frame.midY : frame.midX
        let behind = direction.forward ? centre < span.start : centre >= span.end
        return behind ? nil : direction.forward ? centre - span.end : span.start - centre
    }

    /// The share of the visible part's length, or, when `aim` says how far past the edge the element's centre is,
    /// what brings it `scrollMargin` inside if that is shorter; plus the slop. Never so long that its ends leave the
    /// visible part.
    func dragLength(aim: Double?) -> Double {
        let full = span.length * RunnerEngine.scrollDragShare
        let wanted = min(full, aim.map { $0 + RunnerEngine.scrollMargin } ?? full) + RunnerEngine.scrollSlop
        return max(0, min(wanted, span.length - 2))
    }

    /// Where a drag of `length` starts and ends: centred on the visible part's middle, with the finger moving
    /// against the direction, so the content moves towards the element.
    func dragEnds(_ length: Double) -> (from: ScreenPoint, to: ScreenPoint) {
        let half = (direction.forward ? length : -length) / 2
        func point(_ along: Double) -> ScreenPoint {
            direction.vertical ? ScreenPoint(x: visible.midX, y: along) : ScreenPoint(x: along, y: visible.midY)
        }
        return (point(span.middle + half), point(span.middle - half))
    }
}

extension RunnerEngine {
    static let scrollRoles: Set<String> = ["scrollView", "table", "collectionView"]
    static let barRoles: Set<String> = ["tabBar", "toolbar", "navigationBar"]

    /// The list `nodes[area]` and its visible part.
    func scrollPlace(of area: Int, _ direction: ScrollDirection, in scene: Scene) -> ScrollPlace {
        let vertical = direction.vertical
        var visible = scene.nodes[area].frame.clipped(to: scene.screen)
        if let bar = scrollBar(of: area, vertical: vertical, in: scene) {
            visible = visible.with(visible.span(vertical: vertical).clipped(to: bar.span(vertical: vertical)),
                                   vertical: vertical)
        }
        for bar in bars(around: scene.nodes[area].frame, in: scene) {
            visible = Self.uncovered(visible, by: scene.nodes[bar])
        }
        if let keyboard = keyboardArea(in: scene) { visible = Self.cut(visible, by: keyboard) }
        return ScrollPlace(area: area, visible: visible, direction: direction)
    }

    /// The last listed scroll area whose frame holds `point`. The tree lists an element after the one that holds it,
    /// and one in front after one behind, so that is the innermost of nested areas and the front one of overlapping
    /// areas, such as a sheet's list over the list behind it.
    func scrollArea(at point: ScreenPoint, in scene: Scene) -> Int? {
        scene.nodes.indices.last { index in
            Self.scrollRoles.contains(scene.nodes[index].role)
                && scene.nodes[index].frame.contains(x: point.x, y: point.y)
        }
    }

    /// The frame of the area's own scroll bar along the axis: its first child labelled as iOS labels one. iOS sizes
    /// it to the part between the status bar or navigation bar and the tab bar.
    func scrollBar(of area: Int, vertical: Bool, in scene: Scene) -> ScreenRect? {
        let label = vertical ? "Vertical scroll bar" : "Horizontal scroll bar"
        return scene.nodes.first { $0.parent == area && $0.label.hasPrefix(label) }?.frame
    }

    /// The tab bars, toolbars and navigation bars a tap could hit instead of what lies under them: those nothing
    /// covers, leaving out any whose frame holds the whole of `frame`, as the empty full-screen toolbar of every
    /// NavigationStack screen holds its list.
    func bars(around frame: ScreenRect, in scene: Scene) -> [Int] {
        let covered = scene.cover?.covered ?? []
        return scene.nodes.indices.filter { index in
            let node = scene.nodes[index]
            return Self.barRoles.contains(node.role) && !covered.contains(index) && !node.frame.isEmpty
                && !node.frame.holds(frame)
        }
    }

    /// `rect` less the strip `bar` covers, and, under a navigation bar, less everything above the bar's top: that is
    /// the status bar, which has no element.
    static func uncovered(_ rect: ScreenRect, by bar: FlatNode) -> ScreenRect {
        var rect = rect
        let across = rect.span(vertical: false)
        if bar.role == "navigationBar", bar.frame.span(vertical: false).overlaps(across), rect.y < bar.frame.y {
            let down = rect.span(vertical: true)
            rect = rect.with(ScrollSpan(start: min(bar.frame.y, down.end), end: down.end), vertical: true)
        }
        return cut(rect, by: bar.frame)
    }

    /// `rect` less the strip `cover` lies across, keeping the longer piece when the strip cuts through its middle.
    /// A strip runs across the screen unless it spans `rect`'s whole height and not its width.
    static func cut(_ rect: ScreenRect, by cover: ScreenRect) -> ScreenRect {
        let across = cover.span(vertical: false), down = cover.span(vertical: true)
        guard across.overlaps(rect.span(vertical: false)), down.overlaps(rect.span(vertical: true)) else { return rect }
        let tall = down.start <= rect.y && down.end >= rect.y + rect.h
        let wide = across.start <= rect.x && across.end >= rect.x + rect.w
        let vertical = wide || !tall
        let span = rect.span(vertical: vertical), strip = cover.span(vertical: vertical)
        let before = ScrollSpan(start: span.start, end: max(span.start, strip.start))
        let after = ScrollSpan(start: min(span.end, strip.end), end: span.end)
        return rect.with(before.length >= after.length ? before : after, vertical: vertical)
    }

    /// The stop rule. A match inside the list stops the scroll when its centre is in the list's visible part; one
    /// outside it, when it is on screen and under no bar but its own. Either way, nothing a tap would hit first may
    /// cover it.
    func scrollReached(_ index: Int, _ place: ScrollPlace?, in scene: Scene) -> Bool {
        let node = scene.nodes[index]
        guard !node.frame.isEmpty, coveredBy(index, in: scene) == nil else { return false }
        if let place, TreeBuilder.isInside(index, place.area, in: scene.nodes) {
            return place.visible.contains(x: node.frame.midX, y: node.frame.midY)
        }
        guard TreeBuilder.isOnScreen(node, screen: scene.screen) else { return false }
        let around = place.map { scene.nodes[$0.area].frame } ?? scene.screen
        return !bars(around: around, in: scene).contains { bar in
            !TreeBuilder.isInside(index, bar, in: scene.nodes)
                && scene.nodes[bar].frame.contains(x: node.frame.midX, y: node.frame.midY)
        }
    }

    /// The elements inside `nodes[area]`, in order: those after it that lie deeper, up to the first that does not.
    static func descendants(of area: Int, in nodes: [FlatNode]) -> [FlatNode] {
        let depth = nodes[area].depth
        let end = nodes[(area + 1)...].firstIndex { $0.depth <= depth } ?? nodes.endIndex
        return Array(nodes[(area + 1)..<end])
    }

    /// Whether two reads of a list's elements agree: the same elements in the same order, each frame within the
    /// tolerance.
    static func sameElements(_ first: [FlatNode], _ second: [FlatNode]) -> Bool {
        first.count == second.count && zip(first, second).allSatisfy { one, other in
            one.role == other.role && one.identifier == other.identifier && one.label == other.label
                && one.value == other.value && one.depth == other.depth && close(one.frame, other.frame)
        }
    }

    static func close(_ one: ScreenRect, _ other: ScreenRect) -> Bool {
        [one.x - other.x, one.y - other.y, one.w - other.w, one.h - other.h].allSatisfy {
            abs($0) <= scrollEndTolerance
        }
    }
}
