import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Edges found with the real tools (each has a unit test with stand-in formatters too).
extension FormatIntegrationTests {
    /// Puts `contents` at `path` in `main` (and on `work`), then checks `work` out with nothing changed.
    func commitToMain(_ contents: Data, at path: String, _ project: TempProject) throws {
        try write(contents, at: path, project)
        try project.commit("Add \(path)")
        try project.git("branch", "-f", "main", "HEAD")
    }

    func write(_ contents: Data, at path: String, _ project: TempProject) throws {
        try contents.write(to: URL(fileURLWithPath: project.root + "/" + path))
    }

    func bytes(_ path: String, _ project: TempProject) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: project.root + "/" + path))
    }

    /// SwiftFormat, given a range that reaches a last line with no newline, leaves out the text's last token
    /// (`let c =3`). xcd hands it a newline and takes it off again.
    @Test(arguments: FormatterKind.allCases)
    func aChangedLastLineWithNoNewlineIsFormattedAndStaysWithoutOne(_ kind: FormatterKind) async throws {
        let project = try project(kind)
        defer { project.remove() }
        let path = "Sources/App/Tail.swift"
        try commitToMain(Data("let a = 1\nlet   b = 2\nlet   c=3".utf8), at: path, project)
        try write(Data("let a = 1\nlet   b = 2\nlet   d=3".utf8), at: path, project)
        let report = try await format(FormatOptions(), project)
        #expect(report.failure == nil && report.failed.isEmpty, "\(report.text)")
        #expect(try bytes(path, project) == Data("let a = 1\nlet   b = 2\nlet d = 3".utf8))
        #expect(lines(report) == [path + " 3"])
    }

    /// SwiftFormat, given a range that starts on `else {`, joins it to the `}` on the line above, outside its range.
    /// xcd takes the join: the line above keeps what it held, the range higher up is still formatted on its own line,
    /// and a line the change did not touch stays unformatted.
    @Test func aChangeThatStartsOnElseIsJoinedToTheBraceAboveBySwiftFormat() async throws {
        let project = try project(.swiftFormat)
        defer { project.remove() }
        let path = "Sources/App/Branch.swift"
        let base = "func f(a: Bool) {\n    let x = 1\n    if a {\n        g()\n    }\n}\n\n"
            + "func g() {}\nfunc h() {}\nfunc k(){}\n"
        try commitToMain(Data(base.utf8), at: path, project)
        let edited = base.replacingOccurrences(of: "let x = 1", with: "let y=1")
            .replacingOccurrences(of: "    }\n}\n", with: "    }\n    else {\n        h( )\n    }\n}\n")
        try write(Data(edited.utf8), at: path, project)
        let report = try await format(FormatOptions(), project)
        #expect(report.failure == nil && report.failed.isEmpty, "\(report.text)")
        #expect(try read(path, project)
                == "func f(a: Bool) {\n    let y = 1\n    if a {\n        g()\n    } else {\n        h()\n    }\n}\n\n"
                    + "func g() {}\nfunc h() {}\nfunc k(){}\n")
        #expect(lines(report) == [path + " 2,5-6"])
    }

    /// SwiftFormat, given a range that starts on a comma under a line that ends in a comment, puts the comma inside
    /// the comment, and the call no longer compiles. xcd refuses the file; `--files`
    /// formats it whole, which SwiftFormat gets right.
    @Test func aLeadingCommaUnderACommentIsRefusedBySwiftFormatAndFormattedWithFiles() async throws {
        let project = try project(.swiftFormat)
        defer { project.remove() }
        let path = "Sources/App/Call.swift"
        try commitToMain(Data("let v = f(\n    a: 1 // one\n)\n".utf8), at: path, project)
        let edited = "let v = f(\n    a: 1 // one\n    , b: 2\n)\n"
        try write(Data(edited.utf8), at: path, project)
        let report = try await format(FormatOptions(), project)
        #expect(report.failure?.code == .formatFailed && report.failed.map(\.file) == [path] && report.changed.isEmpty,
                "\(report.text)")
        #expect(report.failed.first?.message.contains("swiftformat changed a line above line 3") == true)
        #expect(report.failed.first?.message.contains("xcd format --files") == true)
        #expect(try bytes(path, project) == Data(edited.utf8))

        let whole = try await format(FormatOptions(files: true), project)
        #expect(whole.failure == nil, "\(whole.text)")
        #expect(try read(path, project) == "let v = f(\n    a: 1, // one\n    b: 2\n)\n")
    }

    /// A `format.path` that names a script which prints a line of its own and then runs the real swift-format. The
    /// answer for a file's changed lines has that line in front of the file's first line: xcd writes none of it.
    @Test func aFormatPathScriptThatPrintsALineOfItsOwnChangesNoFileHandedOverByLines() async throws {
        let project = try project(.appleSwiftFormat)
        defer { project.remove() }
        try project.write("#!/bin/sh\necho formatting\nexec xcrun swift-format \"$@\"\n", to: "tools/chatty-format")
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: project.root + "/tools/chatty-format")
        try project.write("version: 1\nproject: Package.swift\nformat:\n  tool: swift-format\n"
                              + "  path: tools/chatty-format\n", to: ".xcdev.yml")
        try project.write(Self.changed, to: "Sources/App/Login.swift")
        let report = try await format(FormatOptions(), project)
        #expect(report.failure?.code == .formatFailed && report.changed.isEmpty, "\(report.text)")
        #expect(report.failed.map(\.message) == [
            "Sources/App/Login.swift: the formatter changed lines other than lines 2, 5, 9, "
                + "which it was given, so the file was left as it was",
        ])
        #expect(try read("Sources/App/Login.swift", project) == Self.changed)
    }

    /// A file that starts with a byte order mark, and the line of it that the change touches.
    struct Marked: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let path: String
        let body: String
        let line: Int

        static let all = [
            Marked(testDescription: "between lines as the formatter leaves them", path: "Sources/App/Marked.swift",
                   body: "struct Marked {\n    let a: Int\n    let b:Int\n    let c: Int\n}\n", line: 3),
            Marked(testDescription: "under accents and an emoji, between lines the formatter would change",
                   path: "Sources/App/Noël.swift",
                   body: "// Été à Noël 🙂\nstruct Noël {\n    let é:Int\n    let b:Int\n    let c:Int\n}\n", line: 4),
        ]
    }

    /// Apple's swift-format prints a file without its byte order mark, and a `String` drops it: xcd keeps it.
    /// swift-format is given the changed line as offsets, which count bytes: the accented letters and the emoji above
    /// it take more than one each, and the mark is not counted.
    @Test(arguments: FormatterKind.allCases, Marked.all)
    func aFileThatStartsWithAByteOrderMarkKeepsItAndIsFormattedOnItsChangedLine(_ kind: FormatterKind,
                                                                                _ marked: Marked) async throws {
        let project = try project(kind)
        defer { project.remove() }
        let mark = Data([0xEF, 0xBB, 0xBF])
        try commitToMain(mark + Data(marked.body.utf8), at: marked.path, project)
        try write(mark + Data(marked.body.replacingOccurrences(of: "let b:Int", with: "let d:Int").utf8),
                  at: marked.path, project)
        let report = try await format(FormatOptions(), project)
        #expect(report.failure == nil && report.failed.isEmpty, "\(report.text)")
        #expect(try bytes(marked.path, project)
                == mark + Data(marked.body.replacingOccurrences(of: "let b:Int", with: "let d: Int").utf8))
        #expect(lines(report) == ["\(marked.path) \(marked.line)"])
    }
}
