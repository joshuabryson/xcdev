import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `scroll-to` through the engine, on lists that build only the rows near their frame and move by each drag.
@Suite struct EngineScrollTests {
    static let screen = EngineActionsTests.screen

    /// The Lists tab's bars as probe 3 read them on an iPhone 18 Pro: the navigation bar with its large title, the
    /// empty full-screen toolbar every NavigationStack screen holds, and the tab bar.
    static let navigationBar = EngineActionsTests.node(21, id: "Lists", ScreenRect(x: 0, y: 62, w: 402, h: 106))
    static let toolbar = EngineActionsTests.node(24, id: "Toolbar", label: "Toolbar", screen,
                                                 [EngineActionsTests.node(1, screen)])
    static let tabBar = EngineActionsTests.node(22, label: "Tab Bar", ScreenRect(x: 0, y: 791, w: 402, h: 83))
    static let bars = [navigationBar, toolbar, tabBar]
    /// The part of `bigList` a person sees: its scroll bar's span, from the list's top to the tab bar's.
    static let band = 220.0..<791.0
    static let bandLength = 571.0

    static func items(_ count: Int, _ word: String = "Item") -> [String] { (1...count).map { "\(word) \($0)" } }

    /// SampleApp's `bigList` as probe 3 found it: 200 rows of 52 pt in a collection view from y 220 to the screen's
    /// bottom, under the Lists tab's bars, with a scroll bar from 220 to the tab bar's top.
    static func bigList(offset: Double = 0, rows: [String] = items(200), sizes: [Int: Double] = [:],
                        builtPast: Int = 0, scrollBar: ClosedRange<Double>? = 220...791, slop: Double = 20,
                        stillDrags: Set<Int> = [], extra: [SnapshotNode] = bars,
                        frame: ScreenRect = ScreenRect(x: 0, y: 220, w: 402, h: 654)) -> FakeScrollList {
        FakeScrollList(labels: rows, rowSize: 52, frame: frame,
                       identifier: "bigList", offset: offset, sizes: sizes, builtPast: builtPast,
                       scrollBarSpan: scrollBar, slop: slop, stillDrags: stillDrags, extra: extra)
    }

    /// SampleApp's `carousel`: 30 cards of 140 pt in a scroll view from y 0 to 220 that builds every card. The cards
    /// sit below the navigation bar, which covers the frame from 62 to 168.
    static func carousel(extra: [SnapshotNode] = [],
                         frame: ScreenRect = ScreenRect(x: 0, y: 0, w: 402, h: 220)) -> FakeScrollList {
        FakeScrollList(labels: items(30, "Card"), rowSize: 140, frame: frame,
                       axis: .horizontal, elementType: 46, identifier: "carousel", builtPast: 30,
                       scrollBarSpan: 0...402, crossSpan: 176...212, extra: extra)
    }

    /// The Sample tab's Form: 40 rows from the screen's top, under the status bar, with no navigation bar; its scroll
    /// bar spans 62 to the tab bar's top.
    static func form(offset: Double = 0) -> FakeScrollList {
        FakeScrollList(labels: items(40, "Row"), rowSize: 52, frame: screen, identifier: "form", offset: offset,
                       scrollBarSpan: 62...791, extra: [tabBar])
    }

    func make(_ lists: FakeScrollList...) -> (RunnerEngine, FakeDevice) {
        let device = FakeDevice(app: nil, system: RunnerEngineTests.home)
        FakeScrollList.attach(lists, to: device)
        return (RunnerEngine(device: device), device)
    }

    func request(_ target: TargetSpec, _ direction: ScrollDirection = .down, within: TargetSpec? = nil,
                 index: Int? = nil, timeout: Double = 30) -> ScrollRequest {
        let scope = ActionScope(bundleId: EngineActionsTests.bundle, system: false, timeout: timeout, tree: false)
        let list = within.map { ElementQuery(target: $0, role: nil, index: nil) }
        return ScrollRequest(scope: scope, target: ElementQuery(target: target, role: nil, index: index),
                             direction: direction, within: list)
    }

    static func length(_ drag: FakeDevice.Drag) -> Double {
        hypot(drag.to.x - drag.from.x, drag.to.y - drag.from.y)
    }

    /// The centre of the element a scroll-to ended on.
    static func centre(_ result: ActionResult) throws -> ScreenPoint {
        let frame = try #require(result.element?.frame)
        return ScreenPoint(x: frame.midX, y: frame.midY)
    }

    @Test func anElementAlreadyOnScreenNeedsNoDrag() throws {
        let (engine, device) = make(Self.bigList())
        let result = try engine.scrollTo(request(.label("Item 2"))).get()
        #expect(result.element?.label == "Item 2" && result.drags == 0)
        #expect(result.x == 201 && result.y == 298)
        #expect(device.drags.isEmpty)
    }

