public struct XcdevConfig: Codable, Sendable, Equatable {
    public var version: Int
    public var project: String
    public var xcode: String?
    public var schemes: Schemes?
    public var defaultDevice: String?
    public var devices: [String: DeviceSpec]?
    public var presets: [String: LaunchPreset]?
    public var worktrees: WorktreeSettings?
    public var logs: LogSettings?
    public var commands: [String: ProjectCommandSpec]?
    public var hooks: HookCommands?
    public var ui: UISettings?
    public var deeplinks: DeepLinksConfig?
    public var lint: LintConfig?
    public var format: FormatConfig?
    public var sim: SimSettings?
    public var build: XcodebuildSettings?

    public struct Schemes: Codable, Sendable, Equatable {
        public var app: String?
        public var test: String?
    }

    public struct WorktreeSettings: Codable, Sendable, Equatable {
        public var root: String?
    }

    public struct LogSettings: Codable, Sendable, Equatable {
        public var maxFollow: String?
    }

    public struct SimSettings: Codable, Sendable, Equatable {
        public var idle: String?
    }

    /// `build:`: how xcodebuild builds and tests.
    public struct XcodebuildSettings: Codable, Sendable, Equatable {
        public var skipMacroValidation: Bool?
    }

    /// `ui:`: screenshots, recordings, and (later) UI driving.
    public struct UISettings: Codable, Sendable, Equatable {
        public var media: UIMedia?
        public var record: UIRecord?
    }

    /// `ui.media:`.
    public struct UIMedia: Codable, Sendable, Equatable {
        public var dir: String?
    }

    /// `ui.record:`.
    public struct UIRecord: Codable, Sendable, Equatable {
        public var maxDuration: String?
    }

    /// Where captures go when `ui.media.dir` is absent (see `MediaFolder`).
    public static let defaultMediaDir = ".xcdev-media/{worktree}/{branch}"
    /// The placeholders `ui.media.dir` may use.
    public static let mediaPlaceholders = ["project", "worktree", "branch", "device"]

    public var allDevices: [String: DeviceSpec] { devices ?? [:] }
    /// `allDevices` without the phones: the devices a simulator or the Mac itself runs.
    public var devicesOnThisMac: [String: DeviceSpec] { allDevices.filter { !$0.value.isPhone } }
    /// `deeplinks.routes`, empty when the section is absent.
    public var routes: [String: RouteSpec] { deeplinks?.routes ?? [:] }
    /// `deeplinks.vars`, empty when the section is absent.
    public var linkVars: [String: String] { deeplinks?.vars ?? [:] }
    public var worktreesRoot: String { worktrees?.root ?? "../{project}.worktrees" }

    /// Longest `xcd logs --follow --for` allowed, so an agent can never block for long. Default 5 minutes.
    public var maxLogFollow: Duration { logs?.maxFollow.flatMap(DurationText.parse) ?? .seconds(300) }

    /// How long a clone may go without an xcd command before it shuts itself down, in seconds; 0 is never. Default 10m.
    public var idleSeconds: Int { sim?.idle.flatMap(IdleThreshold.parse) ?? IdleThreshold.defaultSeconds }

    /// Whether builds and tests skip Xcode's approval of package macros. Default false.
    public var skipsMacroValidation: Bool { build?.skipMacroValidation ?? false }

    public var mediaDirTemplate: String { ui?.media?.dir ?? Self.defaultMediaDir }

    /// Longest a recording may run before the next `sim`, `ui`, `run`, `launch`, or `test` command stops it.
    /// Default 10m.
    public var maxRecording: Duration { ui?.record?.maxDuration.flatMap(DurationText.parse) ?? .seconds(600) }
}

public struct DeviceSpec: Codable, Sendable, Equatable {
    public var type: String?
    public var runtime: String?
    public var platform: String?
    public var pairWith: String?
    /// Mac devices only: "shared" (the default) or "suffix". Kept as written, so an unknown
    /// value is the schema's error rather than a decoding one.
    public var isolation: String?
    /// A phone's hardware UDID. A device with one is a phone and takes no other key.
    public var udid: String?

