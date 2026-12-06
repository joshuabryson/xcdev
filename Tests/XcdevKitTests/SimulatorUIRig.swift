import Foundation
import Synchronization
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// idb's companion as a test scripts it: the recorded answers of one screen (`Fixtures/Idb/<screen>`) for reads, every
/// touch, key, button, and turn taken and logged, and the test's own reply or error for any call it picks. With
/// `afterInput`, the screen of that recording is the one in front once a touch, key, or button has been sent.
final class ScriptedCompanion: CompanionCalls {
    /// What the test does with a call before the recording answers it: nil lets the recording answer (an input call is
    /// then taken), another reply answers it instead, and `.failure` throws.
    typealias Script = @Sendable (FakeCompanionCalls.Call) throws -> FakeCompanionCalls.Reply?

    private let screen: Mutex<FakeCompanionCalls>
    private let afterInput: FakeCompanionCalls?
    private let script: Script
    private let log = Mutex<[FakeCompanionCalls.Call]>([])

    init(_ screen: String = "sample", afterInput: String? = nil, script: @escaping Script = { _ in nil }) throws {
        self.screen = Mutex(try FakeCompanionCalls(recording: Fixture.url("Idb/\(screen)")))
        self.afterInput = try afterInput.map { try FakeCompanionCalls(recording: Fixture.url("Idb/\($0)")) }
        self.script = script
    }

    /// The recording that answers now.
    private var recording: FakeCompanionCalls { screen.withLock { $0 } }

    /// From now on the recording of `screen` answers, as when the app went to another screen.
    func show(_ screen: String) throws {
        let recording = try FakeCompanionCalls(recording: Fixture.url("Idb/\(screen)"))
        self.screen.withLock { $0 = recording }
    }

    /// Every call, in order.
    var calls: [FakeCompanionCalls.Call] { log.withLock { $0 } }

    /// The event streams sent: one per touch, key run, or button press.
    var hidStreams: [[Idb_HIDEvent]] {
        calls.compactMap { call in
            guard case .hid(let events) = call else { return nil }
            return events
        }
    }

    /// The whole reads of the screen: neither a point read nor the front application's.
    var screenReads: Int {
        calls.filter { call in
            guard case .accessibilityInfo(let request) = call else { return false }
            return request.keys == IdbBackend.keys && !request.hasPoint
        }.count
    }

    private func scripted(_ call: FakeCompanionCalls.Call) throws -> FakeCompanionCalls.Reply? {
        log.withLock { $0.append(call) }
        let reply = try script(call)
        if case .failure(let error)? = reply { throw error }
        return reply
    }

    func accessibilityInfo(_ request: Idb_AccessibilityInfoRequest, deadline: Duration) async throws -> String {
        if case .json(let json)? = try scripted(.accessibilityInfo(request)) { return json }
        return try await recording.accessibilityInfo(request, deadline: deadline)
    }

    func hid(_ events: [Idb_HIDEvent], deadline: Duration) async throws {
        _ = try scripted(.hid(events))
        if let afterInput { screen.withLock { $0 = afterInput } }
    }

    func getOrientation(deadline: Duration) async throws -> Idb_GetOrientationResponse.Orientation {
        if case .orientation(let orientation)? = try scripted(.getOrientation) { return orientation }
        return try await recording.getOrientation(deadline: deadline)
    }

    func setOrientation(_ orientation: Idb_HIDEvent.HIDOrientationType, deadline: Duration) async throws {
        _ = try scripted(.setOrientation(orientation))
    }

    func listApps(deadline: Duration) async throws -> [Idb_InstalledAppInfo] {
        if case .apps(let apps)? = try scripted(.listApps) { return apps }
        return try await recording.listApps(deadline: deadline)
    }

    func describe(deadline: Duration) async throws -> Idb_TargetDescription {
        if case .target(let target)? = try scripted(.describe) { return target }
        return try await recording.describe(deadline: deadline)
    }

    /// Answered only by the script: the recordings hold no hinge angle.
    func hingeAngle(deadline: Duration) async throws -> Double {
        if case .angle(let angle)? = try scripted(.hingeAngle) { return angle }
        throw FakeCompanionCalls.Unrecorded(call: .hingeAngle)
    }
}

/// A UI service that drives the `iphone` clone through idb's companion, over fakes: FakeSimulators makes and boots the
/// clone, a companion is a fake process whose socket takes connections once it has started, and the test gives each
/// companion's calls (`companions`, in the order the companions start; the last serves any later one). The build
/// record names the sample app of the recordings, so a command without `--bundle` drives it. A class, so a test can
/// pass `&rig.ctx` while it calls `rig.service`.
final class SimulatorUIRig {
    static let bundle = "dev.xcdev.SampleApp"
    /// SpringBoard's pid in the recordings, which a companion's start looks up.
    static let springBoard: Int32 = 70720
    static let executable = "/opt/test/bin/idb_companion"
    static let yaml = """
    version: 1
    project: App.xcodeproj
    defaultDevice: iphone
    devices:
      iphone: { type: "iPhone 18 Pro" }
    """
    static let started = Date(timeIntervalSince1970: 1_791_100_000)
    static let options = UIOptions(device: nil, bundle: nil, system: false, role: nil, index: nil, timeout: .seconds(2))

