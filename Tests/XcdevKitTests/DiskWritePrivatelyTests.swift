import Foundation
import Testing
@testable import XcdevKit

@Suite struct DiskWritePrivatelyTests {
    func folder() throws -> String {
        let path = "/tmp/xcd-wp-\(UUID().uuidString.prefix(8))"
        try Disk.makeFolder(path)
        return path
    }

    @Test func aFileIsWrittenForItsOwnerOnly() throws {
        let root = try folder()
        defer { Disk.remove(root) }
        let file = root + "/record.json"
        try Disk.writePrivately(Data("one".utf8), to: file)
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "one")
    }

    @Test func anExistingFileIsReplacedWholeAndNoTemporaryRemains() throws {
        let root = try folder()
        defer { Disk.remove(root) }
        let file = root + "/record.json"
        try Disk.writePrivately(Data("a long first version".utf8), to: file)
        try Disk.writePrivately(Data("two".utf8), to: file)
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "two")
        #expect(Disk.names(in: root) == ["record.json"])
    }

    @Test func aFailedMoveLeavesNothingBehind() throws {
        let root = try folder()
        defer { Disk.remove(root) }
        try Disk.makeFolder(root + "/record.json")              // a folder cannot be replaced by a file
        #expect(throws: POSIXError.self) { try Disk.writePrivately(Data("x".utf8), to: root + "/record.json") }
        #expect(Disk.names(in: root) == ["record.json"])
    }
}
