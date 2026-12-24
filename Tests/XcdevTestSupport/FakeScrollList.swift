import Foundation
import XcdevKit

/// A list for engine tests that behaves as a SwiftUI `List` does on a simulator: it builds only the rows that cross
/// its frame (and `builtPast` more past each edge), and a stopping drag moves its content by the drag's length less
/// the pan's slop, with no momentum. A plain drag moves it twice its length, as a flick would.
public final class FakeScrollList {
    public enum Axis: Sendable {
        case vertical, horizontal
    }

    public let labels: [String]
    public let frame: ScreenRect
    public let axis: Axis
    public let identifier: String
    /// How far the content is scrolled from its start, in points along the axis.
    public private(set) var offset: Double
    /// How far each drag that started on the list moved its content, in order.
    public private(set) var moves: [Double] = []
    /// Runs after each drag the device makes while the list is attached, with the drag's number from 1, once the
    /// list has moved.
    public var onDrag: ((Int, FakeDevice) -> Void)?
    /// The element types of particular rows, by index from 0, such as 46 for a row that scrolls on its own; the
    /// rest are cells.
    public var rowTypes: [Int: Int] = [:]
    /// Wraps the list's snapshot in the nodes that hold it in the app's tree, as a sheet holds its list; nil puts the
    /// list in the app's view as it is.
    public var holder: ((SnapshotNode) -> SnapshotNode)?
    /// A stopping drag shorter than this, in points, moves nothing: its finger rests still at touchdown, and a control
    /// under it can keep the touch. 0 lets every drag move the list.
    public var stillBelow: Double = 0

    let sizes: [Double]
    /// Where each row starts in the content, from the first row's start.
    let starts: [Double]
    let elementType: Int
    let builtPast: Int
    let scrollBarSpan: ClosedRange<Double>?
    let crossSpan: ClosedRange<Double>
    let slop: Double
    let stillDrags: Set<Int>
    let extra: [SnapshotNode]

    /// The seconds a stopping drag's slow finish adds: three 10 pt moves 50 ms apart.
    static let finishSeconds = 0.15

    /// - Parameters:
    ///   - frame: the list's frame on the screen.
    ///   - elementType: the list's element type; 32 is a collection view.
    ///   - offset: how far the content starts scrolled.
    ///   - sizes: the sizes of particular rows along the axis, by index from 0; the rest are `rowSize`.
    ///   - builtPast: how many rows past each edge of the frame are in the tree too.
    ///   - scrollBarSpan: the scroll bar child's extent along the axis, which is also where the content rests at
    ///     either end; nil leaves the scroll bar out, and the content rests at the frame's edges.
    ///   - crossSpan: the rows' extent across the axis; nil is the frame's, 16 pt in from each side.
    ///   - slop: how much less than the finger a stopping drag moves the content.
    ///   - stillDrags: the numbers of the drags, from 1, that move nothing.
    ///   - extra: nodes after the list in the app's window, such as bars, a keyboard, or a sheet.
    public init(labels: [String], rowSize: Double, frame: ScreenRect, axis: Axis = .vertical, elementType: Int = 32,
                identifier: String = "", offset: Double = 0, sizes: [Int: Double] = [:], builtPast: Int = 0,
                scrollBarSpan: ClosedRange<Double>? = nil, crossSpan: ClosedRange<Double>? = nil,
                slop: Double = 20, stillDrags: Set<Int> = [], extra: [SnapshotNode] = []) {
        self.labels = labels
        self.frame = frame
        self.axis = axis
        self.identifier = identifier
        self.offset = offset
        let all = labels.indices.map { sizes[$0] ?? rowSize }
        self.sizes = all
        self.starts = all.indices.map { all.prefix($0).reduce(0, +) }
        self.elementType = elementType
        self.builtPast = builtPast
        self.scrollBarSpan = scrollBarSpan
        let inset = axis == .vertical ? (frame.x + 16)...(frame.x + frame.w - 16)
            : (frame.y + 16)...(frame.y + frame.h - 16)
        self.crossSpan = crossSpan ?? inset
        self.slop = slop
        self.stillDrags = stillDrags
        self.extra = extra
    }

    var vertical: Bool { axis == .vertical }
    var frameStart: Double { vertical ? frame.y : frame.x }
    var frameEnd: Double { frameStart + (vertical ? frame.h : frame.w) }
    /// Where the content rests at either end: the scroll bar's span, or the frame's.
    var viewport: ClosedRange<Double> { scrollBarSpan ?? frameStart...frameEnd }
    var contentLength: Double { sizes.reduce(0, +) }

    /// The furthest the content scrolls: its last row then ends where the viewport does.
    public var maxOffset: Double {
        max(0, contentLength - (viewport.upperBound - viewport.lowerBound))
    }

