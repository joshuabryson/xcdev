import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

@Suite struct ResultsCheckTests {
    let fake = FakeProcessRunner()
    let now = Date()
    var old: Date { now.addingTimeInterval(-8 * 86_400) }
    var lately: Date { now.addingTimeInterval(-2 * 86_400) }

    func service(_ project: TempProject) -> DoctorService {
        DoctorService(runner: RoutingRunner(fake: fake), globalPaths: GlobalPaths(base: project.home),
                      discovery: XcodeDiscovery(runner: fake, applicationsDirectories: []), now: { [now] in now })
    }

    @Test func oldResultsAreReportedAndPruneDeletesThem() async throws {
        let (project, ctx) = try await fake.doctorProject()
        defer { project.remove() }
        try Artifacts.make(Artifacts.names(25, "test.xcresult"), in: ctx.paths.results, changed: old)
        try Artifacts.make(Artifacts.names(22, "test.log"), in: ctx.paths.logs, changed: old)
        try Artifacts.make(Artifacts.names(23, "build.log"), in: ctx.paths.logs, changed: lately)   // not counted
        let doctor = service(project)

        let report = await doctor.run(fix: false, checks: [ResultsCheck()], from: nil, includeDisk: false)
        let problem = try #require(report.problems.first { $0.check == "results" })
        #expect(problem.message == "Sample App/main keeps 7 results and logs over a week old beyond the newest 20 "
            + "of each kind")
        #expect(problem.action == .deleteOldResults && problem.subject == ctx.paths.root)

        let fixed = await doctor.run(fix: true, checks: DoctorService.pruneChecks, from: project.root,
                                     includeDisk: false)
        let results = fixed.problems.filter { $0.check == "results" }
        #expect(results.count == 1 && results.allSatisfy(\.fixed))
        #expect(Artifacts.listed(ctx.paths.results, "test.xcresult").count == 20)
        #expect(Artifacts.listed(ctx.paths.logs, "test.log").count == 20)
        #expect(Artifacts.listed(ctx.paths.logs, "build.log").count == 20)                       // deleted too
        #expect(await doctor.run(fix: false, checks: [ResultsCheck()], from: nil, includeDisk: false).problems.isEmpty)
    }

    @Test func twentyOfEachKindIsNoProblem() async throws {
        let (project, ctx) = try await fake.doctorProject()
        defer { project.remove() }
        try Artifacts.make(Artifacts.names(20, "test.xcresult"), in: ctx.paths.results, changed: old)
        try Artifacts.make(Artifacts.names(20, "build.log") + Artifacts.names(20, "test.log"), in: ctx.paths.logs,
                           changed: old)

        let report = await service(project).run(fix: false, checks: [ResultsCheck()], from: nil, includeDisk: false)
        #expect(report.checks.map(\.id) == ["results"])
        #expect(report.problems.isEmpty)
    }

    /// A burst of runs leaves more than 20 for a while; each later run trims them, so doctor waits a week.
    @Test func aSurplusUnderAWeekOldIsNoProblem() async throws {
        let (project, ctx) = try await fake.doctorProject()
        defer { project.remove() }
        try Artifacts.make(Artifacts.names(25, "test.xcresult"), in: ctx.paths.results, changed: lately)

        let report = await service(project).run(fix: false, checks: [ResultsCheck()], from: nil, includeDisk: false)
        #expect(report.problems.isEmpty)
    }

    @Test func aFixThatCannotDeleteSaysSo() async throws {
        let (project, ctx) = try await fake.doctorProject()
        defer { project.remove() }
        try Artifacts.make(Artifacts.names(21, "test.log"), in: ctx.paths.logs, changed: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ctx.paths.logs)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ctx.paths.logs) }

        let fixed = await service(project).run(fix: true, checks: [ResultsCheck()], from: project.root,
                                               includeDisk: false)
        let problem = try #require(fixed.problems.first { $0.check == "results" })
        #expect(!problem.fixed)
        #expect(problem.fixError?.hasPrefix("1 could not be deleted, such as ") == true)
        #expect(problem.fixError?.hasSuffix("; check that folder's permissions, then run `xcd prune` again") == true)
        // A run that makes a new log there carries on.
        #expect(ctx.paths.newArtifact(in: ctx.paths.logs, kind: "test", ext: "log", now: now).hasSuffix("-test.log"))
    }
}
