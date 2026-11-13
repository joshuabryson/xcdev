import Foundation
import Yams

public enum ConfigLoader {
    public static let fileName = ".xcdev.yml"
    public static let localFileName = ".xcdev.local.yml"

    public static func parse(main: String, local: String? = nil) throws -> XcdevConfig {
        let mainNode = try compose(main, file: fileName)
        var node = mainNode

        // Validate and merge local file separately to attribute errors correctly
        if let local {
            let localNode = try compose(local, file: localFileName)
            let localIssues = SchemaValidator.validate(localNode, against: ConfigSchema.v1, checkRequired: false)
            guard localIssues.isEmpty else { throw invalid(localIssues, file: localFileName) }
            node = NodeMerge.merge(mainNode, localNode)
        }

        let structural = SchemaValidator.validate(node, against: ConfigSchema.v1)
        guard structural.isEmpty else {
            throw invalid(structural, file: local != nil ? "\(fileName) + \(localFileName)" : fileName)
        }

        let config: XcdevConfig
        do {
            config = try YAMLDecoder().decode(XcdevConfig.self, from: plainKeys(node))
        } catch {
            throw XcdError(.configInvalid, "\(fileName) could not be decoded", details: ["\(error)"])
        }
        let semantic = semanticIssues(config)
        guard semantic.isEmpty else {
            throw invalid(semantic, file: local != nil ? "\(fileName) + \(localFileName)" : fileName)
        }
        return config
    }

    /// What a project with no `.xcdev.yml` is told to do.
    static let setUp = "this project isn't set up for xcd yet: follow `xcd guide setup`, which asks the user"

    /// Reads `.xcdev.yml` from the worktree checkout (it is versioned with the branch) and
    /// `.xcdev.local.yml` from the worktree, falling back to the main checkout. `checkout(worktreeRoot:projectRoot:)`
    /// also borrows the main checkout's `.xcdev.yml` when the checkout's branch has none.
    public static func load(worktreeRoot: String, projectRoot: String) throws -> XcdevConfig {
        guard let main = try? String(contentsOfFile: worktreeRoot + "/" + fileName, encoding: .utf8) else {
            throw XcdError(.configMissing, "no \(fileName) in \(worktreeRoot)", next: setUp)
        }
        let local = [worktreeRoot, projectRoot].lazy
            .compactMap { try? String(contentsOfFile: $0 + "/" + localFileName, encoding: .utf8) }
            .first
        return try parse(main: main, local: local)
    }

