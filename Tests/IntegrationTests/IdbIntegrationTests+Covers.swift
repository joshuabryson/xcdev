import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Covered elements on a real simulator: while the Controls tab's sheet, app alert or confirmation dialog is up, the
/// Presented section's `showSheet` is behind it. A tap on it is refused and names the cover, an `expect` in a step
/// file fails and says why, and `ui tree --json` marks it covered and the overlay's own elements not. Once the overlay
/// is closed with its own button, the same tap lands. The covered rule rests on the order iOS lists an overlay in,
/// recorded on iOS 27.3 (Task 3 of plan 20); these read it on the suite's iOS 27.2 clones.
extension IdbIntegrationTests {
    @Test(.timeLimit(.minutes(30))) func coveredBehindASheet() async throws {
        try await withApp { project in try await coverIsRespected(.sheet, project) }
    }

    @Test(.timeLimit(.minutes(30))) func coveredBehindTheAppsAlert() async throws {
        try await withApp { project in try await coverIsRespected(.alert, project) }
    }

    @Test(.timeLimit(.minutes(30))) func coveredBehindADialog() async throws {
        try await withApp { project in try await coverIsRespected(.dialog, project) }
    }

    /// Opens `overlay` over the Presented section, checks the tap, the step file and the tree while it is up, closes
    /// it, and taps `showSheet` again, which now opens the sheet.
    private func coverIsRespected(_ overlay: Overlay, _ project: TempProject) async throws {
        try await toPresented(project)
        try await xcdOK(["ui", "tap", overlay.opener], project)
        try await xcdOK(["ui", "wait", overlay.own[0], "--timeout", "10s"], project)

        let tap = try await xcd(["ui", "tap", Overlay.covered, "--timeout", "1s"], project)
        let checked = try await stepFileFails(overlay, project)
        let (run, shown) = try await tree(project)
        coversAreMarked(overlay, run, shown)
        let frame = shown.element(id: "showSheet")?.frame.text ?? "no frame"
        #expect(!tap.ok && tap.errorCode == "element_not_hittable"
                    && tap.errorMessage == "\(Overlay.covered) is \(overlay.clause) (\(frame))", "\(tap.said)")
        #expect(tap.errorNext == overlay.next, "next: \(tap.errorNext)")
        let covered = shown.elements.filter(\.covered).count
        seen("\(overlay.name) over the Presented section: the tap said \"\(tap.errorMessage)\"; the step said "
            + "\"\(checked)\"; \(covered) of \(shown.elements.count) rows covered; uncovered: "
            + "\(shown.elements.filter { !$0.covered }.prefix(20).map { "\($0.role) \($0.label)" })")

