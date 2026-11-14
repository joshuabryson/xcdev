import Foundation

/// Whether an app is running, and in front, on a simulator. The processes come from the simulator's launchd, and are
/// kept until the process dies, so a state read costs no listing while the app stays up.
final class AppPresence {
    static let springBoardLabel = "com.apple.SpringBoard"

    private let frontmostPid: () -> Int32?
    private let listApps: () throws -> [String: Int32]
    private let alive: (Int32) -> Bool
    private let alertUp: () -> Bool
    private var cache: [String: Int32] = [:]

    /// `frontmostPid` names the frontmost application's process, `listApps` the running processes by bundle id
    /// (SpringBoard under its own label), `alive` whether a process exists, and `alertUp` whether a system alert is
    /// in SpringBoard's frontmost tree.
    init(frontmostPid: @escaping () -> Int32?, listApps: @escaping () throws -> [String: Int32],
         alive: @escaping (Int32) -> Bool, alertUp: @escaping () -> Bool) {
        self.frontmostPid = frontmostPid
        self.listApps = listApps
        self.alive = alive
        self.alertUp = alertUp
    }

    /// The app's process; nil when it is not running. The processes are listed again only when the pid kept for this
    /// one is dead, or none is kept.
    func pid(of bundleId: String) -> Int32? {
        if let kept = cache[bundleId], alive(kept) { return kept }
        // A listing that fails says nothing about the app, so it counts as not running.
        cache = (try? listApps()) ?? [:]
        return cache[bundleId]
    }

    func springBoardPid() -> Int32? { pid(of: Self.springBoardLabel) }

    /// An app under a system alert is foreground: the alert is SpringBoard's, so SpringBoard is frontmost, but the
    /// app stays what the user is working in. When the frontmost lookup names nothing (a clone booted before the
    /// accessibility switches were on), it cannot say the app is away, so a live app is read by its pid and is
    /// foreground; otherwise every action would fail as "not foreground".
    func state(of bundleId: String) -> AppRunState {
        guard let pid = pid(of: bundleId) else { return .notRunning }
        guard let front = frontmostPid(), front != pid else { return .foreground }
        return front == springBoardPid() && alertUp() ? .foreground : .background
    }

    // MARK: - The live listing

    /// A presence over a real simulator: its launchd lists the processes, and a process is alive while the Mac says so,
    /// since a simulator's processes are the Mac's.
    static func live(udid: String, developerDir: String?, frontmostPid: @escaping () -> Int32?,
                     alertUp: @escaping () -> Bool) -> AppPresence {
        AppPresence(frontmostPid: frontmostPid,
                    listApps: { try launchctlList(udid: udid, developerDir: developerDir) },
                    alive: { kill($0, 0) == 0 }, alertUp: alertUp)
    }

    /// `launchctl list` in the simulator, run to completion.
    static func launchctlList(udid: String, developerDir: String?) throws -> [String: Int32] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "spawn", udid, "launchctl", "list"]
        if let developerDir {
            process.environment = ProcessInfo.processInfo.environment.merging(["DEVELOPER_DIR": developerDir]) { $1 }
        }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            throw SimDriverError(step: "app list", detail: "could not run xcrun: \(error.localizedDescription)")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SimDriverError(step: "app list", detail: "launchctl list exited \(process.terminationStatus)")
        }
        return parse(launchctl: String(decoding: data, as: UTF8.self))
    }

    /// The processes of `launchctl list` output: "PID  Status  Label" rows. An app's label is
    /// `UIKitApplication:<bundle id>[…]`; SpringBoard's is its own. A row without a pid is not running.
    static func parse(launchctl output: String) -> [String: Int32] {
        let appPrefix = "UIKitApplication:"
        var processes: [String: Int32] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard fields.count == 3, let pid = Int32(fields[0]) else { continue }
            if fields[2] == springBoardLabel {
                processes[springBoardLabel] = pid
            } else if fields[2].hasPrefix(appPrefix) {
                let name = fields[2].dropFirst(appPrefix.count)
                processes[String(name.prefix { $0 != "[" })] = pid
            }
        }
        return processes
    }
}
