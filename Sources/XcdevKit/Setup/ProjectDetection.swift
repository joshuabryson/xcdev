import Foundation

/// A platform an app (or package) supports. The case order is the preference for the default device.
public enum AppPlatform: String, Codable, Sendable, CaseIterable, Comparable {
    case iOS, visionOS, tvOS, watchOS, macOS

    public static func < (lhs: AppPlatform, rhs: AppPlatform) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// From an SDK name in SUPPORTED_PLATFORMS ("iphonesimulator", "watchos", "macosx", …).
    public init?(sdk: String) {
        switch sdk {
        case "iphoneos", "iphonesimulator": self = .iOS
        case "xros", "xrsimulator": self = .visionOS
        case "appletvos", "appletvsimulator": self = .tvOS
        case "watchos", "watchsimulator": self = .watchOS
        case "macosx": self = .macOS
        default: return nil
        }
    }

    /// From `platformName` in `swift package dump-package` ("ios", "macos", …).
    public init?(packagePlatform: String) {
        switch packagePlatform {
        case "ios": self = .iOS
        case "visionos": self = .visionOS
        case "tvos": self = .tvOS
        case "watchos": self = .watchOS
        case "macos": self = .macOS
        default: return nil
        }
    }
}

/// One target from `xcodebuild -showBuildSettings -json`.
public struct AppTarget: Codable, Sendable, Equatable {
    public let name: String
    public let isApp: Bool
    public let platforms: [AppPlatform]
    /// TARGETED_DEVICE_FAMILY: 1 iPhone, 2 iPad, 3 Apple TV, 4 Apple Watch, 7 Apple Vision.
    public let deviceFamilies: [Int]

    /// Targets in output order, each once (a test host can be listed twice). Empty when unreadable.
    public static func parse(_ data: Data) -> [AppTarget] {
        struct Entry: Decodable { let target: String; let buildSettings: [String: String] }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard seen.insert(entry.target).inserted else { return nil }
            let settings = entry.buildSettings
            let isApp = (settings["PRODUCT_TYPE"] ?? "").hasPrefix("com.apple.product-type.application")
            let sdks = (settings["SUPPORTED_PLATFORMS"] ?? "").split(separator: " ")
            var platforms = Set(sdks.compactMap { AppPlatform(sdk: String($0)) }).sorted()
            if settings["IS_MACCATALYST"] == "YES" || settings["SUPPORTS_MACCATALYST"] == "YES" {
                platforms = Catalyst.asIOS(platforms)
            }
            let families = (settings["TARGETED_DEVICE_FAMILY"] ?? "").split(separator: ",")
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 != Catalyst.deviceFamily }
            return AppTarget(name: entry.target, isApp: isApp, platforms: platforms, deviceFamilies: families)
        }
    }
}

/// The name and declared platforms from `swift package dump-package`.
public struct PackageManifest: Sendable, Equatable {
    public let name: String
    /// Empty when the package declares no platforms (it then builds for every platform, including the Mac).
    public let platforms: [AppPlatform]

    public static func parse(_ data: Data) throws -> PackageManifest {
        struct Platform: Decodable { let platformName: String }
        struct Raw: Decodable { let name: String; let platforms: [Platform]? }
        do {
            let raw = try JSONDecoder().decode(Raw.self, from: data)
            let platforms = Set((raw.platforms ?? []).compactMap { AppPlatform(packagePlatform: $0.platformName) })
            return PackageManifest(name: raw.name, platforms: platforms.sorted())
        } catch {
            throw XcdError(.subprocessFailed, "could not read `swift package dump-package` output",
                           next: "run `swift package dump-package` in the package folder to check Package.swift",
                           details: ["\(error)"])
        }
    }
}

/// What `xcd init` found in a project.
public struct DetectedProject: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case workspace, project, package }

    /// Relative to the project root, as written to `project:`.
    public var container: String
    public var kind: Kind
    public var schemes: [String]
    /// Schemes that build an app (for a package: its schemes), best first.
    public var appSchemes: [String]
    /// Candidate test schemes, best first.
    public var testSchemes: [String]
    /// Sorted by preference for the default device. Empty for a package that declares no platforms.
    public var platforms: [AppPlatform]
    /// TARGETED_DEVICE_FAMILY values of the iOS targets (1 iPhone, 2 iPad).
    public var deviceFamilies: [Int]
    /// What detection could not see, each naming the scheme and why (a failed `-showBuildSettings`, schemes past the
    /// cap).
    public var notes: [String] = []
}

