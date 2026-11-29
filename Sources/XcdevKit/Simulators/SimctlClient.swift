import Foundation

public struct SimctlClient: Sendable {
    public let runner: any ProcessRunning
    public let developerDir: String?
    /// The device set's folder, which holds each device's folder by its udid.
    public let devicesDirectory: String
    let sleep: @Sendable (Duration) async throws -> Void

    /// Where simctl keeps its devices when no other set is named, as xcd never does.
    public static let defaultDevicesDirectory = NSHomeDirectory() + "/Library/Developer/CoreSimulator/Devices"

    public init(runner: any ProcessRunning, developerDir: String?, devicesDirectory: String = defaultDevicesDirectory,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.runner = runner
        self.developerDir = developerDir
        self.devicesDirectory = devicesDirectory
        self.sleep = sleep
    }

    public func catalog() async throws -> SimCatalog {
        let out = try await runner.runChecked(simctl(["list", "-j"]), code: .simulatorFailed, next: "run `xcd doctor`")
        return try SimCatalog.decode(out.stdout)
    }

    public func create(name: String, type: SimDeviceType, runtime: SimRuntime) async throws -> String {
        let out = try await runner.runChecked(simctl(["create", name, type.identifier, runtime.identifier]),
                                              code: .cloneFailed, next: "run `xcd doctor`")
        return out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func clone(udid: String, name: String) async throws -> String {
        let out = try await runner.runChecked(simctl(["clone", udid, name], timeout: .seconds(180)),
                                              code: .cloneFailed, next: "run `xcd doctor`")
        return out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How long `simctl boot` may take, which is about how long a clone may sit in `Booting` while xcd boots it.
    public static let bootTimeout = Duration.seconds(180)

    /// Boots and waits until the device has finished booting. Returns how many transient-state retries happened.
    @discardableResult
    public func boot(udid: String) async throws -> Int {
        let retries = try await retrying(["boot", udid], alreadyDone: "current state: Booted",
                                         timeout: Self.bootTimeout)
        try await runner.runChecked(simctl(["bootstatus", udid, "-b"], timeout: .seconds(300)),
                                    code: .simulatorFailed, next: "run `xcd doctor`")
        return retries
    }

    @discardableResult
    public func shutdown(udid: String) async throws -> Int {
        try await retrying(["shutdown", udid], alreadyDone: "current state: Shutdown")
    }

    public func erase(udid: String) async throws {
        try await runner.runChecked(simctl(["erase", udid]), code: .simulatorFailed, next: "run `xcd doctor`")
    }

    /// Deleting a device that no longer exists is not an error.
    public func delete(udid: String) async throws {
        let invocation = simctl(["delete", udid])
        let out = try await runner.run(invocation)
        guard out.succeeded || out.stderrString.contains("Invalid device") else {
            throw XcdError.subprocess(invocation, out, code: .simulatorFailed, next: "run `xcd doctor`")
        }
    }

    public func pair(watch: String, phone: String) async throws {
        try await runner.runChecked(simctl(["pair", watch, phone]), code: .cloneFailed, next: "run `xcd doctor`")
    }

    public func openSimulatorApp(udid: String) async throws {
        try await runner.runChecked(Invocation("/usr/bin/open",
                                               ["-a", "Simulator", "--args", "-CurrentDeviceUDID", udid]))
    }

    public func install(udid: String, appPath: String) async throws {
        try await runner.runChecked(simctl(["install", udid, appPath], timeout: .seconds(300)), code: .simulatorFailed,
                                    next: "boot the simulator with `xcd sim boot`, or rebuild with `xcd build`")
    }

    public func uninstall(udid: String, bundleId: String) async throws {
        try await runner.runChecked(simctl(["uninstall", udid, bundleId]), code: .simulatorFailed,
                                    next: "run `xcd doctor`")
    }

    /// An installed app as `launch` starts it. `environment` reaches the app through simctl's SIMCTL_CHILD_ prefix.
    public struct AppLaunch: Sendable {
        public let bundleId: String
        public let arguments: [String]
        public let environment: [String: String]

        public init(bundleId: String, arguments: [String], environment: [String: String]) {
            self.bundleId = bundleId
            self.arguments = arguments
            self.environment = environment
        }
    }

    /// Launches the app, replacing a running copy, and returns its (host) pid. stdout and stderr both go to
    /// `logFile`.
    public func launch(udid: String, app: AppLaunch, logFile: String) async throws -> Int32 {
        var invocation = simctl([
            "launch", "--terminate-running-process", "--stdout=\(logFile)", "--stderr=\(logFile)", udid, app.bundleId,
        ] + app.arguments)
        for (key, value) in AppEnvironment.captureOutput.merging(app.environment, uniquingKeysWith: { $1 }) {
            invocation.environment["SIMCTL_CHILD_" + key] = value
        }
        let out = try await runner.runChecked(invocation, code: .simulatorFailed,
                                              next: "install the app with `xcd install` (or use `xcd run`), then retry")
        let text = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.split(separator: ":").last,
              let pid = Int32(last.trimmingCharacters(in: .whitespaces)) else {
            throw XcdError(.simulatorFailed, "could not read the pid from `simctl launch` output", details: [text])
        }
        return pid
    }

    /// Returns false when the app wasn't running (or the simulator is shut down).
    public func terminate(udid: String, bundleId: String) async throws -> Bool {
        let invocation = simctl(["terminate", udid, bundleId])
        let out = try await runner.run(invocation)
        if out.succeeded { return true }
        if out.stderrString.contains("found nothing to terminate")
            || out.stderrString.contains("current state: Shutdown") {
            return false
        }
        throw XcdError.subprocess(invocation, out, code: .simulatorFailed, next: "run `xcd doctor`")
    }

    /// Where the app is installed on the simulator (the `.app` folder, a path on this Mac), or nil when it is not
    /// installed. simctl answers a missing app with exit 2 and "No such file or directory".
    public func appContainer(udid: String, bundleId: String) async throws -> String? {
        let invocation = simctl(["get_app_container", udid, bundleId, "app"])
        let out = try await runner.run(invocation)
        if out.succeeded {
            let path = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            return path.isEmpty ? nil : path
        }
        if out.exitCode == 2 || out.stderrString.contains("No such file or directory") { return nil }
        throw XcdError.subprocess(invocation, out, code: .simulatorFailed, next: "run `xcd doctor`")
    }

    /// Lets a link with `scheme` reach `bundleId` when it is sent with `simctl openurl`. A simulator that has never
    /// opened the scheme otherwise asks "Open in …?" and holds the link behind that alert while simctl reports
    /// success. The scheme is written exactly as the link spells it: the simulator compares it letter for letter
    /// (seen on iOS 27.0). The write takes effect at once and is safe to repeat.
    public func approveScheme(udid: String, scheme: String, bundleId: String) async throws {
        let invocation = simctl([
            "spawn", udid, "defaults", "write", Self.schemeApprovalDomain,
            Self.schemeApprovalSender + scheme, "-string", bundleId,
        ])
        try await runner.runChecked(invocation, code: .simulatorFailed,
                                    next: "boot the simulator with `xcd sim boot`, then retry")
    }

    /// Turns on the simulator's accessibility and tells its system side. It runs before every launch xcd makes and
    /// every companion xcd starts, and is safe to repeat. Each step gets `accessibilityTimeout`, so a hung simulator
    /// holds the command for seconds before it is given up.
    ///
    /// Measured on iOS 27.2:
    /// - An app's tree is readable only when `ApplicationAccessibilityEnabled` and `AutomationEnabled` are on at the
    ///   app's launch; the app reads them itself.
    /// - Which application is in front is answered by the system side (SpringBoard), which loads accessibility only at
    ///   a boot with it on (it then sets `AccessibilityEnabled`), or when told. On a clone booted with it off, a
    ///   `defaults write` alone tells no one: every frontmost read names no application, while point reads, which the
    ///   app answers, work.
    /// - So this also writes `AccessibilityEnabled` and posts `com.apple.accessibility.cache.ax`, after which the next
    ///   read names the front application, with no reboot or relaunch, on a companion already attached too.
    ///
    /// Each `simctl spawn` costs 0.4–0.7 s, so the domain is read first, in one spawn, and only the switches not
    /// already on are written; the system side is told only when one was. A clone already set up costs that one read.
    /// A read that fails says nothing of the switches, so all three are written and the system side told.
    ///
    /// `alwaysTellTheSystem` tells it whatever the read found, for a companion start: after a reboot every switch is
    /// already on, yet no read names the front app on the Home Screen until the system side is told (night run of
    /// 2026-11-27). An app launched after a reboot is read fine without it, so a launch leaves it off.
    public func enableAccessibility(udid: String, alwaysTellTheSystem: Bool = false) async throws {
        let on = await accessibilitySwitchesOn(udid: udid)
        let off = Self.accessibilityKeys.filter { !on.contains($0) }
        guard alwaysTellTheSystem || !off.isEmpty else { return }
        for key in off {
            let invocation = simctl([
                "spawn", udid, "defaults", "write", Self.accessibilityDomain, key, "-bool", "true",
            ], timeout: Self.accessibilityTimeout)
            try await runner.runChecked(invocation, code: .simulatorFailed,
                                        next: "boot the simulator with `xcd sim boot`, then retry")
        }
        let notify = simctl(["spawn", udid, "notifyutil", "-p", Self.accessibilityNotification],
                            timeout: Self.accessibilityTimeout)
        try await runner.runChecked(notify, code: .simulatorFailed,
                                    next: "boot the simulator with `xcd sim boot`, then retry")
    }

    /// The accessibility switches that are on in the simulator's domain; none when it cannot be read.
    private func accessibilitySwitchesOn(udid: String) async -> Set<String> {
        let read = simctl(["spawn", udid, "defaults", "read", Self.accessibilityDomain],
                          timeout: Self.accessibilityTimeout)
        guard let out = try? await runner.run(read), out.succeeded else { return [] }
        return Self.keysSetToOne(inDomain: out.stdoutString)
    }

    /// The keys set to 1 at the top level of `defaults read <domain>`'s output (`{ Key = 1; … }`). A key inside a
    /// nested dictionary or array, which `defaults` prints on lines of their own, is not the domain's.
    static func keysSetToOne(inDomain output: String) -> Set<String> {
        var depth = 0
        var keys: Set<String> = []
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("}") || text.hasPrefix(")") { depth -= 1 }
            if depth == 1, text.hasSuffix(" = 1;") { keys.insert(String(text.dropLast(" = 1;".count))) }
            if text.hasSuffix("{") || text.hasSuffix("(") { depth += 1 }
        }
        return keys
    }

    static let accessibilityDomain = "com.apple.Accessibility"
    static let accessibilityKeys = ["ApplicationAccessibilityEnabled", "AutomationEnabled", "AccessibilityEnabled"]
    /// What the system side listens for to load accessibility again (named in the iOS 27.2 runtime's dyld cache;
    /// `….automation.enabled` and `….app.ax` alone changed nothing).
    static let accessibilityNotification = "com.apple.accessibility.cache.ax"
    static let accessibilityTimeout = Duration.seconds(10)
    static let schemeApprovalDomain = "com.apple.launchservices.schemeapproval"
    /// `simctl openurl` sends links as this process; the key is `<sender>--><scheme>`.
    static let schemeApprovalSender = "com.apple.CoreSimulator.CoreSimulatorBridge-->"

    func simctl(_ args: [String], timeout: Duration = .seconds(60)) -> Invocation {
        .xcrun(["simctl"] + args, developerDir: developerDir, timeout: timeout)
    }

    private static let transientStates = [
        "current state: Booting", "current state: Shutting Down", "current state: Creating",
    ]

    private func retrying(_ args: [String], alreadyDone: String, timeout: Duration = .seconds(60)) async throws -> Int {
        var retries = 0
        while true {
            let invocation = simctl(args, timeout: timeout)
            let out = try await runner.run(invocation)
            if out.succeeded || out.stderrString.contains(alreadyDone) { return retries }
            let transient = Self.transientStates.contains { out.stderrString.contains($0) }
            guard transient, retries < 3 else {
                throw XcdError.subprocess(invocation, out, code: .simulatorFailed, next: "run `xcd doctor`")
            }
            retries += 1
            try await sleep(.seconds(1 << retries))
        }
    }
}
