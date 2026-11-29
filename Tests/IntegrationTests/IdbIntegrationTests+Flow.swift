import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Typing, the arrival check, the Photos alert, and a web page.
extension IdbIntegrationTests {
    // MARK: Typing

    /// Text with nowhere to go is an error, the key table's text reaches the focused field without hiding the
    /// keyboard, and text outside the table is refused before a key is sent.
    @Test(.timeLimit(.minutes(30))) func typingAndTheRefusal() async throws {
        try await withApp { project in
            let before = try await tree(project).tree
            try #require(!before.keyboard, "a keyboard is up before anything was focused: \(before.names)")
            let nowhere = try await xcd(["ui", "type", "nowhere"], project)
            #expect(!nowhere.ok && nowhere.errorCode == "element_not_found"
                        && nowhere.errorMessage.contains("nothing has keyboard focus"), "\(nowhere.said)")
            #expect(nowhere.errorNext.contains("--into"), "next: \(nowhere.errorNext)")
            let email = try await tree(project).tree.element(id: "emailField")?.value
            #expect(email != "nowhere", "the text went into a field nobody focused")

            try await showTab("Controls", waitFor: "id:nameField", project)
            try await xcdOK(["ui", "tap", "id:nameField"], project)
            // xcd's clones type without auto-capitalization (R15), so an empty field's letter keys are lower case.
            let keyboard = try await xcd(["ui", "wait", "label:q", "--timeout", "10s"], project)
            try #require(keyboard.ok, "no software keyboard came up for the name field: \(keyboard.said)")
            let text = "Hello, World! 123"
            let typed = try await xcdOK(["ui", "type", "--tree", text], project).report()
            #expect(typed.method == "keyboard", "typed by \(typed.method ?? "nothing")")
            // Typing as keys does not minimize the software keyboard, as XCTest's typing can.
            #expect(typed.tree?.keyboard == true, "the tree right after typing says the keyboard is hidden")
            var echo = ""
            let complaint = try await eventually(within: .seconds(5)) {
                echo = try await tree(project).tree.element(id: "textEcho")?.label ?? "no echo"
                return echo.hasPrefix("name=\(text) ") ? nil : echo
            }
            #expect(complaint == nil, "typing \"\(text)\" into the focused field left the echo at \"\(echo)\"")

            let refused = try await xcd(["ui", "type", "--into", "id:nameField", "abc é"], project)
            #expect(!refused.ok && refused.errorCode == "platform_unsupported", "\(refused.said)")
            #expect(refused.errorMessage.contains(SimulatorDriver.untypeable) && refused.errorMessage.hasSuffix("é"),
                    "message: \(refused.errorMessage)")
            #expect(refused.errorNext == SimulatorDriver.pasteNext, "next: \(refused.errorNext)")
            let after = try await tree(project).tree.element(id: "textEcho")?.label ?? "no echo"
            #expect(after == echo, "a refused text typed something: the echo read \"\(echo)\", now \"\(after)\"")
        }
    }

    /// `--clear` replaces what the field holds and `--submit` presses Return, and the tree after each says so.
    @Test(.timeLimit(.minutes(30))) func clearAndSubmit() async throws {
        try await withApp { project in
            let typed = try await xcdOK(["ui", "type", "--into", "id:emailField", "--tree", "me@example.com"],
                                        project).report()
            #expect(typed.method == "keyboard" && typed.element?.identifier == "emailField",
                    "typed by \(typed.method ?? "nothing") into \(String(describing: typed.element))")
            let tree = try #require(typed.tree, "no tree came back with --tree")
            let value = tree.element(id: "emailField")?.value
            #expect(tree.keyboard && value == "me@example.com",
                    "after typing: keyboard \(tree.keyboard), the field reads \(value ?? "nothing")")
            // The keyboard's own keys and bars are not listed, and a ref from this tree works.
            let keys = tree.elements.filter { $0.label == "Emoji" || $0.identifier == "inputView" || $0.role == "key" }
            #expect(keys.isEmpty, "the default tree lists the keyboard: \(keys.map(RunnerTreeComparison.describe))")
            let toggle = try #require(tree.element(id: "rememberMe")?.ref, "no switch in: \(tree.names)")
            try await xcdOK(["ui", "tap", "ref:\(toggle)"], project)

            let cleared = try await xcdOK(["ui", "type", "--into", "id:emailField", "--clear", "--tree", "old"],
                                          project).report()
            let old = cleared.tree?.element(id: "emailField")?.value
            let clearedSaid = "after --clear: keyboard \(String(describing: cleared.tree?.keyboard)), the field "
                + "reads \(old ?? "nothing")"
            #expect(cleared.tree?.keyboard == true && old == "old", "\(clearedSaid)")
            let submit = ["ui", "type", "--into", "id:emailField", "--clear", "--submit", "--tree", "new"]
            let replaced = try await xcdOK(submit, project).report()
            let new = replaced.tree?.element(id: "emailField")?.value
            #expect(new == "new", "after --clear --submit the field reads \(new ?? "nothing")")
            let submitted = try await xcd(["ui", "wait", "label:submitted: new", "--timeout", "5s"], project)
            #expect(submitted.ok && (try? submitted.report().element?.identifier) == "submitted",
                    "Return was not seen by the app: \(submitted.said)")
        }
    }

    /// One long `ui type`: 300 characters as keys in one stream, which idb's companion is given 5 s plus 25 ms per
    /// stroke for. Nothing else measures how long a long stream takes, and a missed deadline after input is worded on
    /// the belief that the rate is enough, so the time and the deadline are printed whatever happens. The field must
    /// then hold the whole text; each word holds a digit, which autocorrection leaves alone.
    @Test(.timeLimit(.minutes(30))) func aLongTypeIsTimed() async throws {
        try await withApp { project in
            let text = String(repeating: "Ab1, Cd2; Ef3! Gh4? Ij5. ", count: 12)
            let strokes = try KeyTable.strokes(for: text).get().count
            let deadline = IdbBackend.callDeadline + IdbBackend.strokeTime * strokes
            try await showTab("Controls", waitFor: "id:notesField", project)
            try await xcdOK(["ui", "tap", "id:notesField"], project)
            let noKeyboard = try await eventually(within: .seconds(10)) {
                try await tree(project).tree.keyboard ? nil : "no keyboard"
            }
            try #require(noKeyboard == nil, "no software keyboard came up for the notes field")

            let typed = try await xcd(["ui", "type", text], project, timeout: .seconds(60))
            let engine = (try? typed.report().ms).map { "\($0) ms" } ?? "none"
            let outcome = typed.ok ? "" : "; failed with \(typed.errorCode ?? "no code"): \(typed.errorMessage)"
            measured("long ui type: \(text.count) characters as \(strokes) strokes in one stream: the command "
                + "\(number(typed.milliseconds)) ms, the engine's part \(engine); the keys call's deadline "
                + "\(milliseconds(deadline)) ms (5 s plus 25 ms per stroke)\(outcome)")
            try #require(typed.ok, "\(typed.said)")
            #expect((try? typed.report().method) == "keyboard", "\(typed.said)")
            var echo = ""
            let complaint = try await eventually(within: .seconds(5)) {
                echo = try await tree(project).tree.element(id: "textEcho")?.label ?? "no echo"
                return echo.hasSuffix(" notes=\(text.count)") ? nil : echo
            }
            #expect(complaint == nil, "after typing \(text.count) characters the echo reads \"\(echo)\"")
        }
    }

    // MARK: The arrival check

    @Test(.timeLimit(.minutes(30))) func theArrivalCheckFindsTheRoute() async throws {
        try await withApp { project in
            let opened = try await xcdOK(["open", "item", "id=42"], project)
            let check = opened.data["check"] as? [String: Any]
            #expect(check?["outcome"] as? String == "appeared", "\(opened.said)")
            #expect(check?["target"] as? String == "label~item?id=42", "\(opened.said)")
        }
    }

    // MARK: The Photos alert

    /// Read with `--system`, answered with `tap --system`; meanwhile the app behind it is out of reach, and a wait
    /// for an app element to go never succeeds because it cannot be read.
    @Test(.timeLimit(.minutes(30))) func thePhotosAlertIsReadAndAnswered() async throws {
        try await withApp { project in
            try await xcdOK(["ui", "tap", "id:askPhotos"], project)
            try await waitForThePhotosAlert(project)
            let system = try await tree(project, system: true).tree
            #expect(system.state == "system", "the --system tree's state is \(system.state)")
            #expect(system.elements.contains { $0.role == "alert" && $0.source == .system },
                    "no system alert in the --system tree: \(system.names)")
            for button in ["allow", "limited", "deny"] {
                let found = system.element(id: "kTCCServicePhotos-\(button)-button")
                #expect(found?.source == .system && found?.role == "button",
                        "\(button) is \(found.map(RunnerTreeComparison.describe) ?? "missing"): \(system.names)")
            }

            try await theAppIsOutOfReach(project)

            let tapped = try await xcdOK(["ui", "tap", "--system", "id:kTCCServicePhotos-deny-button"],
                                         project).report()
            #expect(tapped.element?.source == .system, "tapped \(String(describing: tapped.element))")
            let answered = ["ui", "wait", "--system", "--gone", "id:kTCCServicePhotos-deny-button", "--timeout", "20s"]
            let gone = try await xcd(answered, project)
            #expect(gone.ok, "the alert is still up: \(gone.said)")
            // With the alert answered, the app's button can be tapped again.
            try await xcdOK(["ui", "tap", "id:signInButton"], project)
            let welcome = try await xcd(["ui", "wait", "id:welcome", "--timeout", "5s"], project)
            #expect(welcome.ok, "the tap after the alert did not land: \(welcome.said)")
        }
    }

    /// While the alert is up: the app's tree is the alert, once per button, with a note; a tap on the app is refused
    /// as behind the alert; and `wait --gone` on an app element runs out instead of succeeding.
    func theAppIsOutOfReach(_ project: TempProject) async throws {
        let app = try await tree(project).tree
        #expect(app.state == "foreground", "the app's tree under the alert reads \(app.state)")
        #expect(app.element(id: "signInButton") == nil, "the app was read under the alert: \(app.names)")
        let denies = app.elements.filter { $0.identifier == "kTCCServicePhotos-deny-button" }
        #expect(denies.count == 1 && denies.first?.source == .system,
                "the app's tree lists the deny button \(denies.count) times: \(app.names)")
        let notes = app.notes ?? []
        #expect(notes.contains(SimulatorDriver.behindAlertNote), "notes: \(notes)")

        let covered = try await xcd(["ui", "tap", "id:signInButton", "--timeout", "1s"], project)
        #expect(!covered.ok && covered.errorCode == "element_not_hittable"
                    && covered.errorMessage.contains(RunnerEngine.behindAlert), "\(covered.said)")
        #expect(covered.errorNext == "answer the alert: `xcd ui tap --system <button>`", "next: \(covered.errorNext)")
        let hidden = try await xcd(["ui", "wait", "--gone", "id:signInButton", "--timeout", "2s"], project)
        #expect(!hidden.ok && hidden.errorCode == "wait_timeout"
                    && hidden.errorMessage.contains(RunnerEngine.behindAlert), "\(hidden.said)")
    }

    // MARK: A web page

    /// A tap on a web page's button lands. Also (ruling T6-H): the empty web field's value as idb gives it; a plain
    /// read right after web reads still passes the companion check at normal speed; and the page is read in landscape,
    /// where the join of the page to its web view by frame was never measured, and a tap on it lands there too.
    @Test(.timeLimit(.minutes(30))) func aWebButtonTapLands() async throws {
        try await withApp { project in
            let before = try await plainReads(project, afterWebReads: false)
            try await showTab("Web", waitFor: "label:Web button", project)
            let page = try await tree(project, all: true).tree
            try webPageIsRead(page, "portrait")
            let field = page.elements.first { $0.label == "Web search" }
            seen("the empty web field reads value \(field?.value.map { "\"\($0)\"" } ?? "nil"), placeholder "
                + "\(field?.placeholder.map { "\"\($0)\"" } ?? "nil"); the runner read value \"\", placeholder "
                + "\"Search the web\"")
            let notClicked = page.elements.contains { $0.label == "not clicked" }
            #expect(notClicked, "the page's \"not clicked\" text is missing: \(page.names)")

            try await xcdOK(["ui", "tap", "label:Web button", "--role", "button"], project)
            let clicked = try await xcd(["ui", "wait", "label:clicked", "--timeout", "10s"], project)
            #expect(clicked.ok, "the web button's tap did not change the page to \"clicked\": \(clicked.said)")

            let after = try await plainReads(project, afterWebReads: true)
            let (was, now) = (median(before), median(after))
            measured("plain ui tree right after a web read: median \(number(now)) ms, all \(after.map(number)); "
                + "after a plain read instead: median \(number(was)) ms, all \(before.map(number))")
            let slower = "a plain read right after a web read took \(number(now)) ms, \(number(was)) after a plain one"
            #expect(now <= was * 1.5 + 50, "\(slower)")

            try await showTab("Web", waitFor: "label:Web button", project)
            let turned = try await xcdOK(["ui", "rotate", "landscape-left"], project)
            // The read after a turn would catch the interface still turning.
            try await Task.sleep(for: .seconds(1))
            let sideways = try await tree(project, all: true).tree
            let turnedSaid = "after the turn the tree says \(sideways.orientation): " + turned.said
            #expect(sideways.orientation == "landscape-left", "\(turnedSaid)")
            try webPageIsRead(sideways, "landscape-left")
            // A web tap in landscape: the search field takes the focus, and the keyboard comes up.
            try await xcdOK(["ui", "tap", "label:Web search", "--role", "textField"], project)
            let complaint = try await eventually(within: .seconds(5)) {
                try await tree(project).tree.keyboard ? nil : "no keyboard"
            }
            #expect(complaint == nil, "a tap on the web field in landscape brought up no keyboard")
            try await xcdOK(["ui", "rotate", "portrait"], project)
        }
    }

    /// Three timed `ui tree`s of the Sample tab, each the first read after a bare tap on the Sample tab button and
    /// 1.2 s after it, so none waits for the screen to settle. With `afterWebReads` the Web tab is shown first, so the
    /// tap's own lookup is the web read and the timed tree is the plain read right after it; without, the tap's lookup
    /// is a plain read too, so the two medians compare like with like. The milliseconds each whole command took.
    func plainReads(_ project: TempProject, afterWebReads: Bool) async throws -> [Double] {
        let what = afterWebReads ? "a plain read right after a web read" : "a plain read"
        var times: [Double] = []
        for _ in 1...3 {
            if afterWebReads { try await showTab("Web", waitFor: "label:Web button", project) }
            try await xcdOK(["ui", "tap", "label:Sample", "--role", "button"], project)
            try await Task.sleep(for: .seconds(1.2))
            let plain = try await xcd(["ui", "tree"], project)
            try #require(plain.ok, "\(what) failed: \(plain.said)")
            let shown = try plain.tree()
            try #require(shown.element(id: "gearButton") != nil,
                         "\(what) is not of the Sample tab, so the tab did not switch: \(shown.names)")
            times.append(plain.milliseconds)
        }
        return times
    }

    /// The page's heading, field, button, and link are in the tree, inside the web view.
    func webPageIsRead(_ tree: TreeResult, _ orientation: String) throws {
        let view = try #require(tree.element(id: "webArea"), "no web view in the \(orientation) tree: \(tree.names)")
        #expect(view.role == "webView", "the web area reads as \(view.role) in \(orientation)")
        var found: [String] = []
        let parts = [
            ("Web heading", "text"), ("Web search", "textField"), ("Web button", "button"), ("A web link", "link"),
        ]
        for (label, role) in parts {
            guard let element = tree.elements.first(where: { $0.label == label && $0.role == role }) else {
                Issue.record("the \(orientation) tree has no \(role) \"\(label)\": \(tree.names)")
                continue
            }
            let (inner, outer) = (element.frame, view.frame)
            let inside = inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5
                && inner.x + inner.w <= outer.x + outer.w + 0.5 && inner.y + inner.h <= outer.y + outer.h + 0.5
            #expect(inside, "\(label) at \(inner) is outside the web view at \(outer) in \(orientation)")
            found.append("\(label) \(number(inner.x)),\(number(inner.y)) \(number(inner.w))x\(number(inner.h))")
        }
        seen("web page in \(orientation): web view \(number(view.frame.w))x\(number(view.frame.h)); \(found)")
    }
}
