import Foundation

/// Live wiring shared by the CLI (and the future MCP server).
public struct Services: Sendable {
    public let runner: any ProcessRunning
    public let globalPaths: GlobalPaths
    public let currentDirectory: String
    public let environment: [String: String]
    /// One-line progress messages for long operations. The CLI writes them to stderr.
    public let progress: @Sendable (String) -> Void
    /// Raw writes to stderr for animated progress, set only when stderr is a terminal that isn't dumb.
    public let terminal: (@Sendable (String) -> Void)?
    /// The output format of this invocation, passed to extensions as XCD_OUTPUT. The CLI sets it from --json.
    public var output: OutputFormat
    /// The SIGINT/SIGTERM handler's state: cleanups to run, and whether output must stop.
    public let interrupts: Interrupts
    /// Launches processes that outlive the command (screen recordings), and stops them again.
    public let detached: any DetachedProcessLaunching
    /// Carries requests to a clone's UI runner over loopback HTTP.
    public let runnerTransport: any RunnerTransport
    /// Notes added while the command runs, printed after its result.
    public let notes = Notes()
    /// The xcd a Mac recording runs as `xcd _record-window`. Under `swift test` this binary is the test host, so a
    /// test that records through these services names the built xcd here.
    public var xcdExecutable = Bundle.main.executablePath ?? CommandLine.arguments[0]
    /// What tells a launched app's crash from its exit, and finds the crash report, which it waits for longer under
    /// `XCD_TIMEOUT_SCALE`.
    public var crashWatcher: CrashWatcher
    /// The UI driver the command asked for with `--driver`, which no longer chooses one: a simulator is driven through
    /// idb's companion.
    public var driver: UIDriver?

    public init(runner: any ProcessRunning, globalPaths: GlobalPaths, currentDirectory: String,
                environment: [String: String], progress: @escaping @Sendable (String) -> Void = { _ in },
                terminal: (@Sendable (String) -> Void)? = nil, output: OutputFormat? = nil,
                interrupts: Interrupts = .shared,
                detached: any DetachedProcessLaunching = SystemDetachedProcesses(),
                runnerTransport: any RunnerTransport = URLSessionRunnerTransport()) {
        self.runner = runner
        self.globalPaths = globalPaths
        self.currentDirectory = currentDirectory
        self.environment = environment
        self.progress = progress
        self.terminal = terminal
        self.output = output ?? OutputFormat.resolve(jsonFlag: false, environment: environment)
        self.interrupts = interrupts
        self.detached = detached
        self.runnerTransport = runnerTransport
        let reportWait = TimeoutScale(environment: environment).scaled(CrashWatcher.defaultReportWait)
        crashWatcher = CrashWatcher(probe: SystemProcessProbe(), locator: CrashReportLocator(), reportWait: reportWait)
    }

    /// Progress stops once Ctrl-C has fired the handler: what follows would only describe the stopped children.
    public static func live() -> Services {
        let environment = ProcessInfo.processInfo.environment
        let interrupts = Interrupts.shared
        let stderr: @Sendable (String) -> Void = { StandardError.write($0) }
        let interactive = Activity.animates(stderrIsTerminal: isatty(STDERR_FILENO) == 1, environment: environment,
                                            output: .text)
        return Services(runner: SystemProcessRunner(interrupts: interrupts),
                        globalPaths: .live(environment: environment),
                        currentDirectory: FileManager.default.currentDirectoryPath, environment: environment,
                        progress: { line in interrupts.perform { stderr("xcd: \(line)\n") } },
                        terminal: interactive ? stderr : nil, interrupts: interrupts,
                        detached: SystemDetachedProcesses(inheritedEnvironment: environment))
    }

    /// Long steps: a spinner on a terminal, unless the output is JSON; otherwise `progress` lines.
    public var activity: Activity {
        if let terminal, output != .json {
            return .animated(write: terminal, columns: Activity.stderrColumns, interrupts: interrupts)
        }
        return .plain(progress)
    }

