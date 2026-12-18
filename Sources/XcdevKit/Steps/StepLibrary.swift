import Foundation

/// One line of a plan, with the file it came from.
public struct PlannedStep: Sendable {
    public let file: String
    public let line: StepLine
    /// True when the line comes from a path file, which a journey starts from.
    public let inPath: Bool
}

/// A step file resolved into what will run: its `from` chain expanded, its one preset found, its routes checked.
public struct StepPlan: Sendable {
    public let preset: String?
    /// True when the first step is an `open` of a route with a preset, or of a launch route.
    public let restartsAtStart: Bool
    public let steps: [PlannedStep]
    /// The plan's own files, the `from` chain first.
    public let files: [String]
}

/// Every problem found in the files a plan touches. `Result` needs an `Error`, so the list is wrapped.
public struct StepIssues: Error, Sendable {
    public let issues: [StepIssue]
    public init(_ issues: [StepIssue]) { self.issues = issues }
}

/// The project's step files: `xcdev/paths/<name>.steps` and `xcdev/journeys/<name>.steps` under the worktree.
public struct StepLibrary: Sendable {
    public static let folder = "xcdev"
    public let worktreeRoot: String
    public let parse: StepCommandParser

    public init(worktreeRoot: String, parse: @escaping StepCommandParser) {
        self.worktreeRoot = worktreeRoot
        self.parse = parse
    }

    /// Lower case letters, digits, and `-`, with `/` between folders.
    public static func isName(_ name: String) -> Bool {
        name.range(of: "^[a-z0-9-]+(/[a-z0-9-]+)*$", options: .regularExpression) != nil
    }

    /// `xcdev/paths` or `xcdev/journeys`: the one place a kind's folder is spelled.
    static func folder(_ kind: StepFileKind) -> String {
        switch kind {
        case .path: return "\(folder)/paths"
        case .journey: return "\(folder)/journeys"
        case .scratch: preconditionFailure("scratch step text has no folder")
        }
    }

    /// `xcdev/paths/<name>.steps` or `xcdev/journeys/<name>.steps`, below the worktree root.
    static func relative(_ kind: StepFileKind, _ name: String) -> String {
        "\(folder(kind))/\(name).steps"
    }

    private func absolute(_ relative: String) -> String {
        (worktreeRoot as NSString).appendingPathComponent(relative)
    }

    private func exists(_ kind: StepFileKind, _ name: String) -> Bool {
        Self.isName(name) && FileManager.default.fileExists(atPath: absolute(Self.relative(kind, name)))
    }

    /// Reads `xcdev/paths/<name>.steps` or `xcdev/journeys/<name>.steps`.
    public func file(_ kind: StepFileKind, named name: String) async -> Result<StepFile, StepIssues> {
        let (read, issues) = await load(kind, name)
        guard issues.isEmpty, let read else { return .failure(StepIssues(issues)) }
        return .success(read)
    }

    private func load(_ kind: StepFileKind, _ name: String) async -> (StepFile?, [StepIssue]) {
        let path = Self.relative(kind, name)
        guard Self.isName(name) else {
            let message = "'\(name)' is not a name: use lower case letters, digits, and -, with / between folders"
            return (nil, [StepIssue(file: path, line: nil, message: message)])
        }
        let text: String
        switch contents(of: path) {
        case .success(let read): text = read
        case .failure(let found): return (nil, found.issues)
        }
        let (file, issues) = await StepFileReader.read(text, file: path, name: name, kind: kind, parse: parse)
        return (file, issues)
    }

