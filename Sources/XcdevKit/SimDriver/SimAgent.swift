import Darwin
import Foundation
import Synchronization

/// The sim agent's life: it serves the engine's requests over `driver.sock`, one at a time, and ends when its clone is
/// not booted, after `idleLimit` seconds without a request, or when asked to.
///
/// It runs on three threads. The one that calls `run` handles every request, so it alone touches the engine and its
/// driver. One accepts connections and reads their requests. One watches the clone and the clock every
/// `watchInterval` seconds.
final class SimAgent {
    /// The answer to a request that comes while another runs.
    static let busyReply = Data(#"{"busy":true}"#.utf8 + [0x0A])
    /// The request that ends the agent, and its answer.
    static let exitPath = "/exit"
    static let exitReply = Data(#"{"ok":true}"#.utf8 + [0x0A])
    /// The answer to a line that is not an envelope, in the engine's words for a request it cannot read.
    static let badRequestReply = line(RunnerEngine.reply(Result<HealthInfo, RunnerFailure>.failure(
        RunnerFailure(code: RunnerFailure.Code.badRequest, message: "the request is not an envelope"))))
    /// Seconds a client gets to send its request, and to take a reply.
    static let readLimit = 2.0
    static let writeLimit = 5.0

    private let files: DeviceFiles
    private let record: SimAgentRecord
    private let handle: (String, Data) -> Data
    private let isBooted: @Sendable () -> Bool
    private let now: @Sendable () -> Double
    private let idleLimit: Double
    private let watchInterval: Double
    /// Why the agent ended, once `run` has returned.
    private(set) var ending = ""

    /// `record` is written to `driver.json`; `handle` answers a request's path and body; `isBooted` says whether the
    /// agent can go on; `now` is a clock in seconds.
    init(files: DeviceFiles, record: SimAgentRecord, handle: @escaping (String, Data) -> Data,
         isBooted: @escaping @Sendable () -> Bool, now: @escaping @Sendable () -> Double,
         idleLimit: Double = 900, watchInterval: Double = 2) {
        self.files = files
        self.record = record
        self.handle = handle
        self.isBooted = isBooted
        self.now = now
        self.idleLimit = idleLimit
        self.watchInterval = watchInterval
    }

    /// Serves until the agent ends. Returns 0, or 1 when it could not listen or write its record.
    func run() -> Int32 {
        guard let listener = open() else { return 1 }
        let state = AgentState(listener: listener, lastRequest: now())
        let threads = DispatchGroup()
        accept(state, threads)
        watch(state, threads)
        while let job = state.nextJob() {
            let reply = handle(job.envelope.path, job.envelope.body)
            // Free before answering: a client that sends its next request as soon as it has this answer is not busy.
            state.finish(at: now())
            AgentSocket.write(Self.line(reply), to: job.connection)
            close(job.connection)
        }
        threads.wait()
        listener.closePipe()
        removeFiles()
        ending = state.reason
        return 0
    }

    /// Listens at `driver.sock`, then writes `driver.json`, so a record on disk means the socket takes connections.
    /// Nil, with the reason in `ending`, when either fails.
    private func open() -> AgentListener? {
        let listener: AgentListener
        do {
            try Disk.makeFolder(files.folder)
            listener = try AgentListener.open(at: files.driverSocket)
        } catch {
            ending = "could not listen: \(error)"
            return nil
        }
        do {
            try SimAgents.save(record, in: files)
        } catch {
            listener.closeSocket()
            listener.closePipe()
            unlink(files.driverSocket)
            ending = "could not write \(files.driverRecord): \(error)"
            return nil
        }
        return listener
    }

    /// The reply as one line. It is JSON, where a line break can stand only between values, so taking the breaks out
    /// leaves the same JSON.
    static func line(_ reply: Data) -> Data {
        Data(reply.filter { $0 != 0x0A && $0 != 0x0D }) + [0x0A]
    }

    /// Removes the socket and the record, unless the record names another agent: a newer one's files stay.
    private func removeFiles() {
        guard SimAgents.record(files)?.pid == record.pid else { return }
        unlink(files.driverSocket)
        unlink(files.driverRecord)
    }

    // MARK: - The other threads

    /// Takes connections until the agent ends, then closes the socket at once, so a later command finds it closed even
    /// while the last request finishes.
    private func accept(_ state: AgentState, _ threads: DispatchGroup) {
        let now = now
        threads.enter()
        Thread {
            while let connection = state.listener.next(readLimit: Self.readLimit, writeLimit: Self.writeLimit) {
                Self.take(connection, state: state, now: now)
            }
            state.end("its socket stopped taking connections")
            state.listener.closeSocket()
            threads.leave()
        }.start()
    }

    /// Reads a connection's request, then answers it here or hands it to the thread that handles requests. A
    /// connection that sends nothing, as a liveness check does, is closed.
    private static func take(_ connection: Int32, state: AgentState, now: @Sendable () -> Double) {
        guard let line = AgentSocket.readLine(connection) else {
            close(connection)
            return
        }
        guard let envelope = try? JSONDecoder().decode(AgentEnvelope.self, from: line) else {
            AgentSocket.write(badRequestReply, to: connection)
            close(connection)
            return
        }
        if envelope.path == exitPath {
            AgentSocket.write(exitReply, to: connection)
            close(connection)
            state.end("asked to exit")
            return
        }
        switch state.claim(AgentState.Job(connection: connection, envelope: envelope), at: now()) {
        case .queued:
            return
        case .busy:
            AgentSocket.write(busyReply, to: connection)
            close(connection)
        case .ending:
            close(connection)
        }
    }

    /// Ends the agent when it cannot go on, or after `idleLimit` seconds without a request.
    private func watch(_ state: AgentState, _ threads: DispatchGroup) {
        let (isBooted, now, idleLimit, interval) = (isBooted, now, idleLimit, watchInterval)
        threads.enter()
        Thread {
            while !state.waitForEnd(seconds: interval) {
                if !isBooted() {
                    state.end("its clone is not booted, or its link to the clone broke")
                } else if state.idle(at: now(), limit: idleLimit) {
                    state.end("no request for \(Int(idleLimit)) s")
                }
            }
            threads.leave()
        }.start()
    }
}

// MARK: - The agent's process

extension SimAgents {
    /// The stack the agent serves on: the main thread's size, since a deep tree is read recursively.
    static let stackSize = 8 << 20
    /// Seconds dtuhidd gets to open its devices after the warm-up: 0.2–0.8 s was measured.
    static let warmUpWait = 1.0

    /// `xcd _sim-agent <udid>`: loads the private frameworks, builds the driver and the engine, and serves until the
    /// agent ends. It serves on a thread of its own, leaving the main thread free for whatever CoreSimulator sends it.
    /// Its lines go to stderr, which is `driver.log`. Returns the exit code: 1 when it could not start.
    public static func runAgent(udid: String, developerDir: String) async -> Int32 {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: serve(udid: udid, developerDir: developerDir)) }
            thread.stackSize = stackSize
            thread.start()
        }
    }

    /// Logs a line when it starts and when it ends, so the log shows how long loading and the warm-up took.
    private static func serve(udid: String, developerDir: String) -> Int32 {
        let log = { (line: String) in StandardError.write("\(Date()) sim agent \(udid): \(line)\n") }
        log("starting")
        let built: (driver: SimDriver, isBooted: @Sendable () -> Bool)
        do {
            built = try liveDriver(udid: udid, developerDir: developerDir)
        } catch {
            log("could not start: \(error)")
            return 1
        }
        guard let record = ownRecord(developerDir: developerDir) else {
            log("could not start: it cannot read its own process")
            return 1
        }
        let engine = RunnerEngine(device: built.driver)
        engine.runnerBundleId = "sim-agent"
        let agent = SimAgent(files: DeviceFiles(udid: udid, globalPaths: .live()), record: record,
                             handle: engine.handle(path:body:), isBooted: built.isBooted,
                             now: { ProcessInfo.processInfo.systemUptime })
        let code = agent.run()
        log("ended: \(agent.ending)")
        return code
    }

    /// This process's record. Its executable is found as `Services.xcdExecutable` finds it, so the fingerprint is the
    /// one the command that started it compares.
    private static func ownRecord(developerDir: String) -> SimAgentRecord? {
        guard let process = SystemProcessInspector().identity(of: getpid()) else { return nil }
        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return SimAgentRecord(pid: process.pid, startTime: process.startTime,
                              fingerprint: fingerprint(executable: executable, developerDir: developerDir),
                              developerDir: developerDir)
    }

    /// The driver over the clone's services, and whether the agent can go on: the clone is booted, and neither a HID
    /// connection nor the accessibility channel has died. The HID connections are warmed up before the agent serves.
    private static func liveDriver(udid: String,
                                   developerDir: String) throws -> (driver: SimDriver, isBooted: @Sendable () -> Bool) {
        let runtime = try SimDriverRuntime.load(udid: udid, developerDir: developerDir)
        let reader = AXReader(channel: try TranslatorChannel.live(runtime))
        let sender = LiveHIDSender(runtime: runtime)
        try sender.warmUp()
        usleep(useconds_t(warmUpWait * 1_000_000))
        let driver = SimDriver(reader: reader, presence: .live(udid: udid, developerDir: developerDir, reader: reader),
                               sender: sender, scale: runtime.screenScale, portraitSize: runtime.screenSize)
        let (hidDead, channelDead) = (sender.dead, driver.dead)
        return (driver, { runtime.isBooted && !hidDead.isSet && !channelDead.isSet })
    }
}

