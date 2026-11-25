import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Where taps land when the device is turned, and how far a swipe scrolls.
extension IdbIntegrationTests {
    // MARK: Turns

    @Test(.timeLimit(.minutes(30))) func landscapeTapsLandOnTheCanvas() async throws {
        try await withApp { project in
            try await showTab("Touch", waitFor: "id:touchCanvas", project)
            try await xcdOK(["ui", "rotate", "landscape-left"], project)
            // The read after a turn would catch the interface still turning.
            try await Task.sleep(for: .seconds(1))
            let tree = try await tree(project).tree
            #expect(tree.orientation == "landscape-left", "after the turn the tree says \(tree.orientation)")
            let canvas = try #require(tree.element(id: "touchCanvas"), "no canvas in: \(tree.names)")
            for (across, down) in [(0.25, 0.3), (0.75, 0.7)] {
                let aimed = (x: (canvas.frame.x + canvas.frame.w * across).rounded(),
                             y: (canvas.frame.y + canvas.frame.h * down).rounded())
                try await tapLands(at: aimed, "landscape-left", project)
            }
            try await xcdOK(["ui", "rotate", "portrait"], project)
        }
    }

    /// Each of the four turns is reported by the device, the interface follows the three the app supports, and a tap
    /// on the canvas lands where aimed in each.
    @Test(.timeLimit(.minutes(30))) func rotateToAllFourOrientations() async throws {
        try await withApp { project in
            try await showTab("Touch", waitFor: "id:touchCanvas", project)
            var previous = "portrait"
            for orientation in ["landscape-left", "landscape-right", "portrait-upside-down", "portrait"] {
                let turned = try await xcdOK(["ui", "rotate", orientation, "--tree"], project).report()
                let notes = turned.tree?.notes ?? []
                #expect(!notes.contains(SimulatorDriver.turnNote),
                        "the device did not report the turn to \(orientation): notes \(notes)")
                try await Task.sleep(for: .seconds(1))
                let tree = try await tree(project).tree
                let shape = "\(tree.orientation), screen \(number(tree.screen.w))x\(number(tree.screen.h))"
                if orientation == "portrait-upside-down" {
                    // The app does not support it on an iPhone, so its interface stays as it was; R-T1-12's mapping of
                    // the upside-down turn is by analogy, unmeasured.
                    seen("after `ui rotate portrait-upside-down` the iPhone app's tree says \(shape); before, "
                        + "\(previous)")
                } else {
                    #expect(tree.orientation == orientation
                                && (tree.screen.w > tree.screen.h) == orientation.hasPrefix("landscape"),
                            "after `ui rotate \(orientation)` the tree says \(shape)")
                }
                let canvas = try #require(tree.element(id: "touchCanvas"), "no canvas in: \(tree.names)")
                try await tapLands(at: (x: canvas.frame.midX.rounded(), y: canvas.frame.midY.rounded()),
                                   orientation, project)
                previous = shape
            }
        }
    }

    // MARK: Scrolling

    /// How far one `xcd ui swipe up` scrolled the Lists tab with the XCUITest runner, in points: the median of Task 1's
    /// three (R-T1-7).
    static let runnerScroll = 814.3
    /// How far from the runner's the median of three may be. There is no exact bar (spec §7); this one is provisional.
    static let scrollTolerance = 0.10

    /// One swipe up scrolls the list about as far as the runner's did, measured against `lists.json`'s rows; and a
    /// swipe left on a row shows its action.
    @Test(.timeLimit(.minutes(30))) func scrollDistanceIsCloseToTheRunners() async throws {
        try await withApp { project in
            try await showTab("Lists", waitFor: "id:bigList", project)
            let rows = try savedRows()
            var scrolls: [Double] = []
            var starts: [Double] = []
            for _ in 1...3 {
                let start = try await scrollToTheTop(project, rows)
                try await xcdOK(["ui", "swipe", "up"], project)
                // As in Task 1's measurement: the list is read once it has stopped.
                try await Task.sleep(for: .seconds(2.5))
                scrolls.append(try await listOffset(project, rows) - start)
                starts.append(start)
            }
            let scrolled = median(scrolls)
            let (low, high) = (Self.runnerScroll * (1 - Self.scrollTolerance),
                               Self.runnerScroll * (1 + Self.scrollTolerance))
            measured("list scroll per `ui swipe up` (HIDSwipe delta 10, 0.3 s): median \(number(scrolled)) pt, all "
                + "\(scrolls.map(number)), from \(starts.map(number)) pt off lists.json's places; the runner's "
                + "\(Self.runnerScroll) pt")
            let said = "one swipe up scrolled \(number(scrolled)) pt (all \(scrolls.map(number))); the runner's "
                + "\(Self.runnerScroll) pt, the bar \(number(low))–\(number(high)) pt"
            #expect(scrolled >= low && scrolled <= high, "\(said)")

            _ = try await scrollToTheTop(project, rows)
            let swipe = try await xcdOK(["ui", "swipe", "left", "--on", "label:Item 3"], project)
            var shown: TreeElement?
            _ = try await eventually(within: .seconds(5)) {
                shown = try await tree(project).tree.elements.first { $0.label == "Remove" && $0.role == "button" }
                return shown == nil ? "no Remove button" : nil
            }
            measured("row swipe left on Item 3: command \(number(swipe.milliseconds)) ms, Remove "
                + "\(shown == nil ? "absent" : "shown")")
            let took = number(swipe.milliseconds)
            #expect(shown != nil, "a swipe left on Item 3 shows no Remove button; the command took \(took) ms")
        }
    }

    /// `lists.json`'s rows: where "Item 1" was before any swipe, and the distance from one row to the next.
    func savedRows() throws -> (first: Double, pitch: Double) {
        let saved = try RunnerTreeComparison.saved("lists").compactMap { element -> (number: Int, y: Double)? in
            guard element.label.hasPrefix("Item "), let row = Int(element.label.dropFirst("Item ".count)) else {
                return nil
            }
            return (row, element.frame.y)
        }
        let first = try #require(saved.first { $0.number == 1 }, "lists.json has no Item 1")
        let last = try #require(saved.max { $0.number < $1.number }, "lists.json has no rows")
        try #require(last.number > 1, "lists.json has one row")
        return (first.y, (last.y - first.y) / Double(last.number - 1))
    }

    /// How far the list is scrolled from `lists.json`'s places: for each row on screen, where it was then minus where
    /// it is now. The rows must agree within 1 pt.
    func listOffset(_ project: TempProject, _ rows: (first: Double, pitch: Double)) async throws -> Double {
        let tree = try await tree(project).tree
        let offsets = tree.elements.compactMap { element -> Double? in
            guard element.label.hasPrefix("Item "), let row = Int(element.label.dropFirst("Item ".count)) else {
                return nil
            }
            return rows.first + Double(row - 1) * rows.pitch - element.frame.y
        }
        try #require(!offsets.isEmpty, "no row is on screen: \(tree.names)")
        let spread = (offsets.max() ?? 0) - (offsets.min() ?? 0)
        #expect(spread <= 1, "the rows on screen disagree on the scroll by \(number(spread)) pt: \(offsets)")
        return median(offsets)
    }

    /// Swipes the list down until it is back at the top, read once it has stopped; returns how far that is from
    /// `lists.json`'s places, which a fresh Lists tab matches.
    func scrollToTheTop(_ project: TempProject, _ rows: (first: Double, pitch: Double)) async throws -> Double {
        var offset = try await listOffset(project, rows)
        for _ in 0..<6 where offset > 0.5 {
            try await xcdOK(["ui", "swipe", "down"], project)
            try await Task.sleep(for: .seconds(2.5))
            let next = try await listOffset(project, rows)
            if abs(next - offset) <= 0.5 { return next }
            offset = next
        }
        return offset
    }
}