    @Test func aRowFarDownIsReachedAndEndsInsideTheBand() throws {
        let (engine, device) = make(Self.bigList())
        let result = try engine.scrollTo(request(.label("Item 150"))).get()
        #expect(result.element?.label == "Item 150")
        let centre = try Self.centre(result)
        #expect(Self.band.contains(centre.y))
        #expect(result.drags == device.drags.count && device.drags.count > 10)
        for drag in device.drags {
            let length = Self.length(drag)
            #expect(drag.stops)
            #expect(Self.band.contains(drag.from.y) && Self.band.contains(drag.to.y), "\(drag)")
            #expect((0.0..<402.0).contains(drag.from.x) && drag.from.x == drag.to.x, "\(drag)")
            #expect(length <= 0.6 * Self.bandLength + 20 + 1e-9, "\(drag)")
            #expect(abs(drag.duration - max(0.3, (length - 30) / 1200)) < 1e-9, "\(drag)")
        }
    }

    /// A drag longer than the band of `bigList` allows: the Form's 729 pt make 457 pt drags, which keep to the speed
    /// limit and so take longer than the shortest drag.
    @Test func aLongDragKeepsToTheSpeedLimit() throws {
        let (engine, device) = make(Self.form())
        _ = try engine.scrollTo(request(.label("Row 40"))).get()
        let first = try #require(device.drags.first)
        #expect(abs(Self.length(first) - (0.6 * 729 + 20)) < 1e-9)
        #expect(abs(first.duration - (0.6 * 729 + 20 - 30) / 1200) < 1e-9 && first.duration > 0.3)
    }

    /// The fixture holds the empty full-screen toolbar of a NavigationStack screen.
    @Test func aFullScreenToolbarIsSetAside() throws {
        let (engine, _) = make(Self.bigList())
        let result = try engine.scrollTo(request(.label("Item 30"))).get()
        let centre = try Self.centre(result)
        #expect(result.element?.label == "Item 30" && Self.band.contains(centre.y))
    }

    /// iOS 27.3 read `bigList` ending at 874.0000000000002 on the 874 pt screen: the toolbar still holds it.
    @Test func aToolbarHoldsAListThatEndsAHairPastIt() throws {
        let frame = ScreenRect(x: 0, y: 220.33333333333331, w: 402, h: 653.666666666667)
        let (engine, _) = make(Self.bigList(frame: frame))
        let result = try engine.scrollTo(request(.label("Item 30"))).get()
        #expect(result.element?.label == "Item 30")
    }

    /// iOS 27.3 read the carousel 402.00000000000006 wide after two drags: the toolbar still holds it.
    @Test func aToolbarHoldsACarouselAHairWiderThanIt() throws {
        let frame = ScreenRect(x: 0, y: 0, w: 402.00000000000006, h: 220)
        let (engine, _) = make(Self.carousel(extra: Self.bars, frame: frame))
        let result = try engine.scrollTo(request(.label("Card 25"), .right, within: .id("carousel"))).get()
        #expect(result.element?.label == "Card 25")
    }

    /// `Row 5`'s centre at y 19 is under the status bar: on the Form's frame, but above its scroll bar.
    @Test func theScrollBarSetsTheVisiblePartOfAForm() throws {
        let list = Self.form(offset: 277)
        #expect(list.rowFrame(4).midY == 19)
        let (engine, device) = make(list)
        let result = try engine.scrollTo(request(.label("Row 5"), .up)).get()
        #expect(device.drags.count == 1 && result.drags == 1)
        let centre = try Self.centre(result)
        #expect((62.0..<791.0).contains(centre.y))
    }

    @Test func withoutAScrollBarTheFrameLessTheBarsIsVisible() throws {
        let (engine, _) = make(Self.bigList(scrollBar: nil))
        let centre = try Self.centre(try engine.scrollTo(request(.label("Item 20"))).get())
        #expect(centre.y < 791 && centre.y > 168)
    }

    @Test func dragsStartInTheVisiblePartNotTheFramesMiddleOfACarousel() throws {
        let (engine, device) = make(Self.carousel(extra: Self.bars))
        let result = try engine.scrollTo(request(.label("Card 25"), .right, within: .id("carousel"))).get()
        #expect(result.element?.label == "Card 25" && !device.drags.isEmpty)
        for drag in device.drags {
            #expect((168.0..<220.0).contains(drag.from.y) && drag.from.y == drag.to.y, "\(drag)")
        }
    }

    @Test func eachDragAddsTheSlop() throws {
        let (engine, device) = make(Self.bigList(slop: 20))
        let result = try engine.scrollTo(request(.label("Item 20"))).get()
        let first = try #require(device.drags.first)
        #expect(abs(Self.length(first) - (0.6 * Self.bandLength + 20)) < 1e-9)
        let centre = try Self.centre(result)
        #expect(Self.band.upperBound - centre.y >= RunnerEngine.scrollMargin - 10)
    }

    /// The first drag builds `Item 20` with its centre at 891.4. The last is just long enough to bring that centre
    /// `scrollMargin` inside the band's edge, plus the slop, which this list's drags lose exactly.
    @Test func theLastDragBringsTheCentreTheMarginInside() throws {
        let (engine, device) = make(Self.bigList())
        let result = try engine.scrollTo(request(.label("Item 20"))).get()
        let last = try #require(device.drags.last)
        #expect(device.drags.count == 2 && abs(Self.length(last) - (891.4 - 791 + 20 + 20)) < 1e-9)
        let centre = try Self.centre(result)
        #expect(abs(centre.y - (Self.band.upperBound - RunnerEngine.scrollMargin)) < 1e-9)
    }
}
