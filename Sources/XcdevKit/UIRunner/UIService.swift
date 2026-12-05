import AppKit
import Foundation

/// The options every `xcd ui` driving command takes.
public struct UIOptions: Sendable {
    public var device: String?
    /// The app to drive; default: the app of the last build for the device.
    public var bundle: String?
    /// Drive Springboard (the Home Screen) instead of an app.
    public var system: Bool
    public var role: String?
    public var index: Int?
    /// How long to keep looking for an element. xcd clamps it to 0...120 s.
    public var timeout: Duration
    /// For an action: print the tree as it is afterwards.
    public var tree = false

    public init(device: String?, bundle: String?, system: Bool, role: String?, index: Int?, timeout: Duration) {
        self.device = device
        self.bundle = bundle
        self.system = system
        self.role = role
        self.index = index
        self.timeout = timeout
    }

    /// The timeout as the driver will apply it.
    var effectiveTimeout: Duration { min(max(timeout, .zero), .seconds(120)) }
}

/// What a `ui` command reports of the device it drove.
public struct RunnerSession: Sendable, Equatable {
    public let device: String
    public let udid: String
    /// True when this command had to replace a driver that had stopped working.
    public let restarted: Bool
}

/// One request to the engine: where it goes, what it says, and whether a lost answer allows sending it again.
struct RunnerExchange<Request: Encodable> {
    let path: String
    let request: Request
    /// "tap", "wait", or "read", for the error that says what may have happened.
    let what: String
    /// A read or a wait can be sent again after a restart; an action only when it sent nothing yet, since one that did
    /// may already have happened.
    let resend: Bool
}

/// `xcd ui tree`, `tap`, `wait`, and `stop`. The other actions are in UIActions.swift.
public struct UIService: Sendable {
    public let provisioner: DeviceProvisioner
    /// The pause between a failed read and the next; the tests make it instant.
    let sleep: @Sendable (Duration) async throws -> Void
    /// Finds the crash report of an app that an action ended.
    public let crashes: CrashReportLocator
    let now: @Sendable () -> Date
    /// The Accessibility API for a Mac device, made fresh for each command: the real one holds CF objects.
    let accessibility: @Sendable () -> any AccessibilityAPI
    /// The app macOS attributes xcd's grants to.
    let hostApp: @Sendable () -> String
    /// The pids of the running apps with a bundle id, for `--bundle` on a Mac.
    let running: @Sendable (String) -> [Int32]
    /// Whether the Mac's screen is locked, which makes every window read meaningless.
    let screenLocked: @Sendable () -> Bool
    /// Starts, finds, and restarts the clones' idb companions. `Services` gives its own; without it, one over the
    /// launcher, runner, and folders.
    var companions: CompanionSupervisor
    /// Makes the client one simulator request speaks to its companion through.
    var makeCalls: @Sendable (CompanionRecord) -> any CompanionCalls = { CompanionConnection(socket: $0.socket) }
    /// How long a call to the companion is waited for past its deadline.
    var waitMargin: Duration = .seconds(1)
    /// The simulator driver's clock, pause, and process check; the check also tells whether the SpringBoard the
    /// companion's record names still runs.
    var driverSystem = DriverSystem()
    /// Set inside `batched`: the simulator requests share its lock, refs, and client.
    var batch: SimulatorBatch?

    public init(provisioner: DeviceProvisioner, detached: any DetachedProcessLaunching,
                crashes: CrashReportLocator = CrashReportLocator(), now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                accessibility: @escaping @Sendable () -> any AccessibilityAPI = { SystemAccessibility() },
                hostApp: @escaping @Sendable () -> String = { MacHostApp.live() },
                running: @escaping @Sendable (String) -> [Int32] = {
                    NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
                },
                screenLocked: @escaping @Sendable () -> Bool = { MacScreenLock.isLocked() }) {
        self.provisioner = provisioner
        self.sleep = sleep
        self.crashes = crashes
        self.now = now
        self.accessibility = accessibility
        self.hostApp = hostApp
        self.running = running
        self.screenLocked = screenLocked
        companions = CompanionSupervisor(detached: detached, runner: provisioner.runner,
                                         globalPaths: provisioner.globalPaths,
                                         environment: ProcessInfo.processInfo.environment)
    }

    public func tree(all: Bool, _ options: UIOptions, in ctx: inout WorktreeContext) async throws -> UITreeReport {
        let request = TreeRequest(bundleId: try bundleId(options, in: ctx), system: options.system, all: all)
        let exchange = RunnerExchange(path: RunnerProtocol.treePath, request: request, what: "read", resend: true)
        let (session, result) = try await send(exchange, as: TreeResult.self, options, in: &ctx)
        let timeout = options.effectiveTimeout
        let tree = try result.mapError { UIRunnerErrors.error($0, target: "the screen", timeout: timeout) }.get()
        return UITreeReport(device: session.device, udid: session.udid, restarted: session.restarted, tree: tree,
                            worktree: ctx.state.name)
    }

