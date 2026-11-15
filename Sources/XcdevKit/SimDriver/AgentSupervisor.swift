import Darwin
import Foundation

/// Starts, finds, and replaces each clone's sim agent, `xcd _sim-agent <udid>`, for the `ui` commands that drive
/// through it. `SimAgents` is how an agent is seen from outside; `SimAgent` is the agent itself.
public struct AgentSupervisor: Sendable {
    public let provisioner: DeviceProvisioner
    public let detached: any DetachedProcessLaunching
    /// Carries the `/health` checks of a new agent.
    public let client: RunnerClient
    public let globalPaths: GlobalPaths
    /// The xcd an agent runs as.
    public let executable: String
    let now: @Sendable () -> Date
    let sleep: @Sendable (Duration) async throws -> Void

    /// How long a new agent gets to answer `/health`, and how often it is asked.
    static let startWait = Duration.seconds(10)
    static let pollInterval = Duration.milliseconds(50)
    /// A start gives up when this many of the clone's agents started within the last `crashWindow` seconds ended
    /// uncleanly: they died, stopped answering, or never became ready.
    static let crashLimit = 2
    static let crashWindow: TimeInterval = 60

    public init(provisioner: DeviceProvisioner, detached: any DetachedProcessLaunching, client: RunnerClient,
                globalPaths: GlobalPaths, executable: String, now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.provisioner = provisioner
        self.detached = detached
        self.client = client
        self.globalPaths = globalPaths
        self.executable = executable
        self.now = now
        self.sleep = sleep
    }

    /// The clone's live agent, found without simctl; nil when the worktree has no clone or Xcode yet, or the clone has
    /// no live agent of this xcd and this Xcode. `Services.open` has already renewed the clone's lease.
    public func fastSession(device requested: String?, in ctx: WorktreeContext) throws -> RunnerSession? {
        let name = try provisioner.deviceName(requested, config: ctx.config)
        guard let udid = ctx.state.devices[name]?.udid, let xcode = ctx.xcode else { return nil }
        let target = Target(name: name, udid: udid, developerDir: xcode.developerDir, globalPaths: globalPaths)
        guard SimAgents.live(target.files, fingerprint: fingerprint(target), inspector: detached.inspector) else {
            return nil
        }
        return target.session(restarted: false)
    }

    /// A live agent for the device: the one already running, or a new one; `restart` replaces it regardless. The clone
    /// is made, booted, and leased as for the runner. The rest runs under the clone's start lock, so two commands never
    /// start two agents, and an old agent has ended before a new one takes its socket.
    public func session(device requested: String?, in ctx: inout WorktreeContext,
                        restart: Bool = false) async throws -> RunnerSession {
        let name = try provisioner.deviceName(requested, config: ctx.config)
        let (device, xcode) = try await provisioner.uiClone(name, in: &ctx)
        let target = Target(name: name, udid: device.udid, developerDir: xcode.developerDir, globalPaths: globalPaths)
        return try await FileLock.withLock(at: target.files.driverStartLock) {
            try await attachOrStart(target, restart: restart)
        }
    }

    /// The clone an agent serves, and its files.
    struct Target: Sendable {
        let name: String
        let udid: String
        let developerDir: String
        let files: DeviceFiles

        init(name: String, udid: String, developerDir: String, globalPaths: GlobalPaths) {
            self.name = name
            self.udid = udid
            self.developerDir = developerDir
            files = DeviceFiles(udid: udid, globalPaths: globalPaths)
        }

        func session(restarted: Bool) -> RunnerSession {
            RunnerSession(device: name, udid: udid, port: 0, token: "", restarted: restarted,
                          socket: files.driverSocket)
        }
    }

    /// The fingerprint a usable agent's record has: this xcd's, and this Xcode's.
    func fingerprint(_ target: Target) -> String {
        SimAgents.fingerprint(executable: executable, developerDir: target.developerDir)
    }

