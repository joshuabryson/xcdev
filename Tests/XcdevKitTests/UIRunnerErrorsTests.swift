import Testing
@testable import XcdevKit

/// The Mac driver's and the simulator driver's refusals and failures, as xcd errors with their own `next:`.
@Suite struct UIRunnerErrorsTests {
    func error(_ code: String, _ message: String) -> XcdError {
        UIRunnerErrors.error(RunnerFailure(code: code, message: message), target: "id:name", timeout: .seconds(1))
    }

    /// The message names the keyboard, so it must not get the simulator's "dismiss the keyboard" advice.
    @Test func aFieldThatWouldNotTakeFocusSaysToLookAtTheWindow() {
        let refused = error(RunnerFailure.Code.notHittable, "the element would not take keyboard focus")
        #expect(refused.code == .elementNotHittable
                && refused.message == "id:name is not hittable: would not take keyboard focus")
        #expect(refused.next == "the window may be minimized or mostly off screen: `xcd ui screenshot` to see it, "
                + "or name another field")
    }

    @Test func anElementWithNoPressActionSaysToGiveItOne() {
        let refused = error(RunnerFailure.Code.notHittable, "the element has no press action")
        #expect(refused.code == .elementNotHittable && refused.message == "id:name has no press action")
        #expect(refused.next == "give the view an accessibility action or identifier, or tap an element inside it")
    }

    @Test func aSwipeOnAnElementOutsideAnyScrollAreaSaysWhereToSwipe() {
        let refused = error(RunnerFailure.Code.notHittable, "no scroll area encloses it")
        #expect(refused.code == .elementNotHittable
                && refused.message == "id:name is not hittable: no scroll area encloses it")
        #expect(refused.next == "name an element inside a scroll view, or swipe without --on")
    }

    /// `RunnerEngine.tree` wraps every read failure as `internal`, with the driver's message inside its own.
    @Test func anAppThatDoesNotAnswerIsRunnerFailedNamingTheSystemPrompt() {
        let failed = error(RunnerFailure.Code.internal, "could not read the screen: \(MacDriver.notAnswering)")
        #expect(failed.code == .runnerFailed && failed.message == MacDriver.notAnswering)
        #expect(failed.next
                == "run `xcd ui screenshot` to see the window, or ask the user whether a system prompt is up")
        let keyboard = error(RunnerFailure.Code.notHittable, "the element is covered by the keyboard")
        #expect(keyboard.next == "dismiss the keyboard first (tap its Return or Done key), then retry")
    }

    /// Text with a character idb cannot type says how to paste it instead.
    @Test func untypeableTextSaysPaste() {
        let refused = error(RunnerFailure.Code.unsupported, "\(SimulatorDriver.untypeable); it cannot type: é")
        #expect(refused.code == .platformUnsupported
                && refused.message == "idb types only characters on a US keyboard; it cannot type: é")
        #expect(refused.next == SimulatorDriver.pasteNext)
        let absent = error(RunnerFailure.Code.unsupported, "this device has no action button")
        #expect(absent.next
                == "pick a device from .xcdev.yml that can do this with `--device <name>`, or leave this step out")
    }

    /// The driver's read of an app whose tree stayed empty, as an action's failure and wrapped in the tree's words.
    @Test func anEmptyTreeSaysRelaunch() {
        let empty = RunnerFailure(code: RunnerFailure.Code.internal, message: SimulatorDriver.emptyTree)
        for message in [SimulatorDriver.emptyTree, "could not read the screen: \(empty)"] {
            let failed = error(RunnerFailure.Code.internal, message)
            #expect(failed.code == .runnerFailed && failed.message == "the app's accessibility tree is empty")
            #expect(failed.next == "relaunch the app with `xcd run` or `xcd launch`; xcd turns on its accessibility "
                + "before every launch it makes and every companion it starts")
        }
    }

    @Test func behindAnAlertSaysAnswerTheAlert() {
        let refused = error(RunnerFailure.Code.notHittable, RunnerEngine.behindAlert)
        #expect(refused.code == .elementNotHittable)
        #expect(refused.next == "answer the alert: `xcd ui tap --system <button>`")
    }

    /// A tap the engine refused because `clause` covers the element, at Show sheet's frame.
    func covered(_ clause: String) -> XcdError {
        let failure = RunnerFailure(code: RunnerFailure.Code.notHittable, message: "the element is \(clause)",
                                    frame: ScreenRect(x: 16, y: 355, w: 370, h: 52))
        return UIRunnerErrors.error(failure, target: "id:showSheet", timeout: .seconds(1))
    }

    @Test func anElementBehindASheetSaysCloseItFirst() {
        let refused = covered(CoverRule.sheetClause)
        #expect(refused.code == .elementNotHittable
                && refused.message == "id:showSheet is behind a sheet, dialog or popover (16,355 370x52)")
        #expect(refused.next == "close it first with its own close or cancel button (`xcd ui tree` lists it after the "
                + "covered elements), then retry")
        #expect(refused.next?.contains("scroll") == false)
    }

    /// The alert's label is the app's own words, so a word of another reason in it does not change the advice.
    @Test func anElementBehindTheAppsAlertSaysTapOneOfItsButtonsFirst() {
        let alertNext = "tap one of the alert's buttons first (`xcd ui tree` lists them after the covered elements), "
            + "then retry"
        let refused = covered(CoverRule.alertClause("Probe alert"))
        #expect(refused.code == .elementNotHittable
                && refused.message == "id:showSheet is behind the app's alert \"Probe alert\" (16,355 370x52)")
        #expect(refused.next == alertNext && refused.next?.contains("scroll") == false)
        #expect(covered(CoverRule.alertClause("Sync disabled: no keyboard")).next == alertNext)
    }

    /// A wait that timed out on Show sheet, blocked for `reason`.
    func waitBlocked(_ reason: String, gone: Bool = false) -> XcdError {
        let failure = RunnerFailure(code: RunnerFailure.Code.waitTimeout,
                                    message: gone ? "the element is still on screen" : "the element did not appear",
                                    seen: ["Close"], reason: reason)
        return UIRunnerErrors.error(failure, target: "id:showSheet", timeout: .seconds(1))
    }

    /// What blocks the element follows the wait's words, and says what to do instead of what is on screen.
    @Test func aWaitThatSaysWhatBlocksItsElementSaysWhatToDo() {
        let sheet = waitBlocked("it is " + CoverRule.sheetClause)
        #expect(sheet.code == .waitTimeout
                && sheet.message == "id:showSheet did not appear within 1.0s: it is behind a sheet, dialog or popover")
        #expect(sheet.next == "close it first with its own close or cancel button (`xcd ui tree` lists it after the "
                + "covered elements), then retry")
        let stays = waitBlocked("it is " + CoverRule.sheetClause, gone: true)
        #expect(stays.message == "id:showSheet is still on screen after 1.0s: it is behind a sheet, dialog or popover")
        let alert = waitBlocked("it is " + CoverRule.alertClause("Sync disabled: no keyboard"))
        #expect(alert.message == "id:showSheet did not appear within 1.0s: it is behind the app's alert \"Sync "
                + "disabled: no keyboard\"")
        #expect(alert.next == "tap one of the alert's buttons first (`xcd ui tree` lists them after the covered "
                + "elements), then retry")
        let far = waitBlocked("it is in the tree, but its centre is off the screen (frame 24,3600 100x44; screen "
                              + "402x874)")
        #expect(far.next == "scroll it into view, then retry; `xcd ui tree --all` lists off-screen elements")
    }

    @Test func aWaitBehindAnAlertSaysTheSame() {
        let refused = error(RunnerFailure.Code.waitTimeout, RunnerEngine.behindAlert)
        #expect(refused.code == .waitTimeout
                && refused.message == "id:name could not be seen within 1.0s: the app is behind a system alert")
        #expect(refused.next == "answer the alert: `xcd ui tap --system <button>`")
    }
}
