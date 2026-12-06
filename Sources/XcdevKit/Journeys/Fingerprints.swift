import CryptoKit
import Foundation

/// The SHA-256 fingerprints `xcdev/journeys.lock` holds, written in lower-case hex, and the canonical texts they cover.
enum Fingerprints {
    static func of(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A preset's `{"args":[…],"env":{…}}`; nil when there is no preset.
    static func preset(_ preset: LaunchPreset?) -> String? {
        encoded(preset, pretty: false).map { of($0) }
    }

    /// A route's `{"route":…,"vars":{…}}`, with only the vars the route names; nil when there is no route.
    static func route(_ route: RouteSpec?, vars: [String: String]) -> String? {
        encoded(route, vars: vars, pretty: false).map { of($0) }
    }

    /// The hook's command and, when its first word names a regular file inside the worktree, that file's bytes.
    static func hook(command: String?, worktreeRoot: String) -> String {
        hook(command: command, script: scriptData(command: command ?? "", root: worktreeRoot))
    }

    /// The hook's command and its script's bytes, nil when it has no script: for a version of both from git history.
    static func hook(command: String?, script: Data?) -> String {
        let digest = script.map { of($0) } ?? "none"
        return of(Data("command:\n\(command ?? "")\nscript:\n\(digest)\n".utf8))
    }

    /// The path below the worktree root that the hook's first word names, worked out from the word alone, so it
    /// can be read from a commit. Nil when the word names nothing below the root.
    static func scriptPath(command: String?, worktreeRoot: String) -> String? {
        guard let first = (try? StepWords.split(command ?? ""))?.first, !first.isEmpty else { return nil }
        var relative = first
        if first.hasPrefix("/") {
            let roots = [worktreeRoot, URL(fileURLWithPath: worktreeRoot).resolvingSymlinksInPath().path]
            guard let root = roots.first(where: { first.hasPrefix($0 + "/") }) else { return nil }
            relative = String(first.dropFirst(root.count + 1))
        }
        var parts: [Substring] = []
        for part in relative.split(separator: "/") where part != "." {
            if part != ".." {
                parts.append(part)
            } else if parts.popLast() == nil {
                return nil
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// The canonical text of a preset, pretty-printed with sorted keys, for `approve`'s diff.
    static func presetText(_ preset: LaunchPreset?) -> String? {
        encoded(preset, pretty: true).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The canonical text of a route, pretty-printed with sorted keys, for `approve`'s diff.
    static func routeText(_ route: RouteSpec?, vars: [String: String]) -> String? {
        encoded(route, vars: vars, pretty: true).flatMap { String(data: $0, encoding: .utf8) }
    }

    private struct PresetForm: Encodable {
        let args: [String]
        let env: [String: String]
    }

    private struct RouteForm: Encodable {
        let route: RouteSpec
        let vars: [String: String]
    }

    private static func encoder(pretty: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
                                          : [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func encoded(_ preset: LaunchPreset?, pretty: Bool) -> Data? {
        guard let preset else { return nil }
        return try? encoder(pretty: pretty).encode(PresetForm(args: preset.args ?? [], env: preset.env ?? [:]))
    }

    private static func encoded(_ route: RouteSpec?, vars: [String: String], pretty: Bool) -> Data? {
        guard let route else { return nil }
        let named = namedVars(of: route)
        let used = vars.filter { named.contains($0.key) }
        return try? encoder(pretty: pretty).encode(RouteForm(route: route, vars: used))
    }

    /// The placeholders in a route's `url`, `launch.args` and `launch.env` values.
    /// A template that can't be read names none.
    private static func namedVars(of route: RouteSpec) -> Set<String> {
        let env = Array((route.launch?.env ?? [:]).values)
        let texts = [route.url].compactMap { $0 } + (route.launch?.args ?? []) + env
        return Set(texts.flatMap { (try? LinkTemplate($0).names) ?? [] })
    }

    private static func scriptData(command: String, root: String) -> Data? {
        guard let first = (try? StepWords.split(command))?.first, !first.isEmpty else { return nil }
        let rootURL = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL
        let candidate = first.hasPrefix("/") ? URL(fileURLWithPath: first)
                                             : URL(fileURLWithPath: root + "/" + first)
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(rootURL.path + "/") else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), !isDirectory.boolValue
        else { return nil }
        return try? Data(contentsOf: resolved)
    }
}