/// Finds the project container, its schemes, and its platforms, cheapest way first:
/// 1. the project files (`ProjectFileReader`), when they say enough: no xcodebuild at all;
/// 2. xcodebuild, with an APFS clone of Swift packages already resolved for this project (by this worktree's builds,
///    or by Xcode in its DerivedData) and package resolution turned off, so nothing is fetched;
/// 3. xcodebuild resolving the packages afresh into the scratch folder (a minute or more for a big package graph).
/// Nothing is written inside the project or Xcode's DerivedData: xcodebuild and SwiftPM keep their state in `scratch`.
public struct ProjectDetector: Sendable {
    public let runner: any ProcessRunning
    public let developerDir: String?
    /// For xcodebuild's DerivedData, package checkouts, and SwiftPM's build folders. The caller deletes it.
    public let scratch: String
    /// Where Xcode keeps DerivedData, searched for packages it already resolved for the project.
    public let xcodeDerivedData: String
    /// Reports the steps that can take a while: reading packages' manifests, listing schemes, reading build settings.
    public let progress: Activity
    /// Schemes whose build settings are read; the rest are ignored (workspaces with Pods have dozens).
    public static let maxSchemes = 12
    /// How long `xcodebuild -list` may take. Without resolved packages it resolves them first, which on a cold cache
    /// means cloning them all (about 45s for Firebase on a fast network), so it gets far more than the usual 2 minutes.
    public static let listTimeout: Duration = .seconds(600)
    /// Xcode's default DerivedData folder.
    public static let defaultXcodeDerivedData = NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData"
    /// Keep xcodebuild from fetching: use only the packages, at the versions, already resolved.
    static let noResolution = ["-disableAutomaticPackageResolution", "-onlyUsePackageVersionsFromResolvedFile"]
    static let skippedFolders: Set<String> = ["build", "DerivedData", "Pods", "Carthage", "node_modules"]

    /// Clones a folder tree: 0, or why not (an errno). Tests replace it.
    let cloneTree: @Sendable (_ source: String, _ destination: String) -> Int32

    public init(runner: any ProcessRunning, developerDir: String?, scratch: String,
                xcodeDerivedData: String = ProjectDetector.defaultXcodeDerivedData, progress: Activity = .silent,
                cloneTree: @escaping @Sendable (String, String) -> Int32 = ProjectDetector.cloneTree) {
        self.runner = runner
        self.developerDir = developerDir
        self.scratch = scratch
        self.xcodeDerivedData = xcodeDerivedData
        self.progress = progress
        self.cloneTree = cloneTree
    }

    /// `clonefile(2)` on the whole tree at once: 0, or the errno.
    public static func cloneTree(_ source: String, _ destination: String) -> Int32 {
        clonefile(source, destination, 0) == 0 ? 0 : errno
    }

    /// The best containers in `root` or its direct subfolders, relative to `root`: the shallowest ones, preferring
    /// .xcworkspace over .xcodeproj over Package.swift. More than one means the user must choose. Best first.
    public static func containers(in root: String) -> [String] {
        let folder = URL(fileURLWithPath: root).lastPathComponent
        let found = containersFound(in: root, relative: "", depth: 0)
        guard let best = found.min(by: { ($0.depth, $0.rank) < ($1.depth, $1.rank) }) else { return [] }
        func matchesFolder(_ path: String) -> Bool {
            URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent == folder
        }
        return found.filter { $0.depth == best.depth && $0.rank == best.rank }.map(\.path)
            .sorted { (matchesFolder($0) ? 0 : 1, $0) < (matchesFolder($1) ? 0 : 1, $1) }
    }

    /// A container `containers(in:)` found: how deep it is below the root, and its kind's rank (0 .xcworkspace,
    /// 1 .xcodeproj, 2 Package.swift).
    private struct FoundContainer { let path: String; let depth: Int; let rank: Int }

    /// The containers in `directory`, which is `relative` to the root, in the order they are listed. At the root
    /// (`depth` 0) it also looks in each subfolder but the `skippedFolders`.
    private static func containersFound(in directory: String, relative: String, depth: Int) -> [FoundContainer] {
        let fileManager = FileManager.default
        var found: [FoundContainer] = []
        for entry in ((try? fileManager.contentsOfDirectory(atPath: directory)) ?? []) where !entry.hasPrefix(".") {
            let path = relative.isEmpty ? entry : relative + "/" + entry
            if entry.hasSuffix(".xcworkspace") {
                found.append(FoundContainer(path: path, depth: depth, rank: 0))
            } else if entry.hasSuffix(".xcodeproj") {
                found.append(FoundContainer(path: path, depth: depth, rank: 1))
            } else if entry == "Package.swift" {
                found.append(FoundContainer(path: path, depth: depth, rank: 2))
            } else if depth == 0, !skippedFolders.contains(entry) {
                var isDirectory: ObjCBool = false
                let full = directory + "/" + entry
                if fileManager.fileExists(atPath: full, isDirectory: &isDirectory), isDirectory.boolValue {
                    found += containersFound(in: full, relative: path, depth: 1)
                }
            }
        }
        return found
    }