    static func semanticIssues(_ config: XcdevConfig) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        if config.version != 1 {
            issues.append(ConfigIssue(path: "version",
                                      message: "unsupported version \(config.version) (this xcd supports 1)"))
        }
        let devices = config.allDevices
        if let name = config.defaultDevice, devices[name] == nil {
            issues.append(ConfigIssue(path: "defaultDevice", message: "'\(name)' is not a key under devices"))
        }
        for (name, spec) in devices.sorted(by: { $0.key < $1.key }) {
            issues += deviceIssues(name, spec, among: devices)
        }
        issues += settingIssues(config)
        issues += simIssues(config)
        issues += commandIssues(config.commands ?? [:])
        issues += DeepLinksValidation.issues(config)
        issues += QualityValidation.issues(config)
        return issues
    }

    static func deviceIssues(_ name: String, _ spec: DeviceSpec, among devices: [String: DeviceSpec]) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        if !spec.isMac && spec.type == nil {
            issues.append(ConfigIssue(path: "devices.\(name).type", message: "is required unless platform is macOS"))
        }
        if spec.isMac && spec.type != nil {
            issues.append(ConfigIssue(path: "devices.\(name)", message: "set either type or platform: macOS, not both"))
        }
        issues += isolationIssues(name, spec)
        guard let partner = spec.pairWith else { return issues }
        let path = "devices.\(name).pairWith"
        if devices[partner] == nil || partner == name {
            issues.append(ConfigIssue(path: path, message: "'\(partner)' is not a key under devices"))
        } else if devices[partner]?.isMac == true {
            issues.append(ConfigIssue(path: path, message: "'\(partner)' is a macOS device and cannot be paired"))
        } else if devices[partner]?.pairWith != nil {
            // Covers cycles (a↔b) and chains; provisioning pairs one level only.
            issues.append(ConfigIssue(path: path,
                                      message: "'\(partner)' also has pairWith; pairing chains are not supported"))
        }
        return issues
    }

    /// `isolation` is a Mac device's key; an unknown value is the schema's error.
    static func isolationIssues(_ name: String, _ spec: DeviceSpec) -> [ConfigIssue] {
        guard spec.isolation != nil, !spec.isMac else { return [] }
        return [ConfigIssue(path: "devices.\(name).isolation", message: "is only for a Mac device (platform: macOS)")]
    }

    /// `logs:` and `ui:`.
    static func settingIssues(_ config: XcdevConfig) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        if let maxFollow = config.logs?.maxFollow, DurationText.parse(maxFollow) == nil {
            issues.append(ConfigIssue(path: "logs.maxFollow",
                                      message: "'\(maxFollow)' is not a duration like \"30s\", \"5m\", or \"1h\""))
        }
        if let dir = config.ui?.media?.dir {
            if dir.trimmingCharacters(in: .whitespaces).isEmpty {
                issues.append(ConfigIssue(path: "ui.media.dir", message: "must not be empty"))
            }
            for name in placeholders(in: dir) where !XcdevConfig.mediaPlaceholders.contains(name) {
                issues.append(ConfigIssue(path: "ui.media.dir",
                                          message: "unknown placeholder {\(name)}; "
                                              + "use {project}, {worktree}, {branch}, or {device}"))
            }
        }
        if let max = config.ui?.record?.maxDuration, DurationText.parse(max) == nil {
            issues.append(ConfigIssue(path: "ui.record.maxDuration",
                                      message: "'\(max)' is not a duration like \"30s\", \"10m\", or \"1h\""))
        }
        return issues
    }

    /// `sim:`.
    static func simIssues(_ config: XcdevConfig) -> [ConfigIssue] {
        guard let idle = config.sim?.idle, IdleThreshold.parse(idle) == nil else { return [] }
        let message = "'\(idle)' is not a duration like \"30s\", \"5m\", or \"1h\", or off"
        return [ConfigIssue(path: "sim.idle", message: message)]
    }

    static func commandIssues(_ commands: [String: ProjectCommandSpec]) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        for (name, spec) in commands.sorted(by: { $0.key < $1.key }) {
            let path = "commands.\(name)"
            if let problem = nameProblem(name) { issues.append(ConfigIssue(path: path, message: problem)) }
            if spec.run.trimmingCharacters(in: .whitespaces).isEmpty {
                issues.append(ConfigIssue(path: path + ".run", message: "must not be empty"))
            }
            for (index, need) in (spec.needs ?? []).enumerated() where !ProjectCommandSpec.needsValues.contains(need) {
                let hint = Suggest.closest(to: need, in: ProjectCommandSpec.needsValues, limit: 1).first
                    .map { " (did you mean '\($0)'?)" } ?? ""
                let allowed = ProjectCommandSpec.needsValues.joined(separator: ", ")
                issues.append(ConfigIssue(path: "\(path).needs[\(index)]",
                                          message: "'\(need)' is not one of: \(allowed)\(hint)"))
            }
            if let timeout = spec.timeout, DurationText.parse(timeout) == nil {
                issues.append(ConfigIssue(path: path + ".timeout",
                                          message: "'\(timeout)' is not a duration like \"30s\", \"10m\", or \"1h\""))
            }
        }
        return issues
    }

    /// What is wrong with a project command's name, or nil. A name that a config section took over says where the
    /// script goes now.
    static func nameProblem(_ name: String) -> String? {
        if name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) == nil {
            return "'\(name)' is not a valid command name (use letters, digits, '.', '_' or '-')"
        }
        guard BuiltinCommands.reservedNames.contains(name) else { return nil }
        if BuiltinCommands.sectionNames.contains(name) {
            return "'\(name)' is a built-in xcd command; move this script to `\(name): { run: … }`"
        }
        return "'\(name)' is a built-in xcd command, so `xcd \(name)` would never run this; rename it"
    }

    /// `node` with every mapping key as plain text. The decoder finds a key by its text read as YAML, so a quoted
    /// key that looks like a number or a boolean (a route named "404") would otherwise never be found.
    static func plainKeys(_ node: Node) -> Node {
        switch node {
        case .mapping(let mapping):
            return .mapping(Node.Mapping(mapping.map { (Node($0.key.string ?? ""), plainKeys($0.value)) }))
        case .sequence(let sequence):
            return .sequence(Node.Sequence(sequence.map(plainKeys)))
        default:
            return node
        }
    }

    private static func compose(_ yaml: String, file: String) throws -> Node {
        do {
            return try Yams.compose(yaml: yaml) ?? .mapping(Node.Mapping([]))
        } catch {
            throw XcdError(.configInvalid, "\(file) is not valid YAML", next: "fix the YAML syntax in \(file)",
                           details: ["\(error)"])
        }
    }

    private static func invalid(_ issues: [ConfigIssue], file: String = ConfigLoader.fileName) -> XcdError {
        let nextMsg = "fix \(file), then run `xcd config show`"
        return XcdError(.configInvalid, "\(file) is invalid (\(issues.count) problem\(issues.count == 1 ? "" : "s"))",
                 next: nextMsg, details: issues.map(\.line))
    }

    /// The names inside `{…}` in `template`, in order.
    static func placeholders(in template: String) -> [String] {
        var names: [String] = []
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            names.append(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
        }
        return names
    }
}
