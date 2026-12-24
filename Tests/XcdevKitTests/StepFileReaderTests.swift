import Testing
@testable import XcdevKit

@Suite struct StepFileReaderTests {
    func read(_ text: String, kind: StepFileKind = .journey) async -> (StepFile, [String]) {
        let (file, issues) = await StepFileReader.read(text, file: "xcdev/journeys/x.steps", name: "x", kind: kind,
                                                       parse: StepTestParser.parse)
        return (file, issues.map(\.text))
    }

    let prefix = "xcdev/journeys/x.steps"

    @Test func readsStepsAndSkipsCommentsAndBlankLines() async {
        let (file, issues) = await read("# signs in\n\ntap id:signInButton\n  # indented comment\nexpect id:welcome\n")
        #expect(issues.isEmpty)
        #expect(file.lines.map(\.number) == [3, 5])
        #expect(file.lines.map(\.text) == ["tap id:signInButton", "expect id:welcome"])
    }

    // Review Focus 1
    @Test func crlfAndAByteOrderMarkReadAsPlainLines() async {
        let plain = await read("tap id:signInButton\nexpect id:welcome\n")
        let windows = await read("\u{FEFF}tap id:signInButton\r\nexpect id:welcome\r\n")
        #expect(windows.1.isEmpty && windows.0.lines.map(\.text) == plain.0.lines.map(\.text))
        guard case .action(.expect(let target, _, _)) = windows.0.lines[1].step else {
            Issue.record("no expect")
            return
        }
        #expect(target == "id:welcome")
    }

    // Review Focus 2
    @Test func aHashInsideQuotesIsTextAndATabSeparatesWords() async {
        let (file, issues) = await read("tap \"label:Item #3\"\ntap\tid:x\nexpect id:x\n")
        #expect(issues.isEmpty)
        guard case .action(.tap(let first, _)) = file.lines[0].step,
              case .action(.tap(let second, _)) = file.lines[1].step else {
            Issue.record("not taps")
            return
        }
        #expect(first == "label:Item #3" && second == "id:x")
    }

