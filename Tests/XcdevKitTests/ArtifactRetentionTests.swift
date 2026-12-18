import Foundation
import Testing
@testable import XcdevKit

@Suite struct ArtifactRetentionTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xcd-retention \(UUID().uuidString)").path
    var paths: WorktreePaths { WorktreePaths(root: dir) }
    var retention: ArtifactRetention { ArtifactRetention(paths: paths) }
    let now = Date()

    func names(_ count: Int, _ group: String) -> [String] {
        Artifacts.names(count, group)
    }

    func make(_ names: [String], in folder: String, age: TimeInterval) throws {
        try Artifacts.make(names, in: folder, changed: now.addingTimeInterval(-age))
    }

    func listed(_ folder: String, _ group: String) -> [String] {
        Artifacts.listed(folder, group)
    }

    @Test func sameSecondNamesJoinTheirKindInOrder() throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(ArtifactRetention.group(of: "20261217-155305-test-2.log") == "test.log")
        #expect(ArtifactRetention.group(of: "20261217-155305-test.xcresult") == "test.xcresult")
        #expect(ArtifactRetention.group(of: "20261019-170316-hook-pre-build.log") == "hook-pre-build.log")
        #expect(ArtifactRetention.group(of: "20261020-152524-watchdog-iphone.log") == "watchdog-iphone.log")
        #expect(ArtifactRetention.group(of: "ui-runner-iphone.log") == nil)
        #expect(ArtifactRetention.group(of: "notes.txt") == nil)
        // The same-second number is a number: -30 is newer than -2, though it sorts before it as text.
        #expect(ArtifactRetention.parse("20261217-155305-test-30.log")?.number == 30)
        #expect(ArtifactRetention.parse("20261217-155305-test.log")?.number == 1)
        // Twenty seconds, plus a same-second twin of the oldest, which is newer than it: the plain one is the excess.
        try make(names(20, "test.log") + ["20261201-000000-test-2.log"], in: paths.logs, age: 7200)
        #expect(retention.excess(now: now) == [paths.logs + "/20261201-000000-test.log"])
    }

    @Test func aNewArtifactTrimsItsKindToTheNewest19() throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let tests = names(21, "test.log")
        try make(tests, in: paths.logs, age: 7200)
        try make(names(21, "build.log"), in: paths.logs, age: 7200)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"

        let made = paths.newArtifact(in: paths.logs, kind: "test", ext: "log", now: now)
        #expect(made == paths.logs + "/" + formatter.string(from: now) + "-test.log")
        #expect(listed(paths.logs, "test.log") == Array(tests.dropFirst(2)))
        #expect(listed(paths.logs, "build.log").count == 21)
    }

    @Test func eachNewArtifactDeletesAtMostThree() throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let bundles = names(30, "test.xcresult")
        try make(bundles, in: paths.results, age: 7200)

        _ = paths.newArtifact(in: paths.results, kind: "test", ext: "xcresult", now: now)
        #expect(listed(paths.results, "test.xcresult") == Array(bundles.dropFirst(3)))
    }

    @Test func theLaunchedAppsLogAndRecentFilesStay() throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let logs = names(25, "app.log")
        try make(logs, in: paths.logs, age: 7200)
        try make([logs[1]], in: paths.logs, age: 600)                          // still being written, say
        let launch = LaunchRecord(target: "iphone", bundleId: "b", processName: "A", pid: 1,
                                  appLog: paths.logs + "/" + logs[0], launchedAt: now)
        try AppStateStore.save(AppState(lastLaunch: launch), paths)
        try make(["ui-runner-iphone.log", "notes.txt"], in: paths.logs, age: 7200)

        #expect(retention.excess(now: now) == logs[2..<5].map { paths.logs + "/" + $0 })
        #expect(retention.trimAll(now: now).isEmpty)
        #expect(listed(paths.logs, "app.log") == [logs[0], logs[1]] + logs[5...])
        #expect(FileManager.default.fileExists(atPath: paths.logs + "/ui-runner-iphone.log"))
        #expect(FileManager.default.fileExists(atPath: paths.logs + "/notes.txt"))
    }

    /// The per-run trim keeps what doctor keeps, even when the root is spelled with a trailing slash, which a path
    /// worked out again from the new artifact's would lose.
    @Test func aNewArtifactKeepsTheLaunchedAppsLogAndRecentFiles() throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let slashed = WorktreePaths(root: dir + "/")
        let logs = names(25, "app.log")
        try make(logs, in: slashed.logs, age: 7200)
        try make([logs[1]], in: slashed.logs, age: 600)                        // still being written, say
        let launch = LaunchRecord(target: "iphone", bundleId: "b", processName: "A", pid: 1,
                                  appLog: slashed.logs + "/" + logs[0], launchedAt: now)
        try AppStateStore.save(AppState(lastLaunch: launch), slashed)

        _ = slashed.newArtifact(in: slashed.logs, kind: "app", ext: "log", now: now)
        // Beyond the newest 19 are logs[0...5]; the two kept ones are skipped, and three of the rest go.
        #expect(listed(paths.logs, "app.log") == [logs[0], logs[1]] + logs[5...])
    }

    @Test func mediaCapturesAreNeverTrimmed() throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let media = dir + "/media"
        let shots = names(25, "screenshot.png")
        try make(shots, in: media, age: 7200)

        _ = WorktreePaths(root: media).newArtifact(in: media, kind: "screenshot", ext: "png", now: now)
        #expect(listed(media, "screenshot.png") == shots)
    }
}

/// Results and logs named as `WorktreePaths.newArtifact` names them, made with a chosen modification date.
enum Artifacts {
    /// `count` names of one group, a second apart, oldest first: `20261201-000000-test.log`, ….
    static func names(_ count: Int, _ group: String) -> [String] {
        (0..<count).map { String(format: "20261201-%06d-", $0) + group }
    }

    /// Makes each name in `folder`, last changed at `changed`. A bundle is a folder holding one file.
    static func make(_ names: [String], in folder: String, changed: Date) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for name in names {
            let path = folder + "/" + name
            if name.hasSuffix(".xcresult") {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: path + "/Info.plist", contents: Data())
            } else {
                FileManager.default.createFile(atPath: path, contents: Data())
            }
            try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: path)
        }
    }

    /// The names in `folder` that end in `-<group>`, in order.
    static func listed(_ folder: String, _ group: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix("-" + group) }
            .sorted()
    }
}
