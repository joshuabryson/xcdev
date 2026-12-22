import Foundation

/// What every action shares: where it may act, how it finds its element, and how it ends.
extension RunnerEngine {
    /// Seconds an action's effect gets to show before the tree is read for `--tree`.
    static let settle = 0.3

    /// An action must say where to act: an app, or the system. Without either it would act on the Home Screen.
    func refusal(_ scope: ActionScope) -> RunnerFailure? {
        guard !scope.system, scope.bundleId == nil else { return nil }
        return RunnerFailure(code: RunnerFailure.Code.badRequest,
                             message: "the request names no app and is not for the system")
    }

    /// What one look for an action's element found.
    enum Lookup {
        case found(FlatNode)
        /// Not yet: look again until the timeout, then this is the answer.
        case retry(RunnerFailure)
        /// Looking again won't help.
        case stop(RunnerFailure)
    }

    /// What a query matches in a scene, once the matches an overlay covers are set aside.
    enum Matched {
        case one(Int)
        case ambiguous([Int])
        case none
        case staleRef
        /// Every match is covered: these are all of them.
        case covered([Int])
    }

    /// Matches `query` in `scene` as every action and check does. The matches a sheet, dialog, popover or the app's
    /// alert covers are set aside before `--index` picks one and before several are ambiguous, so a Close button on a
    /// sheet is found though the screen under it has one too. A ref names one element, so it takes no index.
    func match(_ query: ElementQuery, in scene: Scene) -> Matched {
        guard let found = everyMatch(query, in: scene) else { return .staleRef }
        guard !found.isEmpty else { return .none }
        let covered = scene.cover?.covered ?? []
        let reachable = found.filter { !covered.contains($0) }
        guard let first = reachable.first else { return .covered(found) }
        if let index = query.index {
            if case .ref = query.target { return .one(first) }
            return reachable.indices.contains(index) ? .one(reachable[index]) : .none
        }
        return reachable.count == 1 ? .one(first) : .ambiguous(reachable)
    }

    /// Every element `query` matches in `scene`, covered or not, whatever its index; nil for a stale ref.
    func everyMatch(_ query: ElementQuery, in scene: Scene) -> [Int]? {
        var every = query
        every.index = nil
        switch TargetMatcher.match(every, in: scene.nodes, refs: refs) {
        case .staleRef: return nil
        case .none: return []
        case .one(let index): return [index]
        case .ambiguous(let several): return several
        }
    }

    /// What the first look at a query settles before its one element is known.
    enum Resolved {
        case one(Int)
        /// The first of the matches, all of which something covers.
        case covered(Int)
        case unresolved(Lookup)
    }

    /// Matches `query` in `scene` as every action and check does. An app that is away, or behind an alert that the
    /// match is not part of, retries (with `behindAlert` for the alert); a stale ref or several matches stop; no match
    /// retries as not found.
    func resolve(_ query: ElementQuery, in scene: Scene,
                 behindAlert: @autoclosure () -> RunnerFailure) -> Resolved {
        if scene.appAway { return .unresolved(.retry(appAwayFailure(scene))) }
        let matched = match(query, in: scene)
        if appIsBehindAlert(scene) {
            // Only an element of the alert itself can be acted on while it is up; anything else waits for it.
            guard case .one(let index) = matched, scene.nodes[index].source == .system else {
                return .unresolved(.retry(behindAlert()))
            }
        }
        switch matched {
        case .staleRef: return .unresolved(.stop(staleRef(query.target)))
        case .ambiguous(let found): return .unresolved(.stop(ambiguous(found, in: scene)))
        case .none: return .unresolved(.retry(notOnScreen(scene)))
        case .covered(let found): return .covered(found[0])
        case .one(let index): return .one(index)
        }
    }

    /// No element to act on or check; `reason` says what keeps a check from the one it found.
    func notOnScreen(_ scene: Scene, reason: String? = nil) -> RunnerFailure {
        RunnerFailure(code: RunnerFailure.Code.notFound, message: "no element matches", seen: seen(scene),
                      reason: reason)
    }

    func lookup(_ query: ElementQuery, in scene: Scene) -> Lookup {
        let blocked = RunnerFailure(code: RunnerFailure.Code.notHittable, message: RunnerEngine.behindAlert)
        let index: Int
        let problem: String?
        switch resolve(query, in: scene, behindAlert: blocked) {
        case .unresolved(let lookup):
            return lookup
        case .covered(let found):
            // What covers it is named first: nothing else about it can be fixed until that closes.
            (index, problem) = (found, coveredBy(found, in: scene))
        case .one(let found):
            (index, problem) = (found, unhittable(found, in: scene))
        }
        let node = scene.nodes[index]
        if let problem {
            return .retry(RunnerFailure(code: RunnerFailure.Code.notHittable, message: problem, frame: node.frame))
        }
        return .found(node)
    }

    /// Whether the scope's app is not running. Always false for the system, which has no app to lose.
    func appIsGone(_ scope: ActionScope) -> Bool {
        guard !scope.system, let bundleId = scope.bundleId else { return false }
        return !device.appRunning(bundleId)
    }

    /// Ends an action that was carried out. If the app was running before and is gone now, the action ended it, and
    /// that is the result. Otherwise the tree is added when the scope asks for it.
    func finished(_ result: ActionResult, _ scope: ActionScope, what: String,
                  appWasRunning: Bool) -> Result<ActionResult, RunnerFailure> {
        if appWasRunning, appIsGone(scope) {
            return .failure(RunnerFailure(code: RunnerFailure.Code.appCrashed,
                                          message: "the app is no longer running after the \(what)"))
        }
        guard scope.tree else { return .success(result) }
        var result = result
        result.tree = treeAfterAction(scope)
        return .success(result)
    }

