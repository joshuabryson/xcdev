import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RouteServiceTests {
    @Test func aPresetRestartsTheAppEvenWhenItIsRunning() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [500])
        let report = try await service().open(.route(name: "welcome", values: [:]), OpenOptions(), in: &ctx)
        #expect(steps == ["launch", "spawn", "openurl"])
        #expect(call("launch")?.arguments.last == "-reset"
                && call("launch")?.environment["SIMCTL_CHILD_MODE"] == "fresh")
        #expect(report.app?.state == .restarted && report.app?.pid == 4242 && report.preset == "fresh")
        #expect(report.text.contains("\npreset: fresh\n"))
    }

    @Test func thePresetFlagReplacesTheRoutesPresetAndRestartsForAnyLink() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [500])
        let svc = service()
        let welcome = try await svc.open(.route(name: "welcome", values: [:]), OpenOptions(preset: "other"), in: &ctx)
        #expect(call("launch")?.arguments.last == "-other" && call("launch")?.environment["SIMCTL_CHILD_MODE"] == nil)
        #expect(welcome.preset == "other" && welcome.app?.state == .restarted)
        let direct = try await svc.open(.url("sampleapp://x"), OpenOptions(preset: "fresh"), in: &ctx)
        #expect(call("launch")?.arguments.last == "-reset" && direct.app?.state == .restarted && direct.route == nil)
        let unknown = await #expect(throws: XcdError.self) {
            _ = try await svc.open(item(), OpenOptions(preset: "nope"), in: &ctx)
        }
        #expect(unknown?.code == .usage && unknown?.next == "use one of: fresh, other")
    }

    @Test func aLaunchRouteStartsTheAppWithThePresetsArgumentsThenItsOwn() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx, pids: [500])
        let svc = service()
        let report = try await svc.open(.route(name: "start", values: ["step": "3"]), OpenOptions(cold: true), in: &ctx)
        #expect(steps == ["launch"])                                        // no link, and --cold changes nothing
        #expect(Array(try #require(call("launch")).arguments.suffix(3)) == ["-reset", "-startRoute", "onboarding/3"])
        #expect(call("launch")?.environment["SIMCTL_CHILD_MODE"] == "fresh"
                && call("launch")?.environment["SIMCTL_CHILD_STEP"] == "3")
        #expect(report.app?.state == .restarted && report.kind == .launch && report.url == nil)
        #expect(report.linkSent == nil)                                     // a launch route has no link
        #expect(report.arguments == ["-reset", "-startRoute", "onboarding/3"]
                && report.environment == ["MODE": "fresh", "STEP": "3"])
        // --preset replaces the route's preset; the route's own arguments and environment still apply.
        _ = try await svc.open(.route(name: "start", values: [:]), OpenOptions(preset: "other"), in: &ctx)
        #expect(Array(try #require(call("launch")).arguments.suffix(3)) == ["-other", "-startRoute", "onboarding/1"])
        #expect(call("launch")?.environment["SIMCTL_CHILD_MODE"] == nil
                && call("launch")?.environment["SIMCTL_CHILD_STEP"] == "1")
    }

    @Test func aStartedAppThatWasNotRunningIsStartedNotRestarted() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        #expect(try await service().open(.route(name: "start", values: [:]), OpenOptions(), in: &ctx).app?.state
                == .started)
    }

    /// A launch route that dies in its window shows what the app printed, since xcd captured it.
    @Test func aLaunchRouteThatExitsShowsTheAppsLastWords() async throws {
        defer { worktree.remove() }
        var ctx = try context()
        try setUp(ctx)
        let report = try await service(FakeProbe(runningChecks: 0))
            .open(.route(name: "start", values: [:]), OpenOptions(), in: &ctx)
        #expect(report.failure?.code == .appCrashed && report.appOutput == ["SampleApp launched"])
        #expect(report.failure?.message == "the app was started with the route's arguments, and the app exited "
                + "0.0s later without a crash report")
    }
}
