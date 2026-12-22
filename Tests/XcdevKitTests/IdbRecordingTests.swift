import Foundation
import Testing
@testable import XcdevKit

/// idb's recorded answers on each fixture screen (`Fixtures/Idb/<screen>`), read through `IdbBackend`, against the
/// screens saved from them (`Fixtures/Screens/<screen>.json`): the inputs of the tests every simulator backend must
/// pass. With `XCD_WRITE_SCREENS=1` the test writes the saved screens instead, and fails, so it is never left on; the
/// written files are reviewed by hand before they are committed.
@Suite struct IdbRecordingTests {
    static let writing = ProcessInfo.processInfo.environment["XCD_WRITE_SCREENS"] == "1"

    /// `Fixtures/Screens` in the source tree: the tests read the copy in the test bundle.
    static let screensFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Screens")

    @Test(arguments: IdbRecording.screens)
    func eachRecordingTranslatesToItsSavedScreen(_ screen: String) async throws {
        let calls = try IdbRecording.calls(screen)
        let springBoardPid = IdbRecording.springBoardPid(screen)
        let read = try await IdbRecording.run(calls, springBoardPid: springBoardPid) {
            try $0.readScreen(lookup: false)
        }.get()
        if Self.writing {
            try FileManager.default.createDirectory(at: Self.screensFolder, withIntermediateDirectories: true)
            // One line, as the other saved trees are: indenting a tree this deep would make most of the file spaces.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try (encoder.encode(read) + Data("\n".utf8)).write(to: Self.screensFolder.appendingPathComponent(
                "\(screen).json"))
            Issue.record("wrote Fixtures/Screens/\(screen).json: review it, then run again without XCD_WRITE_SCREENS")
            return
        }
        let saved = try JSONDecoder().decode(ScreenRead.self, from: Data(Fixture.string("Screens/\(screen).json").utf8))
        #expect(read == saved, "\(screen): \(Self.firstDifference(saved, read))")
    }

    /// Where two reads first differ, to say what changed.
    static func firstDifference(_ saved: ScreenRead, _ read: ScreenRead) -> String {
        var savedHead = saved
        var readHead = read
        savedHead.root.children = []
        readHead.root.children = []
        if savedHead != readHead { return "saved \(savedHead), read \(readHead)" }
        let (was, now) = (IdbRecording.flat(saved.root), IdbRecording.flat(read.root))
        for (index, pair) in zip(was, now).enumerated()
        where pair.0.node != pair.1.node || pair.0.pid != pair.1.pid || pair.0.children.count != pair.1.children.count {
            return "#\(index): saved \(IdbRecording.describe(pair.0)), read \(IdbRecording.describe(pair.1))"
        }
        return "\(now.count) elements, \(was.count) saved"
    }
}

/// idb's recordings, and backends over them, for the idb backend's tests. Every backend is made and called on the
/// engine's thread, as the engine makes its calls.
enum IdbRecording {
    /// Every recorded screen.
    static let screens = [
        "sample", "controls-top", "controls-presented", "touch", "touch-landscape-left", "lists", "web", "home",
        "photos-alert", "keyboard", "duo-closed", "duo-open", "duo-home-closed", "duo-home-open",
        "duo-photos-alert-open",
    ] + presented

    /// The Controls tab with its sheet, its alert or its confirmation dialog open, recorded in a later boot than the
    /// other iPhone screens (`PRESENTED=1 scripts/record-idb-fixtures.sh`).
    static let presented = ["controls-sheet", "controls-alert", "controls-dialog"]

    /// SpringBoard's pid in the iPhone recordings: the front application's on the Home Screen and under the Photos
    /// alert, which were read in the same boot as the app's screens. The Duo's Home Screens and Photos alert were read
    /// in a boot of their own, and its app screens' recordings name no SpringBoard; nor do the presented screens'.
    static func springBoardPid(_ screen: String) -> Int32? {
        if screen.hasPrefix("duo-home") || screen.hasPrefix("duo-photos-alert") { return 35198 }
        return screen.hasPrefix("duo-") || presented.contains(screen) ? nil : 70720
    }

    static func calls(_ screen: String) throws -> FakeCompanionCalls {
        try FakeCompanionCalls(recording: Fixture.url("Idb/\(screen)"))
    }

