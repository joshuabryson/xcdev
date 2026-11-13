import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// How each formatter is run: its arguments and path, side by side with others, on a copy of the text, with what it
/// warns of; and the files it is not given.
extension FormatServiceTests {
    @Test func theProjectsArgumentsAndPathReachTheFormatter() async throws {
        let config = FormatProject.swiftFormat
            + "  args: [\"--config\", \"ci/.swiftformat\"]\n  path: tools/swiftformat\n"
        let project = try FormatProject(config)
        defer { project.project.remove() }
        try project.change()
        try project.project.write("#!/bin/sh\n", to: "tools/swiftformat")
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: project.root + "/tools/swiftformat")
        let ctx = try await project.context()
        _ = try await project.service(formatters, path: "/nowhere")
            .format(FormatOptions(paths: ["Sources/App/A.swift"]), in: ctx)
        let call = try #require(project.fake.calls.first { $0.argv.first == "swiftformat" })
        #expect(call.executable == project.root + "/tools/swiftformat")
        #expect(call.arguments == [
            "stdin", "--stdin-path", project.root + "/Sources/App/A.swift", "--line-range", "7,7",
            "--cache", "ignore", "--quiet", "--config", "ci/.swiftformat",
        ])
        #expect(call.workingDirectory == project.root)
    }

    /// Each file is a process of its own, and several run side by side, never more than the limit. The stand-in's
    /// first runs wait until three are under way: with one at a time they would wait in vain.
    @Test func formattersRunSideBySideUpToTheLimit() async throws {
        let project = try FormatProject()
        defer { project.project.remove() }
        for number in 1...12 { try project.project.write("let n = \(number)   \n", to: "Sources/App/N\(number).swift") }
        let ctx = try await project.context()
        let formatters = FakeFormatters(together: 3)
        var service = project.service(formatters)
        service.atOnce = 3
        let report = try await service.format(FormatOptions(), in: ctx)
        #expect(report.changed.count == 12 && formatters.runs.count == 12)
        #expect(formatters.mostAtOnce == 3)
        // In the files' order, whichever finished first.
        #expect(report.changed.map(\.file) == report.changed.map(\.file).sorted())
        #expect(FormatService.mostAtOnce == 8 && project.service(formatters).atOnce == 8)
    }

    @Test func aFileTheChangeOnlyRenamedIsNotFormatted() async throws {
        let project = try FormatProject()
        defer { project.project.remove() }
        try project.project.git("mv", "Sources/App/A.swift", "Sources/App/Renamed.swift")
        let ctx = try await project.context()
        let report = try await project.service(formatters).format(FormatOptions(), in: ctx)
        #expect(report.files == 1 && report.changed.isEmpty && formatters.runs.isEmpty)
        #expect(report.text == "format: nothing to reformat  tool=swiftformat  files=1  base=main  0.0s")
        #expect(try project.read("Sources/App/Renamed.swift") == FormatProject.base)
        // Renamed and edited: the edited line is measured against the old path.
        let changedText = FormatProject.base.replacingOccurrences(of: "    let b = 2\n", with: "    let b = 20  \n")
        try project.project.write(changedText, to: "Sources/App/Renamed.swift")
        let edited = try await project.service(formatters).format(FormatOptions(), in: ctx)
        #expect(edited.changed == [FormatReport.Changed(file: "Sources/App/Renamed.swift", lines: [LineRange(3, 3)])])
    }

    /// SwiftFormat reads the text from a copy outside the worktree. No copy and no folder is left when the command
    /// ends.
    @Test func theCopiesForStandardInputAreOutsideTheWorktreeAndGoneAfterwards() async throws {
        let project = try FormatProject()
        defer { project.project.remove() }
        try project.change()
        let ctx = try await project.context()
        _ = try await project.service(formatters).format(FormatOptions(), in: ctx)
        let inputs = formatters.runs.compactMap(\.inputFile)
        #expect(inputs.count == 2 && inputs.allSatisfy { !Paths.canonical($0).hasPrefix(project.root + "/") })
        let folders = Set(inputs.map { ($0 as NSString).deletingLastPathComponent })
        #expect(folders.count == 1
                && folders.allSatisfy { ($0 as NSString).lastPathComponent.hasPrefix("xcd-format-") })
        #expect(folders.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
    }

    @Test func whatTheFormatterWarnsOfIsANoteSaidOnce() async throws {
        let project = try FormatProject(FormatProject.appleSwiftFormat)
        defer { project.project.remove() }
        try project.change()
        let ctx = try await project.context()
        let noisy = FakeFormatters(
            stderr: "<unknown>: warning: Configuration contains an unrecognized rule: NoSuchRule\n")
        let report = try await project.service(noisy).format(FormatOptions(), in: ctx)
        #expect(report.notes
                == ["swift-format: <unknown>: warning: Configuration contains an unrecognized rule: NoSuchRule"])
        #expect(report.failure == nil && report.text.contains("\nlog: "))
    }

    /// Given lines of such a file, both formatters damage the lines around them. It is listed, and `--files` formats
    /// it.
    @Test func aChangedFileWithWindowsLineEndingsIsFormattedWholeOrNotAtAll() async throws {
        let project = try FormatProject()
        defer { project.project.remove() }
        let windows = FormatProject.base.replacingOccurrences(of: "\n", with: "\r\n")
        try project.project.write(windows, to: "Sources/App/W.swift")
        try project.project.commit("A file with Windows line endings")
        try project.project.git("branch", "-f", "main", "HEAD")
        try project.project.write(windows.replacingOccurrences(of: "let d = 4\r\n", with: "let d = 40  \r\n"),
                                  to: "Sources/App/W.swift")
        let ctx = try await project.context()
        let byLines = try await project.service(formatters).format(FormatOptions(), in: ctx)
        #expect(byLines.failure?.code == .formatFailed && byLines.failed.map(\.file) == ["Sources/App/W.swift"])
        #expect(byLines.failed.first?.message.hasPrefix("Sources/App/W.swift: has Windows line endings (CRLF)") == true)
        #expect(formatters.runs.isEmpty)
        let whole = try await project.service(formatters).format(FormatOptions(files: true), in: ctx)
        #expect(whole.failure == nil && whole.changed.map(\.file) == ["Sources/App/W.swift"])
    }
}