        try await xcdOK(["ui", "tap", overlay.close], project)
        // The last action is covered until the overlay's marker leaves the tree, so this wait outlasts the cover.
        try await xcdOK(["ui", "wait", "label:last=\(overlay.closed)", "--timeout", "10s"], project)
        let again = try await xcdOK(["ui", "tap", Overlay.covered], project).report()
        #expect(again.element?.identifier == "showSheet", "tapped \(String(describing: again.element))")
        let opened = try await xcd(["ui", "wait", "id:sheetTitle", "--timeout", "10s"], project)
        #expect(opened.ok, "the tap after the \(overlay.name) closed did not open the sheet: \(opened.said)")
    }

    /// Scrolls the Controls tab to its Presented section as Task 3's recording did, then waits until two reads in a
    /// row put `showSheet` in the same place, so the first tap does not meet a list still moving.
    private func toPresented(_ project: TempProject) async throws {
        try await showTab("Controls", waitFor: "id:nameField", project)
        try await xcdOK(["ui", "swipe", "up"], project)
        try await xcdOK(["ui", "swipe", "up"], project)
        try await xcdOK(["ui", "wait", "id:lastAction", "--timeout", "10s"], project)
        var last: ScreenRect?
        let moving = try await eventually(within: .seconds(5)) {
            let frame = try await tree(project).tree.element(id: "showSheet")?.frame
            let still = frame != nil && frame == last
            last = frame
            return still ? nil : "showSheet at \(frame?.text ?? "nowhere")"
        }
        try #require(moving == nil, "the Presented section did not come to rest: \(moving ?? "")")
    }

    /// `expect id:showSheet` in a step file written into the project fails as a check, with the cover as its reason
    /// and the cover's `next:`. Returns the message.
    private func stepFileFails(_ overlay: Overlay, _ project: TempProject) async throws -> String {
        let file = "covers-\(overlay.name).steps"
        try project.write("expect \(Overlay.covered) --timeout 1s\n", to: file)
        let run = try await xcd(["ui", "steps", file], project)
        let said = "\(file):1: \(Overlay.covered) did not appear within 1.0s: it is \(overlay.clause)"
        #expect(!run.ok && run.errorCode == "check_failed" && run.errorMessage == said, "\(run.said)")
        #expect(run.errorNext == overlay.next, "next: \(run.errorNext)")
        let failure = run.data["failure"] as? [String: Any] ?? [:]
        #expect(failure["kind"] as? String == "check_failed", "\(run.said)")
        return run.errorMessage
    }

    /// Every printed row carries `covered` (decoded, a missing key would read as false); `showSheet` and the overlay's
    /// opener are covered, and each of the overlay's own elements is listed and not covered.
    private func coversAreMarked(_ overlay: Overlay, _ run: XcdRun, _ shown: TreeResult) {
        let rows = (run.data["tree"] as? [String: Any])?["elements"] as? [[String: Any]] ?? []
        let unmarked = rows.filter { $0["covered"] as? Bool == nil }
        #expect(!rows.isEmpty && unmarked.isEmpty,
                "\(unmarked.count) of \(rows.count) printed rows have no \"covered\": \(unmarked.prefix(3))")
        let wanted = Set([Overlay.covered, overlay.opener]).map { ($0, true) } + overlay.own.map { ($0, false) }
        for (target, covered) in wanted {
            let found = shown.elements.filter { Self.matches(target, $0) }
            let rowsSaid = found.map { RunnerTreeComparison.describe($0) + " covered=\($0.covered)" }
            let said = "with the \(overlay.name) up, \(target) should be \(covered ? "covered" : "uncovered"); its "
                + "rows: \(rowsSaid); on screen: \(shown.names)"
            #expect(!found.isEmpty && found.allSatisfy { $0.covered == covered }, "\(said)")
        }
    }

    /// Whether a row is the one an `id:` or `label:` target names.
    private static func matches(_ target: String, _ element: TreeElement) -> Bool {
        if target.hasPrefix("id:") { return element.identifier == target.dropFirst("id:".count) }
        return element.label == target.dropFirst("label:".count)
    }
}

/// One of the Presented section's overlays: the button that opens it, its own elements (the first is waited for),
/// the button that closes it and what that sets the last action to, and the words a covered element gets.
private struct Overlay {
    /// The element every overlay covers.
    static let covered = "id:showSheet"
    static let sheetNext = "close it first with its own close or cancel button (`xcd ui tree` lists it after the "
        + "covered elements), then retry"

    static let sheet = Overlay(name: "sheet", opener: "id:showSheet", own: ["id:sheetTitle", "id:closeSheet"],
                               close: "id:closeSheet", closed: "sheet-closed", clause: CoverRule.sheetClause,
                               next: sheetNext)
    static let alert = Overlay(name: "alert", opener: "id:showAlert",
                               own: ["label:OK", "label:Cancel", "label:Probe alert"], close: "label:Cancel",
                               closed: "alert-cancel", clause: CoverRule.alertClause("Probe alert"),
                               next: "tap one of the alert's buttons first (`xcd ui tree` lists them after the "
                                   + "covered elements), then retry")
    static let dialog = Overlay(name: "dialog", opener: "id:showDialog", own: ["label:Keep", "label:Discard"],
                                close: "label:Keep", closed: "keep", clause: CoverRule.sheetClause, next: sheetNext)

    let name: String
    let opener: String
    let own: [String]
    let close: String
    let closed: String
    let clause: String
    let next: String
}