    /// Runs under the clone's start lock: attaches to the live agent unless `restart`, else retires the old one and
    /// starts another. A new agent is a restart when this command replaced one or the clone had one before: its refs
    /// start empty.
    func attachOrStart(_ target: Target, restart: Bool) async throws -> RunnerSession {
        let current = fingerprint(target)
        if !restart, SimAgents.live(target.files, fingerprint: current, inspector: detached.inspector) {
            return target.session(restarted: false)
        }
        // An agent of another xcd or Xcode is retired, not lost; one that is not live, or that is restarted, failed.
        let retired = !restart && SimAgents.record(target.files).map { $0.fingerprint != current } == true
        let replaced = await stop(udid: target.udid, reason: retired ? .deliberate : .failure) != nil
        let logged = try checkStarts(target)
        let process = try detached.start(invocation(target), log: target.files.driverLog)
        try SimAgents.withStarts(in: target.files) {
            $0.append(AgentStart(pid: process.pid, startTime: process.startTime, startedAt: now(), clean: false))
        }
        try await waitUntilReady(process, target)
        return target.session(restarted: restart || replaced || logged)
    }

    /// Stops the clone's agent for `reason`, pacing the wait for it to exit with this supervisor's sleep. Says what it
    /// did; nil when the clone had no agent.
    func stop(udid: String, reason: AgentStopReason) async -> String? {
        await SimAgents.stop(udid: udid, globalPaths: globalPaths, detached: detached, reason: reason, sleep: sleep)
    }

    /// The agent's command line. Its `XCDEV_HOME` is this command's, so it serves from the same device folder whatever
    /// its parent's environment says; it runs in `/`, as it reads only absolute paths.
    func invocation(_ target: Target) -> Invocation {
        Invocation(executable, [SimAgents.marker, target.udid, "--developer-dir", target.developerDir],
                   environment: ["XCDEV_HOME": globalPaths.base], workingDirectory: "/")
    }

    /// Whether the clone's starts log has an earlier agent. Throws instead when `crashLimit` agents started within the
    /// last `crashWindow` seconds ended uncleanly: the agent keeps stopping. An agent the command starts once after a
    /// failure is allowed; a second failure gives up.
    func checkStarts(_ target: Target) throws -> Bool {
        let starts = try SimAgents.withStarts(in: target.files) { $0 }
        let failures = starts.filter { start in
            let age = now().timeIntervalSince(start.startedAt)
            return !start.clean && age >= 0 && age < Self.crashWindow
        }
        if failures.count >= Self.crashLimit {
            throw gaveUp(target, "the \(target.name) sim agent keeps stopping: it stopped twice within a minute")
        }
        return !starts.isEmpty
    }

    /// Waits up to `startWait` for the new agent to answer `/health`, asking every `pollInterval`. An agent that ends
    /// first, or does not answer in time, is a failure, and one still running is stopped.
    func waitUntilReady(_ process: ProcessIdentity, _ target: Target) async throws {
        let deadline = now().addingTimeInterval(DurationText.seconds(Self.startWait))
        let endpoint = RunnerEndpoint(socket: target.files.driverSocket)
        while await client.health(endpoint) == nil {
            let failure: String
            if !detached.inspector.isRunning(process) {
                failure = "the \(target.name) sim agent stopped before it was ready"
            } else if now() >= deadline {
                failure = "the \(target.name) sim agent did not start within \(DurationText.format(Self.startWait))"
            } else {
                try await sleep(Self.pollInterval)
                continue
            }
            _ = await detached.stop(process, marker: SimAgents.marker, signal: SIGTERM, timeout: SimAgents.stopTimeout)
            throw gaveUp(target, failure)
        }
    }

    func gaveUp(_ target: Target, _ message: String) -> XcdError {
        XcdError(.runnerFailed, message, next: "run `xcd ui stop`, then `xcd doctor`",
                 details: ["log: \(target.files.driverLog)"])
    }
}
