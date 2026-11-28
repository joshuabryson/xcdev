import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui long-press`, `swipe`, `type`, `button`, `rotate`, `--tree`, and what happens when an action ends the app.
/// An action on a simulator goes through the real engine over a companion that answers with the recordings of the
/// sample screen (`SimulatorUIRig`); a report's wording is checked on the report itself.
@Suite struct UIActionsTests {
    let options = SimulatorUIRig.options
    static let scope = ActionScope(bundleId: SimulatorUIRig.bundle, system: false, timeout: 2, tree: false)

    /// An action's report, from a result as the engine gives it.
    static func report(_ result: ActionResult, treeAsked: Bool, _ action: String, target: String) -> UIActionReport {
        let session = RunnerSession(device: "iphone", udid: "U", restarted: false)
        return ActionDone(result: result, session: session, worktree: "feat", treeAsked: treeAsked)
            .report(action, target: target)
    }

    @Test func treeAfterATapIsPrintedUnderIt() async throws {
        var result = ActionResult(element: UIServiceTests.element, x: 201, y: 725, ms: 812)
        result.tree = UIServiceTests.tree
        let report = Self.report(result, treeAsked: true, "tapped", target: "id:signIn")
        #expect(report.text == """
        tapped button "Sign In" id=signIn at 201,725  812ms
        app dev.xcdev.App (foreground)  screen 402x874pt @3x  portrait  keyboard: hidden
        e1  button     "Sign In"  id=signIn  24,700 354x50
        e2  textField  (no label)  value=""  placeholder="Email"  id=email  24,300 354x44
        e3  button     "Allow"  57,457 288x48  disabled  selected  system
        """)
        #expect(report.tree == UIServiceTests.tree)
        // `--tree` reaches the engine, which reads the tree after the tap; without it there is none.
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        var asking = options
        asking.tree = true
        let tapped = try await rig.service.tap("id:signInButton", asking, in: &rig.ctx)
        #expect(tapped.tree?.elements.contains { $0.identifier == "signInButton" } == true)
        #expect(tapped.text.contains("\napp dev.xcdev.SampleApp (foreground)  screen 402x874pt"))
        #expect(try await rig.service.tap("id:signInButton", options, in: &rig.ctx).tree == nil)
    }

    @Test func aTreeThatCouldNotBeReadIsNoted() {
        let result = ActionResult(element: nil, x: 1, y: 2, ms: 5)
        #expect(Self.report(result, treeAsked: true, "tapped", target: "@1,2").text
                == "tapped @1,2  5ms\nnote: the tree could not be read after the action; run `xcd ui tree`")
        #expect(Self.report(result, treeAsked: false, "tapped", target: "@1,2").text == "tapped @1,2  5ms")
    }

    /// What an action that ended the app throws: the crash report from this worktree's clone, when there is one.
    @Test func anActionThatEndsTheAppReportsItsCrash() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let udid = try await rig.service.provisioner.ensure("iphone", in: &rig.ctx).udid
        let reports = rig.worktree.root + "/DiagnosticReports"
        try FileManager.default.createDirectory(atPath: reports, withIntermediateDirectories: true)
        let started = Date()
        let service = UIService(provisioner: rig.service.provisioner, detached: FakeDetachedProcesses(),
                                crashes: CrashReportLocator(directory: reports), now: { started },
                                sleep: Instant.sleep)
        let none = await service.crashed(during: "tap", since: started, options, in: rig.ctx)
        #expect(none.code == .appCrashed && none.code.exitCode == 1)
        #expect(none.message == "the app stopped running during the tap (no crash report found)")
        #expect(none.next == "see its last output with `xcd logs --app`, then start it again with `xcd run`")

        // Another worktree's clone can run the same app: its crash, in the folder every simulator shares,
        // is not this one's.
        let file = reports + "/SampleApp-2026-10-04-191010.ips"
        try Fixture.string("crash-sim.ips").write(toFile: file, atomically: true, encoding: .utf8)
        let others = await service.crashed(during: "tap", since: started, options, in: rig.ctx)
        #expect(others.message == "the app stopped running during the tap (no crash report found)")

        // The build's process is "SampleApp", so its report is SampleApp-*.ips, from this worktree's simulator.
        try Fixture.crashReport(in: udid).write(toFile: file, atomically: true, encoding: .utf8)
        let crash = await service.crashed(during: "tap", since: started, options, in: rig.ctx)
        #expect(crash.code == .appCrashed && crash.message.hasPrefix("the app crashed during the tap: EXC_"),
                "\(crash)")
        #expect(crash.details.last == "report: \(file)" && crash.details.count > 1)
        #expect(crash.next == "fix the crash, then start the app again with `xcd run`")

        // Another app's process name isn't known, so no report is looked for.
        var other = options
        other.bundle = "com.example.other"
        let unknown = await service.crashed(during: "tap", since: started, other, in: rig.ctx)
        #expect(unknown.message == "the app stopped running during the tap (no crash report found)")
    }

    @Test func aLongPressSendsItsDurationAndReportsIt() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let report = try await rig.service.longPress("id:signInButton", duration: .milliseconds(2500), options,
                                                     in: &rig.ctx)
        #expect(report.text.hasPrefix(#"long-pressed button "Sign In" id=signInButton at 201,314 for 2.5s  "#))
        #expect(companion.hidStreams.count == 1 && companion.hidStreams[0].contains { $0.delay.duration == 2.5 })
        for bad in [Duration.milliseconds(50), .seconds(21)] {
            let error = await #expect(throws: XcdError.self) {
                _ = try await rig.service.longPress("id:signInButton", duration: bad, options, in: &rig.ctx)
            }
            #expect(error?.code == .usage && error?.next == "pass a duration like 1s or 2.5s")
        }
        #expect(companion.hidStreams.count == 1)
    }

    @Test func aDirectionSwipeNamesItsElementOrTheScreen() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        var withRole = options
        withRole.role = "button"
        let swipe = SwipeOptions(direction: "up", on: "id:signInButton", from: nil, to: nil)
        #expect(try rig.service.swipeRequest(swipe, withRole, in: rig.ctx)
                == SwipeRequest(scope: Self.scope, direction: .up,
                                on: ElementQuery(target: .id("signInButton"), role: "button", index: nil),
                                from: nil, to: nil))
        let report = try await rig.service.swipe(swipe, withRole, in: &rig.ctx)
        #expect(report.text.hasPrefix(#"swiped up on button "Sign In" id=signInButton at 201,314 to 201,293.2  "#))
        #expect(report.toX == 201 && report.toY == 293.2)
    }

    @Test func aSwipeAcrossTheScreenOrBetweenPointsSaysWhereItWent() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let across = SwipeOptions(direction: "up", on: nil, from: nil, to: nil)
        #expect(try rig.service.swipeRequest(across, options, in: rig.ctx)
                == SwipeRequest(scope: Self.scope, direction: .up, on: nil, from: nil, to: nil))
        #expect(try await rig.service.swipe(across, options, in: &rig.ctx).text
                    .hasPrefix("swiped up on the screen from 201,437 to 201,87.4  "))
        let between = SwipeOptions(direction: nil, on: nil, from: "201,437", to: "@201,87.4")
        #expect(try rig.service.swipeRequest(between, options, in: rig.ctx)
                == SwipeRequest(scope: Self.scope, direction: nil, on: nil,
                                from: ScreenPoint(x: 201, y: 437), to: ScreenPoint(x: 201, y: 87.4)))
        #expect(try await rig.service.swipe(between, options, in: &rig.ctx).text
                    .hasPrefix("swiped from 201,437 to 201,87.4  "))
    }

    @Test func aSwipeThatCannotBeReadIsAUsageError() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let neither = "a swipe needs a direction, or both --from and --to"
        let cases: [(SwipeOptions, String)] = [
            (SwipeOptions(direction: nil, on: nil, from: nil, to: nil), neither),
            (SwipeOptions(direction: nil, on: nil, from: "1,2", to: nil), neither),
            (SwipeOptions(direction: nil, on: "id:list", from: "1,2", to: "3,4"), neither),
            (SwipeOptions(direction: "sideways", on: nil, from: nil, to: nil), "'sideways' is not a direction"),
            (SwipeOptions(direction: "up", on: nil, from: "1,2", to: "3,4"),
             "a direction and --from/--to can't be combined"),
            (SwipeOptions(direction: "up", on: "@1,2", from: nil, to: nil), "--on takes an element, not a point"),
            (SwipeOptions(direction: "up", on: "the list", from: nil, to: nil), "'the list' is not a target"),
            (SwipeOptions(direction: nil, on: nil, from: "left", to: "3,4"), "--from left is not a point"),
        ]
        for (swipe, message) in cases {
            let error = await #expect(throws: XcdError.self) {
                _ = try await rig.service.swipe(swipe, options, in: &rig.ctx)
            }
            #expect(error?.code == .usage && error?.message == message && error?.next?.isEmpty == false, "\(message)")
        }
        #expect(companion.calls.isEmpty && rig.detached.starts.isEmpty)
    }
}
