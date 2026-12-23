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
        case .unresolved(.found): return .retry(notOnScreen(scene))
        case .covered(let index): return .retry(notOnScreen(scene, reason: reason(.covered(index), in: scene)))
        case .one(let index):
            let node = scene.nodes[index]
            guard TreeBuilder.isOnScreen(node, screen: scene.screen) else {
                return .retry(notOnScreen(scene, reason: reason(.offScreen(index), in: scene)))
            }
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

/// Where the element a wait or a check looks for is, and what keeps it out of reach.
extension RunnerEngine {
    /// Where the element a wait looks for is.
    enum Presence: Equatable {
        /// On screen, and nothing covers it.
        case onScreen(Int)
        /// A sheet, dialog, popover or the app's alert covers it, on screen or off.
        case covered(Int)
        /// In the tree, uncovered, but not on screen.
        case offScreen(Int)
        case absent
    }

    /// Where the element the request waits for is, matched as a tap matches it; or why the wait can't go on. The first
    /// uncovered match on screen; else, for a gone wait, the first covered match, which is there, so the target is not
    /// gone; else the first uncovered match off the screen, which a tap would also take. With `--index`, the index
    /// picks among the uncovered matches only.
    func presence(of request: TargetRequest, in scene: Scene) -> Result<Presence, RunnerFailure> {
        let found: [Int]
        switch match(request.query, in: scene) {
        case .one(let index): found = [index]
        case .ambiguous(let several): found = several
        case .covered(let several): return .success(.covered(several[0]))
        case .staleRef:
            // A ref that was never issued is unknown; one that was issued and no longer matches is gone.
            if case .ref(let name) = request.target, !request.gone || refs[name] == nil {
                return .failure(staleRef(request.target))
            }
            return .success(.absent)
        case .none:
            return .success(.absent)
        }
        if let index = found.first(where: { TreeBuilder.isOnScreen(scene.nodes[$0], screen: scene.screen) }) {
            return .success(.onScreen(index))
        }
        if request.gone, request.index == nil, let covered = scene.cover?.covered,
           let index = everyMatch(request.query, in: scene)?.first(where: covered.contains) {
            return .success(.covered(index))
        }
        return .success(.offScreen(found[0]))
    }

    /// What keeps a wait or a check from an element that is in the tree: what covers it, or that its centre is off
    /// the screen, with its frame and the screen's size. Nil when nothing does, and for an element with no size whose
    /// centre is on the screen, which is not on screen but not off it either.
    func reason(_ presence: Presence, in scene: Scene) -> String? {
        switch presence {
        case .covered:
            return scene.cover.map { "it is " + CoverRule.clause($0, in: scene.nodes) }
        case .offScreen(let index):
            let frame = scene.nodes[index].frame
            let screen = scene.screen
            guard !screen.contains(x: frame.midX, y: frame.midY) else { return nil }
            return "it is in the tree, but its centre is off the screen (frame \(frame.text); screen "
                + "\(ScreenRect.number(screen.w))x\(ScreenRect.number(screen.h)))"
        case .onScreen, .absent:
            return nil
        }
    }
}