    /// The tree once the action's effect has had `settle` seconds to show; nil if it can't be read in five tries.
    /// It replaces the ref table, like any tree.
    func treeAfterAction(_ scope: ActionScope) -> TreeResult? {
        let request = TreeRequest(bundleId: scope.bundleId, system: scope.system, all: false)
        for _ in 0..<5 {
            device.pause(Self.settle)
            if case .success(let tree) = tree(request) { return tree }
        }
        return nil
    }

    /// Runs a gesture once and stamps how long the action took. A gesture that throws is the action's failure and is
    /// never tried again: it may have happened. One that throws a `RunnerFailure` did nothing, and says why.
    func performed(_ what: String, _ elapsedMs: () -> Int,
                   _ gesture: () throws -> ActionResult) -> Result<ActionResult, RunnerFailure> {
        do {
            var result = try gesture()
            result.ms = elapsedMs()
            return .success(result)
        } catch let refusal as RunnerFailure {
            return .failure(refusal)
        } catch {
            return .failure(RunnerFailure(code: RunnerFailure.Code.internal, message: "the \(what) failed: \(error)"))
        }
    }

    /// Finds the query's element within the scope's timeout, performs `gesture` on it once, and finishes the action.
    func onElement(_ query: ElementQuery, _ scope: ActionScope, what: String,
                   gesture: (FlatNode, Scene) throws -> ActionResult) -> Result<ActionResult, RunnerFailure> {
        let acted = poll(scope, what: what) { scene, elapsedMs in
            switch self.lookup(query, in: scene) {
            case .retry(let failure): return .retry(failure)
            case .stop(let failure): return .done(.failure(failure))
            case .found(let node): return .done(self.performed(what, elapsedMs) { try gesture(node, scene) })
            }
        }
        // The element was found in the app in front (or in the system), so the app was running.
        return acted.flatMap { finished($0, scope, what: what, appWasRunning: true) }
    }

    /// An action that looks nothing up (a point, a hardware button), so it happens whatever is on screen.
    func direct(_ scope: ActionScope, what: String,
                gesture: () throws -> ActionResult) -> Result<ActionResult, RunnerFailure> {
        let start = device.now()
        let wasRunning = !appIsGone(scope)
        return performed(what, { Int((self.device.now() - start) * 1000) }, gesture)
            .flatMap { finished($0, scope, what: what, appWasRunning: wasRunning) }
    }

    /// A tap or a long-press: at the point given, or at the centre of the element found.
    func press(_ request: TargetRequest, what: String,
               gesture: (FlatNode?, ScreenPoint) throws -> Void) -> Result<ActionResult, RunnerFailure> {
        let scope = request.scope
        if let refusal = refusal(scope) { return .failure(refusal) }
        if case .point(let x, let y) = request.target {
            return direct(scope, what: what) {
                try gesture(nil, ScreenPoint(x: x, y: y))
                return ActionResult(element: nil, x: x, y: y, ms: 0)
            }
        }
        if let result = pressWithoutRead(request, what: what, gesture: gesture) { return result }
        return onElement(request.query, scope, what: what) { node, scene in
            try gesture(node, ScreenPoint(x: node.frame.midX, y: node.frame.midY))
            return ActionResult(element: TreeBuilder.element(node, ref: nil, screen: scene.screen), x: node.frame.midX,
                                y: node.frame.midY, ms: 0)
        }
    }

    /// A ref's element, when the device confirms it is still there and uncovered: the gesture goes to it with no read
    /// first. Nil when it does not, and the usual look for the element follows.
    private func pressWithoutRead(_ request: TargetRequest, what: String,
                                  gesture: (FlatNode?, ScreenPoint) throws -> Void)
        -> Result<ActionResult, RunnerFailure>? {
        guard case .ref(let name) = request.target, let node = refNodes[name], let screen = refScreen,
              device.stillThere(node) else { return nil }
        let start = device.now()
        let wasRunning = !appIsGone(request.scope)
        let acted = performed(what, { Int((self.device.now() - start) * 1000) }, {
            try gesture(node, ScreenPoint(x: node.frame.midX, y: node.frame.midY))
            return ActionResult(element: TreeBuilder.element(node, ref: nil, screen: screen), x: node.frame.midX,
                                y: node.frame.midY, ms: 0)
        })
        return acted.flatMap { finished($0, request.scope, what: what, appWasRunning: wasRunning) }
    }

    public func tap(_ request: TargetRequest) -> Result<ActionResult, RunnerFailure> {
        press(request, what: "tap") { node, point in
            if let node { try self.device.tap(node: node) } else { try self.device.tap(x: point.x, y: point.y) }
        }
    }

    /// Seconds a long-press holds when the request doesn't say.
    static let defaultPress = 1.0

    public func longPress(_ request: TargetRequest) -> Result<ActionResult, RunnerFailure> {
        let seconds = request.duration ?? Self.defaultPress
        // Held for at most a minute, so the engine can't be kept busy for hours.
        let duration = seconds.isNaN ? Self.defaultPress : min(max(seconds, 0.1), 60)
        return press(request, what: "long-press") { node, point in
            if let node {
                try self.device.press(node: node, duration: duration)
            } else {
                try self.device.press(x: point.x, y: point.y, duration: duration)
            }
        }
    }
}