    /// Row `index`'s frame on the screen with the content scrolled by `offset`, or by the list's own.
    public func rowFrame(_ index: Int, at offset: Double? = nil) -> ScreenRect {
        let start = viewport.lowerBound + starts[index] - (offset ?? self.offset)
        let across = crossSpan.upperBound - crossSpan.lowerBound
        return vertical ? ScreenRect(x: crossSpan.lowerBound, y: start, w: across, h: sizes[index])
            : ScreenRect(x: start, y: crossSpan.lowerBound, w: sizes[index], h: across)
    }

    /// The rows in the tree: those that cross the frame, and `builtPast` more past each edge.
    var built: [Int] {
        let crossing = labels.indices.filter { index in
            let start = viewport.lowerBound + starts[index] - offset
            return start < frameEnd && start + sizes[index] > frameStart
        }
        guard let first = crossing.first, let last = crossing.last else { return [] }
        return Array(max(0, first - builtPast)...min(labels.count - 1, last + builtPast))
    }

    /// The scroll bar, labelled as iOS labels it; nil without a span.
    var scrollBar: SnapshotNode? {
        guard let span = scrollBarSpan else { return nil }
        let length = span.upperBound - span.lowerBound
        let pages = max(1, Int((contentLength / length).rounded(.up)))
        let bar = vertical ? ScreenRect(x: frame.x + frame.w - 33, y: span.lowerBound, w: 30, h: length)
            : ScreenRect(x: span.lowerBound, y: frame.y + frame.h - 33, w: length, h: 30)
        return Self.node(1, label: "\(vertical ? "Vertical" : "Horizontal") scroll bar, \(pages) pages", bar)
    }

    /// The list as the device reads it now: its built rows, then its scroll bar, listed twice as iOS lists it.
    public var snapshot: SnapshotNode {
        let rows = built.map { Self.node(rowTypes[$0] ?? 75, label: labels[$0], rowFrame($0)) }
        let bars = scrollBar.map { [$0, $0] } ?? []
        return SnapshotNode(elementType: elementType, identifier: identifier, label: "", value: nil, placeholder: nil,
                            frame: frame, enabled: true, selected: false, children: rows + bars)
    }

    /// Moves the content for a drag that started on the list: the finger moving up or left scrolls towards the end.
    func move(by drag: FakeDevice.Drag, number: Int) {
        let finger = vertical ? drag.to.y - drag.from.y : drag.to.x - drag.from.x
        let still = stillDrags.contains(number) || (drag.stops && abs(finger) < stillBelow)
        let length = still ? 0 : drag.stops ? max(0, abs(finger) - slop) : 2 * abs(finger)
        let next = min(max(offset + (finger < 0 ? length : -length), 0), maxOffset)
        moves.append(abs(next - offset))
        offset = next
    }

    static func node(_ type: Int, label: String = "", _ frame: ScreenRect,
                     _ children: [SnapshotNode] = []) -> SnapshotNode {
        SnapshotNode(elementType: type, identifier: "", label: label, value: nil, placeholder: nil, frame: frame,
                     enabled: true, selected: false, children: children)
    }

    /// The app's tree: the lists, each in its holder, in one view, then every list's extra nodes, in one window the
    /// size of the screen.
    public static func app(_ lists: [FakeScrollList], screen: ScreenRect) -> SnapshotNode {
        let held = lists.map { $0.holder?($0.snapshot) ?? $0.snapshot }
        let window = node(4, screen, [node(1, screen, held)] + lists.flatMap(\.extra))
        return node(2, label: "SampleApp", screen, [window])
    }

    /// Puts the list in the device's app, and moves it after each drag the device makes.
    public func attach(to device: FakeDevice) {
        Self.attach([self], to: device)
    }

    /// Puts `lists` in the device's app (on the system snapshot's screen). Each drag moves the list it starts on, the
    /// last listed when two hold its start, and costs its time on the device's clock, a stopping drag's slow finish
    /// included.
    public static func attach(_ lists: [FakeScrollList], to device: FakeDevice) {
        let screen = device.system.frame
        device.app = app(lists, screen: screen)
        var handled = device.drags.count
        let earlier = device.onGesture
        device.onGesture = { device in
            while handled < device.drags.count {
                let drag = device.drags[handled]
                handled += 1
                device.clock += drag.duration + (drag.stops ? finishSeconds : 0)
                lists.last { $0.frame.contains(x: drag.from.x, y: drag.from.y) }?.move(by: drag, number: handled)
                device.app = app(lists, screen: screen)
                for list in lists { list.onDrag?(handled, device) }
            }
            earlier?(device)
        }
    }
}
