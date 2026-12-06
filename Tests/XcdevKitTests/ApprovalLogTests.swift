import Foundation
import Testing
@testable import XcdevKit

@Suite struct ApprovalLogTests {
    private let first = Date(timeIntervalSince1970: 1_800_000_000)
    private let second = Date(timeIntervalSince1970: 1_800_000_100)
    private let third = Date(timeIntervalSince1970: 1_800_000_200)

    private func hex(_ character: Character) -> String { String(repeating: character, count: 64) }

    private func scratch() throws -> String {
        let root = NSTemporaryDirectory() + "approvallog-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        return root
    }

    private func entry(_ character: Character, _ state: LockEntry.State = .approved,
                       name: String = "checkout") -> LockEntry {
        LockEntry(fingerprint: hex(character), state: state, kind: .journey, name: name)
    }

    @Test func theFileIsNamedForTheProject() throws {
        let home = try scratch()
        let log = ApprovalLog.at(globalPaths: GlobalPaths(base: home), projectRoot: "/p")
        let again = ApprovalLog.at(globalPaths: GlobalPaths(base: home), projectRoot: "/p")
        let other = ApprovalLog.at(globalPaths: GlobalPaths(base: home), projectRoot: "/q")
        let name = (log.file as NSString).lastPathComponent
        #expect((log.file as NSString).deletingLastPathComponent == home + "/approvals")
        #expect(name.hasSuffix(".jsonl"))
        let stem = String(name.dropLast(".jsonl".count))
        #expect(stem.count == 16 && stem.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(log.file == again.file)
        #expect(log.file != other.file)
        #expect(log.project == "/p")
    }

    @Test func appendedEntriesMatch() async throws {
        let home = try scratch()
        let log = ApprovalLog.at(globalPaths: GlobalPaths(base: home), projectRoot: "/p")
        #expect(log.records().isEmpty)
        try await log.append([entry("a"), entry("b", .unreviewed, name: "other")], now: first)
        let records = log.records()
        #expect(records.count == 2)
        #expect(log.matches(entry("a"), in: records))
        #expect(log.matches(entry("b", .unreviewed, name: "other"), in: records))
        #expect(!log.matches(entry("c"), in: records))
        #expect(records.allSatisfy { $0.project == "/p" && $0.when == first })
    }

    @Test func aMatchIsAnyRecordNotOnlyTheNewest() async throws {
        let home = try scratch()
        let log = ApprovalLog.at(globalPaths: GlobalPaths(base: home), projectRoot: "/p")
        let onMain = LockEntry(fingerprint: hex("a"), state: .approved, kind: .journey, name: "checkout")
        let onBranch = LockEntry(fingerprint: hex("b"), state: .approved, kind: .journey, name: "checkout")
        try await log.append([onMain], now: first)
        try await log.append([onBranch], now: second)
        let records = log.records()
        #expect(log.matches(onMain, in: records) && log.matches(onBranch, in: records))
        #expect(!log.matches(LockEntry(fingerprint: hex("a"), state: .unreviewed, kind: .journey, name: "checkout"),
                             in: records))
    }

    @Test func aDeletionCountsOnlyWhileItIsNewest() async throws {
        let home = try scratch()
        let log = ApprovalLog.at(globalPaths: GlobalPaths(base: home), projectRoot: "/p")
        #expect(!log.deletionApproved(kind: .journey, name: "checkout", in: log.records()))
        try await log.append([entry("a")], now: first)
        try await log.appendDeletion(kind: .journey, name: "checkout", now: second)
        var records = log.records()
        #expect(log.deletionApproved(kind: .journey, name: "checkout", in: records))
        #expect(!log.deletionApproved(kind: .path, name: "checkout", in: records))
        #expect(records.last?.fingerprint == nil && records.last?.state == .deleted)
        let line = try String(contentsOfFile: log.file, encoding: .utf8)
            .split(separator: "\n").last.map(String.init) ?? ""
        #expect(line.contains("\"fingerprint\":null"))
        try await log.append([entry("b")], now: third)
        records = log.records()
        #expect(!log.deletionApproved(kind: .journey, name: "checkout", in: records))
    }

    @Test func twoWritersAtOnceKeepEveryLine() async throws {
        let home = try scratch()
        let log = ApprovalLog.at(globalPaths: GlobalPaths(base: home), projectRoot: "/p")
        let when = first
        let writes = (0..<20).map { entry("a", name: "j\($0)") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for write in writes {
                group.addTask { try await log.append([write], now: when) }
            }
            try await group.waitForAll()
        }
        #expect(log.records().count == 20)
    }

    @Test func aBrokenLineIsSkipped() async throws {
        let home = try scratch()
        let log = ApprovalLog.at(globalPaths: GlobalPaths(base: home), projectRoot: "/p")
        try await log.append([entry("a")], now: first)
        let handle = try #require(FileHandle(forWritingAtPath: log.file))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n\n{\"kind\":\"journey\"}\n".utf8))
        try handle.close()
        try await log.append([entry("b")], now: second)
        #expect(log.records().count == 2)
    }
}
