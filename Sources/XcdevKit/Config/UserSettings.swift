import Foundation
import Yams

/// The user's own settings file (`~/.config/xcdev/config.yml`) as read: merged under every project's `.xcdev.yml`.
public struct UserSettingsFile: Sendable, Equatable {
    public let path: String
    public let text: String

    public init(path: String, text: String) {
        self.path = path
        self.text = text
    }
}

/// What the user settings file may hold, and its checks. A project's own setting always wins over it.
enum UserSettings {
    /// The settings the user file may hold, as dotted paths. `hooks` stands for every key under it.
    static let allowedKeys = [
        "version", "xcode", "worktrees.root", "logs.maxFollow", "sim.idle", "ui.media.dir", "ui.record.maxDuration",
        "hooks",
    ]

    /// What an agent is told about any problem with the user file at `path`.
    static func next(_ path: String) -> String {
        "\(path) is the user's own settings file: ask the user to fix it, then run `xcd config show`"
    }

    /// The user file's problems: the schema's own, settings it can't hold, a version other than 1, and then the same
    /// value checks a project's settings get.
    static func issues(_ node: Node) -> [ConfigIssue] {
        var issues = SchemaValidator.validate(node, against: ConfigSchema.v1, checkRequired: false)
        if case .object(_, let fields) = ConfigSchema.v1, let mapping = node.mapping {
            issues += disallowed(mapping, fields: fields, path: "")
        }
        if let version = node.mapping?["version"]?.int, version != 1 {
            issues.append(ConfigIssue(path: "version", message: "unsupported version \(version) (this xcd supports 1)"))
        }
        guard issues.isEmpty else { return issues }
        guard let base = try? Yams.compose(yaml: "version: 1\nproject: x\n"),
              let config = try? YAMLDecoder().decode(XcdevConfig.self,
                                                     from: ConfigLoader.plainKeys(NodeMerge.merge(base, node)))
        else { return [] }
        return ConfigLoader.settingIssues(config) + ConfigLoader.simIssues(config)
    }

    /// The outermost keys the schema knows that are neither allowed nor a section on the way to an allowed key.
    private static func disallowed(_ mapping: Node.Mapping, fields: [SchemaField], path: String) -> [ConfigIssue] {
        mapping.flatMap { keyNode, value -> [ConfigIssue] in
            guard let key = keyNode.string, let field = fields.first(where: { $0.name == key }) else { return [] }
            let keyPath = path.isEmpty ? key : path + "." + key
            if allowedKeys.contains(keyPath) { return [] }
            guard allowedKeys.contains(where: { $0.hasPrefix(keyPath + ".") }) else {
                let message = "can't be set in the user settings file; set it in the project's \(ConfigLoader.fileName)"
                return [ConfigIssue(path: keyPath, message: message)]
            }
            guard case .object(_, let inner) = field.node, let section = value.mapping else { return [] }
            return disallowed(section, fields: inner, path: keyPath)
        }
    }
}