    public func tap(_ target: String, _ options: UIOptions,
                    in ctx: inout WorktreeContext) async throws -> UIActionReport {
        var request = try targetRequest(target, gone: false, options, in: ctx)
        request.tree = options.tree
        let call = ActionCall(path: RunnerProtocol.tapPath, request: request, what: "tap", target: target)
        return try await act(call, options, in: &ctx).report("tapped", target: target)
    }

    public func wait(_ target: String, gone: Bool, _ options: UIOptions,
                     in ctx: inout WorktreeContext) async throws -> UIWaitReport {
        let request = try targetRequest(target, gone: gone, options, in: ctx)
        if case .point = request.target {
            // The driver would refuse this too; say so before a companion is started.
            throw XcdError(.usage, "a point can't be waited for: '\(target)' names a place on screen, not an element",
                           next: "wait for an element with `id:<identifier>`, `label:<text>`, or `label~<part>`")
        }
        let exchange = RunnerExchange(path: RunnerProtocol.waitPath, request: request, what: "wait", resend: true)
        let (session, result) = try await send(exchange, as: ActionResult.self, options, in: &ctx)
        let timeout = options.effectiveTimeout
        let action = try result.mapError { UIRunnerErrors.error($0, target: target, timeout: timeout) }.get()
        return UIWaitReport(target: target, gone: gone, element: action.element, ms: action.ms,
                            restarted: session.restarted, device: session.device, udid: session.udid,
                            worktree: ctx.state.name)
    }

    /// Stops what drives the device's clone: its idb companion, any sim agent or UI runner an earlier xcd left, and
    /// forgets the refs. It never makes or boots a clone: with none, only the refs are forgotten.
    public func stop(device: String?, in ctx: inout WorktreeContext) async throws -> UIStopReport {
        let name = try provisioner.deviceName(device, config: ctx.config)
        if ctx.config.allDevices[name]?.isMac == true {
            let file = MacRefStore.file(ctx.paths, device: name)
            let had = Disk.exists(file)
            MacRefStore.forget(file)
            let refs = had ? "forgot the refs of \(name)" : "no refs to forget for \(name)"
            return UIStopReport(device: name, stopped: [refs + "; there is no runner to stop on a Mac"],
                                worktree: ctx.state.name)
        }
        let refFile = SimulatorRefStore.file(ctx.paths, device: name)
        var stopped: [String] = []
        if let udid = ctx.state.devices[name]?.udid {
            // A held lock is a live command: stopping its companion under it would make it restart and maybe resend,
            // and the refs are that command's to save.
            let lock = DeviceFiles(udid: udid, globalPaths: companions.globalPaths).uiLock
            let done = try await FileLock.withLockIfFree(at: lock) {
                stopped = await stopClone(name, udid: udid, in: ctx)
                stopped.append(forgetRefs(refFile, of: name))
                return true
            }
            guard done != nil else { throw Self.busy }
        } else {
            stopped = ["nothing was running for \(name)", forgetRefs(refFile, of: name)]
        }
        return UIStopReport(device: name, stopped: stopped, worktree: ctx.state.name)
    }

    /// What stopping the clone's companion, and the sim agents and UI runners an older xcd left, did; one line when
    /// nothing ran.
    private func stopClone(_ name: String, udid: String, in ctx: WorktreeContext) async -> [String] {
        var notes: [String] = []
        if let note = await companions.stop(udid: udid) { notes.append(note) }
        notes += await companions.reapLeftoverAgents(udid: udid)
        notes += await companions.reapLeftoverRunners(udid: udid, device: name, paths: ctx.paths)
        return notes.isEmpty ? ["nothing was running for \(name)"] : notes
    }

    private func forgetRefs(_ file: String, of name: String) -> String {
        let had = Disk.exists(file)
        SimulatorRefStore.forget(file)
        return had ? "forgot the refs of \(name)" : "no refs to forget for \(name)"
    }

    func targetRequest(_ target: String, gone: Bool, _ options: UIOptions,
                       in ctx: WorktreeContext) throws -> TargetRequest {
        let query = try self.query(target, options)
        return TargetRequest(bundleId: try bundleId(options, in: ctx), system: options.system, target: query.target,
                             role: query.role, index: query.index,
                             timeout: DurationText.seconds(options.effectiveTimeout), gone: gone)
    }

