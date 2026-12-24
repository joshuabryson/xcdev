import Foundation

/// `scroll-to`: drags a list, one stopping drag per look, until the element is where a tap would land.
extension RunnerEngine {
    /// A drag's length: this share of the visible part's length along the axis, plus the slop.
    static let scrollDragShare = 0.6
    /// How much less than the finger a drag moves the content: the pan's slop, added to every drag.
    static let scrollSlop = 20.0
    /// How far inside the visible part's edge the drag that brings the element in aims its centre.
    static let scrollMargin = 20.0
    /// Points a second, at most, for the part of a drag before its slow finish.
    static let scrollSpeed = 1200.0
    /// Seconds, at least, for the part of a drag before its slow finish.
    static let scrollMinSeconds = 0.3
    /// How far apart two reads of a list's elements may be, in points, and still count as the list not moving.
    static let scrollEndTolerance = 0.0
    /// The points at the end of a stopping drag that move slowly, and take no part in its speed.
    static let scrollFinishPoints = 30.0

    public func scrollTo(_ request: ScrollRequest) -> Result<ActionResult, RunnerFailure> {
        if let refusal = refusal(request.scope) ?? Self.scrollRefusal(request) { return .failure(refusal) }
        var progress = ScrollProgress()
        let start = device.now()
        let acted = poll(request.scope, what: "scroll-to") { scene, elapsedMs in
            self.scrollLook(request, in: scene, progress: &progress, elapsedMs: elapsedMs)
        }
        let looked = acted.flatMapError { scrollLastLook(request, progress, failed: $0, since: start) }
        // The element was found in the app in front (or in the system), so the app was running.
        return looked.flatMap { finished($0, request.scope, what: "scroll-to", appWasRunning: true) }
    }

    /// One last read of the tree when the time ran out on a drag no look has seen: only a look that drags answers
    /// `timedOut`. The step passes if that drag brought the element where a tap would land. As at every look, nothing
    /// passes while the app is away or a system alert is up. Any other failure stands.
    func scrollLastLook(_ request: ScrollRequest, _ progress: ScrollProgress, failed failure: RunnerFailure,
                        since start: Double) -> Result<ActionResult, RunnerFailure> {
        guard failure.scroll?.kind == .timedOut, !device.connectionLost,
              let scene = try? readScene(bundleId: request.scope.bundleId, system: request.scope.system,
                                         forAction: true),
              scrollBlocked(scene) == nil, case .success(let candidates) = scrollCandidates(request.target, in: scene)
        else { return .failure(failure) }
        let place = keptPlace(progress.list, request.direction, in: scene)
        guard let index = candidates.first(where: { scrollReached($0, place, in: scene) }) else {
            return .failure(failure)
        }
        return .success(scrolled(to: index, in: scene, drags: progress.drags, ms: Int((device.now() - start) * 1000)))
    }

    /// A ref names an element of one tree, and a point has nothing to find: neither can be scrolled to, or name the
    /// list.
    static func scrollRefusal(_ request: ScrollRequest) -> RunnerFailure? {
        let targets = [request.target.target] + (request.within.map { [$0.target] } ?? [])
        for target in targets {
            switch target {
            case .ref, .point:
                return RunnerFailure(code: RunnerFailure.Code.badRequest,
                                     message: "a scroll-to finds its element and its list by id or label, not by a "
                                         + "ref or a point")
            case .id, .label, .labelContains:
                continue
            }
        }
        return nil
    }

    /// What a scroll-to carries from one look to the next.
    struct ScrollProgress {
        var drags = 0
        /// The list's elements as read just before the last drag; nil once a look after it has compared them.
        var before: [FlatNode]?
        /// How many drags in a row left the list's elements where they were.
        var stills = 0
        /// The list the first look found, which the looks after it drag.
        var list: ScrollList?
    }

    /// The list a scroll-to found at its first look. Later looks know it by its role and frame, which stay while its
    /// content moves, and look under the point the first look found it under only when no element has them: the
    /// `--in` element may have moved off the list, or out of the tree.
    struct ScrollList {
        var role: String
        var frame: ScreenRect
        var start: ScreenPoint
    }

