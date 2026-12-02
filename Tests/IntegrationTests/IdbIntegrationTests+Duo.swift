import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The iPhone Duo through idb's companion: tree, taps, and turns on the cover and the inner screen, and the hinge
/// closed, half open, and open. The hinge is moved with `xcd sim fold`, which goes through idb's companion; the iOS
/// 27.1 Duo is driven by `theDuosCommands`, the iOS 27.2 Duo by `theFoldGoesThroughIdb`.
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
                if display == "inner" { try await duoPhotosAlert(project) }
                try await duoHomeScreen(display, project)
            }
            // Half open (spec §15 folds closed, half, and open). Only the fold's report is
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

    /// The hinge on the iOS 27.2 Duo, the current Xcode's runtime, through the xcd binary: the scenarios of the old
    /// Posture suite. Task 1 measured that iOS 27.2 rests `half` from open at 94.62 deg (verified within
    /// `Posture.angleTolerance`), 0 and 180 deg exactly, that the orientation follows `ui rotate` and a fold leaves
    /// it alone, and that the display can lag a close by about 3.5 s, inside the fold's 5 s wait.
    @Test(.timeLimit(.minutes(45))) func theFoldGoesThroughIdb() async throws {
        try await withApp(.duoLatest) { project in
            let fresh = try await fold([], "on the fresh clone", project)
            #expect(fresh.string("posture") == "closed" && fresh.string("display") == "cover"
                        && fresh.string("route") == nil && fresh.verified, "\(fresh.said)")
            try await foldOpenAndHalf(project)
            try await foldToAnAngleAndTurn(project)
            try await foldClosedAndRefuseAPhone(project)
            // The hinge is open: SpringBoard's alert and Home Screen on the inner display, the Home Screen turned to
            // landscape-left (rotation 0, where upright is 90); then the Home Screen on the cover.
            try await duoPhotosAlert(project)
            try await duoHomeScreen("inner", turned: "landscape-left", project)
            _ = try await fold(["closed"], "closed for the Home Screen", project)
            try await duoHomeScreen("cover", project)
        }
    }

    /// SpringBoard's Home Screen on the display the hinge shows. SpringBoard's XCUITest tree on the Duo is the one it
    /// stored, with both displays' icons at frames from either layout (2026-12-01 findings), so xcd reads the tree it
    /// builds live: the Settings icon is listed once, and a tap on it opens Settings. With `turned`, the Home Screen is
    /// turned first, and back to portrait after. The app is launched again after.
    func duoHomeScreen(_ display: String, turned: String? = nil, _ project: TempProject) async throws {
        // A press on the Home Screen shows its first page, where Settings is.
        try await xcdOK(["ui", "button", "home"], project)
        try await xcdOK(["ui", "button", "home"], project)
        try await xcdOK(["ui", "wait", "--system", "id:Settings", "--timeout", "15s"], project)
        if let turned { try await xcdOK(["ui", "rotate", turned, "--system"], project) }
        let home = try await tree(project, system: true).tree
        let settings = home.elements.filter { $0.identifier == "Settings" }
        seen("Duo \(display) Home Screen: \(home.screen.w)x\(home.screen.h) \(home.orientation), Settings at "
            + "\(settings.map(\.frame.text))")
        #expect(turned.map { home.orientation == $0 } != false, "the Home Screen is \(home.orientation)")
        #expect(settings.count == 1, "the \(display) Home Screen lists Settings \(settings.count) times: \(home.names)")
        try await xcdOK(["ui", "tap", "--system", "id:Settings"], project)
        let settingsShown = ["ui", "wait", "--bundle", "com.apple.Preferences", "label:General", "--timeout", "20s"]
        let opened = try await xcd(settingsShown, project)
        #expect(opened.ok, "the tap on the \(display) Settings icon did not open Settings: \(opened.said)")
        try await xcdOK(["ui", "button", "home"], project)
        if turned != nil { try await xcdOK(["ui", "rotate", "portrait", "--system"], project) }
        try await xcdOK(["launch"], project, launchArguments: ["-probeScreens"])
        try await xcdOK(["ui", "wait", "id:gearButton", "--timeout", "60s"], project)
    }

    /// The Photos alert on the open Duo: SpringBoard's XCUITest tree gives its frames on the inner display's upright
    /// panel (iOS 27.2), so before 2026-12-01 a tap on Don't Allow landed on Select Photos. Frames left on the panel
    /// make the buttons taller than wide. The alert is read with `--system`,
    /// answered with `tap --system`, and the app's button can be tapped after.
    func duoPhotosAlert(_ project: TempProject) async throws {
        try await xcdOK(["ui", "wait", "id:askPhotos", "--timeout", "30s"], project)
        try await xcdOK(["ui", "tap", "id:askPhotos"], project)
        try await xcdOK(["ui", "wait", "--system", "id:kTCCServicePhotos-deny-button", "--timeout", "30s"], project)
        let system = try await tree(project, system: true).tree
        let deny = system.element(id: "kTCCServicePhotos-deny-button")
        seen("Duo inner Photos alert: Don't Allow at \(deny?.frame.text ?? "nil")")
        #expect(system.elements.contains { $0.role == "alert" && $0.source == .system }, "\(system.names)")
        #expect(deny.map { $0.frame.w > $0.frame.h } == true, "Don't Allow is not a wide button: \(system.names)")
        try await xcdOK(["ui", "tap", "--system", "id:kTCCServicePhotos-deny-button"], project)
        let answered = ["ui", "wait", "--system", "--gone", "id:kTCCServicePhotos-deny-button", "--timeout", "20s"]
        let gone = try await xcd(answered, project)
        #expect(gone.ok, "the alert is still up: \(gone.said)")
        // Don't Allow answers without a photo picker, which Select Photos would show over the app.
        try await xcdOK(["ui", "tap", "id:signInButton"], project)
        let welcome = try await xcd(["ui", "wait", "id:welcome", "--timeout", "5s"], project)
        #expect(welcome.ok, "the tap after the alert did not land: \(welcome.said)")
    }

    func foldOpenAndHalf(_ project: TempProject) async throws {
        let open = try await fold(["open"], "open", project)
        #expect(open.string("posture") == "open" && open.near(180) && open.string("display") == "inner"
                    && open.string("route") == "direct" && open.verified, "\(open.said)")
        let half = try await fold(["half"], "half from open", project)
        #expect(half.string("posture") == "half" && half.near(90) && half.verified, "\(half.said)")
        let again = try await fold(["half"], "half again", project)
        #expect(again.bool("already") && again.string("route") == nil, "\(again.said)")
    }

    /// 120 deg after `half` was never measured: iOS 27.2 stops a move 5.13 % of its travel short, which from about
    /// 94.6 deg predicts about 118.7 deg, inside the tolerance. The expectation is a prediction; the `SEEN` line is
    /// what the night run learns.
    func foldToAnAngleAndTurn(_ project: TempProject) async throws {
        let angle = try await fold(["--angle", "120"], "angle 120 from half (predicted about 118.7)", project)
        #expect(angle.string("display") == "inner" && angle.verified, "\(angle.said)")

        try await turnDuo("landscape-right", project)
        let turned = try await fold([], "open and turned to landscape-right", project)
        #expect(turned.string("orientation") == "landscape-right", "\(turned.said)")
        try await turnDuo("portrait", project)
    }

    func foldClosedAndRefuseAPhone(_ project: TempProject) async throws {
        let closed = try await fold(["closed"], "closed", project)
        #expect(closed.string("display") == "cover" && closed.verified, "\(closed.said)")
        let direct = try await fold(["open", "--route", "direct"], "open --route direct", project)
        #expect(direct.ok)
        let phone = try await xcd(["sim", "fold", "--device", "iphone"], project)
        seen("Duo fold: sim fold --device iphone ended \(phone.errorCode ?? "ok"), next \"\(phone.errorNext)\"")
        // The hint names the foldable's key in the project's `devices:`, which is `duoLatest` here.
        let hint = "pass --device \(TestDevice.duoLatest.rawValue)"
        #expect(phone.errorCode == "platform_unsupported" && phone.errorNext == hint, "\(phone.said)")
    }

    /// `xcd sim fold` with `arguments`, required to end ok; prints its report as a `SEEN` line and its time as a
    /// `MEASURED` line.
    func fold(_ arguments: [String], _ what: String, _ project: TempProject) async throws -> XcdRun {
        let run = try await xcdOK(["sim", "fold"] + arguments, project)
        seen("Duo fold \(what): \(run.text("posture")), angle \(run.angle.map(number) ?? "nil"), display "
            + "\(run.text("display")), orientation \(run.text("orientation")), route \(run.text("route")), "
            + "already \(run.bool("already")), verified \(run.verified)")
        measured("Duo fold \(what): \(number(run.milliseconds)) ms")
        return run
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
        // A screenshot captures the display the hinge shows: simctl captures neither of the Duo's two unless one is
        // named, and on Xcode 27.2 refuses to choose.
        let shot = try await xcdOK(["ui", "screenshot"], project)
        let (width, height) = (shot.data["width"] as? Double, shot.data["height"] as? Double)
        seen("Duo \(display): ui screenshot \(width.map(number) ?? "nil")x\(height.map(number) ?? "nil") px")
        #expect(width == all.screen.w * all.scale && height == all.screen.h * all.scale, "\(shot.said)")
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
            seen("turn retried: the Duo's turn to \(orientation) was not reported (attempt \(attempt)); notes \(notes)")
        }
        Issue.record("the Duo did not report the turn to \(orientation) twice")
    }
}
