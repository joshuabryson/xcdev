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
    /// Seconds after a clone's agent was started within which another start gives up: the agent keeps stopping.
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
    /// starts another.
    func attachOrStart(_ target: Target, restart: Bool) async throws -> RunnerSession {
        if !restart, SimAgents.live(target.files, fingerprint: fingerprint(target), inspector: detached.inspector) {
            return target.session(restarted: false)
        }
        let replaced = await SimAgents.stop(udid: target.udid, globalPaths: globalPaths, detached: detached) != nil
        try recordStart(target)
        let process = try detached.start(invocation(target), log: target.files.driverLog)
        try await waitUntilReady(process, target)
        return target.session(restarted: replaced)
    }

    /// The agent's command line. Its `XCDEV_HOME` is this command's, so it serves from the same device folder whatever
    /// its parent's environment says; it runs in `/`, as it reads only absolute paths.
    func invocation(_ target: Target) -> Invocation {
        Invocation(executable, [SimAgents.marker, target.udid, "--developer-dir", target.developerDir],
                   environment: ["XCDEV_HOME": globalPaths.base], workingDirectory: "/")
    }

    /// Logs a start now, unless the clone's previous start was under a minute ago: then its agent keeps stopping, and
    /// this gives up instead.
    func recordStart(_ target: Target) throws {
        if let previous = SimAgents.starts(target.files).last {
            let elapsed = now().timeIntervalSince(previous)
            if elapsed >= 0, elapsed < Self.crashWindow {
                throw gaveUp(target, "the \(target.name) sim agent keeps stopping: it was started twice within a "
                                 + "minute")
            }
        }
        try SimAgents.saveStarts([now()], in: target.files)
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
