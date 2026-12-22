import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui tree`, `tap`, `wait`, and `stop`: the requests the service makes of the engine, what it makes of the
/// engine's answers, and the reports. A simulator request goes through the real engine over a companion that answers
/// with the recordings of the sample screen (`SimulatorUIRig`).
@Suite struct UIServiceTests {
    static let element = TreeElement(ref: "e1", role: "button", label: "Sign In", identifier: "signIn", value: nil,
                                     placeholder: nil, frame: ScreenRect(x: 24, y: 700, w: 354, h: 50), depth: 3,
                                     enabled: true, selected: false, source: .app, offscreen: false, window: 0)
    static let tree = TreeResult(bundleId: "dev.xcdev.App", state: "foreground",
                                 screen: ScreenRect(x: 0, y: 0, w: 402, h: 874), scale: 3, orientation: "portrait",
                                 keyboard: false, elements: [
        element,
        TreeElement(ref: "e2", role: "textField", label: "", identifier: "email", value: "", placeholder: "Email",
                    frame: ScreenRect(x: 24, y: 300, w: 354, h: 44), depth: 3, enabled: true, selected: false,
                    source: .app, offscreen: false, window: 0),
        TreeElement(ref: "e3", role: "button", label: "Allow", identifier: "", value: nil, placeholder: nil,
                    frame: ScreenRect(x: 57, y: 457, w: 288, h: 48), depth: 1, enabled: false, selected: true,
                    source: .system, offscreen: false, window: 0),
    ])

    @Test func aCoveredRowHasTheCoveredTagAfterSystem() {
        var covered = Self.element
        covered.covered = true
        var both = Self.tree.elements[2]
        both.covered = true
        let rows = UIText.rows([covered, both])
        #expect(rows[0].hasSuffix("  covered"))
        #expect(rows[1].hasSuffix("  system  covered"))
    }

    let options = SimulatorUIRig.options

    @Test func theTreeReportHasTheDocumentedShape() async throws {
        let report = UITreeReport(device: "iphone", udid: "U", restarted: false, tree: Self.tree, worktree: "feat")
        #expect(report.text == """
        app dev.xcdev.App (foreground)  screen 402x874pt @3x  portrait  keyboard: hidden
        e1  button     "Sign In"  id=signIn  24,700 354x50
        e2  textField  (no label)  value=""  placeholder="Email"  id=email  24,300 354x44
        e3  button     "Allow"  57,457 288x48  disabled  selected  system
        """)
        // A tree read from the clone has the same shape.
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let read = try await rig.service.tree(all: false, options, in: &rig.ctx)
        #expect(read.text.hasPrefix("app dev.xcdev.SampleApp (foreground)  screen 402x874pt @3x  portrait  "
            + "keyboard: hidden\n"))
        #expect(try read.device == "iphone" && read.udid == rig.udid() && !read.restarted)
    }

    @Test func theBundleComesFromTheBuildABundleFlagOrSystem() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        var custom = options
        custom.bundle = "com.apple.Preferences"
        var system = options
        system.system = true
        #expect(try rig.service.bundleId(options, in: rig.ctx) == SimulatorUIRig.bundle)
        #expect(try rig.service.bundleId(custom, in: rig.ctx) == "com.apple.Preferences")
        #expect(try rig.service.bundleId(system, in: rig.ctx) == nil)
        try AppStateStore.save(AppState(), rig.ctx.paths)                  // no build
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        }
        #expect(error?.code == .appNotBuilt)
        #expect(error?.next == "pass --bundle <id>, use --system for the Home Screen, "
                + "or build first with `xcd build --device iphone`")
    }

    /// idb drives simulators only: a phone is refused before a clone or a companion is started.
    @Test func uiTreeRefusesAPhone() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()],
                                     yaml: DeviceProvisionerPhoneTests.withPhone(SimulatorUIRig.yaml))
        defer { rig.remove() }
        var onPhone = options
        onPhone.device = "phone"
        let error = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tree(all: false, onPhone, in: &rig.ctx)
        }
        #expect(error?.code == .platformUnsupported && error?.message == DeviceProvisionerPhoneTests.refusal)
        #expect(rig.worktree.runner.calls.isEmpty && rig.detached.starts.isEmpty)
    }

    /// `--all` lists what is off the screen; without it, only what is on it. The lists screen has cards scrolled off
    /// to the right.
    @Test func treeAllListsWhatIsOffTheScreen() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion("lists")])
        defer { rig.remove() }
        let all = try await rig.service.tree(all: true, options, in: &rig.ctx).tree.elements
        let visible = try await rig.service.tree(all: false, options, in: &rig.ctx).tree.elements
        #expect(all.contains { $0.label == "Card 6" && $0.offscreen })
        #expect(!visible.contains { $0.label == "Card 6" } && !visible.contains(where: \.offscreen))
        #expect(visible.contains { $0.label == "Card 1" })
    }

    @Test func aTapReportsWhatItHit() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        var withRole = options
        withRole.role = "button"
        #expect(try rig.service.targetRequest("label:Sign In", gone: false, withRole, in: rig.ctx)
                == TargetRequest(bundleId: SimulatorUIRig.bundle, system: false, target: .label("Sign In"),
                                 role: "button", index: nil, timeout: 2, gone: false))
        let report = try await rig.service.tap("label:Sign In", withRole, in: &rig.ctx)
        #expect(report.text.hasPrefix(#"tapped button "Sign In" id=signInButton at 201,314  "#)
                && report.text.hasSuffix("ms"))
        #expect(companion.hidStreams.count == 1)
        let bad = await #expect(throws: XcdError.self) {
            _ = try await rig.service.tap("Sign In", options, in: &rig.ctx)
        }
        #expect(bad?.code == .usage && bad?.next == "use " + TargetParser.forms)
        #expect(companion.hidStreams.count == 1)
    }

    @Test func runnerFailuresBecomeErrorsThatSayWhatToDo() {
        func error(_ failure: RunnerFailure, _ target: String = "label:Sign Inn") -> XcdError {
            UIRunnerErrors.error(failure, target: target, timeout: .seconds(2))
        }
        let notFound = error(RunnerFailure(code: RunnerFailure.Code.notFound, message: "no element matches",
                                           seen: ["Sign In", "signIn", "Email", "Welcome back"]))
        #expect(notFound.code == .elementNotFound && notFound.message == "no element matches label:Sign Inn")
        #expect(notFound.next == "closest on screen: Sign In, signIn; run `xcd ui tree` to see everything")

        let offscreen = error(RunnerFailure(code: RunnerFailure.Code.notHittable, message: "the element is off screen",
                                            frame: ScreenRect(x: 24, y: 3574, w: 100, h: 44)), "id:far")
        #expect(offscreen.code == .elementNotHittable && offscreen.message == "id:far is off screen (24,3574 100x44)")
        #expect(offscreen.next == "scroll it into view, then retry; `xcd ui tree --all` lists off-screen elements")

        let ambiguous = error(RunnerFailure(code: RunnerFailure.Code.ambiguous, message: "2 elements match",
                                            candidates: [Self.element, Self.element]), "label:Delete")
        #expect(ambiguous.code == .elementAmbiguous && ambiguous.details.count == 2)
        #expect(ambiguous.next == "pick one: pass `ref:eN` (or just `eN`) from the list, "
                + "`--index <n>` (0 is the first), or `--role <role>`")

        let gone = error(RunnerFailure(code: RunnerFailure.Code.staleRef,
                                       message: "that ref no longer names one element on screen"), "ref:e9")
        #expect(gone.code == .staleRef && gone.message == "ref:e9 no longer names one element on screen")
        #expect(gone.next == "run `xcd ui tree` and use a ref from it")
        // A ref of an earlier tree, as an agent that kept one would give it: the answer says why it is refused.
        let unknown = error(RunnerFailure(code: RunnerFailure.Code.staleRef, message: RunnerEngine.unknownRef), "e5")
        #expect(unknown.code == .staleRef && unknown.message == "e5 is not a ref of the latest tree")
        #expect(unknown.next == "a ref lasts while each new tree lists its element; "
                + "run `xcd ui tree` and use a ref from it, "
                + "or aim with `id:` or `label:`, which need no tree")

        let inner = error(RunnerFailure(code: RunnerFailure.Code.internal, message: "the tap failed",
                                        issues: ["Failed to tap"]), "id:x")
        #expect(inner.code == .runnerFailed && inner.details == ["Failed to tap"])
    }

    @Test func aWaitReportsWhatItFoundOrTimesOut() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let found = try await rig.service.wait("id:signInButton", gone: false, options, in: &rig.ctx)
        #expect(found.text.hasPrefix(#"found button "Sign In" id=signInButton after "#) && found.text.hasSuffix("ms"))
        #expect(try rig.service.targetRequest("id:spinner", gone: true, options, in: rig.ctx).gone)
        let gone = try await rig.service.wait("id:spinner", gone: true, options, in: &rig.ctx)
        #expect(gone.text.hasPrefix("id:spinner is gone after ") && gone.element == nil)
        // An element that never came: the engine's answer, and what the person reads.
        let never = RunnerFailure(code: RunnerFailure.Code.waitTimeout, message: "the element did not appear",
                                  seen: ["Sign In", "Email"])
        let late = UIRunnerErrors.error(never, target: "id:later", timeout: .seconds(1))
        #expect(late.code == .waitTimeout && late.message == "id:later did not appear within 1.0s")
        #expect(late.next == "on screen now: Sign In, Email; run `xcd ui tree`")
        let report = UIWaitReport(target: "id:signIn", gone: false, element: Self.element, ms: 320, restarted: false,
                                  device: "iphone", udid: "U", worktree: "feat")
        #expect(report.text == #"found button "Sign In" id=signIn after 320ms"#)
    }

    /// A clone a command has made, with a companion running and refs saved.
    func running() async throws -> SimulatorUIRig {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        _ = try await rig.service.tree(all: false, options, in: &rig.ctx)
        return rig
    }

    static func refs(_ rig: SimulatorUIRig) -> String { SimulatorRefStore.file(rig.ctx.paths, device: "iphone") }

    @Test func uiStopStopsTheCompanionAndForgetsTheRefs() async throws {
        let rig = try await running()
        defer { rig.remove() }
        let (files, refs) = (try rig.files(), Self.refs(rig))
        let pid = try #require(try rig.record()?.pid)
        #expect(Disk.exists(refs))
        // An earlier xcd's agent files are cleared too.
        try Data("{}".utf8).write(to: URL(fileURLWithPath: files.driverRecord))
        // And a released xcd's UI runner on the clone is stopped, and its record removed.
        rig.worktree.runner.stub(["ps"], stdout: CompanionLeftoverRunnerTests.listing(11))
        let home = rig.service.companions.globalPaths
        let runner = CompanionLeftoverRunnerTests.runner(udid: try rig.udid(), in: home)
        rig.detached.adopt(ProcessIdentity(pid: 11, startTime: 1, arguments: runner))
        let record = try CompanionLeftoverRunnerTests.record(in: rig.ctx.paths)
        let report = try await rig.service.stop(device: nil, in: &rig.ctx)
        #expect(report.stopped == ["stopped idb's companion", "removed the leftover sim agent files",
                                   "stopped a leftover UI runner", "removed the leftover UI runner record",
                                   "forgot the refs of iphone",
                                  ])
        #expect(try rig.record() == nil && !Disk.exists(refs) && !Disk.exists(files.driverRecord))
        #expect(!Disk.exists(record))
        #expect(rig.detached.stops.contains { $0.pid == pid })
        #expect(rig.detached.stops.contains(.init(pid: 11, signal: SIGTERM)))
        // Nothing is left to stop: one line says so, and the refs line stays.
        let again = try await rig.service.stop(device: nil, in: &rig.ctx)
        #expect(again.stopped == ["nothing was running for iphone", "no refs to forget for iphone"])
    }

    /// A held `ui.lock` is a live command: stopping its companion under it would make it restart and maybe resend.
    @Test func uiStopWhileACommandRunsIsRefused() async throws {
        let rig = try await running()
        defer { rig.remove() }
        let (files, refs) = (try rig.files(), Self.refs(rig))
        let held: Void? = try await FileLock.withLockIfFree(at: files.uiLock) {
            let error = await #expect(throws: XcdError.self) {
                _ = try await rig.service.stop(device: nil, in: &rig.ctx)
            }
            #expect(error == UIService.busy)
        }
        #expect(held != nil)
        #expect(try rig.record() != nil && Disk.exists(refs))
    }

    /// With no clone there is nothing to stop, and `ui stop` does not make or boot one to find out.
    @Test func uiStopWithNoCloneBootsNothing() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let report = try await rig.service.stop(device: nil, in: &rig.ctx)
        #expect(report.stopped == ["nothing was running for iphone", "no refs to forget for iphone"])
        #expect(!rig.worktree.runner.commandLines.contains { $0.contains("simctl") })
        #expect(rig.detached.starts.isEmpty && rig.ctx.state.devices.isEmpty)
    }
}
