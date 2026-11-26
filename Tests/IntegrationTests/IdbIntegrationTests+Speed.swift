import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Spec §1's speed bars: whole-command times on a settled screen with the companion running, and the first command on
/// a fresh companion (§16 item 6).
extension IdbIntegrationTests {
    /// One row of §1's table: the command, and the bar its median must be under, in milliseconds.
    struct SpeedRow {
        let name: String
        let command: [String]
        let bar: Double
    }

    /// What the first run on a fresh companion and the ten after it took, whole command and the engine's own part. A
    /// run that failed is left out of the times and kept in `failed`.
    struct SpeedTimes {
        var first: Double?
        var runs: [Double] = []
        var engine: [Double] = []
        var failed: [XcdRun] = []
    }

    /// The first command on a booted, settled clone with no companion, in milliseconds (§1).
    static let firstCommandBar = 3000.0
    /// Past the settle rule's 1 s window after a gesture, so every timed command reads a settled screen once.
    static let settled = Duration.milliseconds(1200)

    /// Each command of §1's table on the Sample tab: once on a fresh companion, then ten times. Prints one
    /// `MEASURED <name>: median <ms> ms over 10 (first on a fresh companion: <ms> ms)` line per command for the
    /// execution record, whatever happens to the other rows: a run that fails is left out of the times, counted on the
    /// line, and fails the test with its output. The taps are checked to have landed.
    @Test(.timeLimit(.minutes(30))) func theSpeedBars() async throws {
        try await withApp { project in
            let start = try await tree(project)
            let udid = start.run.udid
            let gear = try #require(start.tree.element(id: "gearButton"), "no gear in: \(start.tree.names)")
            let ref = try #require(gear.ref, "the gear has no ref: \(RunnerTreeComparison.describe(gear))")
            let rows = [
                SpeedRow(name: "ui tap @x,y", command: ["ui", "tap", "@\(gear.frame.midX),\(gear.frame.midY)"],
                         bar: 250),
                SpeedRow(name: "ui tap \(ref) (a ref from the last tree)", command: ["ui", "tap", ref], bar: 250),
                SpeedRow(name: "ui tap id:gearButton", command: ["ui", "tap", "id:gearButton"], bar: 450),
                SpeedRow(name: "ui tap label:Sign In", command: ["ui", "tap", "label:Sign In"], bar: 450),
                SpeedRow(name: "ui tree", command: ["ui", "tree"], bar: 300),
            ]
            var times: [SpeedTimes] = []
            for row in rows {
                let timed = try await time(row, udid: udid, project)
                report(row, timed)
                times.append(timed)
            }
            // Ruling T15-D: a point tap makes only the tap's call, its app's process known from the ref file; a ref tap
            // whose element is still there makes a front read, a point read, and the tap's call.
            measured("T15-D: point tap median \(medianText(times[0].runs)), ref tap (element still there) median "
                + "\(medianText(times[1].runs))")
            measured("xcd --version (process start alone): median \(medianText(try await versionTimes()))")
            // Every tap by point, ref, and id that succeeded landed on the gear.
            let landed = times.prefix(3).map { ($0.first == nil ? 0 : 1) + $0.runs.count }.reduce(0, +)
            try await expectCount(landed, project)
            let welcome = try await xcd(["ui", "wait", "id:welcome", "--timeout", "2s"], project)
            #expect(welcome.ok, "the label taps on Sign In did not land: \(welcome.said)")
        }
    }

    /// Prints a row's two `MEASURED` lines, then checks its bars and that none of its runs failed.
    func report(_ row: SpeedRow, _ times: SpeedTimes) {
        let first = times.first.map { "\(number($0)) ms" } ?? "failed"
        let failed = times.failed.isEmpty ? "" : ", \(times.failed.count) of 11 runs failed"
        measured("\(row.name): median \(medianText(times.runs)) over \(times.runs.count) (first on a fresh companion: "
            + "\(first)\(failed))")
        let all = times.runs.map(number)
        // A tree reports no `ms` of its own.
        let engine = times.engine.isEmpty ? "" : "; the engine's own part, median \(medianText(times.engine)) (the "
            + "rest is the process, the worktree, and the companion's connection)"
        measured("\(row.name): all \(all) ms\(engine)")
        if let failure = times.failed.first {
            Issue.record("\(row.name): \(times.failed.count) of 11 runs failed; the first: \(failure.said)")
        }
        if !times.runs.isEmpty {
            let middle = median(times.runs)
            let said = "\(row.name): median \(number(middle)) ms over \(times.runs.count), the bar \(number(row.bar)) "
                + "ms; all \(all)"
            #expect(middle < row.bar, "\(said)")
        }
        if let first = times.first {
            let fresh = "\(row.name) on a fresh companion took \(number(first)) ms, the bar "
                + "\(number(Self.firstCommandBar)) ms"
            #expect(first < Self.firstCommandBar, "\(fresh)")
        }
    }

    /// The median of `values` in milliseconds, or "none" when every run failed.
    func medianText(_ values: [Double]) -> String {
        values.isEmpty ? "none" : "\(number(median(values))) ms"
    }

    /// `row` once right after the clone's companion was stopped, so the command starts a new one, then ten times on
    /// it; each 1.2 s after the last gesture. The milliseconds of each whole command that succeeded, the engine's `ms`
    /// of each action, and the runs that failed. Throws only when the test is cancelled or xcd cannot be started.
    func time(_ row: SpeedRow, udid: String, _ project: TempProject) async throws -> SpeedTimes {
        // Stops only the companion: the saved refs stay, so a ref tap is a first ref tap on a fresh companion.
        _ = await companions(project).stop(udid: udid)
        var times = SpeedTimes()
        for attempt in 0...10 {
            try await Task.sleep(for: Self.settled)
            let run = try await xcd(row.command, project)
            guard run.ok else {
                times.failed.append(run)
                continue
            }
            if attempt == 0 {
                times.first = run.milliseconds
                #expect(liveCompanion(udid, project) != nil, "\(row.name) left no companion running for \(udid)")
                continue
            }
            times.runs.append(run.milliseconds)
            if let report = try? run.report() { times.engine.append(Double(report.ms)) }
        }
        return times
    }

    /// Five runs of `xcd --version`, which starts the process and does nothing else, in milliseconds.
    func versionTimes() async throws -> [Double] {
        var times: [Double] = []
        for _ in 1...5 {
            let started = ContinuousClock.now
            _ = try await runner.run(Invocation(xcdPath, ["--version"]))
            times.append(DurationText.seconds(ContinuousClock.now - started) * 1000)
        }
        return times
    }
}