    public init(type: String? = nil, runtime: String? = nil, platform: String? = nil, pairWith: String? = nil,
                isolation: String? = nil, udid: String? = nil) {
        self.type = type
        self.runtime = runtime
        self.platform = platform
        self.pairWith = pairWith
        self.isolation = isolation
        self.udid = udid
    }

    /// A bare `udid:` still makes the device a phone, with an empty UDID, so its check says the UDID is empty instead
    /// of asking for a type.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        runtime = try container.decodeIfPresent(String.self, forKey: .runtime)
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        pairWith = try container.decodeIfPresent(String.self, forKey: .pairWith)
        isolation = try container.decodeIfPresent(String.self, forKey: .isolation)
        let udid = try container.decodeIfPresent(String.self, forKey: .udid)
        self.udid = udid ?? (container.contains(.udid) ? "" : nil)
    }

    public var isMac: Bool { platform == "macOS" }
    public var isPhone: Bool { udid != nil }
    /// How a Mac launch keeps this worktree's data apart: `shared` when the key is absent.
    public var isolationMode: IsolationMode { IsolationMode(rawValue: isolation ?? "shared") ?? .sharedData }
}

/// `devices.<name>.isolation`: `shared` runs the built app with its real bundle id; `suffix`
/// runs a re-signed copy whose bundle id ends in `.xcd-<worktree>`, so each worktree keeps its own data. The case for
/// `shared` is `sharedData`: linters read a dot followed by the bare word as singleton access.
public enum IsolationMode: String, Codable, Sendable, Equatable, CaseIterable { case sharedData = "shared", suffix }

public struct LaunchPreset: Codable, Sendable, Equatable {
    public var args: [String]?
    public var env: [String: String]?
}

/// A project command under `commands:`, run as `xcd <name> [args…]`.
public struct ProjectCommandSpec: Codable, Sendable, Equatable {
    public var description: String?
    public var run: String
    /// "device" and/or "build".
    public var needs: [String]?
    public var timeout: String?

    public init(description: String? = nil, run: String, needs: [String]? = nil, timeout: String? = nil) {
        self.description = description
        self.run = run
        self.needs = needs
        self.timeout = timeout
    }

    public static let needsValues = ["device", "build"]
    public static let defaultTimeout: Duration = .seconds(1800)

    public var needsDevice: Bool { needs?.contains("device") ?? false }
    public var needsBuild: Bool { needs?.contains("build") ?? false }
    public var timeoutDuration: Duration { timeout.flatMap(DurationText.parse) ?? Self.defaultTimeout }
}

/// The hooks v1 supports, named as they appear under `hooks:`.
public enum HookName: String, Codable, Sendable, CaseIterable {
    case postWorktreeCreate = "post-worktree-create"
    case preBuild = "pre-build"
    case postLaunch = "post-launch"
    case preWorktreeRemove = "pre-worktree-remove"
}

/// `hooks:`: one shell command per hook.
public struct HookCommands: Codable, Sendable, Equatable {
    public var postWorktreeCreate: String?
    public var preBuild: String?
    public var postLaunch: String?
    public var preWorktreeRemove: String?
    /// The hooks whose command came from the user settings file (no project file set them). Not read from YAML.
    public var fromUserFile: Set<HookName> = []
    /// The user settings file's path, when `fromUserFile` is not empty. Not read from YAML.
    public var userFile: String?

    enum CodingKeys: String, CodingKey {
        case postWorktreeCreate = "post-worktree-create"
        case preBuild = "pre-build"
        case postLaunch = "post-launch"
        case preWorktreeRemove = "pre-worktree-remove"
    }

    public init(postWorktreeCreate: String? = nil, preBuild: String? = nil, postLaunch: String? = nil,
                preWorktreeRemove: String? = nil) {
        self.postWorktreeCreate = postWorktreeCreate
        self.preBuild = preBuild
        self.postLaunch = postLaunch
        self.preWorktreeRemove = preWorktreeRemove
    }

    public func command(for hook: HookName) -> String? {
        switch hook {
        case .postWorktreeCreate: return postWorktreeCreate
        case .preBuild: return preBuild
        case .postLaunch: return postLaunch
        case .preWorktreeRemove: return preWorktreeRemove
        }
    }
}
