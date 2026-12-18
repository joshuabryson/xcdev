import Foundation

/// How many of its own results and logs a worktree keeps: the newest `keep` of each group in `.xcdev/results/` and
/// `.xcdev/logs/`. A group is a kind and an extension, such as `test.xcresult`, `test.log`, or
/// `watchdog-iphone.log`. Older ones are deleted, except the app log `.xcdev/app.json` names and anything changed
/// within `recent`. Only names `WorktreePaths.newArtifact` makes are ever touched.
public struct ArtifactRetention: Sendable {
    public static let keep = 20
    /// The most one new artifact deletes of its group, so a backlog never stalls a run.
    static let perArtifact = 3
    /// Anything changed this recently is kept: another run, a follow, or a watchdog may still be writing it.
    static let recent: TimeInterval = 3600

    public let paths: WorktreePaths

    public init(paths: WorktreePaths) {
        self.paths = paths
    }

    /// The group of a name `WorktreePaths.newArtifact` made: `test.log` for `20261217-155305-test-2.log`. Nil for
    /// any other name.
    static func group(of name: String) -> String? {
        parse(name)?.group
    }

    /// The paths in `.xcdev/results/` and `.xcdev/logs/` beyond the newest `keep` of each group, oldest first,
    /// without the ones that are kept whatever their age.
    public func excess(now: Date) -> [String] {
        [paths.results, paths.logs].flatMap { beyond(Self.keep, in: $0, now: now) }
    }

    /// Before `newArtifact` returns `candidate`, which it made in `directory`: deletes up to `perArtifact` of its
    /// group, oldest first, so that with it the group holds no more than `keep`. A file that won't delete is left;
    /// the run goes on. `directory` is taken as given, so it matches `paths.logs` exactly as `newArtifact` saw it.
    func trim(before candidate: String, in directory: String, now: Date) {
        guard let group = Self.group(of: (candidate as NSString).lastPathComponent) else { return }
        beyond(Self.keep - 1, in: directory, group: group, now: now).prefix(Self.perArtifact).forEach(Disk.remove)
    }

    /// Deletes everything `excess` names. Returns the paths still there afterwards.
    public func trimAll(now: Date) -> [String] {
        let doomed = excess(now: now)
        doomed.forEach(Disk.remove)
        return doomed.filter(Disk.exists)
    }

    /// The paths in `directory` beyond the newest `keeping` of each group (of `only`, when given), oldest first,
    /// without the kept ones.
    func beyond(_ keeping: Int, in directory: String, group only: String? = nil, now: Date) -> [String] {
        let launched = directory == paths.logs ? launchedAppLog : nil
        return groups(in: directory).filter { only == nil || $0.key == only }.sorted { $0.key < $1.key }
            .flatMap { $0.value.dropFirst(keeping).reversed() }
            .filter { !isKept($0, now: now, launched: launched) }
    }

    /// Each group's paths in `directory`, newest first.
    func groups(in directory: String) -> [String: [String]] {
        var found: [String: [(name: Name, path: String)]] = [:]
        for name in Disk.names(in: directory) {
            guard let parsed = Self.parse(name) else { continue }
            found[parsed.group, default: []].append((parsed, directory + "/" + name))
        }
        return found.mapValues { $0.sorted { $0.name.isNewer(than: $1.name) }.map(\.path) }
    }

    /// The name of the log of the latest launch, which `xcd logs --app` reads.
    var launchedAppLog: String? {
        (try? AppStateStore.load(paths))?.lastLaunch.map { ($0.appLog as NSString).lastPathComponent }
    }

    func isKept(_ path: String, now: Date, launched: String?) -> Bool {
        if (path as NSString).lastPathComponent == launched { return true }
        guard let changed = Disk.modificationDate(path) else { return true }
        return now.timeIntervalSince(changed) < Self.recent
    }

    /// What a `newArtifact` name says.
    struct Name: Equatable {
        /// The kind and the extension: `test.log`.
        let group: String
        /// `yyyyMMdd-HHmmss`.
        let stamp: String
        /// The same-second number: 1 for a plain name, 2 for `-2`, ….
        let number: Int

        func isNewer(than other: Name) -> Bool {
            (stamp, number) > (other.stamp, other.number)
        }
    }

    /// What a name `newArtifact` made says. Nil for any other name.
    static func parse(_ name: String) -> Name? {
        let chars = Array(name)
        guard chars.count > 16, chars[8] == "-", chars[15] == "-",
              (chars[0..<8] + chars[9..<15]).allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        let rest = String(chars[16...])
        guard let dot = rest.lastIndex(of: "."), dot != rest.startIndex, rest.index(after: dot) != rest.endIndex
        else { return nil }
        var kind = String(rest[..<dot])
        var number = 1
        if let dash = kind.lastIndex(of: "-"), dash != kind.startIndex,
           let same = Int(kind[kind.index(after: dash)...]) {
            number = same
            kind = String(kind[..<dash])
        }
        return Name(group: kind + rest[dot...], stamp: String(chars[0..<15]), number: number)
    }
}
