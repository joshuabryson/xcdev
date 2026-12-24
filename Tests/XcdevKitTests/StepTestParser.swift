@testable import XcdevKit

/// Stands in for the xcd target's parser in step file tests.
enum StepTestParser {
    /// Knows `tap <target> [--index N] [--timeout D]`, `wait <target> [--gone] [--timeout D]`, and
    /// `rotate <orientation>`, and `scroll-to <target> [direction] [--in T]`.
    static let parse: StepCommandParser = { words in
        func value(after flag: String) -> String? { words.firstIndex(of: flag).map { words[$0 + 1] } }
        let fallback: Duration = words.first == "wait" ? .seconds(10) : .seconds(2)
        let options = UIOptions(device: nil, bundle: nil, system: words.contains("--system"), role: nil,
                                index: value(after: "--index").map { Int($0)! },
                                timeout: value(after: "--timeout").flatMap(DurationText.parse) ?? fallback)
        switch words.first {
        case "tap": return .tap(target: words[1], options: options)
        case "wait": return .wait(target: words[1], gone: words.contains("--gone"), options: options)
        case "rotate": return .rotate(words[1], options: options)
        case "scroll-to":
            let direction = words.dropFirst(2).first { !$0.hasPrefix("--") && $0 != value(after: "--in") }
            let scroll = ScrollOptions(direction: direction, within: value(after: "--in"))
            return .scrollTo(target: words[1], scroll: scroll, options: options)
        default: throw XcdError(.usage, "unknown subcommand")
        }
    }

    /// Also knows `type "x" --into T` and `swipe up --on T`.
    static let withTargets: StepCommandParser = { words in
        let options = UIOptions(device: nil, bundle: nil, system: false, role: nil, index: nil, timeout: .seconds(2))
        func value(after flag: String) -> String? { words.firstIndex(of: flag).map { words[$0 + 1] } }
        switch words.first {
        case "type":
            return .type(text: words[1], typing: TypeOptions(into: value(after: "--into"), clear: false, submit: false),
                         options: options)
        case "swipe":
            return .swipe(SwipeOptions(direction: words[1], on: value(after: "--on"), from: nil, to: nil),
                          options: options)
        default: return try await parse(words)
        }
    }
}
