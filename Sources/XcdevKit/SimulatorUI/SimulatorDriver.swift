import Foundation

/// `DeviceDriving` for a simulator, over any `SimulatorBackend`: xcd's rules on top of what the tool reads and sends.
/// One serves one command; `memory` and `notes` are what the session keeps after it.
///
/// A whole read tells which application is in front, so `appState` makes one, and the `appSnapshot`,
/// `systemSnapshot`, and `systemAlert` that follow it use that read until input is sent. Just before and just after an
/// action the engine asks only whether the app runs, which its process answers (`appRunning`); the first `appState`
/// after input, where no whole read would be reused, asks only which application is in front.
final class SimulatorDriver: DeviceDriving {
    /// Why text with a character outside the key table is refused. xcd reads these words.
    static let untypeable = "idb types only characters on a US keyboard"
    /// What to do instead.
    static let pasteNext = "put the text on the pasteboard with `xcd sim pasteboard set --text …`, long-press the "
        + "field, and tap Paste"
    static let systemOnlyNote = "the system's elements are readable only when SpringBoard is in front (an alert or the "
        + "Home Screen)"
    static let behindAlertNote = "the app cannot be read while a system alert is up"
    static let settleNote = "the screen was still moving after 1 s; the tree is the last read"
    /// What a read says of an app whose root never gained children: its accessibility is off, or it is still
    /// launching. xcd finds it by `emptyTreeWords`, inside whatever the engine says around it.
    static let emptyTree = "the app's accessibility tree is empty"
    static let emptyTreeWords = "accessibility tree is empty"

    /// The first read within 1 s of a gesture reads until two reads agree on every frame, for at most 1 s.
    static let settleWindow = 1.0
    static let settleLimit = 1.0
    /// An app whose root has no children, or with nothing in front yet, is read again every 0.25 s for up to 5 s: one
    /// just launched may not have its tree up.
    static let emptyWait = 5.0
    static let emptyInterval = 0.25

    private(set) var memory: DriverMemory
    /// What the report should say about the reads, in the order recorded, each once.
    private(set) var notes: [String] = []
    /// Whether any touch, key, button, or turn was sent: one whose call failed may still have happened.
    private(set) var inputSent = false
    /// Whether the backend's connection was lost: the session then starts a new companion. Nothing is asked of the
    /// backend after that.
    private(set) var unreachable = false
    /// What the engine is told: the backend stopped answering, its connection lost or a call past its deadline, so a
    /// poll that looked again until its timeout would only wait.
    var connectionLost: Bool { stoppedBy != nil }
    private(set) var lastError: BackendError?
    /// The error after which nothing more is asked of the backend in this request: a lost connection, or a missed
    /// deadline, so a companion that stopped answering costs one deadline, not one per look.
    private var stoppedBy: BackendError?
    var readsAppBehindAlerts: Bool { backend.capabilities.readsAppBehindAlerts }

    let backend: any SimulatorBackend
    let clock: () -> Double
    let wait: (Double) -> Void
    let alive: (Int32) -> Bool
    /// The last read, for the screen's scale and turn.
    private var latest: ScreenRead?
    /// The last read while no input has been sent since: what `systemAlert` answers from.
    private(set) var current: ScreenRead?
    /// What `appState`'s read gave, until `appSnapshot` or `systemSnapshot` takes it or input is sent.
    private var stateRead: Result<ScreenRead, any Error>?
    /// The front application `stillThere` just read, for the next `appState`; nil once used, or once input is sent or
    /// the screen read.
    private var keptFront: FrontApp?
    /// Whether input was sent since the last whole read of the screen.
    private var inputSinceRead = false
    /// Whether the last `appState` found nothing in front yet: an app still launching, whose tree `appSnapshot` waits
    /// for even while another application is in front.
    private var launching = false
    /// Whether this command has looked at the screen: a whole read, or the point read of a quick ref tap. A touch
    /// aimed without either (a point) settles first when it follows a gesture closely.
    var lookedAtScreen = false