    /// The element a target string and `--role`/`--index` name; a `usage` error when either can't be read.
    func query(_ target: String, _ options: UIOptions) throws -> ElementQuery {
        guard case .success(let spec) = TargetParser.parse(target) else {
            throw XcdError(.usage, "'\(target)' is not a target", next: "use " + TargetParser.forms)
        }
        if let role = options.role, !ElementRole.all.contains(role) {
            throw XcdError(.usage, "'\(role)' is not a role",
                           next: "use one of: " + ElementRole.all.joined(separator: ", "))
        }
        return ElementQuery(target: spec, role: options.role, index: options.index)
    }

    /// `--system` means no app; else `--bundle`; else the app of the last build for the device (on a Mac under
    /// `isolation: suffix`, its copy's).
    func bundleId(_ options: UIOptions, in ctx: WorktreeContext) throws -> String? {
        if options.system { return nil }
        if let bundle = options.bundle { return bundle }
        let name = try provisioner.deviceName(options.device, config: ctx.config)
        guard let id = try RunService.productIfBuilt(for: name, in: ctx)?.bundleId else {
            // A Mac has no Home Screen to fall back on.
            if ctx.config.allDevices[name]?.isMac == true { throw MacAppLookup.notBuilt(name) }
            throw XcdError(.appNotBuilt, "no app has been built for \(name) in this worktree, so xcd doesn't know "
                               + "which app to drive",
                           next: "pass --bundle <id>, use --system for the Home Screen, or build first with "
                               + "`xcd build --device \(name)`")
        }
        return id
    }

    /// Sends one request: on a Mac to the engine over the Accessibility API, on a simulator to the engine over idb's
    /// companion (UIService+Simulator.swift), which is restarted once if it stops answering.
    func send<Request: Encodable, Payload: Codable>(
        _ exchange: RunnerExchange<Request>, as payload: Payload.Type, _ options: UIOptions,
        in ctx: inout WorktreeContext
    ) async throws -> (RunnerSession, Result<Payload, RunnerFailure>) {
        if let mac = try await macSession(options, in: ctx) {
            return (mac.session, try mac.perform(exchange.path, exchange.request))
        }
        return try await simulatorSend(exchange, as: payload, options, in: &ctx)
    }
}

/// A Mac device runs the engine in-process over the Accessibility API instead of idb's companion.
extension UIService {
    /// A Mac device's session, or nil for a simulator device. `--system` is refused, then a locked screen (whose
    /// windows read as garbage, granted or not), then a missing grant; only then is the app's process looked for.
    func macSession(_ options: UIOptions, screenRecording: Bool = false,
                    in ctx: WorktreeContext) async throws -> MacUISession? {
        let name = try provisioner.deviceName(options.device, config: ctx.config)
        guard ctx.config.allDevices[name]?.isMac == true else { return nil }
        if options.system {
            throw XcdError(.platformUnsupported, "a Mac has no Home Screen to drive: --system is for Springboard, and "
                               + "the desktop is the person's",
                           next: "drop --system; the app's own windows, sheets, and menus are in `xcd ui tree`")
        }
        if screenLocked() { throw MacScreenLock.refusal }
        let api = accessibility()
        try MacPermissions.read(api: api, hostApp: hostApp()).require(screenRecording: screenRecording)
        let pid = try await macPid(options, device: name, in: ctx)
        return MacUISession(device: name, pid: pid, api: api, refFile: MacRefStore.file(ctx.paths, device: name))
    }

    /// `--bundle` names a running app; otherwise the build record's product must be running from this worktree's
    /// path.
    func macPid(_ options: UIOptions, device: String, in ctx: WorktreeContext) async throws -> Int32 {
        guard let bundle = options.bundle else {
            return try await MacAppLookup.runningPid(device: device, runner: provisioner.runner, in: ctx)
        }
        let running = self.running(bundle)
        guard running.count == 1, let pid = running.first else {
            throw XcdError(.usage, running.isEmpty ? "no running app has the bundle id \(bundle)"
                                                   : "\(running.count) running apps have the bundle id \(bundle)",
                           next: running.isEmpty ? "start it first, or drop --bundle to drive this worktree's build"
                                                 : "quit the others, or drop --bundle")
        }
        return pid
    }

    /// `AXShowMenu` opens the context menu on screen even for a hidden app: an opaque menu window at the pop-up menu
    /// level, there until one of its items is pressed (measured 2026-10-20). The driver's press stays for an opt-in.
    static let macLongPress = XcdError(
        .platformUnsupported,
        "a long-press opens the element's context menu on the person's screen (a visible menu window until one of its "
            + "items is pressed)",
        next: "use `xcd ui menu \"<Menu> > <Item>\"` for the app's commands; a flag that allows a visible context menu "
            + "is a follow-up")

    /// Whether `device` (or the default device) is a Mac; false for a name .xcdev.yml does not have.
    func isMac(_ device: String?, in ctx: WorktreeContext) -> Bool {
        guard let name = try? provisioner.deviceName(device, config: ctx.config) else { return false }
        return ctx.config.allDevices[name]?.isMac == true
    }
}
