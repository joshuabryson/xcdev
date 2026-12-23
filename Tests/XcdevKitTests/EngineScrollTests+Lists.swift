import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Which list a scroll-to drags, which way, and where its element ends.
extension EngineScrollTests {
    @Test func upScrollsBackTowardsTheTop() throws {
        let list = Self.bigList()
        let (engine, device) = make(Self.bigList(offset: list.maxOffset))
        let result = try engine.scrollTo(request(.label("Item 1"), .up)).get()
        let centre = try Self.centre(result)
        #expect(result.element?.label == "Item 1" && Self.band.contains(centre.y))
        #expect(!device.drags.isEmpty && device.drags.allSatisfy { $0.to.y > $0.from.y })
    }

    @Test func rightScrollsACarousel() throws {
        let (engine, device) = make(Self.carousel(extra: Self.bars))
        let result = try engine.scrollTo(request(.label("Card 25"), .right, within: .id("carousel"))).get()
        let centre = try Self.centre(result)
        #expect(result.element?.label == "Card 25" && (0.0..<402.0).contains(centre.x))
        #expect(!device.drags.isEmpty && device.drags.allSatisfy { $0.to.x < $0.from.x })
    }

    /// The carousel above `bigList`, as on SampleApp's Lists tab: the middle of the screen is in the list.
    @Test func withoutInItDragsTheListUnderTheMiddle() throws {
        let carousel = Self.carousel()
        let list = Self.bigList()
        let (engine, device) = make(carousel, list)
        _ = try engine.scrollTo(request(.label("Item 30"))).get()
        #expect(!device.drags.isEmpty && carousel.moves.isEmpty)
        #expect(device.drags.allSatisfy { list.frame.contains(x: $0.from.x, y: $0.from.y) })
    }

    @Test func inNamesTheListToDrag() throws {
        let carousel = Self.carousel()
        let list = Self.bigList()
        let (engine, device) = make(carousel, list)
        _ = try engine.scrollTo(request(.label("Card 25"), .right, within: .id("carousel"))).get()
        #expect(!device.drags.isEmpty && list.moves.isEmpty)
        #expect(device.drags.allSatisfy { carousel.frame.contains(x: $0.from.x, y: $0.from.y) })
    }

    /// `--in` names a card, and the carousel builds every card: the first drag moves Card 1's middle off the
    /// carousel, which is still the list dragged.
    @Test func anInCardThatScrollsAwayKeepsItsList() throws {
        let carousel = Self.carousel(extra: Self.bars)
        let (engine, device) = make(carousel)
        let result = try engine.scrollTo(request(.label("Card 25"), .right, within: .label("Card 1"))).get()
        #expect(result.element?.label == "Card 25" && result.drags == device.drags.count && device.drags.count > 1)
        let first = carousel.rowFrame(0)
        #expect(!carousel.frame.contains(x: first.midX, y: first.midY))
    }

    /// `--in` names the top row of a list that builds only the rows on its frame: Item 1 leaves the tree at the
    /// first drag, and the list is still the one dragged.
    @Test func anInRowThatLeavesTheTreeKeepsItsList() throws {
        let (engine, device) = make(Self.bigList())
        let result = try engine.scrollTo(request(.label("Item 150"), within: .label("Item 1"))).get()
        #expect(result.element?.label == "Item 150" && result.drags == device.drags.count && device.drags.count > 10)
    }

    /// Item 11 scrolls on its own, as a row of cards does. The first drag brings it under the screen's middle, where
    /// the first look found `bigList`; every drag before the last is still `bigList`'s full share.
    @Test func aRowThatScrollsSlidingUnderTheStartTakesNoDrag() throws {
        let list = Self.bigList()
        list.rowTypes = [10: 46]
        let (engine, device) = make(list)
        let result = try engine.scrollTo(request(.label("Item 150"))).get()
        #expect(result.element?.label == "Item 150")
        #expect(list.rowFrame(10, at: list.moves[0]).contains(x: Self.screen.midX, y: Self.screen.midY))
        for drag in device.drags.dropLast() {
            #expect(abs(Self.length(drag) - (0.6 * Self.bandLength + 20)) < 1e-9, "\(drag)")
        }
    }

    /// Once the list has moved, its frame grows up to the navigation bar's bottom, as a list's can when the large title
    /// shrinks: no element has the frame the first look found, and the list under that look's point is dragged on.
    @Test func aListWhoseFrameChangesIsFoundAgainUnderTheFirstLooksPoint() throws {
        let list = Self.bigList()
        list.holder = { [unowned list] node in
            var grown = node
            if !list.moves.isEmpty { grown.frame = ScreenRect(x: 0, y: 168, w: 402, h: 706) }
            return grown
        }
        let (engine, device) = make(list)
        let result = try engine.scrollTo(request(.label("Item 150"))).get()
        #expect(result.element?.label == "Item 150" && result.drags == device.drags.count && device.drags.count > 10)
    }

