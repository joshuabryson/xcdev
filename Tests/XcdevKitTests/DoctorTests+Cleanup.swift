import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Folders that earlier runs of xcd left in its cache: `xcd init`'s scratch folders and Swift package caches.
extension DoctorTests {
    @Test func staleInitScratchIsReportedWithItsSizeAndDeletedOnlyByFix() async throws {
        let project = try await setup().project
        defer { project.remove() }
        let now = Date()
        let cache = GlobalPaths(base: project.home).cacheDirectory
        let files = FileManager.default
        func folder(_ name: String, age: TimeInterval) throws -> String {
            let path = cache + "/" + name
            try files.createDirectory(atPath: path + "/.xcdev", withIntermediateDirectories: true)
            try files.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: path)
            return path
        }
        let stale = [
            try folder("init-" + UUID().uuidString, age: 2 * 3600),
            try folder("init-" + UUID().uuidString, age: 26 * 3600),
        ]
        let recent = try folder("init-" + UUID().uuidString, age: 10 * 60)
        let others = [try folder("init-notes", age: 9 * 3600), try folder("packages", age: 9 * 3600)]
        fake.stub(["du", "-sk"]) { inv in
            ProcessOutput(stdout: inv.arguments.dropFirst().map { "614400\t\($0)\n" }.joined())         // 600 MB each
        }
        let service = DoctorService(runner: RoutingRunner(fake: fake), globalPaths: GlobalPaths(base: project.home),
                                    discovery: XcodeDiscovery(runner: fake, applicationsDirectories: []), now: { now })

        let report = await service.run(fix: false, checks: [InitScratchCheck()], from: nil, includeDisk: false)
        let problem = try #require(report.problems.first)
        #expect(report.problems.count == 1 && problem.action == .deleteScratch && !problem.fixed)
        #expect(problem.message == "2 scratch folders of interrupted `xcd init` runs, older than an hour, "
            + "use 1.2GB in \(cache)")
        // Doctor alone changes nothing.
        #expect((stale + [recent] + others).allSatisfy { files.fileExists(atPath: $0) })
        #expect(fake.calls.filter { $0.argv.first == "du" }.map { Set($0.arguments.dropFirst()) } == [Set(stale)])

        let fixed = await service.run(fix: true, checks: [InitScratchCheck()], from: nil, includeDisk: false)
        #expect(fixed.problems.count == 1 && fixed.problems[0].fixed)
        #expect(stale.allSatisfy { !files.fileExists(atPath: $0) })
        #expect(([recent] + others).allSatisfy { files.fileExists(atPath: $0) })
        let again = await service.run(fix: false, checks: [InitScratchCheck()], from: nil, includeDisk: false)
        #expect(again.problems.isEmpty)
    }

    @Test func theScratchFixTriesEveryFolderAndNamesTheOnesItCouldNotDelete() async throws {
        let project = try await setup().project
        defer { project.remove() }
        let now = Date()
        let cache = GlobalPaths(base: project.home).cacheDirectory
        let files = FileManager.default
        var stale: [String] = []
        for _ in 0..<3 {
            let path = cache + "/init-" + UUID().uuidString
            try files.createDirectory(atPath: path + "/.xcdev", withIntermediateDirectories: true)
            files.createFile(atPath: path + "/.xcdev/file", contents: Data())
            try files.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: path)
            stale.append(path)
        }
        let stuck = stale.sorted()[0]                                          // the first one tried
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stuck + "/.xcdev")
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stuck + "/.xcdev") }
        fake.stub(["du", "-sk"], stdout: "")
        let service = DoctorService(runner: RoutingRunner(fake: fake), globalPaths: GlobalPaths(base: project.home),
                                    discovery: XcodeDiscovery(runner: fake, applicationsDirectories: []), now: { now })
        let report = await service.run(fix: true, checks: [InitScratchCheck()], from: nil, includeDisk: false)
        let problem = try #require(report.problems.first)
        #expect(!problem.fixed && problem.fixError?.hasPrefix(
            "could not delete 1 of the scratch folders; delete them by hand: \(stuck): ") == true)
        #expect(stale.filter { files.fileExists(atPath: $0) } == [stuck])
    }

    /// Earlier versions of xcd kept each project's Swift packages for `init` in `<home>/cache/packages/<key>`, locked
    /// by `<key>.lock`. Nothing uses them now, so all of them are reclaimable, except one whose lock an older xcd
    /// holds.
    @Test func packageCachesFromEarlierVersionsAreDeletedOnlyByFix() async throws {
        let project = try await setup().project
        defer { project.remove() }
        let packages = GlobalPaths(base: project.home).cacheDirectory + "/packages"
        let files = FileManager.default
        func cache(_ key: String, root: String? = nil) throws -> String {
            let directory = packages + "/" + key
            try files.createDirectory(atPath: directory + "/SourcePackages/checkouts",
                                      withIntermediateDirectories: true)
            if let root { try root.write(toFile: directory + "/root", atomically: true, encoding: .utf8) }
            files.createFile(atPath: directory + ".lock", contents: Data())
            return directory
        }
        let gone = try cache("Deleted-App-1f2e3d4c5b6a7980", root: project.base + "/Deleted App")
        let live = try cache("Sample-App-0123456789abcdef", root: project.root)
        let unrecorded = try cache("Who-Knows-fedcba9876543210")
        let busy = try cache("Busy-0011223344556677")
        fake.stub(["du", "-sk"]) { inv in
            ProcessOutput(stdout: inv.arguments.dropFirst().map { "1258291\t\($0)\n" }.joined())       // 1.2 GB each
        }
        let release = Counter()
        let holder = Task {
            try await FileLock.withLock(at: busy + ".lock") {
                while release.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        defer { release.increment() }
        while !FileLock.isHeld(at: busy + ".lock") { try await Task.sleep(for: .milliseconds(5)) }

        let report = await doctor(project).run(fix: false, checks: [PackageCacheCheck()], from: nil, includeDisk: false)
        let check = try #require(report.checks.first)
        #expect(check.problems.map(\.subject) == [gone, live, unrecorded].sorted())
        let problem = try #require(check.problems.first { $0.subject == live })
        #expect(problem.action == .deletePackageCache && problem.fix == "delete it")
        #expect(problem.message == "the Swift package cache \(live) (1.2GB) is left over from an earlier version "
                + "of xcd; `xcd init` no longer keeps one")
        #expect(check.inProgress
            == ["the Swift package cache \(busy) is in use by an earlier version's `xcd init`; left alone"])
        // Doctor alone deletes nothing.
        #expect([gone, live, unrecorded, busy].allSatisfy { files.fileExists(atPath: $0 + "/SourcePackages") })

        let fixed = await doctor(project).run(fix: true, checks: [PackageCacheCheck()], from: nil, includeDisk: false)
        #expect(fixed.problems.count == 3 && fixed.problems.allSatisfy(\.fixed))
        #expect([gone, live, unrecorded].allSatisfy {
            !files.fileExists(atPath: $0) && !files.fileExists(atPath: $0 + ".lock")
        })
        #expect(files.fileExists(atPath: busy + "/SourcePackages"))
        // Locked after doctor looked: the fix takes the lock without waiting, and leaves the cache alone.
        let late = DoctorProblem(check: "package-caches", message: "", action: .deletePackageCache, subject: busy)
        let env = await doctor(project).environment(from: nil)
        await #expect(throws: DoctorLeftAlone.self) { try await PackageCacheCheck().fix(late, env) }
        #expect(files.fileExists(atPath: busy + "/SourcePackages"))
        release.increment()
        try await holder.value
    }
}
