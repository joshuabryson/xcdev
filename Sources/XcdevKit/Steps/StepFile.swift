import Foundation

public enum StepFileKind: String, Sendable {
    case scratch, path, journey
}

public enum Step: Sendable {
    case preset(String)
    case from(String)
    case open(route: String, words: [String])
    /// Waits this long before the next step: touches are dropped while a sheet, cover, alert, or dialog appears.
    case pause(Duration)
    case action(StepAction)
}

public struct StepLine: Sendable {
    public let number: Int
    public let text: String
    public let step: Step
}

public struct StepIssue: Sendable, Equatable {
    public let file: String
    public let line: Int?
    public let message: String

    public init(file: String, line: Int?, message: String) {
        self.file = file
        self.line = line
        self.message = message
    }

    public var text: String {
        line.map { "\(file):\($0): \(message)" } ?? "\(file): \(message)"
    }
}

public struct StepFile: Sendable {
    public let name: String
    public let kind: StepFileKind
    public let file: String
    public let lines: [StepLine]

    public var preset: (name: String, line: Int)? {
        for line in lines {
            if case .preset(let name) = line.step { return (name, line.number) }
        }
        return nil
    }

    public var from: (name: String, line: Int)? {
        for line in lines {
            if case .from(let name) = line.step { return (name, line.number) }
        }
        return nil
    }
}

/// Reads a step file into steps and reports every line it refuses.
public enum StepFileReader {
    static let commands: Set<String> = ["tap", "long-press", "type", "swipe", "scroll-to", "button", "rotate", "wait"]
    static let runOptions: Set<String> = ["--tree", "--json", "--device", "--worktree", "--bundle"]

    public static func read(_ text: String, file: String, name: String, kind: StepFileKind,
                            parse: @escaping StepCommandParser) async -> (StepFile, [StepIssue]) {
        var state = ReadState(file: file, parse: parse)
        var content = text
        if content.unicodeScalars.first == "\u{FEFF}" { content.unicodeScalars.removeFirst() }
        let rawLines = content.components(separatedBy: "\n")
        for (offset, raw) in rawLines.enumerated() {
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            await state.read(line, number: offset + 1)
        }
        state.judgeWholeFile(kind)
        return (StepFile(name: name, kind: kind, file: file, lines: state.lines), state.issues)
    }

    public static func invalid(_ issues: [StepIssue]) -> XcdError {
        let count = issues.count
        return XcdError(.stepsInvalid, "the step files have \(count) problem\(count == 1 ? "" : "s")",
                        next: "fix each line listed (`xcd guide ui` describes step lines), then run again",
                        details: issues.map(\.text))
    }
}

/// What the reader has seen so far, and what it has found wrong.
private struct ReadState {
    let file: String
    let parse: StepCommandParser
    var lines: [StepLine] = []
    var issues: [StepIssue] = []
    var contentLines = 0
    var sawPreset = false
    var stepCount = 0
    var hasExpect = false
    var lastStepWord: String?

    init(file: String, parse: @escaping StepCommandParser) {
        self.file = file
        self.parse = parse
    }

