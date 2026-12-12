import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

private let enabled = ProcessInfo.processInfo.environment["XCD_INTEGRATION"] == "1"

/// Xcode's approval of package macros, with real xcodebuild: a Swift package built for the Mac, so no simulator is
/// involved. It takes a macro package by a `file://` URL at a tag, as it would take one from a server. swift-syntax
/// comes from SwiftPM's cache, or from GitHub the first time.
@Suite(.enabled(if: enabled, "set XCD_INTEGRATION=1 to run (needs Xcode, and swift-syntax or the network)"),
       .serialized)
struct MacroApprovalIntegrationTests {
    static let macroPackage = """
    // swift-tools-version: 6.0
    import CompilerPluginSupport
    import PackageDescription

    let package = Package(
        name: "ProbeMacro",
        platforms: [.macOS(.v14)],
        products: [.library(name: "ProbeMacro", targets: ["ProbeMacro"])],
        dependencies: [.package(url: "https://github.com/swiftlang/swift-syntax.git", "604.0.0"..<"605.0.0")],
        targets: [
            .macro(name: "ProbeMacroPlugin", dependencies: [
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
            ]),
            .target(name: "ProbeMacro", dependencies: ["ProbeMacroPlugin"]),
        ]
    )

    """

    static let plugin = """
    import SwiftCompilerPlugin
    import SwiftSyntax
    import SwiftSyntaxMacros

    public struct SevenMacro: ExpressionMacro {
        public static func expansion(of node: some FreestandingMacroExpansionSyntax,
                                     in context: some MacroExpansionContext) -> ExprSyntax { "7" }
    }

    @main struct ProbePlugin: CompilerPlugin {
        let providingMacros: [Macro.Type] = [SevenMacro.self]
    }

    """

    static func consumer(macros: String) -> String {
        """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "ProbeApp",
            platforms: [.macOS(.v14)],
            dependencies: [.package(url: "\(URL(fileURLWithPath: macros).absoluteString)", exact: "0.1.0")],
            targets: [.executableTarget(name: "ProbeApp",
                                        dependencies: [.product(name: "ProbeMacro", package: "ProbeMacro")])]
        )

        """
    }

    @Test func aMacroNobodyApprovedAsksForTheUserAndTheKeyBuildsIt() async throws {
        let config = "version: 1\nproject: Package.swift\n"
        let project = try TempProject.make(config: config, name: "Macros \(UUID().uuidString.prefix(6))")
        defer { project.remove() }
        let macros = project.base + "/ProbeMacro"
        try project.write(Self.macroPackage, to: "Package.swift", in: macros)
        try project.write(Self.plugin, to: "Sources/ProbeMacroPlugin/Plugin.swift", in: macros)
        try project.write("@freestanding(expression) public macro seven() -> Int = "
                          + "#externalMacro(module: \"ProbeMacroPlugin\", type: \"SevenMacro\")\n",
                          to: "Sources/ProbeMacro/ProbeMacro.swift", in: macros)
        try TempProject.git(["init", "-q", "-b", "main"], in: macros)
        try TempProject.git(["add", "."], in: macros)
        try TempProject.git(["-c", "user.name=xcd", "-c", "user.email=xcd@example.com", "commit", "-q", "-m", "Macro"],
                            in: macros)
        try TempProject.git(["tag", "0.1.0"], in: macros)
        try project.write(Self.consumer(macros: macros), to: "Package.swift")
        try project.write("import ProbeMacro\n\nprint(#seven)\n", to: "Sources/ProbeApp/main.swift")
        try project.commit("Consumer")
        let svc = Services(runner: SystemProcessRunner(), globalPaths: GlobalPaths(base: project.home),
                           currentDirectory: project.root, environment: [:])

        var ctx = try await svc.open(worktree: nil)
        let refused = try await svc.builds.build(BuildOptions(), in: &ctx)
        #expect(!refused.succeeded)
        #expect(refused.errors.contains { $0.needsMacroApproval }, "\(refused.text)")
        #expect(refused.failure?.next?.hasPrefix("ask the user to enable the macro in Xcode") == true)

        try project.write("build: { skipMacroValidation: true }\n", to: ".xcdev.local.yml")
        var skipping = try await svc.open(worktree: nil)
        let built = try await svc.builds.build(BuildOptions(), in: &skipping)
        #expect(built.succeeded, "\(built.text)")
    }
}
