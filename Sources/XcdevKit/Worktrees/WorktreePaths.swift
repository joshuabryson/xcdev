import Foundation

public struct GlobalPaths: Sendable, Equatable {
    public let base: String
    /// The user's own settings file, merged under every project's `.xcdev.yml`. Only `live` without `XCDEV_HOME`
    /// names the real `~/.config/xcdev/config.yml`; any other base keeps it at `<base>/config.yml`, so no test
    /// reads it.
    public let userSettingsFile: String

    public init(base: String, userSettingsFile: String? = nil) {
        self.base = base
        self.userSettingsFile = userSettingsFile ?? base + "/config.yml"
    }

    /// `XCDEV_HOME` overrides the default `~/Library/Application Support/xcdev` and `~/.config/xcdev/config.yml`
    /// (used by tests).
    public static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> GlobalPaths {
        if let custom = environment["XCDEV_HOME"], !custom.isEmpty { return GlobalPaths(base: custom) }
        return GlobalPaths(base: NSHomeDirectory() + "/Library/Application Support/xcdev",
                           userSettingsFile: NSHomeDirectory() + "/.config/xcdev/config.yml")
    }

    public var registryFile: String { base + "/registry.json" }
    public var cacheDirectory: String { base + "/cache" }
    public var locksDirectory: String { base + "/locks" }
    /// One folder per simulator clone with a booted session: its lease, lock, and watchdog record.
    public var devicesDirectory: String { base + "/devices" }
}

public struct WorktreePaths: Sendable, Equatable {
    public let root: String

    public init(root: String) { self.root = root }

    public var stateDirectory: String { root + "/.xcdev" }
    public var stateFile: String { stateDirectory + "/worktree.json" }
    public var derivedData: String { stateDirectory + "/DerivedData" }
    public var sourcePackages: String { stateDirectory + "/SourcePackages" }
    /// Where the packages are copied to before they are moved to `sourcePackages`.
    public var partialSourcePackages: String { sourcePackages + ".partial" }
    public var logs: String { stateDirectory + "/logs" }
    public var results: String { stateDirectory + "/results" }
    /// The re-signed copies of Mac apps that `isolation: suffix` launches, one `<App>.app` each.
    public var macCopies: String { stateDirectory + "/mac" }

    public var appStateFile: String { stateDirectory + "/app.json" }

    /// `<directory>/<yyyyMMdd-HHmmss>-<kind>.<ext>`, suffixed `-2`, `-3`, … if taken. Creates `directory`. In `logs`
    /// and `results`, first deletes older ones of the same kind beyond what `ArtifactRetention` keeps.
    public func newArtifact(in directory: String, kind: String, ext: String, now: Date) -> String {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stem = directory + "/" + formatter.string(from: now) + "-" + kind
        var candidate = stem + "." + ext
        var number = 2
        while fileManager.fileExists(atPath: candidate) {
            candidate = "\(stem)-\(number).\(ext)"
            number += 1
        }
        if directory == logs || directory == results {
            ArtifactRetention(paths: self).trim(before: candidate, in: directory, now: now)
        }
        return candidate
    }
}
