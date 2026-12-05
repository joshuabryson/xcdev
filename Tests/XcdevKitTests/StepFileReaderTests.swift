import Testing
@testable import XcdevKit

@Suite struct StepFileReaderTests {
    /// Stands in for the xcd target's parser: knows `tap <target> [--index N]` and `wait <target> [--gone]`.
    static let parse: StepCommandParser = { words in
        let options = UIOptions(device: nil, bundle: nil, system: words.contains("--system"), role: nil,
                                index: words.firstIndex(of: "--index").map { Int(words[$0 + 1])! },
                                timeout: .seconds(2))
        switch words.first {
        case "tap": return .tap(target: words[1], options: options)
        case "wait": return .wait(target: words[1], gone: words.contains("--gone"), options: options)
        default: throw XcdError(.usage, "unknown subcommand")
        }
    }

    /// Also knows `type "x" --into T` and `swipe up --on T`.
    static let parseWithTargets: StepCommandParser = { words in
        let options = UIOptions(device: nil, bundle: nil, system: false, role: nil, index: nil, timeout: .seconds(2))
        func value(after flag: String) -> String? { words.firstIndex(of: flag).map { words[$0 + 1] } }
        switch words.first {
        case "type":
            return .type(text: words[1], typing: TypeOptions(into: value(after: "--into"), clear: false, submit: false),
                         options: options)
        case "swipe":
            return .swipe(SwipeOptions(direction: words[1], on: value(after: "--on"), from: nil, to: nil),
                          options: options)
        default: return try parse(words)
        }
    }

    func read(_ text: String, kind: StepFileKind = .journey) -> (StepFile, [String]) {
        let (file, issues) = StepFileReader.read(text, file: "xcdev/journeys/x.steps", name: "x", kind: kind,
                                                 parse: Self.parse)
        return (file, issues.map(\.text))
    }

    let prefix = "xcdev/journeys/x.steps"

    @Test func readsStepsAndSkipsCommentsAndBlankLines() {
        let (file, issues) = read("# signs in\n\ntap id:signInButton\n  # indented comment\nexpect id:welcome\n")
        #expect(issues.isEmpty)
        #expect(file.lines.map(\.number) == [3, 5])
        #expect(file.lines.map(\.text) == ["tap id:signInButton", "expect id:welcome"])
    }

    // Review Focus 1
    @Test func crlfAndAByteOrderMarkReadAsPlainLines() {
        let plain = read("tap id:signInButton\nexpect id:welcome\n")
        let windows = read("\u{FEFF}tap id:signInButton\r\nexpect id:welcome\r\n")
        #expect(windows.1.isEmpty && windows.0.lines.map(\.text) == plain.0.lines.map(\.text))
        guard case .action(.expect(let target, _, _)) = windows.0.lines[1].step else {
            Issue.record("no expect")
            return
        }
        #expect(target == "id:welcome")
    }

    // Review Focus 2
    @Test func aHashInsideQuotesIsTextAndATabSeparatesWords() {
        let (file, issues) = read("tap \"label:Item #3\"\ntap\tid:x\nexpect id:x\n")
        #expect(issues.isEmpty)
        guard case .action(.tap(let first, _)) = file.lines[0].step,
              case .action(.tap(let second, _)) = file.lines[1].step else {
            Issue.record("not taps")
            return
        }
        #expect(first == "label:Item #3" && second == "id:x")
    }