    init(backend: any SimulatorBackend, memory: DriverMemory,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         pause: @escaping (Double) -> Void = { usleep(useconds_t(max(0, $0) * 1_000_000)) },
         alive: @escaping (Int32) -> Bool = { kill($0, 0) == 0 }) {
        self.backend = backend
        self.memory = memory
        clock = now
        wait = pause
        self.alive = alive
    }

    func pause(_ seconds: Double) { wait(seconds) }
    func now() -> Double { clock() }

    var scale: Double { screen()?.scale ?? 1 }
    /// The interface's turn, which an app that supports only portrait keeps while the device turns.
    var orientation: String { (screen()?.interfaceOrientation ?? .portrait).rawValue }

    /// The last read; before any, one read.
    private func screen() -> ScreenRead? { latest ?? (try? freshRead()) }

    func note(_ text: String) {
        if !notes.contains(text) { notes.append(text) }
    }

    /// A gesture ended now: the next read waits for the screen to settle.
    func markGesture() { memory.lastGesture = clock() }

    /// Keeps the front application `stillThere` read, so the `appState` that follows needs no call.
    func keepFront(_ front: FrontApp) { keptFront = front }
}

// MARK: - The app and the system

extension SimulatorDriver {
    /// Foreground when the app is in front, or when a system alert is over it; background when another application is
    /// in front; not running when the app has no process.
    func appState(_ bundleId: String) -> AppRunState {
        launching = false
        let pid: Int32?
        do {
            pid = try appPid(bundleId)
        } catch {
            // A lookup that failed says nothing of the app: the tree read next reports the failure.
            return stateAfterAFailedCall
        }
        guard let pid else { return .notRunning }
        if let front = quickFront(), let state = state(fromFront: front, pid: pid) {
            // A whole read made before this answer is older than it.
            stateRead = nil
            return state
        }
        let outcome = Result { try freshRead() }
        stateRead = outcome
        return state(fromRead: outcome, pid: pid)
    }

    /// The app's state from a whole read: foreground when the app is in front or a system alert is over it. Nothing in
    /// front yet is an app still launching, which `appSnapshot` waits for; any other failure is `appSnapshot`'s to
    /// throw.
    private func state(fromRead outcome: Result<ScreenRead, any Error>, pid: Int32) -> AppRunState {
        switch outcome {
        case .success(let read) where read.root.pid == pid:
            return .foreground
        case .success(let read) where Self.isAlert(read):
            note(Self.behindAlertNote)
            return .foreground
        case .success:
            return .background
        case .failure(let error as BackendError) where error.kind == .nothingInFront:
            launching = true
            return .foreground
        case .failure:
            return stateAfterAFailedCall
        }
    }

    /// The state when a call failed: foreground, so the tree read next reports the failure; background once the
    /// connection is lost, so a wait for the app to leave the front ends at once.
    private var stateAfterAFailedCall: AppRunState { unreachable ? .background : .foreground }

    /// The front application without a whole read, where none would be reused: the answer `stillThere` just had, or,
    /// with input sent since the last read, one `front()`, since the tree read after input settles and reads again
    /// anyway. Nil when the whole read is due. That look past its deadline is no answer, not the end of the request:
    /// an app leaving the front can leave it unanswered for the whole deadline (seen after Home on a busy Mac,
    /// 2026-11-28), while the input has gone out and the next look finds who is in front.
    private func quickFront() -> Result<FrontApp?, any Error>? {
        if let kept = keptFront {
            keptFront = nil
            return .success(kept)
        }
        guard inputSinceRead else { return nil }
        return Result { try call(stallIsNoAnswer: true) { try backend.front() } }
    }

