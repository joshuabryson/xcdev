import Foundation
import Testing
@testable import XcdevKit

@Suite struct JourneyLockTests {
    private static let header =
        "# Written by xcd. Never edit it: changes need the user's approval (xcd journey approve)."

    private func hex(_ character: Character) -> String { String(repeating: character, count: 64) }

    private func entry(_ kind: LockEntry.Kind, _ name: String, _ character: Character,
                       _ state: LockEntry.State = .approved) -> LockEntry {
        LockEntry(fingerprint: hex(character), state: state, kind: kind, name: name)
    }

    private func scratch() throws -> String {
        let root = NSTemporaryDirectory() + "journeylock-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        return root
    }

    @Test func writesTheExactFormatSorted() {
        var lock = JourneyLock(entries: [])
        lock[.hook, "post-launch"] = entry(.hook, "post-launch", "5")
        lock[.route, "r"] = entry(.route, "r", "4")
        lock[.preset, "p"] = entry(.preset, "p", "3")
        lock[.journey, "x"] = entry(.journey, "x", "2", .unreviewed)
        lock[.path, "b/c"] = entry(.path, "b/c", "1")
        lock[.path, "a"] = entry(.path, "a", "0")
        let expected = [
            Self.header,
            "\(hex("0"))  approved    path a",
            "\(hex("1"))  approved    path b/c",
            "\(hex("2"))  unreviewed  journey x",
            "\(hex("3"))  approved    preset p",
            "\(hex("4"))  approved    route r",
            "\(hex("5"))  approved    hook post-launch",
        ].joined(separator: "\n") + "\n"
        #expect(lock.text == expected)
    }

    @Test func readsWhatItWrites() {
        var lock = JourneyLock(entries: [])
        lock[.journey, "x"] = entry(.journey, "x", "2", .unreviewed)
        lock[.path, "a/b"] = entry(.path, "a/b", "1")
        lock[.hook, "post-launch"] = entry(.hook, "post-launch", "5")
        #expect(JourneyLock.parse(lock.text) == lock)
        #expect(JourneyLock.parse(lock.text).unreadable.isEmpty)
    }

    @Test func readsTabsAndRunsOfSpaces() {
        let text = "\(Self.header)\n\(hex("a"))\tapproved \t  path one\n\(hex("b")) unreviewed\t\tjourney two\n"
        let lock = JourneyLock.parse(text)
        #expect(lock.unreadable.isEmpty)
        #expect(lock.entries.map(\.key) == ["path:one", "journey:two"])
        #expect(lock.entries.map(\.state) == [.approved, .unreviewed])
    }

    @Test func conflictMarkersAndForeignLinesAreUnreadable() {
        let text = """
        # Written by xcd. Never edit it: changes need the user's approval (xcd journey approve).
        <<<<<<< HEAD
        \(String(repeating: "a", count: 64))  unreviewed  journey one
        =======
        \(String(repeating: "b", count: 64))  unreviewed  journey two
        >>>>>>> feature
        \(String(repeating: "c", count: 63))  approved    path short
        \(String(repeating: "d", count: 64))  approved    path one
        \(String(repeating: "e", count: 64))  approved    path one
        """
        let lock = JourneyLock.parse(text)
        #expect(lock.unreadable == [2, 4, 6, 7, 9])
        #expect(lock.entries.map(\.key) == ["journey:one", "journey:two", "path:one"])
        #expect(lock.entries.last?.fingerprint == String(repeating: "d", count: 64))
    }

    /// A line that is not UTF-8 is never a line xcd writes, even when its bad bytes sit in a name a lossy decoding
    /// would keep: it is unreadable, and every other line is read.
    @Test func aLineThatIsNotUTF8IsUnreadableAndTheOthersAreRead() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(atPath: root) }
        var data = Data("\(Self.header)\n\(hex("a"))  approved    path one\n\(hex("b"))  approved    preset se".utf8)
        data += Data([0xFF, 0xFE]) + Data("ed\n\(hex("c"))  unreviewed  journey two\n".utf8)
        try FileManager.default.createDirectory(atPath: root + "/xcdev", withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: root + "/" + JourneyLock.file))
        let lock = try JourneyLock.load(worktreeRoot: root)
        #expect(lock.unreadable == [3])
        #expect(lock.entries.map(\.key) == ["path:one", "journey:two"])
    }

    @Test func aMissingFileIsEmptyAndAnEmptyLockRemovesIt() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(try JourneyLock.load(worktreeRoot: root) == JourneyLock(entries: []))
        var lock = JourneyLock(entries: [])
        lock[.path, "a"] = entry(.path, "a", "0")
        try lock.save(worktreeRoot: root)
        let file = root + "/" + JourneyLock.file
        #expect(FileManager.default.fileExists(atPath: file))
        #expect(try JourneyLock.load(worktreeRoot: root) == lock)
        try JourneyLock(entries: []).save(worktreeRoot: root)
        #expect(!FileManager.default.fileExists(atPath: file))
        try JourneyLock(entries: []).save(worktreeRoot: root)
    }

    @Test func settingNilRemovesAnEntry() {
        var lock = JourneyLock(entries: [entry(.path, "a", "0")])
        lock[.path, "a"] = nil
        #expect(lock.entries.isEmpty)
    }
}
