import Foundation

/// The UI driver's failure codes as xcd errors that say what to do next. Every code the driver can send has
/// an entry; one xcd doesn't know is reported as `runner_failed` with the code in the message.
enum UIRunnerErrors {
    typealias Mapper = @Sendable (_ failure: RunnerFailure, _ target: String, _ timeout: Duration) -> XcdError

    static let mappers: [String: Mapper] = [
        RunnerFailure.Code.notFound: notFound,
        RunnerFailure.Code.notHittable: notHittable,
        RunnerFailure.Code.ambiguous: ambiguous,
        RunnerFailure.Code.staleRef: staleRef,
        RunnerFailure.Code.waitTimeout: waitTimeout,
        RunnerFailure.Code.appNotForeground: appNotForeground,
        RunnerFailure.Code.appCrashed: appCrashed,
        RunnerFailure.Code.unsupported: unsupported,
        RunnerFailure.Code.nothingFocused: nothingFocused,
        RunnerFailure.Code.badRequest: badRequest,
        RunnerFailure.Code.internal: internalFailure,
    ]

    static func error(_ failure: RunnerFailure, target: String, timeout: Duration) -> XcdError {
        guard let mapper = mappers[failure.code] else {
            return XcdError(.runnerFailed, "the UI driver reported \(failure.code): \(failure.message)",
                            next: "run `xcd ui stop`, then retry; `xcd doctor` if it keeps happening",
                            details: failure.issues)
        }
        return mapper(failure, target, timeout)
    }

    /// A scroll-to's failure: its own words when the engine says why it stopped, else what any action's failure says.
    /// `within` is the `--in` text, if one was given.
    static func scrollTo(_ failure: RunnerFailure, target: String, within: String? = nil, direction: ScrollDirection,
                         timeout: Duration) -> XcdError {
        guard let stop = failure.scroll else { return scrollLookup(failure, target: target, within: within, timeout) }
        let command = "`xcd ui scroll-to \(target) \(direction.opposite.rawValue)`"
        let back = "scroll the other way: " + command
        let drags = "\(stop.drags) drag\(stop.drags == 1 ? "" : "s") \(direction.rawValue)"
        let list = "name the list with --in; `xcd ui tree` shows what is on screen"
        switch stop.kind {
        case .ended:
            return XcdError(.elementNotFound, "\(target) was not found: the list ended after \(drags)",
                            next: "check the name with `xcd ui tree --all`, or " + back)
        case .stuck:
            return XcdError(.elementNotFound, "\(target) was not found, and the list did not move",
                            next: "check the name with `xcd ui tree --all`, scroll the other way (\(command)), or "
                                + "name the list with --in")
        case .noList:
            return XcdError(.elementNotFound, "\(target) was not found: there is no list there", next: list)
        case .otherSide:
            return XcdError(.elementNotFound, "\(target) is \(direction.otherSide)", next: back)
        case .timedOut:
            return XcdError(.waitTimeout,
                            "\(target) was not found within \(DurationText.format(timeout)) (\(drags); the list had "
                                + "not ended)",
                            next: "give it longer with --timeout, or scroll from nearer first")
        }
    }

    /// A scroll-to's failure with no stop. A missing target is a stop, and several matches of it are candidates, so
    /// a not found or an ambiguous failure is the `--in` element's lookup: only the first look makes it.
    static func scrollLookup(_ failure: RunnerFailure, target: String, within: String?,
                             _ timeout: Duration) -> XcdError {
        guard let within else { return error(failure, target: target, timeout: timeout) }
        switch failure.code {
        case RunnerFailure.Code.ambiguous:
            return XcdError(.elementAmbiguous,
                            "\(within) matches \(failure.candidates.count) elements, and --in names one list",
                            next: "name the list by an id only it has, e.g. --in id:<list id>; `xcd ui tree` shows "
                                + "the ids",
                            details: UIText.rows(failure.candidates))
        case RunnerFailure.Code.notFound:
            return error(failure, target: within, timeout: timeout)
        default:
            return error(failure, target: target, timeout: timeout)
        }
    }

    static func notFound(_ failure: RunnerFailure, target: String, _: Duration) -> XcdError {
        let wanted = text(of: target)
        let close = Suggest.closest(to: wanted, in: failure.seen, limit: 5)
        return XcdError(.elementNotFound, "\(failure.message) \(target)",
                        next: close.isEmpty ? "run `xcd ui tree` to see what is on screen"
                                            : "closest on screen: \(close.joined(separator: ", ")); run `xcd ui tree` "
                                                + "to see everything")
    }

