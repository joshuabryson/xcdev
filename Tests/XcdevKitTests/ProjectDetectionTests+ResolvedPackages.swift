import Foundation
import Synchronization
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension ProjectDetectionTests {
    /// A folder of Swift packages Xcode resolved for `container`, as DerivedData holds it.
    @discardableResult
    func xcodeResolved(_ container: String, name: String, modified: Date = Date()) throws -> String {
        let folder = derivedData + "/" + name
        try FileManager.default.createDirectory(atPath: folder + "/SourcePackages", withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": container], format: .xml,
                                                      options: 0)
        try info.write(to: URL(fileURLWithPath: folder + "/info.plist"))
        let state = folder + "/SourcePackages/workspace-state.json"
        FileManager.default.createFile(atPath: state, contents: Data("{}".utf8))
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: state)
        return folder + "/SourcePackages"
    }

    func stubXcodebuild() {
        fake.stub(["xcrun", "xcodebuild", "-list"], stdout: Fixture.string("xcodebuild-list-project.json"))
        fake.stub(["xcrun", "xcodebuild", "-showBuildSettings"],
                  stdout: Fixture.string("build-settings-scheme-app.json"))
    }

    /// The project files leave Configured's platform open, so detection asks xcodebuild.
    func makeConfigured() throws -> String {
        try Fixture.copy("ProjectFiles/Configured", to: root)
        return URL(fileURLWithPath: root + "/Configured.xcodeproj").standardizedFileURL.path
    }

    @Test func whenTheFilesAreNotEnoughXcodebuildUsesAClonedCopyOfPackagesXcodeAlreadyResolved() async throws {
        defer { cleanUp() }
        let container = try makeConfigured()
        stubXcodebuild()
        try xcodeResolved("/elsewhere/Configured.xcodeproj", name: "Configured-other")
        try xcodeResolved(container, name: "Configured-older", modified: Date().addingTimeInterval(-3600))
        let newest = try xcodeResolved(container, name: "Configured-newest")
        let lines = Mutex<[String]>([])
        let detected = try await detector(progress: .plain { line in lines.withLock { $0.append(line) } })
            .detect(root: root, container: "Configured.xcodeproj")
        #expect(detected.appSchemes == ["SampleApp"] && detected.platforms == [.iOS])
        #expect(detected.notes == [configuredNote])
        // xcodebuild may write into a package folder it uses, so it gets an APFS clone in the scratch folder.
        let copy = scratch + "/.xcdev/SourcePackages"
        #expect(clones.all == [[newest, copy]])
        #expect(FileManager.default.fileExists(atPath: copy + "/workspace-state.json"))  // the whole tree, in one call
        let xcodebuild = fake.calls.filter { $0.arguments.first == "xcodebuild" }
        #expect(xcodebuild.count == 2)
        for call in xcodebuild {
            let args = call.arguments
            #expect(args[args.firstIndex(of: "-clonedSourcePackagesDirPath")! + 1] == copy)
            #expect(args.contains("-disableAutomaticPackageResolution")
                    && args.contains("-onlyUsePackageVersionsFromResolvedFile"))
        }
        // -list can't take -derivedDataPath, so Xcode's DerivedData location is moved into the scratch folder.
        #expect(xcodebuild[0].arguments.contains("-IDECustomDerivedDataLocation=" + scratch + "/XcodeDerivedData"))
        #expect(lines.withLock { $0 }.first
                == "copying the Swift packages already resolved for Configured.xcodeproj from \(newest)…")
    }

    @Test func theWorktreesOwnResolvedPackagesComeFirst() async throws {
        defer { cleanUp() }
        let container = try makeConfigured()
        stubXcodebuild()
        try xcodeResolved(container, name: "Configured-xcode")
        let own = root + "/.xcdev/SourcePackages"
        try FileManager.default.createDirectory(atPath: own, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: own + "/workspace-state.json", contents: Data("{}".utf8))
        _ = try await detector().detect(root: root, container: "Configured.xcodeproj")
        #expect(clones.all == [[own, scratch + "/.xcdev/SourcePackages"]])
    }

    /// A worktree xcd just created has no packages of its own and no DerivedData yet, but its main checkout may.
    @Test func aNewWorktreeUsesPackagesXcodeResolvedForTheMainCheckout() async throws {
        defer { cleanUp() }
        _ = try makeConfigured()
        stubXcodebuild()
        let main = root + "/../Main Checkout"
        let resolved = try xcodeResolved(main + "/Configured.xcodeproj", name: "Configured-main")
        _ = try await detector().detect(root: root, container: "Configured.xcodeproj", projectRoot: main)
        #expect(clones.all == [[resolved, scratch + "/.xcdev/SourcePackages"]])
    }

    /// clonefile works only within an APFS volume; elsewhere xcodebuild resolves the packages afresh.
    @Test func packagesThatCantBeClonedAreResolvedAfresh() async throws {
        defer { cleanUp() }
        let container = try makeConfigured()
        stubXcodebuild()
        let resolved = try xcodeResolved(container, name: "Configured-xcode")
        let copy = scratch + "/.xcdev/SourcePackages"
        let partialRemoved = Counter()
        // A clone that fails partway can leave part of the tree behind; it is deleted before xcodebuild resolves
        // afresh.
        fake.stub(["xcrun", "xcodebuild", "-list"]) { _ in
            if !FileManager.default.fileExists(atPath: copy + "/checkouts") { partialRemoved.increment() }
            return ProcessOutput(stdout: Fixture.string("xcodebuild-list-project.json"))
        }
        let detected = try await detector(clone: { _, destination in
            try? FileManager.default.createDirectory(atPath: destination + "/checkouts",
                                                     withIntermediateDirectories: true)
            return EXDEV
        }).detect(root: root, container: "Configured.xcodeproj")
        #expect(partialRemoved.value == 1)
        #expect(detected.notes == [
            configuredNote,
            "could not clone the Swift packages already resolved in \(resolved) "
                + "(Cross-device link), so xcodebuild resolved them again",
        ])
        #expect(!fake.calls.contains { $0.arguments.contains("-disableAutomaticPackageResolution") })
    }

    /// xcodebuild -list creates project.xcworkspace/xcshareddata/swiftpm/configuration; xcd removes the empty
    /// folders it caused, and leaves the ones that were there and any with files in them.
    @Test func emptyFoldersXcodebuildCreatesInTheProjectAreRemoved() async throws {
        defer { cleanUp() }
        _ = try makeConfigured()
        stubXcodebuild()
        let workspace = root + "/Configured.xcodeproj/project.xcworkspace"
        fake.stub(["xcrun", "xcodebuild", "-list"]) { _ in
            try FileManager.default.createDirectory(atPath: workspace + "/xcshareddata/swiftpm/configuration",
                                                    withIntermediateDirectories: true)
            return ProcessOutput(stdout: Fixture.string("xcodebuild-list-project.json"))
        }
        _ = try await detector().detect(root: root, container: "Configured.xcodeproj")
        #expect(!FileManager.default.fileExists(atPath: workspace))

        try FileManager.default.createDirectory(atPath: workspace + "/xcshareddata", withIntermediateDirectories: true)
        try "<Workspace/>".write(toFile: workspace + "/contents.xcworkspacedata", atomically: true, encoding: .utf8)
        _ = try await detector().detect(root: root, container: "Configured.xcodeproj")
        #expect(FileManager.default.fileExists(atPath: workspace + "/xcshareddata"))
        #expect(!FileManager.default.fileExists(atPath: workspace + "/xcshareddata/swiftpm"))

        // A folder xcodebuild put a file in (say, Package.resolved) stays.
        fake.stub(["xcrun", "xcodebuild", "-list"]) { _ in
            try FileManager.default.createDirectory(atPath: workspace + "/xcshareddata/swiftpm/configuration",
                                                    withIntermediateDirectories: true)
            try "{}".write(toFile: workspace + "/xcshareddata/swiftpm/Package.resolved", atomically: true,
                           encoding: .utf8)
            return ProcessOutput(stdout: Fixture.string("xcodebuild-list-project.json"))
        }
        _ = try await detector().detect(root: root, container: "Configured.xcodeproj")
        #expect(FileManager.default.fileExists(atPath: workspace + "/xcshareddata/swiftpm/Package.resolved"))
        #expect(!FileManager.default.fileExists(atPath: workspace + "/xcshareddata/swiftpm/configuration"))
    }

    @Test func withNoResolvedPackagesXcodebuildResolvesThemIntoTheScratchFolder() async throws {
        defer { cleanUp() }
        _ = try makeConfigured()
        stubXcodebuild()
        try FileManager.default.createDirectory(atPath: derivedData + "/Unrelated", withIntermediateDirectories: true)
        let lines = Mutex<[String]>([])
        _ = try await detector(progress: .plain { line in lines.withLock { $0.append(line) } })
            .detect(root: root, container: "Configured.xcodeproj")
        #expect(clones.all.isEmpty)
        for call in fake.calls {
            let args = call.arguments
            #expect(args[args.firstIndex(of: "-clonedSourcePackagesDirPath")! + 1]
                    == scratch + "/.xcdev/SourcePackages")
            #expect(!args.contains("-disableAutomaticPackageResolution"))
        }
        #expect(lines.withLock { $0 } == [
            "listing the schemes of Configured.xcodeproj: no resolved Swift packages found for this project; "
                + "resolving them (can take a minute)…",
            "reading the build settings of 1 scheme…",
        ])
    }

    @Test func packagesThatNoLongerMatchAreResolvedAfterAll() async throws {
        defer { cleanUp() }
        let container = try makeConfigured()
        stubXcodebuild()
        let resolved = try xcodeResolved(container, name: "Configured-stale")
        fake.stub(["xcrun", "xcodebuild", "-list"]) { inv in
            guard inv.arguments.contains("-disableAutomaticPackageResolution") else {
                return ProcessOutput(stdout: Fixture.string("xcodebuild-list-project.json"))
            }
            return ProcessOutput(exitCode: 74, stderr: "xcodebuild: error: Could not resolve package dependencies.\n")
        }
        let detected = try await detector().detect(root: root, container: "Configured.xcodeproj")
        #expect(detected.appSchemes == ["SampleApp"])
        #expect(detected.notes.count == 2 && detected.notes[0] == configuredNote)
        #expect(detected.notes[1]
                    .hasPrefix("xcodebuild could not use the Swift packages already resolved in \(resolved) ("))
        let lists = fake.calls.filter { $0.arguments.contains("-list") }
        #expect(lists.count == 2 && !lists[1].arguments.contains("-disableAutomaticPackageResolution"))
    }
}
