import Foundation
import Testing
@testable import xcd
@testable import XcdevKit

/// A `ui` step line read by the real command types: each line becomes the action its command would perform, with
/// every option it sets and the command's own defaults, and anything the command refuses is a one-line problem.
@Suite struct StepCommandsTests {
    func action(_ line: String) async throws -> StepAction {
        try await StepCommands.parse(try StepWords.split(line))
    }

    /// The error a line is refused with, recorded as an issue when it reads cleanly.
    func refusal(_ line: String) async -> XcdError? {
        await #expect(throws: XcdError.self) { try await action(line) }
    }

    @Test func eachCommandBecomesItsAction() async throws {
        if case .tap(let target, let options) = try await action("tap id:x --index 1 --role button --timeout 3s") {
            #expect(target == "id:x" && options.index == 1 && options.role == "button")
            #expect(options.timeout == .seconds(3))
        } else { Issue.record("tap with options") }
        if case .tap(let target, let options) = try await action("tap id:x") {
            #expect(target == "id:x" && options.timeout == .seconds(2) && options.index == nil && !options.system)
            #expect(options.role == nil && options.bundle == nil && options.device == nil && !options.tree)
        } else { Issue.record("tap") }
        let held = try await action("long-press id:x --duration 0.5s")
        if case .longPress(let target, let duration, let options) = held {
            #expect(target == "id:x" && duration == .milliseconds(500) && options.timeout == .seconds(2))
        } else { Issue.record("long-press") }
        if case .longPress(_, let duration, _) = try await action("long-press id:x") {
            #expect(duration == .seconds(1))
        } else { Issue.record("long-press without --duration") }
        if case .type(let text, let typing, let options) = try await action("type \"a b\" --into id:f --submit") {
            #expect(text == "a b" && typing.into == "id:f" && typing.submit && !typing.clear)
            #expect(options.timeout == .seconds(2))
        } else { Issue.record("type") }
        if case .swipe(let swipe, let options) = try await action("swipe up --on label~Row") {
            #expect(swipe.direction == "up" && swipe.on == "label~Row" && swipe.from == nil && swipe.to == nil)
            #expect(options.timeout == .seconds(2))
        } else { Issue.record("swipe") }
        if case .button(let name, let options) = try await action("button home") {
            #expect(name == "home" && options.timeout == .seconds(2) && !options.system)
        } else { Issue.record("button") }
        if case .rotate(let orientation, let options) = try await action("rotate landscape-left") {
            #expect(orientation == "landscape-left" && options.timeout == .seconds(2))
        } else { Issue.record("rotate") }
        if case .wait(let target, let gone, let options) = try await action("wait id:x --gone --timeout 4s") {
            #expect(target == "id:x" && gone && options.timeout == .seconds(4) && !options.system)
        } else { Issue.record("wait --gone") }
        if case .wait(let target, let gone, let options) = try await action("wait label:Settings --system") {
            #expect(target == "label:Settings" && !gone && options.system && options.timeout == .seconds(10))
        } else { Issue.record("wait --system") }
    }

    @Test func aScrollToLineBecomesTheStep() async throws {
        let line = "scroll-to label:\"Row 40\" up --in id:list"
        guard case .scrollTo(let target, let scroll, let options) = try await action(line) else {
            Issue.record("scroll-to")
            return
        }
        #expect(target == "label:Row 40" && scroll.direction == "up" && scroll.within == "id:list")
        #expect(options.timeout == .seconds(30) && options.device == nil)
        if case .scrollTo(_, let plain, _) = try await action("scroll-to id:x") {
            #expect(plain.direction == nil && plain.within == nil)
        } else { Issue.record("scroll-to without a direction") }
    }

    @Test func scrollToIsAStepWord() {
        #expect(StepFileReader.commands.contains("scroll-to"))
        #expect(StepCommands.commands.contains { $0._commandName == "scroll-to" })
    }

    @Test func aParseErrorIsStepsInvalidOnOneLine() async throws {
        // ArgumentParser's message for --help is the whole help text; the reader refuses --help before the parser
        // sees it, but the parser still keeps one line.
        for line in ["tap", "tap id:x --bogus", "tap id:x --help"] {
            let error = try #require(await refusal(line))
            #expect(error.code == .stepsInvalid)
            #expect(!error.message.isEmpty && !error.message.contains("\n") && !error.message.hasPrefix("Error: "))
        }
        #expect(await refusal("tap id:x --bogus")?.message.contains("--bogus") == true)
    }

    @Test func aValueTheCommandRefusesIsStepsInvalid() async {
        let error = await refusal("long-press id:x --duration soon")
        #expect(error == XcdError(.stepsInvalid, "--duration soon is not a duration"))
        let timeout = await refusal("tap id:x --timeout soon")
        #expect(timeout == XcdError(.stepsInvalid, "--timeout soon is not a duration"))
    }

    @Test func onlyTheUICommandsAreKnown() async {
        #expect(await refusal("expect id:x")?.code == .stepsInvalid)
        #expect(await refusal("tree")?.code == .stepsInvalid)
        // The reader reads `expect` itself and refuses `tree` before it asks the commands.
        let (file, issues) = await StepFileReader.read("expect id:x\ntree\n", file: "f.steps", name: "f",
                                                       kind: .scratch, parse: StepCommands.parse)
        #expect(file.lines.count == 1 && issues.map(\.line) == [2])
        #expect(issues.first?.message.hasPrefix("'tree' is not a step: ") == true)
    }

    @Test func aFileThatCannotBeReadIsStepsInvalid() throws {
        let missing = NSTemporaryDirectory() + "xcd-steps-\(UUID().uuidString).steps"
        #expect(throws: StepFileReader.invalid([StepIssue(file: missing, line: nil, message: "no such file")])) {
            try UICommand.Steps.text(of: missing)
        }
        try Data([0xFF, 0xFE, 0x00]).write(to: URL(fileURLWithPath: missing))
        defer { try? FileManager.default.removeItem(atPath: missing) }
        let unreadable = StepIssue(file: missing, line: nil, message: "could not be read as UTF-8 text")
        #expect(throws: StepFileReader.invalid([unreadable])) { try UICommand.Steps.text(of: missing) }
        try "tap id:x\n".write(toFile: missing, atomically: true, encoding: .utf8)
        #expect(try UICommand.Steps.text(of: missing) == "tap id:x\n")
        let folder = NSTemporaryDirectory()
        #expect(throws: StepFileReader.invalid([StepIssue(file: folder, line: nil, message: "could not be read")])) {
            try UICommand.Steps.text(of: folder)
        }
    }

    /// Standard input that fails to read, as a closed one does (`xcd ui steps - <&-`), is a problem, not a crash.
    @Test func standardInputThatCannotBeReadIsStepsInvalid() throws {
        let unreadable = StepFileReader.invalid([StepIssue(file: "<stdin>", line: nil, message: "could not be read")])
        #expect(throws: unreadable) {
            try UICommand.Steps.text(of: "-", standardInput: { throw CocoaError(.fileReadUnknown) })
        }
        #expect(try UICommand.Steps.text(of: "-", standardInput: { nil }).isEmpty)
        #expect(try UICommand.Steps.text(of: "-", standardInput: { Data("tap id:x\n".utf8) }) == "tap id:x\n")
    }

    /// `xcd ui steps --help` says what a line is and where the line format is described.
    @Test func theStepsHelpPointsToTheGuide() {
        let discussion = UICommand.Steps.configuration.discussion
        #expect(discussion.contains("`xcd guide ui` describes the line format"))
        #expect(discussion.contains("an `xcd ui` command without the `xcd ui`"))
    }
}
