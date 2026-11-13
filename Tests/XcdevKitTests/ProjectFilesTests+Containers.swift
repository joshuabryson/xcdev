import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension ProjectFilesTests {
    /// The Suite fixture's Mac app project, copied in as `Sub/Other.xcodeproj`, with a Phone scheme "Main" that
    /// builds it.
    func addOutsideScheme() throws {
        let tools = Fixture.url("ProjectFiles/Suite/Tools/Tools.xcodeproj").path
        try FileManager.default.createDirectory(atPath: root + "/Sub", withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: tools, toPath: root + "/Sub/Other.xcodeproj")
        try write(Self.scheme(building: "D10000000000000000000101", "Mac Tool", container: "Sub/Other.xcodeproj"),
                  to: "Phone.xcodeproj/xcshareddata/xcschemes/Main.xcscheme")
    }

    /// A scheme can name any project, but xcodebuild builds only those the container includes or its projects
    /// reference.
    @Test func aSchemeBuildingAProjectOutsideTheContainerIsNotEnough() async throws {
        defer { cleanUp() }
        try makePhone()
        try addOutsideScheme()
        let outcome = try await ProjectFileReader(runner: fake, developerDir: nil, scratch: scratch)
            .read(.project(root + "/Phone.xcodeproj"))
        #expect(outcome == .unsure("scheme \"Main\" builds Mac Tool in Sub/Other.xcodeproj, "
                                   + "which Phone.xcodeproj doesn't include"))
    }

    @Test func aProjectTheContainerReferencesCanBeBuilt() async throws {
        defer { cleanUp() }
        try makePhone()
        try addOutsideScheme()
        let pbxproj = root + "/Phone.xcodeproj/project.pbxproj"
        let text = try String(contentsOfFile: pbxproj, encoding: .utf8)
        try text.replacingOccurrences(of: "\t\t\t\tA10000000000000000000003 /* Packages */,\n", with: """
                \t\t\t\tA10000000000000000000003 /* Packages */,
                \t\t\t\tA10000000000000000000012 /* Other.xcodeproj */,

                """)
            .replacingOccurrences(of: "\t\tA10000000000000000000101 /* Phone */ = {", with: """
                \t\tA10000000000000000000012 /* Other.xcodeproj */ = {isa = PBXFileReference; \
                lastKnownFileType = "wrapper.pb-project"; path = Sub/Other.xcodeproj; sourceTree = "<group>"; };
                \t\tA10000000000000000000101 /* Phone */ = {
                """)
            .write(toFile: pbxproj, atomically: true, encoding: .utf8)
        let outcome = try await ProjectFileReader(runner: fake, developerDir: nil, scratch: scratch)
            .read(.project(root + "/Phone.xcodeproj"))
        guard case .confident = outcome else { Issue.record("\(outcome)"); return }
        let detected = try await detector().detect(root: root, container: "Phone.xcodeproj")
        #expect(detected.notes.isEmpty && detected.schemes.contains("Main"))
        #expect(detected.platforms == [.iOS, .watchOS, .macOS])
    }

    @Test func aWorkspaceReadsEachMemberProjectAndPackageFolder() async throws {
        defer { cleanUp() }
        try Fixture.copy("ProjectFiles/Suite", to: root)
        try write("", to: "Packages/Feature/Package.swift")
        let feature = """
            {"name": "Feature", "products": [{"name": "Feature", "targets": ["Feature"], \
            "type": {"library": ["automatic"]}}],
             "targets": [{"name": "Feature", "type": "regular", "dependencies": []},
                         {"name": "FeatureTests", "type": "test", "dependencies": [{"target": ["Feature", null]}]}]}
            """
        stubPackages(["Feature": feature])
        let detected = try await detector().detect(root: root, container: "Suite.xcworkspace")
        // Everything builds both apps, so neither gets a scheme of its own; Helper does. So does AppTests: no scheme
        // tests it, it depends on no target, and its project gets no other autocreated scheme to hold it.
        #expect(detected == DetectedProject(
            container: "Suite.xcworkspace", kind: .workspace, schemes: ["AppTests", "Everything", "Feature", "Helper"],
            appSchemes: ["Everything"], testSchemes: ["AppTests", "Everything"],
            platforms: [.iOS, .visionOS, .macOS], deviceFamilies: [1, 2, 7]))
        #expect(xcodebuildCalls.isEmpty)
    }
}