    /// A catalog with the Duo and a phone on one runtime the fake Xcode's SDK supports (iOS 27.0).
    static let duoCatalog = """
    {
      "devicetypes" : [
        { "name" : "iPhone 18 Pro", \
    "identifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro", "productFamily" : "iPhone" },
        { "name" : "iPhone Duo", \
    "identifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo", "productFamily" : "iPhone" }
      ],
      "runtimes" : [
        { "name" : "iOS 27.0", "identifier" : "com.apple.CoreSimulator.SimRuntime.iOS-27-0", \
    "version" : "27.0", "platform" : "iOS",
          "isAvailable" : true, "buildversion" : "25A5295e",
          "supportedDeviceTypes" : [
            { "identifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro", \
    "name" : "iPhone 18 Pro", "productFamily" : "iPhone" },
            { "identifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo", \
    "name" : "iPhone Duo", "productFamily" : "iPhone" } ] }
      ],
      "devices" : { "com.apple.CoreSimulator.SimRuntime.iOS-27-0" : [] }
    }
    """

    let worktree: FakeWorktree
    let detached: FakeDetachedProcesses
    /// The record each request's client was made for, in order.
    let made: Shared<[CompanionRecord]>
    /// The processes that have ended, as the service's check of SpringBoard and of the app sees them.
    let ended: Shared<Set<Int32>>
    /// The driver's clock, which moves only when the driver pauses.
    let clock: Shared<Double>
    var service: UIService
    var ctx: WorktreeContext

    /// `executable` is where `idb_companion` is installed; `onStart` runs as each companion starts, and one that throws
    /// fails that start. `yaml` and `catalog` give another worktree config and simulator catalog, such as one with the
    /// iPhone Duo.
    init(_ companions: [any CompanionCalls], executable: String = SimulatorUIRig.executable,
         yaml: String = SimulatorUIRig.yaml, catalog: String? = nil,
         onStart: @escaping @Sendable () throws -> Void = {}) throws {
        let worktree = FakeWorktree(prefix: "xcd ui idb")
        _ = try FakeSimulators(runner: worktree.runner, catalogJSON: catalog ?? Fixture.string("simctl-list.json"),
                               devicesDirectory: worktree.root + "/sims")
        worktree.runner.stub(["ps"], stdout: "")
        worktree.runner.stub(["xcrun", "simctl", "spawn"], stdout: Self.launchctl(Self.springBoard))
        let listening = Shared(Set<String>())
        let detached = FakeDetachedProcesses(onStart: { invocation, _ in
            try onStart()
            guard let flag = invocation.arguments.firstIndex(of: "--grpc-domain-sock") else { return }
            listening.change { $0.insert(invocation.arguments[flag + 1]) }
        })
        let paths = GlobalPaths(base: worktree.root + "/home")
        let provisioner = DeviceProvisioner(runner: worktree.runner, globalPaths: paths,
                                        devicesDirectory: worktree.root + "/sims")
        var service = UIService(provisioner: provisioner, detached: detached, sleep: Instant.sleep)
        let socketFolder = "/tmp/xcu-\(UUID().uuidString.prefix(8))/"   // short: a socket path has 103 bytes
        service.companions = CompanionSupervisor(
            detached: detached, runner: worktree.runner, globalPaths: paths,
            environment: ["PATH": (executable as NSString).deletingLastPathComponent], tempFolder: { socketFolder },
            accepts: { listening.value.contains($0) }, now: { Self.started }, sleep: Instant.sleep,
            isExecutable: { $0 == executable })
        let made = Shared<[CompanionRecord]>([])
        service.makeCalls = { record in
            made.change { $0.append(record) }
            let index = detached.starts.firstIndex { $0.identity.pid == record.pid } ?? 0
            return companions[min(index, companions.count - 1)]
        }
        service.waitMargin = .patient
        let (clock, ended) = (Shared(1_000.0), Shared(Set<Int32>()))
        service.driverSystem = .standingStill(clock, ended: ended)
        let ctx = try worktree.context(yaml)
        var state = AppState()
        let product = AppProduct(path: "/A.app", bundleId: Self.bundle, executableName: "SampleApp",
                                 platform: "iphonesimulator")
        state.builds["iphone"] = BuildRecord(scheme: "App", configuration: nil, product: product, finishedAt: Date())
        try AppStateStore.save(state, ctx.paths)
        self.worktree = worktree
        self.detached = detached
        self.made = made
        self.ended = ended
        self.clock = clock
        self.service = service
        self.ctx = ctx
    }

    /// `launchctl list` in a clone whose SpringBoard has `pid`.
    static func launchctl(_ pid: Int32) -> String {
        "PID\tStatus\tLabel\n-\t0\tcom.apple.cfprefsd.xpc.daemon\n\(pid)\t0\tcom.apple.SpringBoard\n"
    }

    /// The clone's udid, once a command has made it.
    func udid() throws -> String { try #require(ctx.state.devices["iphone"]?.udid) }

    func files() throws -> DeviceFiles { DeviceFiles(udid: try udid(), globalPaths: service.companions.globalPaths) }

    /// The clone's companion record as it is on disk.
    func record() throws -> CompanionRecord? { service.companions.record(udid: try udid()) }

    /// The command lines the fake runner ran after the first `count`.
    func commands(after count: Int) -> [String] { Array(worktree.runner.commandLines.dropFirst(count)) }

    func remove() { worktree.remove() }
}
