import Foundation

/// What a check that held found.
struct UICheckResult: Sendable {
    let element: TreeElement?
    let ms: Int
}

/// `expect`: one condition of one element, with the failure worded for what the element held.
extension UIService {
    static let checkNext = "look at the element in the tree: fix the app, or the check if it expects the wrong thing"

    func expect(_ target: String, _ condition: ExpectCondition, _ options: UIOptions,
                in ctx: inout WorktreeContext) async throws -> UICheckResult {
        let request = ExpectRequest(target: try targetRequest(target, gone: condition == .gone, options, in: ctx),
                                    condition: condition)
        let exchange = RunnerExchange(path: RunnerProtocol.expectPath, request: request, what: "read", resend: true)
        let (_, result) = try await send(exchange, as: ActionResult.self, options, in: &ctx)
        switch result {
        case .success(let action):
            return UICheckResult(element: action.element, ms: action.ms)
        case .failure(let failure):
            throw Self.checkError(failure, target: target, condition, timeout: options.effectiveTimeout)
        }
    }

    /// The condition as a step line writes it; empty for `present`.
    static func checkText(_ condition: ExpectCondition) -> String {
        switch condition {
        case .present: return ""
        case .gone: return "gone"
        case .value(let text): return "value \"\(text)\""
        case .valueContains(let text): return "value~\"\(text)\""
        case .label(let text): return "label \"\(text)\""
        case .enabled: return "enabled"
        case .disabled: return "disabled"
        case .selected: return "selected"
        case .unselected: return "unselected"
        }
    }

    /// A check's failure as `check_failed` where the check itself did not hold; anything else (an ambiguous target, a
    /// check behind an alert, a lost connection) is what `ui wait` and `ui tap` report. An element the engine found
    /// but could not use gets the advice a wait gets: close what covers it, or scroll to it.
    static func checkError(_ failure: RunnerFailure, target: String, _ condition: ExpectCondition,
                           timeout: Duration) -> XcdError {
        guard let said = checkMessage(failure, target: target, condition, timeout: timeout) else {
            return UIRunnerErrors.error(failure, target: target, timeout: timeout)
        }
        var details = ["checked for \(DurationText.format(timeout))"]
        if said.missing, !failure.seen.isEmpty {
            details.append("on screen: " + UIRunnerErrors.seenNames(failure.seen))
        }
        return XcdError(.checkFailed, said.text, next: failure.reason.map(UIRunnerErrors.next(for:)) ?? checkNext,
                        details: details)
    }

    /// The message, and whether it is about an element that never showed; nil when the failure is not the check's own.
    /// What keeps the element out of reach, when the engine says, follows the check's words.
    private static func checkMessage(_ failure: RunnerFailure, target: String, _ condition: ExpectCondition,
                                     timeout: Duration) -> (text: String, missing: Bool)? {
        let time = DurationText.format(timeout)
        let why = failure.reason.map { ": \($0)" } ?? ""
        switch condition {
        case .present, .gone:
            guard failure.code == RunnerFailure.Code.waitTimeout, failure.message != RunnerEngine.behindAlert else {
                return nil
            }
            return condition == .gone ? ("\(target) was still on screen after \(time)\(why)", false)
                                      : ("\(target) did not appear within \(time)\(why)", true)
        default:
            if failure.code == RunnerFailure.Code.notFound {
                return ("\(target) is not on screen, so its \(aspect(condition)) could not be checked\(why)", true)
            }
            guard failure.code == RunnerFailure.Code.checkFailed, let element = failure.candidates.first else {
                return nil
            }
            return (heldMessage(element, target: target, condition), false)
        }
    }

    private static func aspect(_ condition: ExpectCondition) -> String {
        switch condition {
        case .value, .valueContains: return "value"
        case .label: return "label"
        default: return "state"
        }
    }

    private static func heldMessage(_ element: TreeElement, target: String, _ condition: ExpectCondition) -> String {
        switch condition {
        case .value(let text):
            return element.value.map { "\(target)'s value is \"\($0)\", not \"\(text)\"" }
                ?? "\(target) has no value, not \"\(text)\""
        case .valueContains(let text):
            return element.value.map { "\(target)'s value is \"\($0)\", which does not contain \"\(text)\"" }
                ?? "\(target) has no value, so it does not contain \"\(text)\""
        case .label(let text): return "\(target)'s label is \"\(element.label)\", not \"\(text)\""
        case .enabled: return "\(target) is disabled, not enabled"
        case .disabled: return "\(target) is enabled, not disabled"
        case .selected: return "\(target) is not selected"
        default: return "\(target) is selected, not unselected"
        }
    }
}
