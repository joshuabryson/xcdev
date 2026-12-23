import Foundation

/// Touches, keys, buttons, and turns, each sent to the backend once. A touch marks the time, so the read after it
/// waits for the screen to settle.
extension SimulatorDriver {
    /// After a turn, the device's own orientation is looked at every 0.1 s for up to 2 s.
    static let turnWait = 2.0
    static let turnInterval = 0.1
    static let turnNote = "the device did not report the turn within 2 s"
    /// How long a turn waits after the device reports it, for the interface to finish turning. idb's companion reports
    /// the new orientation at once, while UIKit ignores touches until the interface has turned: by hand on iOS 27.2
    /// (2026-11-27), a tab tapped right after `ui rotate portrait` was reported tapped and did not change (2 of 2),
    /// and one tapped 0.6 s later did (1 of 1). A shorter wait is unmeasured.
    static let interfaceTurnTime = 0.6

    func tap(x: Double, y: Double) throws {
        try touch(.tap(ScreenPoint(x: x, y: y)))
    }

    func press(x: Double, y: Double, duration: Double) throws {
        try touch(.hold(ScreenPoint(x: x, y: y), seconds: duration))
    }

    func drag(from: ScreenPoint, to end: ScreenPoint, duration: Double) throws {
        try touch(.drag(from: from, to: end, seconds: duration))
    }

    func stoppingDrag(from: ScreenPoint, to end: ScreenPoint, duration: Double) throws {
        try touch(.stoppingDrag(from: from, to: end, seconds: duration))
    }

    private func touch(_ touch: Touch) throws {
        settleBeforeAPointTouch()
        try surfaced {
            try call(input: true) {
                defer { markGesture() }
                try backend.touch(touch)
            }
        }
    }

    /// A touch this command aimed without looking at the screen (a point), within 1 s of the last gesture, which the
    /// ref file carries from the command before: the content may still be moving after a swipe, so the screen is read
    /// until it settles first, by the settle rule's own read (spec §7). Any other touch makes no call here: one aimed
    /// at an element already read the screen, which took the gesture's time. A read that fails leaves the touch to go
    /// out, as the read before a point tap used to.
    private func settleBeforeAPointTouch() {
        guard !lookedAtScreen, let last = memory.lastGesture else { return }
        let age = clock() - last
        guard age >= 0, age < Self.settleWindow else { return }
        _ = try? freshRead()
    }

    /// The text as key strokes. Text with a character the key table has no key for is refused before any key is sent,
    /// so a field is never left half typed.
    func typeText(_ text: String) throws {
        switch KeyTable.strokes(for: text) {
        case .failure(let gap):
            throw Self.refusing(gap)
        case .success(let strokes):
            guard !strokes.isEmpty else { return }
            try surfaced { try call(input: true) { try backend.keys(strokes) } }
        }
    }

    /// The engine asks this before it taps a field or selects its text for `--clear`.
    func refusal(forText text: String) -> RunnerFailure? {
        guard case .failure(let gap) = KeyTable.strokes(for: text) else { return nil }
        return Self.refusing(gap)
    }

    /// The refusal of text the key table cannot type, naming the first character it has no key for.
    private static func refusing(_ gap: KeyTableGap) -> RunnerFailure {
        let first = gap.characters.first.map(String.init) ?? ""
        return RunnerFailure(code: RunnerFailure.Code.unsupported, message: "\(untypeable); it cannot type: \(first)")
    }

    /// The engine presses only keys the table names: Return, Delete, and Command with a letter.
    func pressKey(_ key: String, command: Bool) throws {
        guard let stroke = KeyTable.named(key, command: command) else {
            throw RunnerFailure(code: RunnerFailure.Code.badRequest,
                                message: "the UI driver has no key for \(key.debugDescription)")
        }
        try surfaced { try call(input: true) { try backend.keys([stroke]) } }
    }

    /// False for a button the backend does not have, which the engine reports as unsupported.
    func pressButton(_ button: HardwareButton) throws -> Bool {
        guard backend.capabilities.buttons.contains(button) else { return false }
        try surfaced { try call(input: true) { try backend.press(button) } }
        return true
    }

    /// Turns the device, waits for it to report the turn, then waits `interfaceTurnTime` for the interface, so the
    /// command returns once a touch would land, as the old UI runner's turn did. A device already in that
    /// orientation is not turned and nothing is waited for; a read of it that fails leaves it unknown, and the turn
    /// is sent. A turn that never shows is noted, not failed, and not waited for further: the interface of an app
    /// that supports only portrait stays portrait, and the tree's orientation is the interface's.
    func rotate(to orientation: DeviceOrientation) throws {
        guard backend.capabilities.rotates else {
            throw RunnerFailure(code: RunnerFailure.Code.unsupported, message: "the UI driver cannot turn this device")
        }
        try surfaced {
            if lookThatMayFail({ try backend.deviceOrientation() }) == orientation { return }
            try call(input: true) { try backend.setOrientation(orientation) }
            if try turnShows(orientation) {
                wait(Self.interfaceTurnTime)
            } else {
                note(Self.turnNote)
            }
        }
    }

    /// Whether the device reports `orientation` within 2 s. A look that fails is a turn not seen, unless the
    /// connection is lost: the turn was sent, and is never sent again.
    private func turnShows(_ orientation: DeviceOrientation) throws -> Bool {
        let started = clock()
        while true {
            do {
                if try call({ try backend.deviceOrientation() }) == orientation { return true }
            } catch {
                if unreachable { throw error }
                return false
            }
            guard clock() - started + Self.turnInterval <= Self.turnWait else { return false }
            wait(Self.turnInterval)
        }
    }

    /// Never needed: the engine pastes only when focus is unknown, and the backend reports focus on every element.
    func setPasteboard(text: String) {
        // Nothing to do; see above.
    }

    /// The backend has no pasteboard call.
    func setPasteboard(image: Data) -> Bool { false }
}
