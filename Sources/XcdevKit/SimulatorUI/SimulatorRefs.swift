import Foundation

/// What the driver keeps between commands.
struct DriverMemory: Codable, Equatable, Sendable {
    /// `ProcessInfo.systemUptime` when the last gesture ended.
    var lastGesture: Double?
    /// Bundle id to the pid last seen.
    var appPids: [String: Int32]

    static let empty = DriverMemory(lastGesture: nil, appPids: [:])
}

/// The engine's ref table and the driver's memory between two xcd commands on a simulator: xcd exits after each.
struct SimulatorRefs: Codable, Equatable, Sendable {
    var refs: [String: RefSignature]
    var lastRef: Int
    var refNodes: [String: FlatNode]
    var refScreen: ScreenRect?
    var memory: DriverMemory
    /// The companion's boot time when saved: refs from an earlier boot mean nothing.
    var bootedAt: Double?

    static let empty = SimulatorRefs(refs: [:], lastRef: 0, refNodes: [:], refScreen: nil, memory: .empty,
                                     bootedAt: nil)
}

enum SimulatorRefStore {
    static func file(_ paths: WorktreePaths, device: String) -> String {
        paths.stateDirectory + "/ui-sim-\(device).json"
    }

    /// A file that is missing, unreadable, or saved under another boot is an empty table: every old ref is then
    /// unknown, which is the safe answer.
    static func load(_ file: String, bootedAt: Double) -> SimulatorRefs {
        let refs = load(file)
        return refs.bootedAt == bootedAt ? refs : .empty
    }

    /// The table under whatever boot it was saved; an empty one for a file that is missing or unreadable. A batch
    /// loads it before it knows the companion, and each of its requests checks the boot.
    static func load(_ file: String) -> SimulatorRefs {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              let refs = try? JSONCoding.decoder.decode(SimulatorRefs.self, from: data) else {
            return .empty
        }
        return refs
    }

    static func save(_ refs: SimulatorRefs, to file: String) throws {
        try Disk.makeFolder((file as NSString).deletingLastPathComponent)
        try JSONCoding.encoder(pretty: true).encode(refs).write(to: URL(fileURLWithPath: file), options: .atomic)
    }

    static func forget(_ file: String) { Disk.remove(file) }
}
