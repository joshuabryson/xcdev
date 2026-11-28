import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

private let enabled = ProcessInfo.processInfo.environment["XCD_INTEGRATION"] == "1"

/// The simulator UI driver over idb's companion, end to end: `xcd ui`, `xcd open`, and `xcd sim fold` on real clones,
/// through the xcd built in `.build/debug/xcd` (or the one `XCD_INTEGRATION_XCD` names), one process per command as a
/// person or an agent runs them. Run `swift build` first, and run the suite alone, only between 23:00 and 05:00 with
/// the Mac left alone: touches and keys go to the simulators. Each test builds the sample app on a new clone of its
/// own and, failed or not, stops its companions and deletes its clones afterwards.
///
/// Needs `idb_companion` (`brew install meta/fb/idb-companion`), the iOS 27.2 runtime with the iPhone 18 Pro and the
/// iPad Pro 11-inch (M5), and the iPhone Duo on both the iOS 27.1 and the iOS 27.2 runtimes (`theDuosCommands` and
/// `theFoldGoesThroughIdb`).
///
/// Timings go to the test output as `MEASURED …` lines, and what a provisional check saw as `SEEN …` lines.
@Suite(.enabled(if: enabled, "set XCD_INTEGRATION=1 to run (needs idb_companion and the iOS 27.2 and 27.1 runtimes)"),
       .serialized)
struct IdbIntegrationTests {
    let runner = SystemProcessRunner()
    let xcdPath = ProcessInfo.processInfo.environment["XCD_INTEGRATION_XCD"] ?? repoRoot + "/.build/debug/xcd"

    /// Every `ui` command on the sample screen, and none of them changes the frontmost Mac app or starts the
    /// simulator's Mac app.
    @Test(.timeLimit(.minutes(30))) func everyCommandWorksOnAnIPhone() async throws {
        try await withApp(.iphone) { project in
            try await everyCommand(project, turns: ["landscape-left", "portrait"], softwareKeyboard: true,
                                   offscreenRow: true)
        }
    }

    /// The same on an iPad, whose app takes all four orientations. The app runs without its tab bar, which an iPad
    /// shows over the top of the content.
    @Test(.timeLimit(.minutes(30))) func everyCommandWorksOnAnIPad() async throws {
        try await withApp(.ipad, launchArguments: []) { project in
            let turns = ["landscape-left", "landscape-right", "portrait-upside-down", "portrait"]
            try await everyCommand(project, turns: turns, softwareKeyboard: false, offscreenRow: false)
        }
    }

    /// `softwareKeyboard`: whether the clone shows the software keyboard for a focused field; an iPad clone may take a
    /// hardware keyboard instead, so there it is only reported. `offscreenRow`: whether `--all` must list a list row
    /// past the screen's edge (see `readsTheSampleScreen`). The Mac is checked once driving has started, whether the
    /// steps pass or fail; a step's own error is thrown after it.
    func everyCommand(_ project: TempProject, turns: [String], softwareKeyboard: Bool,
                      offscreenRow: Bool) async throws {
        let simulatorWasRunning = try await SimulatorApp.isRunning(runner)
        let front = try await frontmost(runner)
        var failure: (any Error)?
        do {
            try await driveEveryCommand(project, turns: turns, softwareKeyboard: softwareKeyboard,
                                        offscreenRow: offscreenRow)
        } catch {
            failure = error
        }
        await expectTheMacLeftAlone(front: front, simulatorWasRunning: simulatorWasRunning)
        if let failure { throw failure }
    }

    func driveEveryCommand(_ project: TempProject, turns: [String], softwareKeyboard: Bool,
                           offscreenRow: Bool) async throws {
        try await readsTheSampleScreen(project, offscreenRow: offscreenRow)
        try await tapsAndWaits(project)
        try await refusesWhatCannotBeTapped(project)
        try await longPresses(project)
        try await swipesTheForm(project)
        try await rotates(through: turns, project)
        try await typesIntoTheEmailField(project, softwareKeyboard: softwareKeyboard)
        try await refusesAbsentButtonsAndImages(project)
        try await findsTheAppsFilesAndSetsTheTextSize(project)
        try await goesHome(project)
    }

