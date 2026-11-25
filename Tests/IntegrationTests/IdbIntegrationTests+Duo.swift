import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The iPhone Duo through idb's companion: tree, taps, and turns on the cover and the inner screen, and the hinge
/// closed, half open, and open. The hinge is moved with `xcd sim fold`, which stays Posture's in plan 13a.
extension IdbIntegrationTests {
    @Test(.timeLimit(.minutes(45))) func theDuosCommands() async throws {
        try await withApp(.duo) { project in
            let udid = try await tree(project).run.udid
            // The first command on a fresh companion, which on the Duo took about 1 s in Task 1 (R-T1-6).
            _ = await companions(project).stop(udid: udid)
            let first = try await xcdOK(["ui", "tree"], project)
            let took = number(first.milliseconds)
            measured("Duo: first command on a fresh companion (ui tree): \(took) ms")
            #expect(first.milliseconds < Self.firstCommandBar, "the first command took \(took) ms")

            for (posture, display) in [("closed", "cover"), ("open", "inner")] {
                let folded = try await xcdOK(["sim", "fold", posture], project)
                let verified = folded.data["verified"] as? Bool ?? false
                seen("Duo: sim fold \(posture) reports posture \(folded.data["posture"] as? String ?? "nil"), display "
                    + "\(folded.data["display"] as? String ?? "nil"), verified \(verified)")
                #expect(folded.data["display"] as? String == display, "\(folded.said)")
                try await xcdOK(["ui", "wait", "id:gearButton", "--timeout", "30s"], project)
                try await duoScreen(display, project)
            }
            // Half open (spec §15 folds closed, half, and open). As in the Posture suite, only the fold's report is
            // checked here: the hinge near 90°, within the fold's tolerance, and verified.
            let half = try await xcdOK(["sim", "fold", "half"], project)
            let angle = half.data["angle"] as? Double
            seen("Duo: sim fold half reports posture \(half.data["posture"] as? String ?? "nil"), angle "
                + "\(angle.map(number) ?? "nil"), display \(half.data["display"] as? String ?? "nil"), verified "
                + "\(half.data["verified"] as? Bool ?? false)")
            let near = angle.map { abs($0 - 90) <= Posture.angleTolerance } == true
            #expect(half.data["posture"] as? String == "half" && near && half.data["verified"] as? Bool == true,
                    "\(half.said)")
            _ = try? await xcd(["sim", "fold", "closed"], project)
        }
    }

    /// On the screen the hinge shows: the tree's root fills the screen, the tab bar's container as idb gives it, taps
    /// by id, ref, and point land, and a turn to landscape and back is read and taken.
    func duoScreen(_ display: String, _ project: TempProject) async throws {
        try await Task.sleep(for: .seconds(1))
        let all = try await tree(project, all: true).tree
        seen("Duo \(display): \(all.orientation), screen \(number(all.screen.w))x\(number(all.screen.h)) "
            + "@\(number(all.scale))x")
        let root = all.elements.first { $0.role == "application" }
        let size = root.map { "\($0.frame.w)x\($0.frame.h)" } ?? "missing"
        let fills = root.map { abs($0.frame.w - all.screen.w) < 0.5 && abs($0.frame.h - all.screen.h) < 0.5 } == true
        #expect(fills, "the \(display) root is \(size), the screen \(all.screen.w)x\(all.screen.h)")
        // Ruling T5-C: R-T5-9 says the Duo's screen-wide Toolbar group stays a toolbar, so the Duo has no tabBar.
        let toolbar = all.elements.first { $0.identifier == "Toolbar" }
        let tabBars = all.elements.filter { $0.role == "tabBar" }
        seen("Duo \(display) (R-T5-9): the Toolbar group reads as \(toolbar?.role ?? "absent")"
            + "\(toolbar.map { " at \(number($0.frame.w))x\(number($0.frame.h))" } ?? ""); tabBar elements: "
            + "\(tabBars.map { "\"\($0.label)\" \(number($0.frame.w))x\(number($0.frame.h))" })")

        let start = Int(all.element(id: "tapCount")?.label.dropFirst("taps: ".count) ?? "") ?? 0
        let gear = try #require(all.element(id: "gearButton"), "no gear on the \(display) screen: \(all.names)")
        let listed = try await tree(project).tree
        let ref = try #require(listed.element(id: "gearButton")?.ref, "no gear ref: \(listed.names)")
        try await xcdOK(["ui", "tap", "id:gearButton"], project)
        try await xcdOK(["ui", "tap", ref], project)
        try await xcdOK(["ui", "tap", "@\(gear.frame.midX),\(gear.frame.midY)"], project)
        try await expectCount(start + 3, project)

        let upright = all.screen
        try await turnDuo("landscape-left", project)
        try await Task.sleep(for: .seconds(1))
        let sideways = try await tree(project).tree
        let turned = "the \(display) screen after the turn: \(sideways.orientation) "
            + "\(sideways.screen.w)x\(sideways.screen.h); upright it was \(upright.w)x\(upright.h)"
        #expect(sideways.orientation == "landscape-left"
                    && abs(sideways.screen.w - upright.h) < 0.5 && abs(sideways.screen.h - upright.w) < 0.5,
                "\(turned)")
        // A tap in landscape lands: a tab button is always on screen, and so is the top of each tab's form.
        try await showTab("Controls", waitFor: "id:nameField", project)
        try await showTab("Sample", waitFor: "id:emailField", project)
        try await turnDuo("portrait", project)
    }

    /// `ui rotate`, sent once more if the device did not report the turn: the simulator drops about one cover turn in
    /// 47 (2026-10-19 findings).
    func turnDuo(_ orientation: String, _ project: TempProject) async throws {
        for attempt in 1...2 {
            let turned = try await xcdOK(["ui", "rotate", orientation, "--tree"], project).report()
            let notes = turned.tree?.notes ?? []
            guard notes.contains(SimulatorDriver.turnNote) else { return }
            seen("Duo: the turn to \(orientation) was not reported (attempt \(attempt)); notes \(notes)")
        }
        Issue.record("the Duo did not report the turn to \(orientation) twice")
    }
}