    /// The text a target looks for, without its `id:`, `label:`, `label~`, or `ref:` prefix, to compare with what is on
    /// screen.
    static func text(of target: String) -> String {
        switch TargetParser.parse(target) {
        case .success(.id(let text)), .success(.label(let text)), .success(.labelContains(let text)),
             .success(.ref(let text)):
            return text
        case .success(.point), .failure:
            return target
        }
    }

    /// What to do for an element a sheet, dialog, popover or the app's alert covers, by its cover clause: close what
    /// covers it first. Never tap the dismiss region: its centre can fall inside the sheet.
    static let coverNexts: [(reason: String, next: String)] = [
        (CoverRule.alertClause(""),
         "tap one of the alert's buttons first (`xcd ui tree` lists them after the covered elements), then retry"),
        (CoverRule.sheetClause,
         "close it first with its own close or cancel button (`xcd ui tree` lists it after the covered elements), "
             + "then retry"),
    ]

    /// What to do for each reason an element is not hittable, by a word of the reason, the first match winning. The
    /// cover's come first: the app's alert's label is the app's own words, and may hold a word of any reason below.
    /// The Mac driver's refusals come next: "would not take keyboard focus" names the keyboard, but no keyboard is up.
    static let notHittableNexts: [(reason: String, next: String)] = coverNexts + [
        ("would not take keyboard focus",
         "the window may be minimized or mostly off screen: `xcd ui screenshot` to see it, or name another field"),
        ("has no press action", "give the view an accessibility action or identifier, or tap an element inside it"),
        ("no scroll area encloses it", "name an element inside a scroll view, or swipe without --on"),
        ("disabled", "it can't be tapped while disabled; do what enables it first"),
        (RunnerEngine.behindAlert, "answer the alert: `xcd ui tap --system <button>`"),
        ("system alert", "answer the system alert first (`xcd ui tree` lists its buttons), then retry"),
        ("keyboard", "dismiss the keyboard first (tap its Return or Done key), then retry"),
        ("no size",
         "wait for it to lay out (`xcd ui wait`), then retry; `xcd ui tree --all` lists every element"),
    ]

    /// What to do for an element that is off the screen.
    static let offScreenNext = "scroll it into view, then retry; `xcd ui tree --all` lists off-screen elements"

    /// What to do for an element a wait or a check found in the tree but could not use, by the engine's `reason`:
    /// close what covers it, or scroll to it.
    static func next(for reason: String) -> String {
        coverNexts.first { reason.contains($0.reason) }?.next ?? offScreenNext
    }

    /// The runner says why: disabled, no size, off screen, covered by a system alert or the keyboard, or behind a
    /// sheet, dialog, popover or the app's alert; the Mac driver also says when an element takes no focus, has no
    /// press action, or is in no scroll area.
    static func notHittable(_ failure: RunnerFailure, target: String, _: Duration) -> XcdError {
        let reason = failure.message.hasPrefix("the element ")
            ? String(failure.message.dropFirst("the element ".count)) : failure.message
        let said = reason.hasPrefix("is ") || reason.hasPrefix("has ") ? reason : "is not hittable: \(reason)"
        let message = "\(target) \(said)" + (failure.frame.map { " (\($0.text))" } ?? "")
        let next = notHittableNexts.first { failure.message.contains($0.reason) }?.next ?? offScreenNext
        return XcdError(.elementNotHittable, message, next: next)
    }

    static func ambiguous(_ failure: RunnerFailure, target: String, _: Duration) -> XcdError {
        XcdError(.elementAmbiguous, "\(failure.candidates.count) elements match \(target)",
                 next: "pick one: pass `ref:eN` (or just `eN`) from the list, `--index <n>` (0 is the first), or "
                     + "`--role <role>`",
                 details: UIText.rows(failure.candidates))
    }

    /// A ref that is in no table is from an earlier tree (or was never given out); one that is has lost its
    /// element.
    static func staleRef(_ failure: RunnerFailure, target: String, _: Duration) -> XcdError {
        guard failure.message == RunnerEngine.unknownRef else {
            return XcdError(.staleRef, "\(target) no longer names one element on screen",
                            next: "run `xcd ui tree` and use a ref from it")
        }
        return XcdError(.staleRef, "\(target) is not a ref of the latest tree",
                        next: "a ref lasts while each new tree lists its element; run `xcd ui tree` and use a ref "
                            + "from it, or aim with `id:` or `label:`, which need no tree")
    }