    /// Makes a backend over `calls` on the engine's thread and runs `body` with it there.
    static func run<T: Sendable>(_ calls: FakeCompanionCalls, springBoardPid: Int32? = 70720,
                                 replyChecked: Bool = false,
                                 now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                                 _ body: @escaping @Sendable (IdbBackend) throws -> T) async -> Result<T, any Error> {
        await EngineThread.timed {
            let backend = IdbBackend(calls: calls, replyChecked: replyChecked, springBoardPid: springBoardPid,
                                     waitMargin: .patient, now: now)
            return try body(backend)
        }.result
    }

    /// The error `body` throws, as a `BackendError`; nil when it throws none.
    static func error(_ body: () throws -> Void) -> BackendError? {
        do {
            try body()
            return nil
        } catch {
            return error as? BackendError ?? BackendError(kind: .failed, step: "test", message: "\(error)")
        }
    }

    /// The accessibility requests the companion was sent, in order.
    static func requests(_ calls: FakeCompanionCalls) -> [Idb_AccessibilityInfoRequest] {
        calls.calls.compactMap { call in
            guard case .accessibilityInfo(let request) = call else { return nil }
            return request
        }
    }

    /// A COMPLETE reply from ax-coresimulator for xctest, with the screen's rotation, its scale 2, and its display
    /// when `display` names one.
    static func reply(rotation: Int = 0, display: String? = nil,
                      elements: String = #"[{"type": "Application", "pid": 5}]"#) -> String {
        let uniqueID = display.map { #", "unique_id": "\#($0)""# } ?? ""
        let screen = #"{"width": 100, "height": 200, "display": {"rotation": \#(rotation), "scale": 2\#(uniqueID)}}"#
        return #"{"backend": "ax-coresimulator", "client": {"type": "xctest"}, "screen": \#(screen), "#
            + #""elements": \#(elements)}"#
    }

    /// The recorded point reads of `screen` (`point-<n>`), each with its file's name.
    static func points(_ screen: String) throws -> [(name: String, point: ScreenPoint)] {
        let data = Data(Fixture.string("Idb/\(screen)/calls.json").utf8)
        let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return entries.compactMap { entry in
            guard let file = entry["file"] as? String, file.hasPrefix("point-"),
                  let point = (entry["request"] as? [String: Any])?["point"] as? [String: Double],
                  let x = point["x"], let y = point["y"] else { return nil }
            return (String(file.dropLast(".ax.json".count)), ScreenPoint(x: x, y: y))
        }
    }

    /// A point where idb's point read and its full read do not give the same element, and why.
    struct PointGap {
        let screen: String
        let name: String
        let reason: String
    }

    static let pointGaps = [
        PointGap(screen: "controls-top", name: "point-4",
                 reason: "the level slider's centre: the point read gives the slider's thumb, which the full read "
                    + "does not list"),
        PointGap(screen: "keyboard", name: "point-4",
                 reason: "just above the keyboard: the point read gives the keyboard's suggestion bar, which the "
                    + "full read does not list"),
        PointGap(screen: "keyboard", name: "point-7",
                 reason: "the keyboard's bottom row between its keys: the point read gives the part holding the Emoji "
                    + "and Dictate keys, which, read alone, holds the most keys and so is taken for the keyboard; in "
                    + "the full read the keyboard is the part with the letter keys"),
    ]

    /// `root` and every element under it, depth first.
    static func flat(_ root: ScreenElement) -> [ScreenElement] {
        [root] + root.children.flatMap(flat)
    }

    static func near(_ one: ScreenRect, _ other: ScreenRect) -> Bool {
        [one.x - other.x, one.y - other.y, one.w - other.w, one.h - other.h].allSatisfy { abs($0) <= 0.5 }
    }

    /// The same element to the engine's ref taps: role, identifier, label, enabled, and process.
    static func same(_ one: ScreenElement, _ other: ScreenElement) -> Bool {
        one.node.elementType == other.node.elementType && one.node.identifier == other.node.identifier
            && one.node.label == other.node.label && one.node.enabled == other.node.enabled && one.pid == other.pid
    }

    static func describe(_ element: ScreenElement) -> String {
        let node = element.node
        return "\(ElementRole.name(for: node.elementType)) \"\(node.label)\" id=\"\(node.identifier)\" "
            + "enabled=\(node.enabled) pid=\(element.pid) at \(node.frame.text)"
    }
}
