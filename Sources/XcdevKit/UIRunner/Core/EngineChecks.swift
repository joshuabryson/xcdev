import Foundation

/// A check (`expect`): polled like a wait, and passed the first time its condition holds.
extension RunnerEngine {
    public func expect(_ request: ExpectRequest) -> Result<ActionResult, RunnerFailure> {
        let target = request.target
        if let refusal = refusal(target.scope) { return .failure(refusal) }
        if case .point = target.target {
            return .failure(RunnerFailure(code: RunnerFailure.Code.badRequest, message: "a point can't be checked"))
        }
        switch request.condition {
        case .present, .gone:
            var waited = target
            waited.gone = request.condition == .gone
            return wait(waited)
        default:
            return poll(target.scope, what: "check") { scene, elapsedMs in
                self.stateAttempt(request, in: scene, elapsedMs: elapsedMs)
            }
        }
    }

    /// One look for a state check: the one on-screen match must meet the condition. Several matches end the check at
    /// once, as they end a tap, whether or not all of them are on screen.
    func stateAttempt(_ request: ExpectRequest, in scene: Scene, elapsedMs: () -> Int) -> Attempt {
        // Behind an alert, a check waits as a wait does.
        let query = request.target.query
        switch resolve(query, in: scene, behindAlert: RunnerFailure(
            code: RunnerFailure.Code.waitTimeout, message: Self.behindAlert, seen: seen(scene))) {
        case .unresolved(.retry(let failure)): return .retry(failure)
        case .unresolved(.stop(let failure)): return .done(.failure(failure))
        case .unresolved(.found), .covered: return .retry(notOnScreen(scene))
        case .one(let index):
            let node = scene.nodes[index]
            guard TreeBuilder.isOnScreen(node, screen: scene.screen) else { return .retry(notOnScreen(scene)) }
            let element = TreeBuilder.element(node, ref: nil, screen: scene.screen)
            if Self.holds(request.condition, node) {
                return .done(.success(ActionResult(element: element, x: nil, y: nil, ms: elapsedMs())))
            }
            return .retry(RunnerFailure(code: RunnerFailure.Code.checkFailed, message: "the condition does not hold",
                                        candidates: [element]))
        }
    }

    /// An element with no value holds an empty one, so `value ""` holds on an empty field.
    static func holds(_ condition: ExpectCondition, _ node: FlatNode) -> Bool {
        switch condition {
        case .present, .gone: return true
        case .value(let text): return (node.value ?? "") == text
        case .valueContains(let text): return (node.value ?? "").localizedCaseInsensitiveContains(text)
        case .label(let text): return node.label == text
        case .enabled: return node.enabled
        case .disabled: return !node.enabled
        case .selected: return node.selected
        case .unselected: return !node.selected
        }
    }
}