    public var worktrees: WorktreeService {
        var service = WorktreeService(runner: runner, globalPaths: globalPaths, hooks: hooks, detached: detached)
        service.notes = notes
        return service
    }
    /// Every clone it boots begins an idle session, whose watchdog runs as this xcd.
    public var provisioner: DeviceProvisioner {
        DeviceProvisioner(runner: runner, globalPaths: globalPaths,
                          sessions: IdleSessions(leases: DeviceLeases(globalPaths: globalPaths), detached: detached,
                                                 executable: xcdExecutable))
    }
    public var xcodeOpener: XcodeOpener { XcodeOpener(runner: runner, provisioner: provisioner) }
    public var media: MediaService {
        MediaService(provisioner: provisioner, detached: detached, currentDirectory: currentDirectory,
                     xcdExecutable: xcdExecutable)
    }
    public var runnerBuilder: RunnerBuilder {
        RunnerBuilder(runner: runner, globalPaths: globalPaths, progress: progress)
    }
    public var runners: RunnerSupervisor {
        RunnerSupervisor(provisioner: provisioner, builder: runnerBuilder, detached: detached,
                         client: RunnerClient(transport: runnerTransport), globalPaths: globalPaths)
    }
    /// Starts and finds the clones' sim agents, as this xcd.
    public var agents: AgentSupervisor {
        AgentSupervisor(provisioner: provisioner, detached: detached, client: RunnerClient(transport: AgentTransport()),
                        globalPaths: globalPaths, executable: xcdExecutable)
    }
    /// Starts, finds, and stops the clones' idb companions, as this xcd.
    var companions: CompanionSupervisor {
        CompanionSupervisor(detached: detached, runner: runner, globalPaths: globalPaths, environment: environment)
    }
    public var ui: UIService {
        let agents = self.agents
        var service = UIService(supervisor: runners, client: RunnerClient(transport: runnerTransport), agents: agents,
                                agentClient: agents.client)
        service.companions = companions
        return service
    }
    public var deviceState: DeviceStateService { DeviceStateService(provisioner: provisioner) }
    public var posture: PostureService { PostureService(provisioner: provisioner, globalPaths: globalPaths) }
    public var hooks: HookRunner { HookRunner(runner: runner, output: output, progress: progress) }
    public var builds: BuildService {
        BuildService(runner: runner, provisioner: provisioner, progress: progress, hooks: hooks)
    }
    public var tests: TestService { TestService(builds: builds, detached: detached) }
    public var apps: RunService {
        RunService(builds: builds, watcher: crashWatcher, isolation: MacIsolationService(runner: runner))
    }
    public var routes: RouteService { RouteService(apps: apps, arrival: ui, output: output) }
    public var projectCommands: ProjectCommandRunner {
        ProjectCommandRunner(builds: builds, output: output, environment: environment)
    }
    public var setup: InitService {
        var service = InitService(runner: runner, globalPaths: globalPaths, progress: activity, interrupts: interrupts)
        service.locator = ToolLocator(environment: environment)
        return service
    }
    public var doctor: DoctorService { DoctorService(runner: runner, globalPaths: globalPaths, detached: detached,
                                                      runnerClient: RunnerClient(transport: runnerTransport),
                                                      xcdExecutable: xcdExecutable, progress: progress) }
    /// What `xcd lint` and `xcd format` run with.
    public var quality: QualityHost {
        QualityHost(runner: runner, locator: ToolLocator(environment: environment), currentDirectory: currentDirectory,
                    interrupts: interrupts, output: output)
    }
    public var lint: LintService { LintService(quality) }
    public var format: FormatService { FormatService(quality) }
    public var externalCommands: ExternalCommands { ExternalCommands(services: self) }
    public var help: HelpService { HelpService(services: self) }
    public var logs: LogService { LogService(runner: runner, provisioner: provisioner) }

    /// Opens the worktree; `xcode` is a one-off `--xcode` override that is never pinned. A command that only looks
    /// passes `runsPendingHook: false`; inside a hook (`XCD_HOOK`), no pending hook runs either. Every lease of the
    /// worktree's clones is held until the process exits, and renewed unless `renewsLeases` is false (commands that end
    /// a session).
    public func open(worktree: String?, xcode: String? = nil, idle: Int? = nil, runsPendingHook: Bool = true,
                     renewsLeases: Bool = true) async throws -> WorktreeContext {
        var ctx = try await worktrees.open(from: currentDirectory, worktreeName: worktree,
                                           runsPendingHook: runsPendingHook && environment["XCD_HOOK"] == nil)
        if let xcode { ctx.xcodeOverride = try await XcodeDiscovery(runner: runner).resolve(spec: xcode) }
        ctx.idleOverride = idle
        try await DeviceLeases(globalPaths: globalPaths).keep(ctx.state, renewing: renewsLeases, now: Date())
        return ctx
    }
}