    /// A sheet over `bigList` holds its own list, less deep in the tree than `bigList`, which sits in two more views
    /// as a list in a tab and a navigation stack does: the drags go to the sheet's list, the last listed.
    @Test func aSheetsOwnListTakesTheDragsOverTheListBehind() throws {
        let list = Self.bigList(extra: [])
        list.holder = { EngineActionsTests.node(1, Self.screen, [EngineActionsTests.node(1, Self.screen, [$0])]) }
        let frame = ScreenRect(x: 8, y: 415, w: 386, h: 459)
        let choices = FakeScrollList(labels: Self.items(40, "Choice"), rowSize: 52, frame: frame, identifier: "choices")
        let dismiss = EngineActionsTests.node(1, id: CoverRule.dismissRegion, label: "dismiss popup", Self.screen)
        choices.holder = { EngineActionsTests.node(1, frame, [dismiss, $0]) }
        let (engine, device) = make(list, choices)
        let result = try engine.scrollTo(request(.label("Choice 30"))).get()
        #expect(result.element?.label == "Choice 30" && !device.drags.isEmpty && list.moves.isEmpty)
        #expect(device.drags.allSatisfy { frame.contains(x: $0.from.x, y: $0.from.y) })
    }

    /// From offset 71.4, the first drag leaves `Item 20`'s centre at y 820, under the tab bar: on the list's frame,
    /// but not where a tap would land. With the scroll bar its span stops at the tab bar; without it, the tab bar's
    /// strip is cut from the frame.
    @Test(arguments: [220...791, nil] as [ClosedRange<Double>?])
    func aRowUnderTheTabBarIsNotYetReached(scrollBar: ClosedRange<Double>?) throws {
        let list = Self.bigList(offset: 71.4, scrollBar: scrollBar)
        let (engine, device) = make(list)
        let result = try engine.scrollTo(request(.label("Item 20"))).get()
        let afterFirst = list.rowFrame(19, at: 71.4 + list.moves[0]).midY
        #expect(afterFirst >= 791 && afterFirst < 874)
        let centre = try Self.centre(result)
        #expect(device.drags.count == 2 && centre.y < 791)
    }

    @Test func aRowEndsAboveTheKeyboard() throws {
        let keyboard = EngineActionsTests.node(19, ScreenRect(x: 0, y: 546, w: 402, h: 328))
        let (engine, device) = make(Self.bigList(extra: Self.bars + [keyboard]))
        let result = try engine.scrollTo(request(.label("Item 20"))).get()
        let centre = try Self.centre(result)
        #expect(result.element?.label == "Item 20" && centre.y < 546)
        #expect(device.drags.allSatisfy { $0.from.y < 546 && $0.to.y < 546 })
    }

    /// `Item 10` is 1,200 pt tall: more than twice the band, so it never fits inside it.
    @Test func aTallTargetStopsOnceItsCentreIsIn() throws {
        let (engine, device) = make(Self.bigList(sizes: [9: 1200]))
        let result = try engine.scrollTo(request(.label("Item 10"))).get()
        let centre = try Self.centre(result)
        #expect(result.element?.label == "Item 10" && Self.band.contains(centre.y))
        #expect(!device.drags.isEmpty && device.drags.allSatisfy { $0.to.y < $0.from.y })
    }

    /// A stack that builds every row, each labelled `Delete`, scrolled so the first two are above the band.
    @Test func theFirstReachableMatchPassesAndIndexPicksAnotherInAStack() throws {
        let rows = Array(repeating: "Delete", count: 200)
        let (engine, device) = make(Self.bigList(offset: 100, rows: rows, builtPast: 200))
        let first = try engine.scrollTo(request(.label("Delete"))).get()
        #expect(first.drags == 0 && first.element?.frame.y == 224)
        let list = Self.bigList(offset: 100, rows: rows, builtPast: 200)
        let (picking, _) = make(list)
        let picked = try picking.scrollTo(request(.label("Delete"), index: 30)).get()
        #expect(picked.element?.frame == list.rowFrame(30) && (picked.drags ?? 0) > 0)
        let pickedCentre = try Self.centre(picked)
        #expect(Self.band.contains(pickedCentre.y) && device.drags.isEmpty)
    }
}