    static func waitTimeout(_ failure: RunnerFailure, target: String, timeout: Duration) -> XcdError {
        if failure.message == RunnerEngine.behindAlert {
            return XcdError(.waitTimeout,
                            "\(target) could not be seen within \(DurationText.format(timeout)): "
                                + RunnerEngine.behindAlert,
                            next: "answer the alert: `xcd ui tap --system <button>`")
        }
        let appeared = failure.message.contains("did not appear")
        let what = appeared ? "did not appear within" : "is still on screen after"
        let said = "\(target) \(what) \(DurationText.format(timeout))"
        if let reason = failure.reason {
            return XcdError(.waitTimeout, "\(said): \(reason)", next: next(for: reason))
        }
        return XcdError(.waitTimeout, said,
                        next: failure.seen.isEmpty ? "run `xcd ui tree`"
                                                   : "on screen now: \(seenNames(failure.seen)); run `xcd ui tree`")
    }

    /// The names on screen as an error lists them: the first eight.
    static func seenNames(_ seen: [String]) -> String {
        seen.prefix(8).joined(separator: ", ")
    }

    static func appNotForeground(_ failure: RunnerFailure, target: String, _: Duration) -> XcdError {
        XcdError(.elementNotFound, "\(target): the app isn't in the foreground (\(failure.message))",
                 next: "bring the app to the foreground with `xcd launch` or `xcd run`, then retry")
    }

    /// `UIService` adds the crash report when it can find one; this is the error without it.
    static func appCrashed(_ failure: RunnerFailure, target _: String, _: Duration) -> XcdError {
        XcdError(.appCrashed, failure.message,
                 next: "see its last output with `xcd logs --app`, then start it again with `xcd run`")
    }

    static func unsupported(_ failure: RunnerFailure, target _: String, _: Duration) -> XcdError {
        // Text with a character the simulator driver has no key for, which can be pasted instead.
        if failure.message.contains(SimulatorDriver.untypeable) {
            return XcdError(.platformUnsupported, failure.message, next: SimulatorDriver.pasteNext)
        }
        return XcdError(.platformUnsupported, failure.message,
                        next: "pick a device from .xcdev.yml that can do this with `--device <name>`, or leave this "
                            + "step out")
    }

    static func badRequest(_ failure: RunnerFailure, target _: String, _: Duration) -> XcdError {
        XcdError(.runnerFailed, "the UI driver refused the request: \(failure.message)",
                 next: "this is likely an xcd bug; run `xcd ui stop`, then retry", details: failure.issues)
    }

    /// Text was typed with no field focused.
    static func nothingFocused(_ failure: RunnerFailure, target _: String, _: Duration) -> XcdError {
        XcdError(.elementNotFound, "nothing has keyboard focus, so there was nowhere to type",
                 next: "focus a field first: pass `--into <target>`, or tap it", details: failure.issues)
    }

    static func internalFailure(_ failure: RunnerFailure, target: String, timeout: Duration) -> XcdError {
        // The Mac driver's timeout, which `RunnerEngine.tree` wraps in its own words.
        if failure.message.contains(MacDriver.notAnswering) {
            return XcdError(.runnerFailed, MacDriver.notAnswering,
                            next: "run `xcd ui screenshot` to see the window, or ask the user whether a system prompt "
                                + "is up")
        }
        // The simulator driver's read of an app whose accessibility is off, or not up yet after its launch.
        if failure.message.contains(SimulatorDriver.emptyTreeWords) {
            return XcdError(.runnerFailed, SimulatorDriver.emptyTree,
                            next: "relaunch the app with `xcd run` or `xcd launch`; xcd turns on its accessibility "
                                + "before every launch it makes and every companion it starts")
        }
        // XCTest's own words when text is typed with no field focused.
        if failure.issues.contains(where: { $0.localizedCaseInsensitiveContains("keyboard focus") }) {
            return nothingFocused(failure, target: target, timeout)
        }
        return XcdError(.runnerFailed, failure.message,
                        next: "run `xcd ui stop`, then retry; `xcd doctor` if it keeps happening",
                        details: failure.issues)
    }
}
