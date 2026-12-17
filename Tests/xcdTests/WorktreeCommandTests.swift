import Testing
@testable import xcd

/// `xcd wt list` measures folder sizes only when `--sizes` is given: `du` can take minutes on large build folders.
@Suite struct WorktreeCommandTests {
    func list(_ words: [String]) async throws -> WorktreeCommand.List {
        try #require(try await Xcd.asyncParseAsRoot(["wt", "list"] + words) as? WorktreeCommand.List)
    }

    @Test func listMeasuresSizesOnlyWithTheFlag() async throws {
        #expect(try await !list([]).sizes)
        #expect(try await !list(["--all", "--json"]).sizes)
        #expect(try await list(["--sizes"]).sizes)
    }
}
