import ArgumentParser
import XcdevKit

/// `xcd ui scroll-to`.
extension UICommand {
    struct ScrollTo: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "scroll-to",
            abstract: "Drag a list until an element is where a tap would land.",
            discussion: """
            The direction says where the element is: `down` (the default) towards the end of the list, `up` back \
            towards its top, `right` towards the end of a carousel, `left` back. A swipe's word is the way the finger \
            moves, so it is the other way round. The step stops where a tap would land: the element is on screen, not \
            covered, and not under a bar or the keyboard. The list under the middle of the screen is dragged; --in \
            names another list, or an element inside it. --index counts only the matches the list has built, so give \
            the row a label or id of its own. The default timeout is 30s. It is not a check: end a path with `wait` \
            or `expect`.
            """
        )
        @Argument(help: "The element to bring into view, e.g. id:row40 or \"label:Row 40\".") var target: String
        @Argument(help: "Where the element is: down, up, right, or left (default: down).",
                  completion: .list(ScrollDirection.allCases.map(\.rawValue)))
        var direction: String?
        @Option(name: .customLong("in"), help: "The list to drag, or an element inside it, e.g. id:feedList.")
        var within: String?
        @OptionGroup var match: MatchOptions
        @Option(help: "How long to scroll, at most 120s (default: 30s).") var timeout: String?
        @OptionGroup var driving: DrivingOptions
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            let uiOptions = try resolvedOptions()
            let scroll = scrollOptions
            try await UICommand.act("ui scroll-to", options) { service, ctx in
                try await service.scrollTo(target, scroll, uiOptions, in: &ctx)
            }
        }

        /// The options `run()` and a step line use.
        func resolvedOptions() throws -> UIOptions {
            try driving.options(role: match.role, index: match.index, timeout: timeout, defaultTimeout: .seconds(30))
        }

        /// The scroll `run()` and a step line make.
        var scrollOptions: ScrollOptions { ScrollOptions(direction: direction, within: within) }
    }
}
