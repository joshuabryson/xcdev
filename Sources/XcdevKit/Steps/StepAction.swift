/// What an `expect` line asks of the element.
public enum ExpectCondition: Codable, Sendable, Equatable {
    case present, gone
    case value(String), valueContains(String)
    case label(String)
    case enabled, disabled, selected, unselected
}

/// One `xcd ui` step, read from a step file line.
public enum StepAction: Sendable {
    case tap(target: String, options: UIOptions)
    case longPress(target: String, duration: Duration, options: UIOptions)
    case type(text: String, typing: TypeOptions, options: UIOptions)
    case swipe(SwipeOptions, options: UIOptions)
    case scrollTo(target: String, scroll: ScrollOptions, options: UIOptions)
    case button(String, options: UIOptions)
    case rotate(String, options: UIOptions)
    case wait(target: String, gone: Bool, options: UIOptions)
    case expect(target: String, condition: ExpectCondition, options: UIOptions)

    public var options: UIOptions {
        switch self {
        case .tap(_, let options), .longPress(_, _, let options), .type(_, _, let options), .swipe(_, let options),
             .scrollTo(_, _, let options), .button(_, let options), .rotate(_, let options), .wait(_, _, let options),
             .expect(_, _, let options):
            return options
        }
    }

    /// The same step aimed at `device`.
    public func with(device: String?) -> StepAction {
        func moved(_ options: UIOptions) -> UIOptions {
            var copy = options
            copy.device = device
            return copy
        }
        switch self {
        case .tap(let target, let options): return .tap(target: target, options: moved(options))
        case .longPress(let target, let duration, let options):
            return .longPress(target: target, duration: duration, options: moved(options))
        case .type(let text, let typing, let options): return .type(text: text, typing: typing, options: moved(options))
        case .swipe(let swipe, let options): return .swipe(swipe, options: moved(options))
        case .scrollTo(let target, let scroll, let options):
            return .scrollTo(target: target, scroll: scroll, options: moved(options))
        case .button(let name, let options): return .button(name, options: moved(options))
        case .rotate(let name, let options): return .rotate(name, options: moved(options))
        case .wait(let target, let gone, let options): return .wait(target: target, gone: gone, options: moved(options))
        case .expect(let target, let condition, let options):
            return .expect(target: target, condition: condition, options: moved(options))
        }
    }

    /// True for an `expect`.
    public var isCheck: Bool {
        if case .expect = self { return true }
        return false
    }
}

/// Reads one line's words (the first is the command name) into a step. Throws an `XcdError` whose `message` is the
/// problem. The `xcd` target supplies it, because the `ui` command types live there. It is async because their
/// completions are: ArgumentParser stops a debug build that parses such a command synchronously.
public typealias StepCommandParser = @Sendable ([String]) async throws -> StepAction