    mutating func read(_ line: String, number: Int) async {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return }
        let before = contentLines
        contentLines += 1
        let words: [String]
        do {
            words = try StepWords.split(line)
        } catch {
            let first = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
            note(firstWord: first)
            report(error, number)
            return
        }
        guard let first = words.first else { return }
        note(firstWord: first)
        do {
            let step = try await step(for: words, before: before)
            lines.append(StepLine(number: number, text: trimmed, step: step))
            if case .preset = step { sawPreset = true }
        } catch {
            report(error, number)
        }
    }

    private mutating func report(_ error: Error, _ number: Int) {
        let message: String
        if let problem = error as? StepWords.Problem {
            message = problem.message
        } else if let failure = error as? XcdError {
            message = failure.message
        } else {
            message = "\(error)"
        }
        issues.append(StepIssue(file: file, line: number, message: message))
    }

    /// Whole-file rules look at each line's first word, whether or not the line read cleanly.
    private mutating func note(firstWord: String) {
        guard firstWord != "preset", firstWord != "from" else { return }
        stepCount += 1
        lastStepWord = firstWord
        if firstWord == "expect" { hasExpect = true }
    }

    private func step(for words: [String], before: Int) async throws -> Step {
        try refuseWhatBelongsElsewhere(words)
        let first = words[0]
        switch first {
        case "preset": return try presetStep(words)
        case "from": return try fromStep(words, before: before)
        case "open": return try openStep(words)
        case "pause": return try pauseStep(words)
        default:
            let action: StepAction
            if first == "expect" {
                action = try ExpectLine.parse(words)
            } else {
                guard StepFileReader.commands.contains(first) else {
                    throw problem("'\(first)' is not a step: use tap, long-press, type, swipe, scroll-to, button, "
                        + "rotate, wait, expect, pause, open, preset, or from")
                }
                action = try await parse(words)
            }
            try refusePointsAndRefs(in: action)
            return .action(action)
        }
    }

    private func presetStep(_ words: [String]) throws -> Step {
        guard words.count == 2 else { throw problem("preset takes one preset name") }
        guard !sawPreset else { throw problem("preset is allowed once") }
        guard stepCount == 0 else { throw problem("preset comes before every step") }
        return .preset(words[1])
    }

    private func fromStep(_ words: [String], before: Int) throws -> Step {
        guard words.count == 2 else { throw problem("from takes one path name") }
        guard before == 0 else { throw problem("from must be the first line") }
        return .from(words[1])
    }

    private func openStep(_ words: [String]) throws -> Step {
        guard words.count > 1 else { throw problem("open needs a route name") }
        guard !words[1].contains("://") else { throw problem("open takes a route name from .xcdev.yml, not a URL") }
        return .open(route: words[1], words: Array(words.dropFirst()))
    }

    /// The longest pause: a longer wait is for something to show, which `wait` and `expect` look for.
    static let longestPause: Duration = .seconds(10)

    /// One duration with its unit, at most `longestPause`. A bare number is refused: durations read it as seconds,
    /// so `pause 700` would wait 700 s. The unit is looked for after the spaces `DurationText` trims.
    private func pauseStep(_ words: [String]) throws -> Step {
        guard words.count == 2 else { throw problem("pause takes one duration, like 700ms") }
        let word = words[1]
        let endsInAUnit = word.trimmingCharacters(in: .whitespaces).last?.isLetter == true
        guard endsInAUnit, let duration = DurationText.parse(word) else {
            throw problem("pause takes a duration with its unit, like 700ms or 1s")
        }
        guard duration <= Self.longestPause else {
            throw problem("a pause is at most 10s: to wait for something to show, use wait or expect")
        }
        return .pause(duration)
    }

    private func problem(_ message: String) -> StepWords.Problem {
        StepWords.Problem(message: message)
    }

    private func refuseWhatBelongsElsewhere(_ words: [String]) throws {
        for word in words.dropFirst() {
            let name = String(word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0])
            if name == "-h" || name == "--help" { throw problem("\(name) can't be used in a step") }
            if StepFileReader.runOptions.contains(name) {
                throw problem("\(name) belongs to the run, not a step: remove it")
            }
            if words[0] == "swipe", name == "--from" || name == "--to" {
                throw problem("swipe --from and --to are points: swipe in a direction, with --on <target>")
            }
        }
    }

    private func refusePointsAndRefs(in action: StepAction) throws {
        var targets: [String] = []
        switch action {
        case .tap(let target, _), .longPress(let target, _, _), .wait(let target, _, _), .expect(let target, _, _):
            targets = [target]
        case .type(_, let typing, _): targets = typing.into.map { [$0] } ?? []
        case .swipe(let swipe, _): targets = swipe.on.map { [$0] } ?? []
        case .scrollTo(let target, let scroll, _): targets = [target] + (scroll.within.map { [$0] } ?? [])
        case .button, .rotate: break
        }
        for target in targets {
            switch TargetParser.parse(target) {
            case .success(.point):
                throw problem("'\(target)' is a point, which taps whatever is there: "
                    + "name an element with id:, label:, or label~")
            case .success(.ref):
                throw problem("'\(target)' is a ref, which belongs to one tree: "
                    + "name the element with id:, label:, or label~")
            case .success: break
            case .failure(let failure): throw problem(failure.message)
            }
        }
    }

    mutating func judgeWholeFile(_ kind: StepFileKind) {
        func add(_ message: String) {
            issues.append(StepIssue(file: file, line: nil, message: message))
        }
        guard stepCount > 0 else { return add("there are no steps") }
        switch kind {
        case .scratch: break
        case .path:
            if lastStepWord != "wait", lastStepWord != "expect" {
                add("a path must end with a wait or an expect that shows it arrived")
            }
        case .journey:
            if !hasExpect { add("a journey needs at least one expect") }
        }
    }
}
