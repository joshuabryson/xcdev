import Foundation

extension ProjectDetector {
    /// Tiers 2 and 3: `xcodebuild -list`, then `-showBuildSettings` for each scheme up to `maxSchemes`. The notes are
    /// these tiers' own. `projectRoot` is the main checkout, whose packages a new worktree can use.
    func detectWithXcodebuild(_ resolved: ProjectContainer, root: String, container: String, names: [String],
                              projectRoot: String? = nil) async throws -> DetectedProject {
        var notes: [String] = []
        let created = Self.foldersXcodebuildMayCreate(resolved).filter { !FileManager.default.fileExists(atPath: $0) }
        defer { Self.removeEmpty(created) }
        let packages = resolvedPackages(for: resolved, container: container, worktree: root, projectRoot: projectRoot)
        let listed = try await schemeList(resolved, container: container, resolvedPackages: packages, notes: &notes)
        let schemes = Schemes.parseList(listed.output.stdout)
        let readOrder = Self.readOrder(schemes, names: names)
        let ordered = Array(readOrder.prefix(Self.maxSchemes))
        let results = try await buildSettings(of: ordered, in: resolved, extra: listed.extra)
        let read = Self.readSchemes(ordered, from: results, notes: &notes)
        if readOrder.count > ordered.count {
            let skipped = readOrder.dropFirst(ordered.count)
            notes.append("read the build settings of \(ordered.count) of \(schemes.count) schemes; not read: "
                         + skipped.joined(separator: ", ")
                         + " (set schemes.app in .xcdev.yml if the app is among them)")
        }
        var detected = Self.assemble(container: container, schemes: schemes, read: read, names: names)
        detected.notes = notes
        return detected
    }

    /// Each of `schemes` whose build settings were read, with its targets, in order, and a note for each that
    /// could not be read.
    static func readSchemes(_ schemes: [String], from results: [String: SchemeSettings],
                            notes: inout [String]) -> [ProjectFileReader.Scheme] {
        var read: [ProjectFileReader.Scheme] = []
        for scheme in schemes {
            switch results[scheme] {
            case .read(let targets)?: read.append(ProjectFileReader.Scheme(name: scheme, targets: targets))
            case .unreadable(let reason)?:
                notes.append("could not read the build settings of scheme \"\(scheme)\" (\(reason)), "
                             + "so its platforms are not included")
            case nil: break
            }
        }
        return read
    }

    /// `xcodebuild -list`, with a clone of `resolvedPackages` (Swift packages already resolved for the project) and
    /// package resolution off when there are such packages; else, or when xcodebuild can't use them, resolving the
    /// packages afresh. `extra` is what keeps the later xcodebuild runs to the same packages.
    func schemeList(_ resolved: ProjectContainer, container: String, resolvedPackages: String?,
                    notes: inout [String]) async throws -> (output: ProcessOutput, extra: [String]) {
        let packages = WorktreePaths(root: scratch).sourcePackages
        if let resolvedPackages, try await clone(resolvedPackages, to: packages, container: container, notes: &notes) {
            do {
                let output = try await listSchemes(resolved, container: container, extra: Self.noResolution,
                                                   alreadyResolved: true)
                return (output, Self.noResolution)
            } catch let error as XcdError where error.code != .timeout {
                // Most likely Package.resolved changed since those packages were resolved.
                notes.append("xcodebuild could not use the Swift packages already resolved in \(resolvedPackages) "
                             + "(\(error.message)), so it resolved them again")
                try? FileManager.default.removeItem(atPath: packages)
            }
        }
        let output = try await listSchemes(resolved, container: container, extra: [], alreadyResolved: false)
        return (output, [])
    }

    /// `-showBuildSettings` for each of `schemes`, all at once. `extra` goes after each command's own arguments.
    func buildSettings(of schemes: [String], in resolved: ProjectContainer,
                       extra: [String]) async throws -> [String: SchemeSettings] {
        let paths = WorktreePaths(root: scratch)
        let count = "\(schemes.count) scheme\(schemes.count == 1 ? "" : "s")"
        return try await progress.step("reading the build settings of \(count)…",
                                       done: "read the build settings of \(count)") {
            await withTaskGroup(of: (String, SchemeSettings).self) { group in
                for scheme in schemes {
                    group.addTask {
                        let request = XcodebuildRequest(actions: [], container: resolved, scheme: scheme, paths: paths)
                        var invocation = request.buildSettingsInvocation(developerDir: developerDir)
                        invocation.arguments += extra
                        return (scheme, await readTargets(invocation))
                    }
                }
                var result: [String: SchemeSettings] = [:]
                for await (scheme, targets) in group { result[scheme] = targets }
                return result
            }
        }
    }

    /// Swift packages already resolved for this container: this worktree's own (from `xcd build`), else the most
    /// recently resolved of Xcode's DerivedData folders whose info.plist names the container, else (for a new
    /// worktree) one that names the same container in the main checkout `projectRoot`. `container` is relative to
    /// the worktree.
    func resolvedPackages(for resolved: ProjectContainer, container: String, worktree: String,
                          projectRoot: String?) -> String? {
        // workspace-state.json records the packages (identity, location, version), not the project they were
        // resolved for, so this folder can't be checked against the container. It is this worktree's own, from
        // `xcd build` of its configured project, almost always this container. If it isn't, and its packages don't
        // satisfy this container's Package.resolved, xcodebuild -list fails with resolution off and detection
        // resolves afresh (the fallback in `detectWithXcodebuild`); extra packages it doesn't need are harmless.
        let own = WorktreePaths(root: worktree).sourcePackages
        if FileManager.default.fileExists(atPath: own + "/workspace-state.json") { return own }
        let path: String
        switch resolved {
        case .workspace(let location), .project(let location): path = location
        case .package: return nil
        }
        if let found = Self.xcodeResolved(path, in: xcodeDerivedData) { return found }
        guard let projectRoot else { return nil }
        let main = URL(fileURLWithPath: projectRoot).appendingPathComponent(container).standardizedFileURL.path
        return main == path ? nil : Self.xcodeResolved(main, in: xcodeDerivedData)
    }

