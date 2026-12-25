import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui scroll-to` on the sample app's long lists: it returns once the element is where a tap lands, so the tap
/// that follows needs no wait.
extension IdbIntegrationTests {
    // MARK: Scrolling to rows

    /// Item 150 is 20 to 22 drags from either end, about 1.5 s each: 32.8 s once by hand on iOS 27.3, past the 30 s
    /// default, so these scrolls give it longer.
    static let farScroll = "90s"

    @Test(.timeLimit(.minutes(30))) func scrollsToARowFarDownAndTapsIt() async throws {
        try await withApp { project in
            try await showTab("Lists", waitFor: "id:bigList", project)
            try await scrollToItem150AndTapIt(project)
        }
    }

    /// Scrolls `bigList` to `Item 150` and taps it. Probe 3 showed that a tap on a row under the tab bar reports
    /// success while it switches tabs, so the row's centre must lie under no tab bar, and the list must still be
    /// showing after the tap.
    func scrollToItem150AndTapIt(_ project: TempProject) async throws {
        try await xcdOK(["ui", "scroll-to", "label:Item 150", "--timeout", Self.farScroll], project,
                        timeout: .seconds(300))
        let elements = try await tree(project, all: true).tree.elements
        let row = try #require(elements.first { $0.label == "Item 150" }, "Item 150 is not in the tree")
        let bars = elements.filter { $0.role == "tabBar" }
        let under = bars.filter { $0.frame.contains(x: row.frame.midX, y: row.frame.midY) }
        try #require(under.isEmpty, "Item 150 at \(row.frame.text) lies under a tab bar: \(bars.map(\.frame.text))")
        try await xcdOK(["ui", "tap", "label:Item 150"], project)
        try await xcdOK(["ui", "wait", "id:bigList", "--timeout", "2s"], project)
    }

    @Test(.timeLimit(.minutes(30))) func scrollsToTheFormsLastRow() async throws {
        try await withApp { project in
            try await showTab("Sample", waitFor: "id:askPhotos", project)
            try await xcdOK(["ui", "scroll-to", "label:Row 40"], project, timeout: .seconds(300))
        }
    }

    /// Also guards drags that would start under the navigation bar, where the carousel's frame middle may lie.
    @Test(.timeLimit(.minutes(30))) func scrollsACarouselRight() async throws {
        try await withApp { project in
            try await showTab("Lists", waitFor: "id:carousel", project)
            try await xcdOK(["ui", "scroll-to", "label:Card 25", "right", "--in", "id:carousel"], project,
                            timeout: .seconds(300))
        }
    }

    @Test(.timeLimit(.minutes(30))) func scrollsBackUp() async throws {
        try await withApp { project in
            try await showTab("Lists", waitFor: "id:bigList", project)
            try await xcdOK(["ui", "scroll-to", "label:Item 150", "--timeout", Self.farScroll], project,
                            timeout: .seconds(300))
            try await xcdOK(["ui", "scroll-to", "label:Item 1", "up", "--timeout", Self.farScroll], project,
                            timeout: .seconds(300))
        }
    }

    // MARK: Refusals and safety

    @Test(.timeLimit(.minutes(30))) func aMissingRowEndsWithTheList() async throws {
        try await withApp { project in
            try await showTab("Lists", waitFor: "id:bigList", project)
            let missing = try await xcd(["ui", "scroll-to", "label:Item 999", "--timeout", "120s"], project,
                                        timeout: .seconds(300))
            #expect(!missing.ok && missing.errorCode == "element_not_found"
                        && missing.errorMessage.contains("the list ended after"), "\(missing.said)")
        }
    }

    /// An open context menu shows `Copy`, `Delete` and a preview; dragging past the row that has one opens none.
    @Test(.timeLimit(.minutes(30))) func scrollingPastAContextMenuOpensNoMenu() async throws {
        try await withApp { project in
            try await showTab("Controls", waitFor: "id:nameField", project)
            // From the top of the Form, so the drags down to the last row carry `Context me` under the finger's path.
            try await xcdOK(["ui", "scroll-to", "id:nameField", "up"], project, timeout: .seconds(300))
            let run = try await xcdOK(["ui", "scroll-to", "id:lastAction"], project, timeout: .seconds(300))
            let drags = run.data["drags"] as? Int ?? 0
            try #require(drags > 0, "scroll-to made \(drags) drags, so nothing could have opened a menu: \(run.said)")
            let elements = try await tree(project).tree.elements
            let menu = elements.filter {
                $0.label == "Preview" || ($0.role == "button" && ["Copy", "Delete"].contains($0.label))
            }
            #expect(menu.isEmpty, "a context menu is open: \(menu.map { "\($0.role) \($0.label)" })")
        }
    }

    // MARK: iPad

    @Test(.timeLimit(.minutes(30))) func scrollsOnAnIPad() async throws {
        try await withApp(.ipad) { project in
            try await showTab("Lists", waitFor: "id:bigList", project)
            try await scrollToItem150AndTapIt(project)
        }
    }
}
