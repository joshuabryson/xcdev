import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Typing, lists, the arrival check, the agent's life, and its first commands after a start.
extension SimDriverIntegrationTests {
    // MARK: Typing

    @Test(.timeLimit(.minutes(30))) func typingKeyTableTextAndRefusingTheRest() async throws {
        try await withApp { project in
            try await showTab("Controls", waitFor: "id:nameField", project)
            let text = "Hello, World! 123"
            try await xcdOK(["ui", "type", "--into", "id:nameField", text], project)
            let typed = try await tree(project).tree
            #expect(typed.element(id: "textEcho")?.label.hasPrefix("name=\(text) ") == true,
                    "the echo reads \(typed.element(id: "textEcho")?.label ?? "nothing")")
            // Typing through the HID route does not minimize the software keyboard, as XCTest's typing can.
            let keyboard = String(describing: typed.keyboard)
            #expect(typed.keyboard == true, "the tree right after typing says keyboard: \(keyboard)")

            let refused = try await xcd(["ui", "type", "--into", "id:nameField", "é"], project)
            #expect(!refused.ok && refused.errorCode == "platform_unsupported", "\(refused.said)")
            #expect(refused.errorNext.contains("--driver runner"), "next: \(refused.errorNext)")
            let after = try await tree(project).tree
            #expect(after.element(id: "textEcho")?.label == typed.element(id: "textEcho")?.label,
                    "a refused text typed something: \(after.element(id: "textEcho")?.label ?? "nothing")")
        }
    }

    // MARK: Lists

    /// The number of the first row on screen, "Item N".
    func firstRow(_ project: TempProject) async throws -> Int {
        let rows = try await tree(project).tree.elements.filter { !$0.offscreen }.compactMap { element in
            element.label.hasPrefix("Item ") ? Int(element.label.dropFirst("Item ".count)) : nil
        }
        return try #require(rows.first, "no row is on screen")
    }

    /// The engine's 0.3 s and 40% swipe are kept unless these two checks fail through the agent; a failure says what
    /// was measured, so that values that would pass can be chosen.
    @Test(.timeLimit(.minutes(30))) func aListScrollsAndARowSwipeRevealsItsAction() async throws {
        try await withApp { project in
            try await showTab("Lists", waitFor: "id:bigList", project)
            let before = try await firstRow(project)
            let scroll = try await xcdOK(["ui", "swipe", "up"], project)
            var after = before
            _ = try await eventually(within: .seconds(5)) {
                after = try await firstRow(project)
                return after - before >= 5 ? nil : "row \(after)"
            }
            measured("list swipe up: first row \(before) to \(after), command \(scroll.seconds) s")
            let scrolled = "one swipe up moved the list \(after - before) rows (first row \(before) to \(after)), "
                + "at the engine's 0.3 s and 40%; the command took \(scroll.seconds) s"
            #expect(after - before >= 5, "\(scrolled)")

            // Back to the top, where "Item 3" is.
            for _ in 1...6 {
                if try await firstRow(project) <= 1 { break }
                try await xcdOK(["ui", "swipe", "down"], project)
            }
            let swipe = try await xcdOK(["ui", "swipe", "left", "--on", "label:Item 3"], project)
            var shown: TreeElement?
            _ = try await eventually(within: .seconds(5)) {
                shown = try await tree(project).tree.elements.first { $0.label == "Remove" && $0.role == "button" }
                return shown == nil ? "no Remove button" : nil
            }
            let outcome = shown == nil ? "absent" : "shown"
            measured("row swipe left on Item 3: command \(swipe.seconds) s, Remove \(outcome)")
            let swiped = "a swipe left on Item 3 shows no Remove button, at the engine's 0.3 s and 40%; "
                + "the command took \(swipe.seconds) s"
            #expect(shown != nil, "\(swiped)")
        }
    }

    // MARK: The arrival check

    @Test(.timeLimit(.minutes(30))) func theArrivalCheckRunsThroughTheAgent() async throws {
        try await withApp { project in
            let opened = try await xcdOK(["open", "item", "id=42"], project)
            let check = opened.data["check"] as? [String: Any]
            #expect(check?["outcome"] as? String == "appeared", "\(opened.said)")
            #expect(check?["target"] as? String == "label~item?id=42", "\(opened.said)")
        }
    }

    // MARK: The agent's life

    @Test(.timeLimit(.minutes(30))) func theAgentLeavesWhenTheCloneShutsDown() async throws {
        try await withApp { project in
            let udid = try await tree(project).run.udid
            let files = agentFiles(udid, project)
            let pid = try #require(livePid(files), "no agent is running for \(udid)")
            #expect(FileManager.default.fileExists(atPath: files.driverSocket), "the agent has no socket")

            try await xcdOK(["sim", "shutdown"], project)
            let started = ContinuousClock.now
            // The agent looks at its clone every 2 s; the rest is its exit and the time a shutdown takes to show.
            let complaint = await eventually(within: .seconds(5)) {
                if kill(pid, 0) == 0 { return "agent \(pid) is still running" }
                let left = [files.driverSocket, files.driverRecord].filter(FileManager.default.fileExists(atPath:))
                return left.isEmpty ? nil : "still there: \(left)"
            }
            let took = ContinuousClock.now - started
            measured("agent gone \(took) after the shutdown command returned")
            #expect(complaint == nil, "after \(took): \(complaint ?? "")")
        }
    }

    @Test(.timeLimit(.minutes(60))) func twoWorktreesGetTwoAgents() async throws {
        try await withApp { project in
            let main = try await tree(project)
            try await xcdOK(["worktree", "create", "second"], project)
            try await xcdOK(["run"], project, worktree: "second", launchArguments: ["-probeScreens"],
                            timeout: .seconds(1800))
            try await xcdOK(["ui", "wait", "id:gearButton", "--timeout", "60s"], project, worktree: "second")
            let second = try await tree(project, worktree: "second")
            #expect(main.run.udid != second.run.udid && !second.run.udid.isEmpty, "both worktrees use one clone")

            let mainFiles = agentFiles(main.run.udid, project)
            let secondFiles = agentFiles(second.run.udid, project)
            let pids = (livePid(mainFiles), livePid(secondFiles))
            #expect(pids.0 != nil && pids.1 != nil && pids.0 != pids.1, "agents: \(pids)")
            #expect(mainFiles.driverSocket != secondFiles.driverSocket
                    && FileManager.default.fileExists(atPath: mainFiles.driverSocket)
                    && FileManager.default.fileExists(atPath: secondFiles.driverSocket), "a socket is missing")

            // Ref numbers are per worktree and never reused. Tap in the main worktree until its counter's ref number is
            // beyond every ref the second has issued, so the second cannot hold it, not even by a number's chance.
            let secondTree = try await tree(project, all: true, worktree: "second").tree
            let secondTop = secondTree.elements.compactMap { Int($0.ref?.dropFirst() ?? "") }.max() ?? 0
            var taps = 0
            var mainRef = ""
            for _ in 1...60 {
                try await xcdOK(["ui", "tap", "id:gearButton"], project)
                taps += 1
                mainRef = try #require(try await tree(project).tree.element(id: "tapCount")?.ref)
                if (Int(mainRef.dropFirst()) ?? 0) > secondTop { break }
            }
            try #require((Int(mainRef.dropFirst()) ?? 0) > secondTop, "main ref \(mainRef) never passed e\(secondTop)")
            let foreign = try await xcd(["ui", "tap", "ref:\(mainRef)"], project, worktree: "second")
            #expect(!foreign.ok && foreign.errorCode == "stale_ref", "\(foreign.said)")
            #expect(try await tree(project, worktree: "second").tree.element(id: "tapCount")?.label == "taps: 0",
                    "a tap in the main worktree reached the second")
            #expect(try await tree(project).tree.element(id: "tapCount")?.label == "taps: \(taps)")
        }
    }

    // MARK: First commands after an agent start

    /// The fixture's tap counter, as the tree reads it. A tap on the `rememberMe` row lands on its label, which flips
    /// nothing for either driver, so the gear button's counter is what shows a tap landed.
    func tapCount(_ project: TempProject) async throws -> String {
        try await tree(project).tree.element(id: "tapCount")?.label ?? "nothing"
    }

    @Test(.timeLimit(.minutes(30))) func theFirstCommandsAfterAnAgentStartWork() async throws {
        try await withApp { project in
            let udid = try await tree(project).run.udid
            let starts = agentFiles(udid, project).driverStarts
            #expect(try await tapCount(project) == "taps: 0")

            // The HID warm-up: the first tap after a start lands. The agent starts within its 10 s wait.
            try await xcdOK(["ui", "stop"], project)
            #expect(!FileManager.default.fileExists(atPath: starts), "ui stop left driver-starts.json")
            let tap = try await xcdOK(["ui", "tap", "id:gearButton"], project)
            measured("first command after ui stop (agent start, then a tap): \(tap.seconds) s")
            #expect(tap.seconds < 12, "the first command took \(tap.seconds) s")
            #expect(try await tapCount(project) == "taps: 1", "the first tap after a start did not land")

            // A stop and an immediate command is not a crash loop (the start before it was seconds ago), and the
            // button warm-up: the first Home after a start goes home.
            try await xcdOK(["ui", "stop"], project)
            #expect(!FileManager.default.fileExists(atPath: starts), "ui stop left driver-starts.json")
            let home = try await xcdOK(["ui", "button", "home"], project)
            measured("first command after a second ui stop (agent start, then Home): \(home.seconds) s")
            var state = ""
            let complaint = try await eventually(within: .seconds(5)) {
                state = try await tree(project).tree.state
                return state == "background" ? nil : state
            }
            #expect(complaint == nil, "after the first Home the app reads \(state), not background")
        }
    }
}