    /// The most recently resolved SourcePackages in Xcode's DerivedData for the workspace or project at `path`.
    static func xcodeResolved(_ path: String, in xcodeDerivedData: String) -> String? {
        let fileManager = FileManager.default
        func canonical(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        }
        let wanted = canonical(path)
        var best: (folder: String, modified: Date)?
        for entry in (try? fileManager.contentsOfDirectory(atPath: xcodeDerivedData)) ?? [] {
            let folder = xcodeDerivedData + "/" + entry
            let state = folder + "/SourcePackages/workspace-state.json"
            guard let data = fileManager.contents(atPath: folder + "/info.plist"),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let workspace = info["WorkspacePath"] as? String, canonical(workspace) == wanted,
                  let modified = (try? fileManager.attributesOfItem(atPath: state))?[.modificationDate] as? Date
            else { continue }
            if best.map({ modified > $0.modified }) ?? true { best = (folder + "/SourcePackages", modified) }
        }
        return best?.folder
    }

    /// Clones `source` to `destination` with one `clonefile(2)` of the whole tree: instant, and no extra space.
    /// xcodebuild rewrites checkouts' git indexes and workspace-state.json even with package resolution off, so it
    /// never gets the original. False, with a note, when the clone fails (EXDEV across volumes, ENOTSUP off APFS).
    func clone(_ source: String, to destination: String, container: String,
               notes: inout [String]) async throws -> Bool {
        try? FileManager.default.createDirectory(atPath: (destination as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        let message = "copying the Swift packages already resolved for \(container) from \(source)…"
        let code = try await progress.step(message, done: "copied the resolved Swift packages") { [cloneTree] in
            cloneTree(source, destination)
        }
        guard code == 0 else {
            try? FileManager.default.removeItem(atPath: destination)
            let reason = String(cString: strerror(code))
            notes.append("could not clone the Swift packages already resolved in \(source) (\(reason)), "
                         + "so xcodebuild resolved them again")
            return false
        }
        return true
    }

    /// The folders `xcodebuild -list` creates in a project or workspace if they're missing, outermost first.
    static func foldersXcodebuildMayCreate(_ resolved: ProjectContainer) -> [String] {
        let outer: [String]
        let shared: String
        switch resolved {
        case .project(let path):
            shared = path + "/project.xcworkspace/xcshareddata"
            outer = [path + "/project.xcworkspace", shared]
        case .workspace(let path):
            shared = path + "/xcshareddata"
            outer = [shared]
        case .package: return []
        }
        return outer + [shared + "/swiftpm", shared + "/swiftpm/configuration"]
    }

    /// Removes each folder that is empty, innermost first; a folder with anything in it stays.
    static func removeEmpty(_ folders: [String]) {
        for folder in folders.reversed() { rmdir(folder) }
    }

    /// `xcodebuild -list`. Without `alreadyResolved` it first resolves the Swift packages into the scratch folder's
    /// `sourcePackages`, and a timeout says so, since that is what takes the time.
    func listSchemes(_ resolved: ProjectContainer, container: String, extra: [String],
                     alreadyResolved: Bool) async throws -> ProcessOutput {
        let paths = WorktreePaths(root: scratch)
        var invocation = Schemes.listInvocation(resolved, paths: paths, developerDir: developerDir,
                                                timeout: Self.listTimeout)
        // -list rejects -derivedDataPath, and would otherwise write logs into Xcode's DerivedData.
        invocation.arguments += extra + ["-IDECustomDerivedDataLocation=" + scratch + "/XcodeDerivedData"]
        let message = alreadyResolved
            ? "listing the schemes of \(container) with its resolved Swift packages…"
            : "listing the schemes of \(container): no resolved Swift packages found for this project; "
                + "resolving them (can take a minute)…"
        do {
            return try await progress.step(message, done: "listed the schemes of \(container)") {
                try await runner.runChecked(invocation)
            }
        } catch var error as XcdError {
            if error.code == .timeout, !alreadyResolved {
                error.next = "it was resolving the Swift packages of \(container); "
                    + "check the network and the package URLs, then run `xcd init --plan` again"
            } else if error.code != .timeout {
                error.next = "run `xcodebuild -list` in the project folder to see why"
            }
            throw error
        }
    }

    /// One scheme's targets, or why its build settings could not be read.
    enum SchemeSettings: Sendable {
        case read([AppTarget])
        case unreadable(String)
    }

    func readTargets(_ invocation: Invocation) async -> SchemeSettings {
        // `xcodebuild -showBuildSettings`
        let command = "`" + invocation.argv.dropFirst().prefix(2).joined(separator: " ") + "`"
        do {
            let output = try await runner.run(invocation)
            guard output.succeeded else {
                let lines = output.stderrString.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                let detail = lines.last { $0.contains("error:") } ?? lines.last
                return .unreadable("\(command) exit \(output.exitCode)" + (detail.map { ": " + $0 } ?? ""))
            }
            return .read(AppTarget.parse(output.stdout))
        } catch let error as XcdError {
            return .unreadable(error.message)
        } catch {
            return .unreadable("\(command) could not run: \(error)")
        }
    }
}