    /// One look: done when the element meets the stop rule, or the list can't bring it; otherwise one drag, and look
    /// again until the time runs out.
    func scrollLook(_ request: ScrollRequest, in scene: Scene, progress: inout ScrollProgress,
                    elapsedMs: () -> Int) -> Attempt {
        if let blocked = scrollBlocked(scene) { return .retry(blocked) }
        if progress.list == nil, let halted = scrollFirstLook(request.within, in: scene, progress: &progress) {
            return halted
        }
        let place = keptPlace(progress.list, request.direction, in: scene)
        switch scrollCandidates(request.target, in: scene) {
        case .failure(let covered):
            return .retry(covered)
        case .success(let candidates):
            if let index = candidates.first(where: { scrollReached($0, place, in: scene) }) {
                return .done(.success(scrolled(to: index, in: scene, drags: progress.drags, ms: elapsedMs())))
            }
            return scrollOn(place, candidates, in: scene, progress: &progress)
        }
    }

    /// Why nothing can be dragged now: the app is not in front, or a system alert is up. Either may pass, so the
    /// look is tried again on the step's clock. An alert still up when the time runs out fails the step as it fails a
    /// tap behind it.
    func scrollBlocked(_ scene: Scene) -> RunnerFailure? {
        if scene.appAway { return appAwayFailure(scene) }
        guard scene.alert != nil else { return nil }
        return RunnerFailure(code: RunnerFailure.Code.notHittable, message: Self.behindAlert, seen: seen(scene))
    }

    /// The first look keeps the list under the middle of the `--in` element, or of the screen without one; none is
    /// kept when no list is there. The answer when the `--in` element can't be found; nil when the look goes on.
    func scrollFirstLook(_ within: ElementQuery?, in scene: Scene, progress: inout ScrollProgress) -> Attempt? {
        switch scrollStart(within, in: scene) {
        case .retry(let failure):
            return .retry(failure)
        case .stop(let failure):
            return .done(.failure(failure))
        case .found(let node):
            let start = ScreenPoint(x: node.frame.midX, y: node.frame.midY)
            progress.list = scrollArea(at: start, in: scene).map { area in
                ScrollList(role: scene.nodes[area].role, frame: scene.nodes[area].frame, start: start)
            }
            return nil
        }
    }

    /// The kept list's place in this look's tree; nil when no list was kept, or none is there now.
    func keptPlace(_ list: ScrollList?, _ direction: ScrollDirection, in scene: Scene) -> ScrollPlace? {
        list.flatMap { keptArea($0, in: scene) }.map { scrollPlace(of: $0, direction, in: scene) }
    }

    /// The kept list in this look's tree: the last element with its role and frame, or else the list under the point
    /// the first look found it under.
    func keptArea(_ list: ScrollList, in scene: Scene) -> Int? {
        scene.nodes.indices.last { scene.nodes[$0].role == list.role && scene.nodes[$0].frame == list.frame }
            ?? scrollArea(at: list.start, in: scene)
    }

    /// The element whose middle the first look finds the list under: the `--in` element, or, without one, the root,
    /// whose frame is the screen. An `--in` that matches nothing is looked for again, as a tap's target is.
    func scrollStart(_ within: ElementQuery?, in scene: Scene) -> Lookup {
        guard let within else { return .found(scene.nodes[0]) }
        switch match(within, in: scene) {
        case .one(let index): return .found(scene.nodes[index])
        case .ambiguous(let found): return .stop(ambiguous(found, in: scene))
        case .covered(let found): return .retry(coverFailure(found[0], in: scene))
        case .none, .staleRef: return .retry(notOnScreen(scene))
        }
    }

    /// The target's matches, in order; a failure when an overlay covers every one of them.
    func scrollCandidates(_ query: ElementQuery, in scene: Scene) -> Result<[Int], RunnerFailure> {
        switch match(query, in: scene) {
        case .one(let index): return .success([index])
        case .ambiguous(let several): return .success(several)
        case .none, .staleRef: return .success([])
        case .covered(let found): return .failure(coverFailure(found[0], in: scene))
        }
    }

    /// The refusal for an element a sheet, dialog, popover or the app's alert covers, in a tap's words.
    func coverFailure(_ index: Int, in scene: Scene) -> RunnerFailure {
        let clause = scene.cover.map { CoverRule.clause($0, in: scene.nodes) } ?? CoverRule.sheetClause
        return RunnerFailure(code: RunnerFailure.Code.notHittable, message: "the element is " + clause,
                             frame: scene.nodes[index].frame)
    }