/// What the agent's threads share: the request being handled, when the last one came, and why the agent ends.
final class AgentState: Sendable {
    enum Claim { case queued, busy, ending }

    /// A request read from a connection, which the handling thread answers and closes.
    struct Job: Sendable {
        let connection: Int32
        let envelope: AgentEnvelope
    }

    private struct Inner {
        var busy = false
        var job: Job?
        var lastRequest: Double
        var reason: String?
    }

    let listener: AgentListener
    private let inner: Mutex<Inner>
    /// Signalled when a job is queued, and when the agent ends.
    private let jobs = DispatchSemaphore(value: 0)
    /// Signalled when the agent ends.
    private let ended = DispatchSemaphore(value: 0)

    init(listener: AgentListener, lastRequest: Double) {
        self.listener = listener
        inner = Mutex(Inner(lastRequest: lastRequest))
    }

    /// Queues the job unless another runs or the agent is ending. A queued request counts as one at `time`.
    func claim(_ job: Job, at time: Double) -> Claim {
        let claim = inner.withLock { inner -> Claim in
            guard inner.reason == nil else { return .ending }
            guard !inner.busy else { return .busy }
            inner.busy = true
            inner.job = job
            inner.lastRequest = time
            return .queued
        }
        if claim == .queued { jobs.signal() }
        return claim
    }

