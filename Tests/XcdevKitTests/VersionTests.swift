import Foundation
import Testing
@testable import XcdevKit

@Test func versionIsSemantic() {
    #expect(XcdevVersion.current.split(separator: ".").count == 3)
}

@Suite struct VersionLineTests {
    private let utc = TimeZone(identifier: "UTC")!

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xcd-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A file named `xcd` in a new folder, last changed at 2026-12-19 16:20 UTC. The test removes `folder` after.
    private func executable(in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent("xcd")
        try Data().write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1797697200)], ofItemAtPath: file.path)
        return file
    }

    @Test func theLineShowsTheExecutablesModificationDate() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try executable(in: folder)
        #expect(XcdevVersion.line(executable: file.path, timeZone: utc)
            == "\(XcdevVersion.current) (built 2026-12-19 16:20 +0000)")
    }

    @Test func aLinkShowsTheDateOfTheFileItPointsTo() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try executable(in: folder)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(XcdevVersion.line(executable: link.path, timeZone: utc)
            == "\(XcdevVersion.current) (built 2026-12-19 16:20 +0000)")
    }

    @Test func withoutAReadableFileTheLineIsTheVersionAlone() {
        #expect(XcdevVersion.line(executable: nil) == XcdevVersion.current)
        #expect(XcdevVersion.line(executable: "/nonexistent/xcd") == XcdevVersion.current)
    }
}
