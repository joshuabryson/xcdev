import Foundation
import Synchronization

/// Whether an app is running, and in front, on a simulator. The processes come from the simulator's launchd, and are
/// kept until the process dies, so a state read costs no listing while the app stays up.
final class AppPresence {
    static let springBoardLabel = "com.apple.SpringBoard"

    private let frontmostPid: () -> Int32?
    private let listApps: () throws -> [String: Int32]
    private let alive: (Int32) -> Bool
    private let alertUp: (Int32) -> Bool
    private var cache: [String: Int32] = [:]

    /// `frontmostPid` names the frontmost application's process, `listApps` the running processes by bundle id
    /// (SpringBoard under its own label), `alive` whether a process exists, and `alertUp` whether a system alert is
    /// up: SpringBoard, whose pid it is given, is the frontmost application, and its tree holds an alert.
    init(frontmostPid: @escaping () -> Int32?, listApps: @escaping () throws -> [String: Int32],
         alive: @escaping (Int32) -> Bool, alertUp: @escaping (Int32) -> Bool) {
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
        guard let springBoard = springBoardPid(), front == springBoard else { return .background }
        return alertUp(springBoard) ? .foreground : .background
    }

    // MARK: - The live listing

    /// Seconds `launchctl list` gets: the accessibility service's per-request limit.
    static let listLimit = 5.0

    /// A presence over a real simulator: its launchd lists the processes, a process is alive while the Mac says so,
    /// since a simulator's processes are the Mac's, and the reader names the frontmost application.
    static func live(udid: String, developerDir: String?, reader: AXReader) -> AppPresence {
        AppPresence(frontmostPid: { (try? reader.frontmost())?.pid },
                    listApps: { try launchctlList(udid: udid, developerDir: developerDir) },
                    alive: { kill($0, 0) == 0 }, alertUp: { alertInFront(reader, springBoard: $0) })
    }

    /// Whether SpringBoard is the frontmost application and its tree holds an alert. The lookup set is enough: it
    /// reads the element types.
    static func alertInFront(_ reader: AXReader, springBoard: Int32) -> Bool {
        guard let front = try? reader.frontmost(), front.pid == springBoard,
              let tree = try? reader.read(front, attributes: AXAttributes.lookup) else { return false }
        return SimDriver.holdsAlert(tree)
    }

    /// `launchctl list` in the simulator, which gets 5 s: a `simctl spawn` that hangs must not hold the agent's only
    /// queue.
    static func launchctlList(udid: String, developerDir: String?) throws -> [String: Int32] {
        let environment = developerDir.map {
            ProcessInfo.processInfo.environment.merging(["DEVELOPER_DIR": $0]) { $1 }
        }
        let output = try listing("/usr/bin/xcrun", ["simctl", "spawn", udid, "launchctl", "list"],
                                 environment: environment, limit: listLimit)
        return parse(launchctl: String(decoding: output, as: UTF8.self))
    }

    /// What a listing program prints, once it has exited 0. One that has not closed its output after `limit` seconds
    /// is stopped. Throws `SimDriverError(step: "app list", …)`.
    static func listing(_ executable: String, _ arguments: [String], environment: [String: String]?,
                        limit: Double) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            throw SimDriverError(step: "app list", detail: "could not run \(executable): \(error.localizedDescription)")
        }
        // Read on a thread of its own, so the wait below keeps its limit. A dispatch queue's thread could come late
        // when the queue's threads are all busy.
        let printed = Printed()
        let reading = output.fileHandleForReading
        Thread { printed.finish(reading.readDataToEndOfFile()) }.start()
        guard printed.done.wait(timeout: .now() + limit) == .success else {
            process.terminate()
            throw SimDriverError(step: "app list", detail: "launchctl list did not finish within "
                                    + DurationText.format(.seconds(limit)))
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SimDriverError(step: "app list", detail: "launchctl list exited \(process.terminationStatus)")
        }
        return printed.data
    }

    /// The output a listing printed, handed from the thread that read it.
    private final class Printed: Sendable {
        let done = DispatchSemaphore(value: 0)
        private let output = Mutex(Data())

        func finish(_ data: Data) {
            output.withLock { $0 = data }
            done.signal()
        }

        var data: Data { output.withLock { $0 } }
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