    /// The app's state from the front application alone; nil when SpringBoard is in front, since only a whole read
    /// shows whether an alert is up. Nothing in front yet is an app still launching; a failure is left to the read
    /// that follows, unless the connection is lost.
    private func state(fromFront front: Result<FrontApp?, any Error>, pid: Int32) -> AppRunState? {
        switch front {
        case .success(let found?) where found.isSystem:
            return nil
        case .success(let found?):
            return found.pid == pid ? .foreground : .background
        case .success(nil):
            launching = true
            return .foreground
        case .failure:
            return stateAfterAFailedCall
        }
    }

    /// The app's process: the one last seen while it lives, else the backend's answer, kept for later commands.
    func appPid(_ bundleId: String) throws -> Int32? {
        if let pid = memory.appPids[bundleId], alive(pid) { return pid }
        let pid = try call { try backend.appProcess(bundleId) }
        memory.appPids[bundleId] = pid
        return pid
    }

    /// Whether the app has a process, from `appPid` alone: the one last seen while it lives, which costs no call, else
    /// the backend's answer, so an app relaunched under a new process still runs. `appState` says not running exactly
    /// when `appPid` finds no process; its read says only where the app is, which the engine does not ask around an
    /// action, so that read is not made. A lookup that fails is no answer, and the app is taken to run, as there.
    func appRunning(_ bundleId: String) -> Bool {
        do {
            return try appPid(bundleId) != nil
        } catch {
            return true
        }
    }

    /// What `appSnapshot` throws when its read finds another application in front of an app `appState` called
    /// foreground, as when a tap opened a link in another app. The engine's next look then finds the app in the
    /// background.
    static let notInFront = RunnerFailure(code: RunnerFailure.Code.appNotForeground,
                                          message: "the app is in the background")

    /// The app's tree once it has one; under a system alert, only a root sized to the screen. A root without
    /// children, or nothing in front, is read again every 0.25 s for up to 5 s, and so is another application in front
    /// of an app still launching.
    func appSnapshot(_ bundleId: String) throws -> SnapshotNode {
        try surfaced {
            guard let pid = try appPid(bundleId) else {
                throw RunnerFailure(code: RunnerFailure.Code.internal, message: "\(bundleId) is not running")
            }
            let started = clock()
            var outcome = takeStateRead() ?? Result { try freshRead() }
            while true {
                if let tree = try tree(from: outcome, pid: pid) { return tree }
                guard clock() - started + Self.emptyInterval <= Self.emptyWait else {
                    throw RunnerFailure(code: RunnerFailure.Code.internal, message: Self.emptyTree)
                }
                wait(Self.emptyInterval)
                outcome = Result { try freshRead() }
            }
        }
    }

    /// What one read gives `appSnapshot`: the app's tree, or under a system alert only a root sized to the screen; nil
    /// to read again. Another application in front ends it at once, unless the app was still launching.
    private func tree(from outcome: Result<ScreenRead, any Error>, pid: Int32) throws -> SnapshotNode? {
        if let tree = try Self.appTree(outcome, pid: pid) { return tree }
        guard case .success(let read) = outcome else { return nil }
        if Self.isAlert(read) {
            note(Self.behindAlertNote)
            return Self.standIn(for: read)
        }
        if read.root.pid != pid, !launching { throw Self.notInFront }
        return nil
    }

    /// The app's tree from one read; nil when it is not up yet. A failure other than nothing in front is thrown.
    private static func appTree(_ outcome: Result<ScreenRead, any Error>, pid: Int32) throws -> SnapshotNode? {
        switch outcome {
        case .success(let read):
            return read.root.pid == pid && !read.root.children.isEmpty ? read.root.snapshot : nil
        case .failure(let error as BackendError) where error.kind == .nothingInFront:
            return nil
        case .failure(let error):
            throw error
        }
    }