    /// The next job, once one is queued; nil once the agent is ending. A job still queued then is closed unanswered.
    func nextJob() -> Job? {
        while true {
            jobs.wait()
            let (job, ending) = inner.withLock { inner -> (Job?, Bool) in
                defer { inner.job = nil }
                return (inner.job, inner.reason != nil)
            }
            if ending {
                if let job { close(job.connection) }
                return nil
            }
            if let job { return job }
        }
    }

    /// The job's request is done at `time`; the next may come.
    func finish(at time: Double) {
        inner.withLock { inner in
            inner.busy = false
            inner.lastRequest = time
        }
    }

    /// Whether no request runs and the last was more than `limit` seconds before `time`.
    func idle(at time: Double, limit: Double) -> Bool {
        inner.withLock { !$0.busy && time - $0.lastRequest > limit }
    }

    /// Ends the agent for `reason`, unless it is ending already, and wakes every thread that waits.
    func end(_ reason: String) {
        let first = inner.withLock { inner -> Bool in
            guard inner.reason == nil else { return false }
            inner.reason = reason
            return true
        }
        guard first else { return }
        ended.signal()
        jobs.signal()
        listener.wake()
    }

    /// Whether the agent ends within `seconds`.
    func waitForEnd(seconds: Double) -> Bool {
        guard ended.wait(timeout: .now() + seconds) == .success else { return false }
        ended.signal()
        return true
    }

    var reason: String { inner.withLock { $0.reason ?? "" } }
}
