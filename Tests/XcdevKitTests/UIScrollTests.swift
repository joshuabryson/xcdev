import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd ui scroll-to`: the words of each way it stops, its report, and what it refuses before the driver starts.
@Suite struct UIScrollTests {
    let options = SimulatorUIRig.options

    struct Row: Sendable, CustomTestStringConvertible {
        let kind: ScrollStop.Kind
        let drags: Int
        let direction: ScrollDirection
        let code: ErrorCode
        let message: String
        let next: String
        var testDescription: String { "\(kind) \(direction)" }
    }

    static let listNext = "name the list with --in; `xcd ui tree` shows what is on screen"

    static let rows: [Row] = [
        Row(kind: .ended, drags: 14, direction: .down, code: .elementNotFound,
            message: "id:row was not found: the list ended after 14 drags down",
            next: "check the name with `xcd ui tree --all`, or scroll the other way: `xcd ui scroll-to id:row up`"),
        Row(kind: .ended, drags: 1, direction: .right, code: .elementNotFound,
            message: "id:row was not found: the list ended after 1 drag right",
            next: "check the name with `xcd ui tree --all`, or scroll the other way: `xcd ui scroll-to id:row left`"),
        Row(kind: .stuck, drags: 2, direction: .down, code: .elementNotFound,
            message: "id:row was not found, and the list did not move",
            next: "check the name with `xcd ui tree --all`, scroll the other way (`xcd ui scroll-to id:row up`), or "
                + "name the list with --in"),
        Row(kind: .noList, drags: 0, direction: .down, code: .elementNotFound,
            message: "id:row was not found: there is no list there", next: listNext),
        Row(kind: .otherSide, drags: 3, direction: .down, code: .elementNotFound,
            message: "id:row is above the screen", next: "scroll the other way: `xcd ui scroll-to id:row up`"),
        Row(kind: .otherSide, drags: 3, direction: .up, code: .elementNotFound,
            message: "id:row is below the screen", next: "scroll the other way: `xcd ui scroll-to id:row down`"),
        Row(kind: .otherSide, drags: 3, direction: .right, code: .elementNotFound,
            message: "id:row is to the left of the screen",
            next: "scroll the other way: `xcd ui scroll-to id:row left`"),
        Row(kind: .otherSide, drags: 3, direction: .left, code: .elementNotFound,
            message: "id:row is to the right of the screen",
            next: "scroll the other way: `xcd ui scroll-to id:row right`"),
        Row(kind: .timedOut, drags: 9, direction: .down, code: .waitTimeout,
            message: "id:row was not found within 30.0s (9 drags down; the list had not ended)",
            next: "give it longer with --timeout, or scroll from nearer first"),
        Row(kind: .timedOut, drags: 1, direction: .up, code: .waitTimeout,
            message: "id:row was not found within 30.0s (1 drag up; the list had not ended)",
            next: "give it longer with --timeout, or scroll from nearer first"),
    ]

    @Test(arguments: rows)
    func eachStopHasItsWords(_ row: Row) {
        let code = row.kind == .timedOut ? RunnerFailure.Code.waitTimeout : RunnerFailure.Code.notFound
        let failure = RunnerFailure(code: code, message: "the engine's words",
                                    scroll: ScrollStop(kind: row.kind, drags: row.drags))
        let error = UIRunnerErrors.scrollTo(failure, target: "id:row", direction: row.direction, timeout: .seconds(30))
        #expect(error.code == row.code)
        #expect(error.message == row.message)
        #expect(error.next == row.next)
    }

    @Test func aFailureWithNoStopIsTheMapperOfAnyOtherFailure() {
        let failure = RunnerFailure(code: RunnerFailure.Code.notFound, message: "no element matches", seen: ["Other"])
        let error = UIRunnerErrors.scrollTo(failure, target: "id:list", direction: .down, timeout: .seconds(30))
        #expect(error == UIRunnerErrors.error(failure, target: "id:list", timeout: .seconds(30)))
        #expect(error.code == .elementNotFound && error.message.hasSuffix("id:list"))
    }

    @Test func theReportSaysHowManyDrags() throws {
        let element = UIServiceTests.element
        let words = [0: "already on screen", 1: "after 1 drag", 14: "after 14 drags"]
        for (drags, detail) in words {
            var result = ActionResult(element: element, x: 201, y: 725, ms: 812)
            result.drags = drags
            let session = RunnerSession(device: "iphone", udid: "U", restarted: false)
            let done = ActionDone(result: result, session: session, worktree: "feat", treeAsked: false)
            let report = done.scrolledReport(target: "id:signIn")
            #expect(report.text == "scrolled to button \"Sign In\" id=signIn at 201,725 \(detail)  812ms")
            #expect(report.drags == drags)
        }
        var result = ActionResult(element: element, x: 201, y: 725, ms: 812)
        result.drags = 14
        let session = RunnerSession(device: "iphone", udid: "U", restarted: false)
        let report = ActionDone(result: result, session: session, worktree: "feat", treeAsked: false)
            .scrolledReport(target: "id:signIn")
        let json = try #require(String(data: JSONEncoder().encode(report), encoding: .utf8))
        #expect(json.contains("\"drags\":14"))
    }

    @Test func anElementOnScreenAlreadyTakesNoDrag() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let report = try await rig.service.scrollTo("id:signInButton", ScrollOptions(), options, in: &rig.ctx)
        #expect(report.drags == 0 && report.action == "scrolled to" && report.detail == "already on screen")
        #expect(companion.hidStreams.isEmpty)
    }

    @Test func anInThatMatchesNothingIsNotFoundNamingIt() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            try await rig.service.scrollTo("id:signInButton", ScrollOptions(within: "id:noSuchList"), options,
                                           in: &rig.ctx)
        }
        #expect(error?.code == .elementNotFound && error?.message.hasPrefix("no element matches id:noSuchList") == true)
    }

    /// The target is never ambiguous in a scroll-to, so several matches are the `--in` text's: `label~Row` matches
    /// the sample's `Rows` header and its rows.
    @Test func anAmbiguousInIsNamedWithHowToNameOneList() async throws {
        let rig = try SimulatorUIRig([try ScriptedCompanion()])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            try await rig.service.scrollTo("id:signInButton", ScrollOptions(within: "label~Row"), options, in: &rig.ctx)
        }
        #expect(error?.code == .elementAmbiguous)
        #expect(error?.message == "label~Row matches 4 elements, and --in names one list")
        #expect(error?.next
            == "name the list by an id only it has, e.g. --in id:<list id>; `xcd ui tree` shows the ids")
        #expect(error?.details.count == 4)
    }

    @Test(arguments: [
        ("ref:e3", nil as String?), ("e3", nil), ("@10,20", nil), ("id:row", "ref:e3"), ("id:row", "@10,20"),
    ])
    func aRefOrAPointIsRefusedBeforeTheDriverStarts(_ target: String, _ within: String?) async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            try await rig.service.scrollTo(target, ScrollOptions(within: within), options, in: &rig.ctx)
        }
        #expect(error?.code == .usage)
        #expect(error?.next?.contains("id:") == true && error?.next?.contains("label") == true)
        #expect(companion.calls.isEmpty && rig.made.value.isEmpty)
    }

    @Test func anUnknownDirectionIsAUsageError() async throws {
        let companion = try ScriptedCompanion()
        let rig = try SimulatorUIRig([companion])
        defer { rig.remove() }
        let error = await #expect(throws: XcdError.self) {
            try await rig.service.scrollTo("id:row", ScrollOptions(direction: "sideways"), options, in: &rig.ctx)
        }
        #expect(error?.code == .usage && error?.message == "'sideways' is not a direction")
        #expect(error?.next == "use one of: down, up, right, left")
        #expect(companion.calls.isEmpty && rig.made.value.isEmpty)
    }
}