    @Test func refusesPointsRefsAndRunOptionsWithTheirLineNumbers() {
        let (_, issues) = read("""
        tap @120,300
        tap e4
        tap ref:e4
        tap id:x --tree
        tap id:x --device=iphone
        swipe --from 10,10 --to 10,400
        tree
        menu "File > Save"
        expect id:x --help
        expect id:x
        """)
        let point = "is a point, which taps whatever is there: name an element with id:, label:, or label~"
        let ref = "is a ref, which belongs to one tree: name the element with id:, label:, or label~"
        let notAStep = "is not a step: use tap, long-press, type, swipe, button, rotate, wait, expect, open, "
            + "preset, or from"
        #expect(issues == [
            "\(prefix):1: '@120,300' \(point)",
            "\(prefix):2: 'e4' \(ref)",
            "\(prefix):3: 'ref:e4' \(ref)",
            "\(prefix):4: --tree belongs to the run, not a step: remove it",
            "\(prefix):5: --device belongs to the run, not a step: remove it",
            "\(prefix):6: swipe --from and --to are points: swipe in a direction, with --on <target>",
            "\(prefix):7: 'tree' \(notAStep)",
            "\(prefix):8: 'menu' \(notAStep)",
            "\(prefix):9: --help can't be used in a step",
        ])
    }

    @Test func presetAndFromMustLeadTheFile() {
        #expect(read("tap id:x\npreset seeded\nexpect id:x", kind: .scratch).1
            == ["\(prefix):2: preset comes before every step"])
        #expect(read("preset a\npreset b\nexpect id:x").1 == ["\(prefix):2: preset is allowed once"])
        #expect(read("tap id:x\nfrom cart\nexpect id:x").1 == ["\(prefix):2: from must be the first line"])
        #expect(read("from\nexpect id:x").1 == ["\(prefix):1: from takes one path name"])
        #expect(read("from a b\nexpect id:x").1 == ["\(prefix):1: from takes one path name"])
        #expect(read("preset\nexpect id:x").1 == ["\(prefix):1: preset takes one preset name"])
        let (file, issues) = read("from cart\npreset seeded\nexpect id:x")
        #expect(issues.isEmpty)
        #expect(file.from?.name == "cart" && file.from?.line == 1)
        #expect(file.preset?.name == "seeded" && file.preset?.line == 2)
    }

    @Test func openTakesARouteName() {
        let (file, issues) = read("open item id=42\nexpect id:x")
        #expect(issues.isEmpty)
        guard case .open(let route, let words) = file.lines[0].step else {
            Issue.record("not an open")
            return
        }
        #expect(route == "item" && words == ["item", "id=42"])
        #expect(read("open 'myapp://x'\nexpect id:x").1
            == ["\(prefix):1: open takes a route name from .xcdev.yml, not a URL"])
        #expect(read("open\nexpect id:x").1 == ["\(prefix):1: open needs a route name"])
    }

    @Test func aPathMustEndWithItsArrivalCheck() {
        #expect(read("tap id:x", kind: .path).1
            == ["\(prefix): a path must end with a wait or an expect that shows it arrived"])
        #expect(read("tap id:x\nwait id:y", kind: .path).1.isEmpty)
        #expect(read("tap id:x\nexpect id:y", kind: .path).1.isEmpty)
    }

    @Test func aJourneyNeedsACheck() {
        #expect(read("tap id:x\nwait id:y", kind: .journey).1 == ["\(prefix): a journey needs at least one expect"])
    }

    @Test func aScratchFileNeedsAStep() {
        #expect(read("# nothing\n", kind: .scratch).1 == ["\(prefix): there are no steps"])
        #expect(read("tap id:x", kind: .scratch).1.isEmpty)
    }

    @Test func theParsersOwnMessageIsKept() {
        #expect(read("button home", kind: .scratch).1 == ["\(prefix):1: unknown subcommand"])
    }

    @Test func aBadQuoteIsReportedOnItsLine() {
        #expect(read("tap \"label:x", kind: .scratch).1 == ["\(prefix):1: a quote is never closed"])
    }

    @Test func aBrokenLineAddsNoFalseWholeFileProblem() {
        #expect(read("tap @1,2\nexpect id:x --bogus").1 == [
            "\(prefix):1: '@1,2' is a point, which taps whatever is there: "
                + "name an element with id:, label:, or label~",
            "\(prefix):2: '--bogus' is not an option of expect: use --role, --index, --timeout, or --system",
        ])
    }

    @Test func refusesPointsAndRefsNamedByIntoAndOn() {
        let (_, issues) = StepFileReader.read("type \"x\" --into @1,2\nswipe up --on e4\nexpect id:x", file: prefix,
                                              name: "x", kind: .journey, parse: Self.parseWithTargets)
        #expect(issues.map(\.text) == [
            "\(prefix):1: '@1,2' is a point, which taps whatever is there: "
                + "name an element with id:, label:, or label~",
            "\(prefix):2: 'e4' is a ref, which belongs to one tree: name the element with id:, label:, or label~",
        ])
    }

    @Test func refusesEveryRunOptionAndHelp() {
        let (_, issues) = read(
            "tap id:x --json\ntap id:x --worktree=x\ntap id:x --bundle com.x\ntap id:x -h\nexpect id:x")
        #expect(issues.map { $0.replacingOccurrences(of: "\(prefix):", with: "") } == [
            "1: --json belongs to the run, not a step: remove it",
            "2: --worktree belongs to the run, not a step: remove it",
            "3: --bundle belongs to the run, not a step: remove it",
            "4: -h can't be used in a step",
        ])
    }

    @Test func invalidCountsTheProblems() {
        let one = StepIssue(file: "a.steps", line: 3, message: "bad")
        let error = StepFileReader.invalid([one])
        #expect(error.code == .stepsInvalid)
        #expect(error.message == "the step files have 1 problem")
        #expect(error.details == ["a.steps:3: bad"])
        #expect(error.next == "fix each line listed (`xcd guide ui` describes step lines), then run again")
        #expect(StepFileReader.invalid([one, one]).message == "the step files have 2 problems")
    }
}