    /// SpringBoard's tree when it is in front; otherwise only a root sized to the screen, since the tool reads only
    /// the application in front.
    func systemSnapshot() throws -> SnapshotNode {
        try surfaced {
            let read = try takeStateRead()?.get() ?? freshRead()
            if read.frontIsSystem { return read.root.snapshot }
            note(Self.systemOnlyNote)
            return Self.standIn(for: read)
        }
    }

    private func takeStateRead() -> Result<ScreenRead, any Error>? {
        defer { stateRead = nil }
        return stateRead
    }

    /// An application root sized to the screen, with nothing under it, for a tree the tool cannot read. It has no
    /// keyboard focus: saying so keeps the engine from pasting.
    static func standIn(for read: ScreenRead) -> SnapshotNode {
        SnapshotNode(elementType: 2, identifier: "", label: "", value: nil, placeholder: nil,
                     frame: read.root.node.frame, enabled: true, selected: false, children: [], focused: false)
    }
}

// MARK: - Reads and calls

extension SimulatorDriver {
    /// One read of the screen. The first within 1 s of a gesture reads until two reads agree on every frame, for at
    /// most 1 s, and takes the last.
    func freshRead() throws -> ScreenRead {
        let age = memory.lastGesture.map { clock() - $0 }
        memory.lastGesture = nil
        lookedAtScreen = true
        let read: ScreenRead
        if let age, age >= 0, age < Self.settleWindow {
            read = try settledRead()
        } else {
            read = try call { try backend.readScreen(lookup: true) }
        }
        latest = read
        current = read
        inputSinceRead = false
        keptFront = nil
        return read
    }

    private func settledRead() throws -> ScreenRead {
        let started = clock()
        var last = try call { try backend.readScreen(lookup: true) }
        while clock() - started < Self.settleLimit {
            let next = try call { try backend.readScreen(lookup: true) }
            if Self.frames(of: next.root) == Self.frames(of: last.root) { return next }
            last = next
        }
        note(Self.settleNote)
        return last
    }

    private static func frames(of element: ScreenElement) -> [ScreenRect] {
        [element.node.frame] + element.children.flatMap(frames(of:))
    }

    /// One backend call, whose error is kept. After a lost connection or a missed deadline nothing is called: that
    /// error is thrown again. Input (`input`) is marked sent before the call, and makes the reads so far out of date.
    /// With `stallIsNoAnswer`, a missed deadline is thrown but neither kept nor stops later calls.
    func call<Value>(input: Bool = false, stallIsNoAnswer: Bool = false, _ body: () throws -> Value) throws -> Value {
        if let stoppedBy { throw stoppedBy }
        if input {
            inputSent = true
            inputSinceRead = true
            stateRead = nil
            current = nil
            keptFront = nil
        }
        do {
            return try body()
        } catch let error as BackendError {
            if stallIsNoAnswer, error.kind == .deadline { throw error }
            keep(error)
            if error.kind == .unreachable || error.kind == .deadline { stoppedBy = error }
            throw error
        }
    }

    /// One backend call that only spares a step, such as the orientation read before a turn: one that fails is no
    /// answer (nil), so the step goes ahead, and it is neither kept nor stops later calls, a missed deadline
    /// included. A lost connection is kept as `call` keeps it, since nothing more can be asked; nil after it.
    func lookThatMayFail<Value>(_ body: () throws -> Value?) -> Value? {
        guard stoppedBy == nil else { return nil }
        do {
            return try body()
        } catch let error as BackendError where error.kind == .unreachable {
            keep(error)
            stoppedBy = error
            return nil
        } catch {
            return nil
        }
    }

    private func keep(_ error: BackendError) {
        lastError = error
        if error.kind == .unreachable { unreachable = true }
    }

    /// `body`, with a backend's error thrown as the engine's failure, which carries the tool's own words.
    func surfaced<Value>(_ body: () throws -> Value) throws -> Value {
        do {
            return try body()
        } catch let error as BackendError {
            throw RunnerFailure(code: RunnerFailure.Code.internal, message: error.description, issues: [error.message])
        }
    }
}