    /// The frontmost Mac app is the one before the steps, and is neither Simulator nor Device Hub; and whether either
    /// runs is unchanged. Read with `lsappinfo` and `pgrep` only, which launch and activate nothing, and outside the
    /// test's task, so a step that ran out of time is still followed by the check.
    func expectTheMacLeftAlone(front: String, simulatorWasRunning: Bool) async {
        let runner = runner
        let (nowFront, simulatorIsRunning) = await Task.detached {
            (try? await frontmost(runner), try? await SimulatorApp.isRunning(runner))
        }.value
        guard let nowFront, let simulatorIsRunning else {
            let unread = "after the steps the frontmost Mac app read \(nowFront ?? "nothing") and whether the "
                + "simulator's Mac app runs read \(simulatorIsRunning.map { "\($0)" } ?? "nothing")"
            Issue.record("\(unread)")
            return
        }
        #expect(nowFront == front, "driving the simulator changed the frontmost Mac app from \(front) to \(nowFront)")
        #expect(!SimulatorApp.isNamed(nowFront), "the simulator's Mac app is in front: \(nowFront)")
        let simulator = "a ui command started or quit the simulator's Mac app: running before "
            + "\(simulatorWasRunning), now \(simulatorIsRunning)"
        #expect(simulatorIsRunning == simulatorWasRunning, "\(simulator)")
    }