    public func detect(root: String, container: String, projectRoot: String? = nil) async throws -> DetectedProject {
        let config = XcdevConfig(version: 1, project: container)
        let resolved = try ProjectContainer.resolve(config: config, worktreeRoot: root)
        if case .package(let directory) = resolved {
            return try await detectPackage(container: container, directory: directory)
        }
        let names = [
            URL(fileURLWithPath: container).deletingPathExtension().lastPathComponent,
            URL(fileURLWithPath: root).lastPathComponent,
        ]
        let reader = ProjectFileReader(runner: runner, developerDir: developerDir, scratch: scratch, progress: progress)
        switch try await reader.read(resolved) {
        case .confident(let schemes):
            return Self.assemble(container: container, schemes: schemes.map(\.name), read: schemes, names: names)
        case .unsure(let reason):
            var detected = try await detectWithXcodebuild(resolved, root: root, container: container, names: names,
                                                          projectRoot: projectRoot)
            detected.notes.insert(reason + "; asked xcodebuild", at: 0)
            return detected
        }
    }

    /// The detected project from each read scheme's targets, with no notes. `read` are the schemes whose targets are
    /// known, in any order; `names` are the container's and the folder's names.
    static func assemble(container: String, schemes: [String], read: [ProjectFileReader.Scheme],
                         names: [String]) -> DetectedProject {
        // A scheme's own app is the first app it lists (a watch app's scheme lists the watch app, then its companion).
        // Watch apps' schemes are offered only when no other scheme builds an app: they can't run on a phone.
        func watchScheme(_ scheme: ProjectFileReader.Scheme) -> Bool {
            scheme.targets.first(where: \.isApp)?.platforms == [.watchOS]
        }
        let withApps = read.filter { $0.targets.contains(where: \.isApp) }
        let phoneOrMac = withApps.filter { !watchScheme($0) }
        // Named like the container or the folder first, as in `readOrder`, then alphabetically.
        func rank(_ scheme: String) -> Int { names.contains(scheme) ? 0 : 1 }
        let appSchemes = (phoneOrMac.isEmpty ? withApps : phoneOrMac).map(\.name)
            .sorted { (rank($0), $0) < (rank($1), $1) }
        let all = read.flatMap(\.targets)
        let source = all.contains(where: \.isApp) ? all.filter(\.isApp) : all
        let platforms = Set(source.flatMap(\.platforms)).sorted()
        let families = Set(source.filter { $0.platforms.contains(.iOS) }.flatMap(\.deviceFamilies)).sorted()
        let kind: DetectedProject.Kind = container.hasSuffix(".xcworkspace") ? .workspace : .project
        return DetectedProject(container: container, kind: kind, schemes: schemes, appSchemes: appSchemes,
                               testSchemes: testSchemes(schemes, app: appSchemes.first),
                               platforms: platforms, deviceFamilies: families)
    }

    /// The order in which schemes' build settings are read, so the app's scheme is inside the cap: schemes named like
    /// the container or the folder, then the rest in xcodebuild's order, then the ones that can't be the app
    /// (tests, CocoaPods' umbrella "Pods-…" schemes).
    static func readOrder(_ schemes: [String], names: [String]) -> [String] {
        func rank(_ scheme: String) -> Int {
            if names.contains(scheme) { return 0 }
            return scheme.hasSuffix("Tests") || scheme.hasPrefix("Pods-") ? 2 : 1
        }
        return schemes.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    /// A package is read from its manifest alone: `dump-package` fetches none of its dependencies (xcodebuild would).
    func detectPackage(container: String, directory: String) async throws -> DetectedProject {
        let dump = ProjectFileReader.dumpPackage(in: directory, scratchPath: scratch + "/swiftpm",
                                                 developerDir: developerDir)
        let next = "run `swift package dump-package` in the package folder to check Package.swift"
        let out = try await progress.step("reading Package.swift with `swift package dump-package`…",
                                          done: "read Package.swift") {
            try await runner.runChecked(dump, next: next)
        }
        let manifest = try PackageManifest.parse(out.stdout)
        let schemes = try PackageLayout.parse(out.stdout).schemes(as: .root)
            .sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }
        // A package with several products also gets a "<name>-Package" scheme that builds and tests everything.
        let all = manifest.name + "-Package"
        let ranked = schemes.sorted { ($0 == all ? 0 : 1, $0) < ($1 == all ? 0 : 1, $1) }
        return DetectedProject(container: container, kind: .package, schemes: schemes, appSchemes: ranked,
                               testSchemes: ranked, platforms: manifest.platforms, deviceFamilies: [])
    }

    /// Schemes named like tests ("<app>Tests" first, UI tests last), then the app scheme, whose test action
    /// usually runs the unit tests.
    static func testSchemes(_ schemes: [String], app: String?) -> [String] {
        func rank(_ scheme: String) -> Int {
            if let app, scheme == app + "Tests" { return 0 }
            return scheme.hasSuffix("UITests") ? 2 : 1
        }
        var result = schemes.filter { $0.hasSuffix("Tests") }.sorted { (rank($0), $0) < (rank($1), $1) }
        if let app, !result.contains(app) { result.append(app) }
        return result
    }
}