    @Test func refusesPointsRefsAndRunOptionsWithTheirLineNumbers() async {
        let (_, issues) = await read("""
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
        let notAStep = "is not a step: use tap, long-press, type, swipe, scroll-to, button, rotate, wait, "
            + "expect, pause, open, preset, or from"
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

    @Test func presetAndFromMustLeadTheFile() async {
        #expect(await read("tap id:x\npreset seeded\nexpect id:x", kind: .scratch).1
            == ["\(prefix):2: preset comes before every step"])
        #expect(await read("preset a\npreset b\nexpect id:x").1 == ["\(prefix):2: preset is allowed once"])
        #expect(await read("tap id:x\nfrom cart\nexpect id:x").1 == ["\(prefix):2: from must be the first line"])
        #expect(await read("from\nexpect id:x").1 == ["\(prefix):1: from takes one path name"])
        #expect(await read("from a b\nexpect id:x").1 == ["\(prefix):1: from takes one path name"])
        #expect(await read("preset\nexpect id:x").1 == ["\(prefix):1: preset takes one preset name"])
        let (file, issues) = await read("from cart\npreset seeded\nexpect id:x")
        #expect(issues.isEmpty)
        #expect(file.from?.name == "cart" && file.from?.line == 1)
        #expect(file.preset?.name == "seeded" && file.preset?.line == 2)
    }

    @Test func openTakesARouteName() async {
        let (file, issues) = await read("open item id=42\nexpect id:x")
        #expect(issues.isEmpty)
        guard case .open(let route, let words) = file.lines[0].step else {
            Issue.record("not an open")
            return
        }
        #expect(route == "item" && words == ["item", "id=42"])
        #expect(await read("open 'myapp://x'\nexpect id:x").1
            == ["\(prefix):1: open takes a route name from .xcdev.yml, not a URL"])
        #expect(await read("open\nexpect id:x").1 == ["\(prefix):1: open needs a route name"])
    }

    private func pauses(_ file: StepFile) -> [Duration] {
        file.lines.compactMap { if case .pause(let duration) = $0.step { duration } else { nil } }
    }

    @Test func readsAPauseInEveryUnitSpelling() async {
        let (file, issues) = await read("pause 700ms\npause 0.7s\npause 700MS\npause 10s\nexpect id:x\n")
        #expect(issues.isEmpty)
        #expect(pauses(file) == [.milliseconds(700), .milliseconds(700), .milliseconds(700), .seconds(10)])
        #expect(file.lines.first?.text == "pause 700ms")
    }

    // Review Focus 1, 2, 3
    @Test func refusesAPauseThatIsNotOneDurationWithItsUnitOrIsOverTenSeconds() async {
        let (_, issues) = await read(
            "pause\npause 700\npause soon\npause 0ms\npause 10001ms\npause 700ms # sheet\npause \"5 \"\npause 0X5\n"
            + "expect id:x\n")
        let unit = "pause takes a duration with its unit, like 700ms or 1s"
        #expect(issues == [
            "\(prefix):1: pause takes one duration, like 700ms", "\(prefix):2: \(unit)", "\(prefix):3: \(unit)",
            "\(prefix):4: \(unit)",
            "\(prefix):5: a pause is at most 10s: to wait for something to show, use wait or expect",
            "\(prefix):6: pause takes one duration, like 700ms", "\(prefix):7: \(unit)", "\(prefix):8: \(unit)",
        ])
    }

    // Review Focus 4
    @Test func aPathMayNotEndWithAPause() async {
        let (_, issues) = await read("wait id:x\npause 700ms\n", kind: .path)
        #expect(issues == ["\(prefix): a path must end with a wait or an expect that shows it arrived"])
    }

    @Test func aPathMustEndWithItsArrivalCheck() async {
        #expect(await read("tap id:x", kind: .path).1
            == ["\(prefix): a path must end with a wait or an expect that shows it arrived"])
        #expect(await read("tap id:x\nwait id:y", kind: .path).1.isEmpty)
        #expect(await read("tap id:x\nexpect id:y", kind: .path).1.isEmpty)
    }

    @Test func aJourneyNeedsACheck() async {
        #expect(await read("tap id:x\nwait id:y", kind: .journey).1
            == ["\(prefix): a journey needs at least one expect"])
    }

    @Test func aScratchFileNeedsAStep() async {
        #expect(await read("# nothing\n", kind: .scratch).1 == ["\(prefix): there are no steps"])
        #expect(await read("tap id:x", kind: .scratch).1.isEmpty)
    }

    @Test func theParsersOwnMessageIsKept() async {
        #expect(await read("button home", kind: .scratch).1 == ["\(prefix):1: unknown subcommand"])
    }

    @Test func aBadQuoteIsReportedOnItsLine() async {
        #expect(await read("tap \"label:x", kind: .scratch).1 == ["\(prefix):1: a quote is never closed"])
    }

    @Test func aPathEndingWithScrollToStillNeedsAnArrivalCheck() async {
        #expect(await read("wait id:x\nscroll-to id:y", kind: .path).1
            == ["\(prefix): a path must end with a wait or an expect that shows it arrived"])
        #expect(await read("scroll-to id:y\nwait id:y", kind: .path).1.isEmpty)
    }

    @Test func aScrollToRefOrPointIsRefusedWhenTheFileIsRead() async {
        let (_, issues) = await read("""
        scroll-to e4
        scroll-to @1,2 down
        scroll-to id:row --in ref:e3
        scroll-to id:row up --in @10,20
        scroll-to id:row --in id:list
        expect id:x
        """)
        let ref = "is a ref, which belongs to one tree: name the element with id:, label:, or label~"
        let point = "is a point, which taps whatever is there: name an element with id:, label:, or label~"
        #expect(issues == [
            "\(prefix):1: 'e4' \(ref)", "\(prefix):2: '@1,2' \(point)",
            "\(prefix):3: 'ref:e3' \(ref)", "\(prefix):4: '@10,20' \(point)",
        ])
    }

    @Test func aBrokenLineAddsNoFalseWholeFileProblem() async {
        #expect(await read("tap @1,2\nexpect id:x --bogus").1 == [
            "\(prefix):1: '@1,2' is a point, which taps whatever is there: "
                + "name an element with id:, label:, or label~",
            "\(prefix):2: '--bogus' is not an option of expect: use --role, --index, --timeout, or --system",
        ])
    }

    @Test func refusesPointsAndRefsNamedByIntoAndOn() async {
        let (_, issues) = await StepFileReader.read("type \"x\" --into @1,2\nswipe up --on e4\nexpect id:x",
                                                    file: prefix, name: "x", kind: .journey,
                                                    parse: StepTestParser.withTargets)
        #expect(issues.map(\.text) == [
            "\(prefix):1: '@1,2' is a point, which taps whatever is there: "
                + "name an element with id:, label:, or label~",
            "\(prefix):2: 'e4' is a ref, which belongs to one tree: name the element with id:, label:, or label~",
        ])
    }

    @Test func refusesEveryRunOptionAndHelp() async {
        let (_, issues) = await read(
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
