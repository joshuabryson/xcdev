import Foundation
import Synchronization
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The scratch folder `init` detects in, and its cleanup.
extension InitServiceTests {
    /// What the first `-showBuildSettings` call saw.
    struct ScratchSeen {
        var claimed = false
        var scratch: String?
        var removed = false
    }

    /// Ctrl-C ends xcd before `init`'s own cleanup runs, so the scratch folder is removed by a cleanup on its
    /// Interrupts, registered only while detection runs.
    @Test func ctrlCDuringDetectionRemovesTheScratchFolder() async throws {
        let interrupts = Interrupts(report: { _ in })
        let (project, service) = try setup(interrupts: interrupts)
        defer { project.remove() }
        let cache = GlobalPaths(base: project.home).cacheDirectory
        let seen = Mutex(ScratchSeen())
        fake.stub(["xcrun", "xcodebuild", "-showBuildSettings"]) { inv in
            let derivedData = inv.arguments[inv.arguments.firstIndex(of: "-derivedDataPath")! + 1]
            let scratch = cache + "/" + derivedData.dropFirst(cache.count + 1).prefix { $0 != "/" }
            // Only the first call (schemes are read concurrently) writes and interrupts; the others touch nothing.
            if seen.withLock({ seen in defer { seen.claimed = true }; return !seen.claimed }) {
                // As xcodebuild would.
                try FileManager.default.createDirectory(atPath: derivedData, withIntermediateDirectories: true)
                _ = interrupts.handle(SIGINT)                                // what Ctrl-C runs, minus the exit
                let removed = !FileManager.default.fileExists(atPath: scratch)
                seen.withLock { $0 = ScratchSeen(claimed: true, scratch: scratch, removed: removed) }
            }
            return ProcessOutput(stdout: Fixture.string("build-settings-scheme-app.json"))
        }
        _ = try? await service.plan(from: project.root)
        let result = seen.withLock { $0 }
        #expect(result.scratch?.hasPrefix(cache + "/init-") == true)
        #expect(result.removed)
    }

    @Test func detectionLeavesNoCleanupRegistered() async throws {
        let ran = Counter()
        let interrupts = Interrupts(report: { _ in })
        let (project, service) = try setup(interrupts: interrupts)
        defer { project.remove() }
        _ = try await service.plan(from: project.root)
        _ = interrupts.addCleanup { ran.increment() }
        #expect(interrupts.handle(SIGINT) == 130)
        #expect(ran.value == 1)                                              // only the one added here
    }

    /// The `-clonedSourcePackagesDirPath` and `-derivedDataPath` of each xcodebuild call so far.
    func xcodebuildPaths() -> (packages: Set<String>, derivedData: Set<String>) {
        func values(_ flag: String) -> Set<String> {
            Set(fake.calls.compactMap { call in
                call.arguments.firstIndex(of: flag).map { call.arguments[$0 + 1] }
            })
        }
        return (values("-clonedSourcePackagesDirPath"), values("-derivedDataPath"))
    }

    @Test func packagesXcodebuildResolvesAreDeletedWithTheScratchFolder() async throws {
        let (project, service) = try setup()
        defer { project.remove() }
        _ = try await service.plan(from: project.root)
        _ = try await service.write(answers: [:], force: false, from: project.root)
        let paths = xcodebuildPaths()
        let cache = GlobalPaths(base: project.home).cacheDirectory
        // One per run.
        #expect(paths.packages.count == 2 && paths.packages.allSatisfy { $0.hasPrefix(cache + "/init-") })
        #expect(paths.derivedData.count == 2 && paths.derivedData.allSatisfy { $0.hasPrefix(cache + "/init-") })
        #expect(leftoverScratch(project).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cache + "/packages"))     // no cache kept between runs
        #expect(!FileManager.default.fileExists(atPath: project.root + "/.xcdev"))
    }

    @Test func staleScratchFoldersAreDeletedWhenInitStarts() async throws {
        let now = Date()
        let (project, service) = try setup(now: { now })
        defer { project.remove() }
        let cache = GlobalPaths(base: project.home).cacheDirectory
        let fileManager = FileManager.default
        func folder(_ name: String, age: TimeInterval) throws -> String {
            let path = cache + "/" + name
            try fileManager.createDirectory(atPath: path + "/.xcdev/DerivedData", withIntermediateDirectories: true)
            try fileManager.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: path)
            return path
        }
        let stale = try folder("init-" + UUID().uuidString, age: 2 * 3600)
        let recent = try folder("init-" + UUID().uuidString, age: 50 * 60)
        let notOurs = try folder("init-backup", age: 5 * 3600)
        let packages = try folder("packages", age: 5 * 3600)
        _ = try await service.plan(from: project.root)
        #expect(!fileManager.fileExists(atPath: stale))
        #expect(fileManager.fileExists(atPath: recent) && fileManager.fileExists(atPath: notOurs)
                && fileManager.fileExists(atPath: packages))

        let again = try folder("init-" + UUID().uuidString, age: 3 * 3600)
        _ = try await service.write(answers: [:], force: false, from: project.root)
        #expect(!fileManager.fileExists(atPath: again))
    }

    @Test func theScratchFolderIsDeletedWhenDetectionFails() async throws {
        let (project, service) = try setup()
        defer { project.remove() }
        fake.stub(["xcrun", "xcodebuild", "-list"]) { inv in
            try Self.writeState(inv)
            return ProcessOutput(exitCode: 74, stdout: "", stderr: "xcodebuild: error: The project is damaged.\n")
        }
        await #expect(throws: XcdError.self) { try await service.plan(from: project.root) }
        #expect(fake.commandLines.contains { $0.contains("-list") })
        #expect(leftoverScratch(project).isEmpty)
    }
}
