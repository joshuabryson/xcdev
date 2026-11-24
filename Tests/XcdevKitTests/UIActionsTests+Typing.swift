import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui type`: what it reports, where the text goes, and what it refuses. The recordings of the keyboard screen have
/// the name field focused, with the keyboard up.
extension UIActionsTests {
    @Test func typingSaysHowManyCharactersWhereAndHow() async throws {
        let companion = try ScriptedCompanion("keyboard")
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let report = try await rig.service.type("me@example.com",
                                                TypeOptions(into: "id:nameField", clear: true, submit: true), options,
                                                in: &rig.ctx)
        #expect(report.text.hasPrefix("typed 14 characters into textField (no label) id=nameField at "))
        #expect(report.text.contains(" by keyboard, after clearing, then Return  "), "\(report.text)")
        #expect(report.method == "keyboard" && !report.text.contains("me@example.com"))      // the text may be a secret
        #expect(!companion.hidStreams.isEmpty)
    }

    @Test func typingWithoutATargetGoesToTheFocusedElement() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion("keyboard")])
        defer { rig.remove() }
        let plain = TypeOptions(into: nil, clear: false, submit: false)
        #expect(try await rig.service.type("a", plain, options, in: &rig.ctx).text
                    .hasPrefix("typed 1 character into the focused element by keyboard  "))
        let submit = TypeOptions(into: nil, clear: false, submit: true)
        #expect(try await rig.service.type("", submit, options, in: &rig.ctx).text
                    .hasPrefix("typed 0 characters into the focused element by keyboard, then Return  "))
    }

    @Test func typingThatCannotBeSentIsAUsageError() async throws {
        let companion = try ScriptedCompanion("keyboard")
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let plain = TypeOptions(into: nil, clear: false, submit: false)
        let nothing = await #expect(throws: XcdError.self) {
            _ = try await rig.service.type("", plain, options, in: &rig.ctx)
        }
        #expect(nothing?.code == .usage && nothing?.message == "there is nothing to type")
        let long = await #expect(throws: XcdError.self) {
            _ = try await rig.service.type(String(repeating: "a", count: 2001), plain, options, in: &rig.ctx)
        }
        #expect(long?.code == .usage
                && long?.message == "the text is 2001 characters; one `xcd ui type` takes at most 2000")
        let point = await #expect(throws: XcdError.self) {
            _ = try await rig.service.type("a", TypeOptions(into: "@1,2", clear: false, submit: false), options,
                                           in: &rig.ctx)
        }
        #expect(point?.code == .usage && point?.message == "--into takes an element, not a point")
        #expect(companion.calls.isEmpty)
        _ = try await rig.service.type(String(repeating: "a", count: 2000), plain, options, in: &rig.ctx)
        #expect(companion.hidStreams.count == 1)
    }

    /// What typing "a" into the focused element throws when the engine answers `failure`.
    func typingError(_ failure: RunnerFailure) -> XcdError {
        UIRunnerErrors.error(failure, target: "the focused element", timeout: options.effectiveTimeout)
    }

    @Test func typingWithNothingFocusedSaysSo() {
        let error = typingError(RunnerFailure(
            code: RunnerFailure.Code.internal, message: "XCTest reported a problem",
            issues: ["Failed to synthesize event: Neither element nor any descendant has keyboard focus."]))
        #expect(error.code == .elementNotFound
                && error.message == "nothing has keyboard focus, so there was nowhere to type")
        #expect(error.next == "focus a field first: pass `--into <target>`, or tap it")
    }

    /// With no keyboard up XCTest reports nothing, so the engine says it itself.
    @Test func theRunnersOwnWordThatNothingHasFocusReadsTheSame() {
        let error = typingError(RunnerFailure(code: RunnerFailure.Code.nothingFocused,
                                              message: "nothing has keyboard focus"))
        #expect(error.code == .elementNotFound && error.code.exitCode == 1)
        #expect(error.message == "nothing has keyboard focus, so there was nowhere to type")
        #expect(error.next == "focus a field first: pass `--into <target>`, or tap it")
    }
}