    /// The text of the file at `path` (relative), or the problem that kept it from being read, in the words
    /// `xcd ui steps` uses for its own file.
    private func contents(of path: String) -> Result<String, StepIssues> {
        func refused(_ message: String) -> Result<String, StepIssues> {
            .failure(StepIssues([StepIssue(file: path, line: nil, message: message)]))
        }
        let full = absolute(path)
        guard FileManager.default.fileExists(atPath: full) else { return refused("no such file") }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: full)) else { return refused("could not be read") }
        guard let text = String(data: data, encoding: .utf8) else { return refused("could not be read as UTF-8 text") }
        return .success(text)
    }

    /// Every `.steps` file under the kind's folder, as a name, sorted. A name that isn't valid is still listed.
    public func names(_ kind: StepFileKind) -> [String] {
        let root = absolute(Self.folder(kind))
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        var found: [String] = []
        for case let entry as String in walker where entry.hasSuffix(".steps") {
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: root + "/" + entry, isDirectory: &isFolder)
            guard exists, !isFolder.boolValue else { continue }
            found.append(String(entry.dropLast(".steps".count)))
        }
        return found.sorted()
    }

    /// Reads the named file and plans it, even when the file has problems: its valid lines and its `from` still
    /// count, and the file's own problems come back with the chain's.
    public func plan(_ kind: StepFileKind, named name: String,
                     config: XcdevConfig) async -> Result<StepPlan, StepIssues> {
        let (file, readIssues) = await load(kind, name)
        guard let file else { return .failure(StepIssues(readIssues)) }
        return await plan(file, readIssues: readIssues, config: config)
    }

    /// Resolves the file into a plan, reporting every problem in every file it touches. `readIssues` are the problems
    /// the reader found in the file itself, which come first: a file with problems is still planned, since its valid
    /// lines and its `from` still count.
    public func plan(_ file: StepFile, readIssues: [StepIssue] = [],
                     config: XcdevConfig) async -> Result<StepPlan, StepIssues> {
        var issues = readIssues
        let ancestors = await chain(of: file, visited: file.kind == .path ? [file.name] : [], issues: &issues)
        let files = ancestors + [file]

        var claims = presetClaims(files, config: config, issues: &issues)
        var steps: [PlannedStep] = []
        var restarts = false
        for source in files {
            for line in source.lines {
                switch line.step {
                case .preset, .from: continue
                case .open(let route, let words):
                    let first = steps.isEmpty
                    let site = OpenSite(source: source, line: line, first: first)
                    let found = check(open: route, words: words, at: site, config: config, issues: &issues)
                    if first, found.restarts {
                        restarts = true
                        if let preset = found.preset {
                            claims.append(PresetClaim(name: preset, file: source.file, line: line.number))
                        }
                    }
                case .pause, .action: break
                }
                steps.append(PlannedStep(file: source.file, line: line, inPath: source.kind == .path))
            }
        }
        judge(claims, issues: &issues)
        guard issues.isEmpty else { return .failure(StepIssues(issues)) }
        return .success(StepPlan(preset: claims.first?.name, restartsAtStart: restarts, steps: steps,
                                 files: files.map(\.file)))
    }

    // MARK: from

    /// The files `file` starts from, the deepest first.
    private func chain(of file: StepFile, visited: [String], issues: inout [StepIssue]) async -> [StepFile] {
        guard let from = file.from else { return [] }
        func note(_ message: String) {
            issues.append(StepIssue(file: file.file, line: from.line, message: message))
        }
        let name = from.name
        guard Self.isName(name) else {
            note("from: '\(name)' is not a path name: use lower case letters, digits, and -, with / between folders")
            return []
        }
        if let start = visited.firstIndex(of: name) {
            let loop = Array(visited[start...]) + [name]
            note("from: the paths start from each other: " + loop.joined(separator: " → "))
            return []
        }
        guard exists(.path, name) else {
            if exists(.journey, name) {
                note("from: '\(name)' is a journey; a journey starts from a path, never another journey")
            } else {
                let close = Suggest.closest(to: name, in: names(.path), limit: 1).first
                    .map { "; did you mean '\($0)'?" } ?? ""
                note("from: no path named '\(name)' in \(Self.folder(.path))" + close)
            }
            return []
        }
        let (path, readIssues) = await load(.path, name)
        issues += readIssues
        guard let path else { return [] }
        return await chain(of: path, visited: visited + [name], issues: &issues) + [path]
    }

    // MARK: presets

    private struct PresetClaim {
        let name: String
        let file: String
        let line: Int
    }

    private func presetClaims(_ files: [StepFile], config: XcdevConfig, issues: inout [StepIssue]) -> [PresetClaim] {
        var claims: [PresetClaim] = []
        for source in files {
            guard let preset = source.preset else { continue }
            if config.presets?[preset.name] == nil {
                issues.append(StepIssue(file: source.file, line: preset.line,
                                        message: "preset: no preset named '\(preset.name)' in .xcdev.yml"))
            }
            claims.append(PresetClaim(name: preset.name, file: source.file, line: preset.line))
        }
        return claims
    }

    /// Several claims of one name are one preset; a second name is refused.
    private func judge(_ claims: [PresetClaim], issues: inout [StepIssue]) {
        guard let first = claims.first else { return }
        for other in claims.dropFirst() where other.name != first.name {
            issues.append(StepIssue(file: other.file, line: other.line,
                message: "two presets: '\(first.name)' (\(first.file):\(first.line)) and '\(other.name)' "
                    + "(\(other.file):\(other.line)); a journey and the paths it starts from name at most one"))
        }
    }

    // MARK: routes

    /// Where an `open` line sits.
    private struct OpenSite {
        let source: StepFile
        let line: StepLine
        let first: Bool
    }

    private func check(open route: String, words: [String], at site: OpenSite, config: XcdevConfig,
                       issues: inout [StepIssue]) -> (restarts: Bool, preset: String?) {
        func note(_ message: String) {
            issues.append(StepIssue(file: site.source.file, line: site.line.number, message: "open: " + message))
        }
        guard let spec = config.routes[route] else {
            note("no route named '\(route)' in .xcdev.yml")
            return (false, nil)
        }
        if spec.kinds.contains(.run) {
            note("'\(route)' runs a project script, which a step file can't use: write its steps in a path instead")
            return (false, nil)
        }
        do {
            let request = try OpenRequest.parse(words)
            guard case .route = request else {
                note("'\(route)' is not a route name")
                return (false, nil)
            }
            _ = try RouteResolver(config: config).resolve(request)
        } catch let failure as XcdError {
            note(failure.message)
            return (false, nil)
        } catch {
            note("\(error)")
            return (false, nil)
        }
        let restarts = spec.preset != nil || spec.kinds.contains(.launch)
        if restarts, !site.first {
            note("'\(route)' restarts the app, so it must be the first step")
            return (false, nil)
        }
        return (restarts, spec.preset)
    }
}
