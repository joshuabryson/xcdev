import Foundation
import Yams

public enum ConfigLoader {
    public static let fileName = ".xcdev.yml"
    public static let localFileName = ".xcdev.local.yml"

    /// The merged config: the user settings file, then `.xcdev.yml`, then `.xcdev.local.yml`; each later file wins.
    public static func parse(main: String, local: String? = nil, user: UserSettingsFile? = nil) throws -> XcdevConfig {
        try layered(main: main, local: local, user: user, dropsProjectHooks: false).config
    }

    /// `parse`, and, with `dropsProjectHooks` (a borrowed `.xcdev.yml`), without the hooks either project file sets,
    /// nor the user's hooks of those names. `droppedHooks` says whether a project file had a `hooks:` section.
    static func layered(main: String, local: String?, user: UserSettingsFile?,
                        dropsProjectHooks: Bool) throws -> (config: XcdevConfig, droppedHooks: Bool) {
        var mainNode = try compose(main, file: fileName)
        // Validate the local file separately to attribute errors correctly
        var localNode: Node?
        if let local {
            let node = try compose(local, file: localFileName)
            let localIssues = SchemaValidator.validate(node, against: ConfigSchema.v1, checkRequired: false)
            guard localIssues.isEmpty else { throw invalid(localIssues, file: localFileName) }
            localNode = node
        }
        var userNode: Node?
        if let user {
            let next = UserSettings.next(user.path)
            let node = try compose(user.text, file: user.path, next: next)
            let userIssues = UserSettings.issues(node)
            guard userIssues.isEmpty else { throw invalid(userIssues, file: user.path, next: next) }
            // The user file's version describes the user file; it never stands in for the project's.
            userNode = removing(["version"], from: node)
        }
        let projectHooks = hookNames(in: mainNode).union(localNode.map(hookNames) ?? [])
        let droppedHooks = dropsProjectHooks && (hasHooks(mainNode) || localNode.map(hasHooks) == true)
        if dropsProjectHooks {
            mainNode = removing(["hooks"], from: mainNode)
            localNode = localNode.map { removing(["hooks"], from: $0) }
            userNode = userNode.map { removingHooks(projectHooks, from: $0) }
        }
        var node = userNode.map { NodeMerge.merge($0, mainNode) } ?? mainNode
        if let localNode { node = NodeMerge.merge(node, localNode) }

        var config = try decoded(node, hasLocal: local != nil)
        let fromUser = userNode.map(hookNames).map { $0.subtracting(projectHooks) } ?? []
        if !fromUser.isEmpty {
            config.hooks?.fromUserFile = fromUser
            config.hooks?.userFile = user?.path
        }
        return (config, droppedHooks)
    }

    /// The merged `node`, checked against the schema, decoded, and checked for meaning.
    private static func decoded(_ node: Node, hasLocal: Bool) throws -> XcdevConfig {
        let structural = SchemaValidator.validate(node, against: ConfigSchema.v1)
        guard structural.isEmpty else {
            throw invalid(structural, file: hasLocal ? "\(fileName) + \(localFileName)" : fileName)
        }

        let config: XcdevConfig
        do {
            config = try YAMLDecoder().decode(XcdevConfig.self, from: plainKeys(node))
        } catch {
            throw XcdError(.configInvalid, "\(fileName) could not be decoded", details: ["\(error)"])
        }
        let semantic = semanticIssues(config)
        guard semantic.isEmpty else {
            throw invalid(semantic, file: hasLocal ? "\(fileName) + \(localFileName)" : fileName)
        }
        return config
    }

    /// The hook names a config node's `hooks:` section sets.
    private static func hookNames(in node: Node) -> Set<HookName> {
        Set(node.mapping?["hooks"]?.mapping?.keys.compactMap { $0.string.flatMap(HookName.init(rawValue:)) } ?? [])
    }

    private static func hasHooks(_ node: Node) -> Bool {
        node.mapping?["hooks"] != nil
    }

    /// `node` without the top-level `keys`.
    private static func removing(_ keys: Set<String>, from node: Node) -> Node {
        guard let mapping = node.mapping else { return node }
        return .mapping(Node.Mapping(mapping.filter { !keys.contains($0.key.string ?? "") }.map { ($0.key, $0.value) }))
    }

    /// `node` without the `names` under `hooks:`, and without `hooks:` when nothing is left in it.
    private static func removingHooks(_ names: Set<HookName>, from node: Node) -> Node {
        guard let mapping = node.mapping, let hooks = mapping["hooks"]?.mapping else { return node }
        let kept = hooks.filter { HookName(rawValue: $0.key.string ?? "").map { !names.contains($0) } ?? true }
        guard !kept.isEmpty else { return removing(["hooks"], from: node) }
        let keptHooks = Node.mapping(Node.Mapping(kept.map { ($0.key, $0.value) }))
        return .mapping(Node.Mapping(mapping.map { ($0.key, $0.key.string == "hooks" ? keptHooks : $0.value) }))
    }

    /// What a project with no `.xcdev.yml` is told to do.
    static let setUp = "this project isn't set up for xcd yet: follow `xcd guide setup`, which asks the user"

    /// Reads `.xcdev.yml` from the worktree checkout (it is versioned with the branch) and
    /// `.xcdev.local.yml` from the worktree, falling back to the main checkout. `checkout(worktreeRoot:projectRoot:)`
    /// also borrows the main checkout's `.xcdev.yml` when the checkout's branch has none.
    /// `userFile` is the user settings file's path (`GlobalPaths.userSettingsFile`), merged under both.
    public static func load(worktreeRoot: String, projectRoot: String, userFile: String?) throws -> XcdevConfig {
        try loaded(worktreeRoot: worktreeRoot, projectRoot: projectRoot, userFile: userFile).config
    }

    /// `load`, with the files merged, in merge order.
    static func loaded(worktreeRoot: String, projectRoot: String,
                       userFile: String?) throws -> (config: XcdevConfig, sources: [String]) {
        let mainPath = worktreeRoot + "/" + fileName
        guard let main = try? String(contentsOfFile: mainPath, encoding: .utf8) else {
            throw XcdError(.configMissing, "no \(fileName) in \(worktreeRoot)", next: setUp)
        }
        let local = localFile(worktreeRoot: worktreeRoot, projectRoot: projectRoot)
        let user = try UserSettings.read(userFile)
        let config = try layered(main: main, local: local?.text, user: user, dropsProjectHooks: false).config
        return (config, [user?.path, mainPath, local?.path].compactMap { $0 })
    }

    /// The `.xcdev.local.yml` in the worktree, else in the main checkout.
    static func localFile(worktreeRoot: String, projectRoot: String) -> (path: String, text: String)? {
        [worktreeRoot, projectRoot].lazy
            .compactMap { root in
                let path = root + "/" + localFileName
                return (try? String(contentsOfFile: path, encoding: .utf8)).map { (path, $0) }
            }
            .first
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

    private static func compose(_ yaml: String, file: String, next: String? = nil) throws -> Node {
        do {
            return try Yams.compose(yaml: yaml) ?? .mapping(Node.Mapping([]))
        } catch {
            throw XcdError(.configInvalid, "\(file) is not valid YAML", next: next ?? "fix the YAML syntax in \(file)",
                           details: ["\(error)"])
        }
    }

    private static func invalid(_ issues: [ConfigIssue], file: String = ConfigLoader.fileName,
                                next: String? = nil) -> XcdError {
        let nextMsg = next ?? "fix \(file), then run `xcd config show`"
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
