import Foundation

/// What `xcd ui scroll-to` was given besides the element it looks for.
public struct ScrollOptions: Sendable {
    /// Where the element is: down (the default), up, right, or left.
    public var direction: String?
    /// The list to drag, or an element inside it; none drags the list under the middle of the screen.
    public var within: String?

    public init(direction: String? = nil, within: String? = nil) {
        self.direction = direction
        self.within = within
    }
}

extension ScrollDirection {
    /// The word for the other way along the same axis.
    var opposite: ScrollDirection {
        switch self {
        case .down: return .up
        case .up: return .down
        case .right: return .left
        case .left: return .right
        }
    }

    /// Where an element is that the list would have to go the other way to reach.
    var otherSide: String {
        switch self {
        case .down: return "above the screen"
        case .up: return "below the screen"
        case .right: return "to the left of the screen"
        case .left: return "to the right of the screen"
        }
    }
}

extension ActionDone {
    /// A scroll-to's report: how many drags it took to bring the element where a tap would land.
    func scrolledReport(target: String) -> UIActionReport {
        let drags = result.drags ?? 0
        let detail = drags == 0 ? "already on screen" : "after \(drags) drag\(drags == 1 ? "" : "s")"
        return report("scrolled to", target: target, detail: detail)
    }
}

/// `xcd ui scroll-to`.
extension UIService {
    static let macScrollTo = XcdError(
        .platformUnsupported, "`xcd ui scroll-to` drives iPhone and iPad simulators, not a Mac app",
        next: "swipe on the list instead: `xcd ui swipe up --on <list>`")

    /// Drags a list until the element is where a tap would land. A direction that is not one, or a target or `--in`
    /// that is a ref or a point, is refused before anything starts.
    public func scrollTo(_ target: String, _ scroll: ScrollOptions, _ options: UIOptions,
                         in ctx: inout WorktreeContext) async throws -> UIActionReport {
        if isMac(options.device, in: ctx) { throw Self.macScrollTo }
        let direction = try scrollDirection(scroll.direction)
        // --role and --index pick the element looked for, not the list.
        var listOptions = options
        listOptions.role = nil
        listOptions.index = nil
        let request = ScrollRequest(scope: try self.scope(options, in: ctx), target: try scrollQuery(target, options),
                                    direction: direction,
                                    within: try scroll.within.map { try scrollQuery($0, listOptions) })
        let within = scroll.within
        var call = ActionCall(path: RunnerProtocol.scrollPath, request: request, what: "scroll-to", target: target)
        call.failed = { failure, timeout in
            // Only the `--in` element's lookup fails with no stop: the first look keeps the list it finds.
            let named = failure.scroll == nil && failure.code == RunnerFailure.Code.notFound ? within ?? target : target
            return UIRunnerErrors.scrollTo(failure, target: named, direction: direction, timeout: timeout)
        }
        return try await act(call, options, in: &ctx).scrolledReport(target: target)
    }

    private func scrollDirection(_ word: String?) throws -> ScrollDirection {
        guard let word else { return .down }
        guard let direction = ScrollDirection(rawValue: word) else {
            throw XcdError(.usage, "'\(word)' is not a direction",
                           next: "use one of: " + ScrollDirection.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return direction
    }

    /// The element a scroll-to or its `--in` names: by id or label, as a wait takes it.
    private func scrollQuery(_ text: String, _ options: UIOptions) throws -> ElementQuery {
        let query = try self.query(text, options)
        switch query.target {
        case .ref, .point:
            throw XcdError(.usage, "a scroll-to finds its element and its list by id or label, not by a ref or a point",
                           next: "name it with `id:<identifier>`, `\"label:<text>\"`, or `\"label~<part>\"`; "
                               + "`xcd ui tree` shows them")
        case .id, .label, .labelContains:
            return query
        }
    }
}