    func scrolled(to index: Int, in scene: Scene, drags: Int, ms: Int) -> ActionResult {
        let node = scene.nodes[index]
        var result = ActionResult(element: TreeBuilder.element(node, ref: nil, screen: scene.screen),
                                  x: node.frame.midX, y: node.frame.midY, ms: ms)
        result.drags = drags
        return result
    }

    /// No match meets the stop rule: the list must be there and uncovered, must not have ended, and must not have
    /// the element behind it; then one drag, and the next look.
    func scrollOn(_ place: ScrollPlace?, _ candidates: [Int], in scene: Scene,
                  progress: inout ScrollProgress) -> Attempt {
        guard let place, !place.visible.isEmpty else {
            return .done(.failure(scrollStopped(.noList, after: progress.drags, in: scene)))
        }
        if scene.cover?.covered.contains(place.area) == true { return .retry(coverFailure(place.area, in: scene)) }
        let now = Self.descendants(of: place.area, in: scene.nodes)
        if let ended = Self.scrollEnded(now, &progress) {
            return .done(.failure(scrollStopped(ended, after: progress.drags, in: scene)))
        }
        let pasts = candidates.filter { TreeBuilder.isInside($0, place.area, in: scene.nodes) }
            .map { place.past(scene.nodes[$0].frame) }
        let aim = pasts.compactMap { $0 }.filter { $0 >= 0 }.min()
        if aim == nil, pasts.contains(nil) {
            return .done(.failure(scrollStopped(.otherSide, after: progress.drags, in: scene)))
        }
        // After a drag that moved nothing, the next is a full one: a short drag starts with the finger still, a control
        // under it can keep the touch, and the same drag again would move nothing again.
        if let failed = scrollDrag(place, aim: progress.stills > 0 ? nil : aim) { return .done(.failure(failed)) }
        progress.before = now
        progress.drags += 1
        return .retry(scrollStopped(.timedOut, after: progress.drags, in: scene))
    }

    /// Whether the last drags ended the list: two in a row left its elements where they were, which is `stuck` when
    /// they were the first two. One alone is not enough: a short drag once moved a list nothing mid-list.
    static func scrollEnded(_ now: [FlatNode], _ progress: inout ScrollProgress) -> ScrollStop.Kind? {
        if let before = progress.before {
            progress.stills = sameElements(before, now) ? progress.stills + 1 : 0
            progress.before = nil
        }
        guard progress.stills >= 2 else { return nil }
        return progress.stills == progress.drags ? .stuck : .ended
    }

    /// One stopping drag through the middle of the visible part; the failure when the device could not make it.
    func scrollDrag(_ place: ScrollPlace, aim: Double?) -> RunnerFailure? {
        let length = place.dragLength(aim: aim)
        let ends = place.dragEnds(length)
        do {
            try device.stoppingDrag(from: ends.from, to: ends.to,
                                    duration: max(Self.scrollMinSeconds,
                                                  (length - Self.scrollFinishPoints) / Self.scrollSpeed))
            return nil
        } catch let refusal as RunnerFailure {
            return refusal
        } catch {
            return RunnerFailure(code: RunnerFailure.Code.internal, message: "the scroll-to failed: \(error)")
        }
    }

    /// The engine's words for each way a scroll-to stops without its element. xcd puts them in its own.
    static func scrollStopWords(_ kind: ScrollStop.Kind) -> String {
        switch kind {
        case .ended: return "no element matches: the list ended"
        case .stuck: return "no element matches, and the list did not move"
        case .noList: return "there is no list there"
        case .otherSide: return "the element is on the other side of the list"
        case .timedOut: return "no element matches yet: the list had not ended"
        }
    }

    func scrollStopped(_ kind: ScrollStop.Kind, after drags: Int, in scene: Scene) -> RunnerFailure {
        RunnerFailure(code: kind == .timedOut ? RunnerFailure.Code.waitTimeout : RunnerFailure.Code.notFound,
                      message: Self.scrollStopWords(kind), seen: seen(scene),
                      scroll: ScrollStop(kind: kind, drags: drags))
    }
}