    /// With `offscreenRow`, `--all` must list a list row past the screen's edge: the iPhone's list runs on under the
    /// tab bar. UIKit makes rows only to about the screen's edge, so on the iPad whether a made row lies past it
    /// depends on the layout of the moment (seen 2026-11-27: of Row 1–9, only Row 9 ran past it, by 37 points);
    /// there `--all` must only list more than the default tree, an application first (ruling T15-L).
    func readsTheSampleScreen(_ project: TempProject, offscreenRow: Bool) async throws {
        let tree = try await tree(project).tree
        #expect(tree.state == "foreground" && tree.scale >= 2 && tree.screen.w > 300,
                "header: \(tree.state), screen \(tree.screen.w)x\(tree.screen.h) @\(tree.scale)x")
        let ids = tree.elements.map(\.identifier)
        for expected in [
            "emailField", "rememberMe", "signInButton", "gearButton", "disabledButton", "tapCount", "askPhotos",
            "holdTarget",
        ] {
            #expect(ids.contains(expected), "\(expected) is missing from: \(ids)")
        }
        let email = try #require(tree.element(id: "emailField"), "no email field in: \(tree.names)")
        // The placeholder is not its value.
        #expect(email.role == "textField" && email.placeholder == "Email" && (email.value ?? "").isEmpty,
                "the email field: \(RunnerTreeComparison.describe(email)) placeholder=\(email.placeholder ?? "nil")")
        let remember = tree.element(id: "rememberMe")
        #expect(remember?.role == "switch" && remember?.value == "0",
                "the switch: \(remember.map(RunnerTreeComparison.describe) ?? "missing")")
        #expect(tree.element(id: "disabledButton")?.enabled == false, "the disabled button reads enabled")
        // The button, not also its text.
        let signIn = tree.elements.filter { $0.label == "Sign In" }.map(\.role)
        #expect(signIn == ["button"], "elements labelled Sign In: \(signIn)")
        let odd = tree.elements.filter { $0.source != .app || $0.offscreen || $0.ref == nil }
        #expect(odd.isEmpty, "the default tree lists \(odd.map(RunnerTreeComparison.describe))")
        let all = try await self.tree(project, all: true).tree
        if offscreenRow {
            #expect(all.elements.contains { $0.offscreen && $0.label.hasPrefix("Row ") },
                    "--all lists no off-screen row: \(all.names)")
        }
        let counts = "--all lists \(all.elements.count) elements, the default \(tree.elements.count); the first is "
            + (all.elements.first?.role ?? "nothing")
        #expect(all.elements.count > tree.elements.count && all.elements.first?.role == "application", "\(counts)")
    }

    func tapsAndWaits(_ project: TempProject) async throws {
        let tapped = try await xcdOK(["ui", "tap", "label:Sign In"], project).report()
        #expect(tapped.element?.identifier == "signInButton",
                "label:Sign In tapped \(String(describing: tapped.element))")
        let welcome = try await xcdOK(["ui", "wait", "id:welcome"], project).report()
        #expect(welcome.element?.label == "Welcome back", "id:welcome is \(String(describing: welcome.element))")

        let first = try await tree(project).tree
        let gear = try #require(first.element(id: "gearButton"), "no gear in: \(first.names)")
        let gearRef = try #require(gear.ref, "the gear has no ref: \(RunnerTreeComparison.describe(gear))")
        let counterRef = try #require(first.element(id: "tapCount")?.ref, "no counter in: \(first.names)")
        // A ref as the tree prints it, with no `ref:`.
        try await xcdOK(["ui", "tap", gearRef], project)
        try await xcdOK(["ui", "wait", "label:taps: 1"], project)
        // The next tree lists the gear again, so it keeps its ref. The counter's label changed, which makes it a new
        // element: it gets a number no element has had, and its old ref names nothing.
        let after = try await tree(project).tree
        let gearNow = after.element(id: "gearButton")?.ref
        #expect(gearNow == gearRef, "the gear was \(gearRef), now \(gearNow ?? "missing")")
        let recounted = try #require(after.element(id: "tapCount")?.ref, "no counter ref in: \(after.names)")
        #expect(recounted != counterRef && !after.elements.contains { $0.ref == counterRef },
                "the counter was \(counterRef), now \(recounted)")
        let old = try await xcd(["ui", "tap", counterRef], project)
        #expect(!old.ok && old.errorCode == "stale_ref"
                    && old.errorMessage == "\(counterRef) is not a ref of the latest tree", "\(old.said)")
        // A point tap lands where the tree says the element is.
        let point = try await xcdOK(["ui", "tap", "@\(gear.frame.midX),\(gear.frame.midY)"], project).report()
        let landed = "the point tap at \(gear.frame.midX),\(gear.frame.midY) reported "
            + "\(String(describing: point.element)) at \(point.x ?? -1),\(point.y ?? -1)"
        #expect(point.element == nil && abs((point.x ?? 0) - gear.frame.midX) < 0.01
                    && abs((point.y ?? 0) - gear.frame.midY) < 0.01, "\(landed)")
        try await xcdOK(["ui", "wait", "label:taps: 2"], project)
        try await xcdOK(["ui", "wait", "label:taps: 1", "--gone"], project)
        // An `id:` tap lands on the element it names.
        let byId = try await xcdOK(["ui", "tap", "id:gearButton"], project).report()
        #expect(byId.element?.identifier == "gearButton", "id:gearButton tapped \(String(describing: byId.element))")
        try await xcdOK(["ui", "wait", "label:taps: 3"], project)
    }

    func refusesWhatCannotBeTapped(_ project: TempProject) async throws {
        let missing = try await xcd(["ui", "tap", "id:nope", "--timeout", "1s"], project)
        #expect(!missing.ok && missing.errorCode == "element_not_found", "\(missing.said)")
        let disabled = try await xcd(["ui", "tap", "id:disabledButton", "--timeout", "1s"], project)
        #expect(!disabled.ok && disabled.errorCode == "element_not_hittable", "\(disabled.said)")
        let stale = try await xcd(["ui", "tap", "ref:e999"], project)
        #expect(!stale.ok && stale.errorCode == "stale_ref"
                    && stale.errorMessage == "ref:e999 is not a ref of the latest tree", "\(stale.said)")
        let never = try await xcd(["ui", "wait", "id:nope", "--timeout", "1s"], project)
        #expect(!never.ok && never.errorCode == "wait_timeout", "\(never.said)")
        let counter = try await tree(project).tree.element(id: "tapCount")?.label
        #expect(counter == "taps: 3", "a refused tap changed the screen: the counter reads \(counter ?? "nothing")")
        // An app that is not installed is an ordinary answer, not a driver failure.
        let other = try await xcdOK(["ui", "tree", "--bundle", "com.example.notinstalled"], project).tree()
        #expect(other.state == "not_running", "an app that is not installed reads \(other.state)")
    }

    func longPresses(_ project: TempProject) async throws {
        let pressed = try await xcdOK(["ui", "long-press", "id:holdTarget", "--duration", "1s"], project).report()
        #expect(pressed.element?.identifier == "holdTarget", "long-pressed \(String(describing: pressed.element))")
        let held = try await xcd(["ui", "wait", "label:held", "--timeout", "5s"], project)
        #expect(held.ok, "the hold target never read \"held\": \(held.said)")
    }

    /// A screen swipe scrolls the form, a swipe on a row moves the way asked, and point swipes bring it back.
    func swipesTheForm(_ project: TempProject) async throws {
        let before = try await tree(project).tree
        let counterY = try #require(before.element(id: "tapCount"), "no counter in: \(before.names)").frame.y
        let swiped = try await xcdOK(["ui", "swipe", "up", "--tree"], project).report()
        let moved = try #require(swiped.tree, "no tree came back with --tree")
        let nowY = moved.element(id: "tapCount")?.frame.y
        #expect(nowY.map { counterY - $0 >= 200 } ?? true,
                "one swipe up moved the counter from y \(counterY) to \(nowY.map { "y \($0)" } ?? "off screen")")
        let row = try #require(moved.elements.first { $0.label.hasPrefix("Row ") },
                               "no row is on screen after a swipe up: \(moved.names)")
        let onRow = try await xcdOK(["ui", "swipe", "down", "--on", "label:\(row.label)"], project).report()
        let went = "the swipe down on \(row.label) went from \(onRow.y ?? -1) to \(onRow.toY ?? -1) on "
            + String(describing: onRow.element)
        #expect(onRow.element?.label == row.label && (onRow.toY ?? 0) > (onRow.y ?? 0), "\(went)")
        // Back to the top with point swipes.
        let x = number(moved.screen.w / 2)
        let (from, to) = (number(moved.screen.h * 0.35), number(moved.screen.h * 0.9))
        for _ in 0..<3 {
            try await xcdOK(["ui", "swipe", "--from", "\(x),\(from)", "--to", "\(x),\(to)"], project)
        }
        try await xcdOK(["ui", "wait", "id:emailField"], project)
    }

    /// Each turn's tree says the orientation asked, with the screen's sides to match, and the device reported it.
    func rotates(through turns: [String], _ project: TempProject) async throws {
        for orientation in turns {
            let turned = try await xcdOK(["ui", "rotate", orientation, "--tree"], project).report()
            let tree = try #require(turned.tree, "no tree came back with --tree after the turn to \(orientation)")
            let said = "after `ui rotate \(orientation)` the tree says \(tree.orientation), screen "
                + "\(tree.screen.w)x\(tree.screen.h); notes: \(tree.notes ?? [])"
            #expect(tree.orientation == orientation, "\(said)")
            #expect((tree.screen.w > tree.screen.h) == orientation.hasPrefix("landscape"), "\(said)")
            #expect(!(tree.notes ?? []).contains(SimulatorDriver.turnNote), "\(said)")
        }
        try await xcdOK(["ui", "wait", "id:emailField"], project)
    }

    func typesIntoTheEmailField(_ project: TempProject, softwareKeyboard: Bool) async throws {
        let typed = try await xcdOK(["ui", "type", "--into", "id:emailField", "--tree", "hello"], project).report()
        #expect(typed.method == "keyboard" && typed.element?.identifier == "emailField",
                "typed by \(typed.method ?? "nothing") into \(String(describing: typed.element))")
        let tree = try #require(typed.tree, "no tree came back with --tree")
        let value = tree.element(id: "emailField")?.value
        #expect(value == "hello", "the email field reads \(value ?? "nothing") after typing hello")
        if softwareKeyboard {
            #expect(tree.keyboard, "the tree right after typing says the keyboard is hidden")
        } else {
            seen("the iPad's tree right after typing says keyboard: \(tree.keyboard ? "shown" : "hidden")")
        }
    }

    /// The buttons idb has no call for, and an image for the pasteboard, are refused with a reason.
    func refusesAbsentButtonsAndImages(_ project: TempProject) async throws {
        for name in ["action", "camera"] {
            let refused = try await xcd(["ui", "button", name], project)
            #expect(!refused.ok && refused.errorCode == "platform_unsupported", "\(refused.said)")
        }
        let shot = project.base + "/shot-\(UUID().uuidString.prefix(6)).png"
        try await xcdOK(["ui", "screenshot", "--out", shot], project)
        let image = try await xcd(["sim", "pasteboard", "set", "--image", shot], project)
        #expect(!image.ok && image.errorCode == "platform_unsupported"
                    && image.errorMessage.contains("idb has no pasteboard call"), "\(image.said)")
    }

    /// Home sends the app to the background: not a crash, and an action on the app then says it is not in front.
    func goesHome(_ project: TempProject) async throws {
        let home = try await xcdOK(["ui", "button", "home", "--tree"], project).report()
        seen("the tree with Home's --tree reads \(home.tree?.state ?? "nothing")")
        var state = ""
        let complaint = try await eventually(within: .seconds(5)) {
            state = try await tree(project).tree.state
            return state == "background" ? nil : state
        }
        #expect(complaint == nil, "after Home the app reads \(state), not background")
        let away = try await xcd(["ui", "tap", "id:signInButton", "--timeout", "1s"], project)
        #expect(!away.ok && away.errorCode == "element_not_found"
                    && away.errorMessage.contains("isn't in the foreground"), "\(away.said)")
    }
}
