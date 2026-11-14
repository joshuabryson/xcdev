import Foundation

/// Touches, keys, and buttons through the simulator's HID daemon. A tap, press, or drag marks the time, so the read
/// after it waits for the screen to settle.
extension SimDriver {
    public func tap(x: Double, y: Double) throws {
        defer { lastGesture = now() }
        try gestures.tap((x: x, y: y), geometry: geometry)
    }

    public func press(x: Double, y: Double, duration: Double) throws {
        defer { lastGesture = now() }
        try gestures.press((x: x, y: y), duration: duration, geometry: geometry)
    }

    public func drag(from: ScreenPoint, to end: ScreenPoint, duration: Double) throws {
        defer { lastGesture = now() }
        try gestures.drag(from: from, to: end, duration: duration, geometry: geometry)
    }

    /// The text as key strokes. A character with no key refuses the whole text before any key is sent, naming each
    /// such character once, so a field is never left half typed.
    public func typeText(_ text: String) throws {
        switch KeyTable.strokes(for: text) {
        case .success(let strokes):
            try gestures.keys(strokes)
        case .failure(let gap):
            let characters = gap.characters.map(String.init).joined(separator: " ")
            throw RunnerFailure(code: RunnerFailure.Code.unsupported,
                                message: "this text has characters xcd cannot type yet: \(characters); "
                                    + "\(Self.useRunner) for it")
        }
    }

    public func pressKey(_ key: String, command: Bool) throws {
        guard let stroke = KeyTable.named(key, command: command) else {
            throw RunnerFailure(code: RunnerFailure.Code.unsupported,
                                message: "xcd cannot press the key \(key.debugDescription) yet; "
                                    + "\(Self.useRunner) for it")
        }
        try gestures.keys([stroke])
    }

    public func setPasteboard(text: String) {
        // Never needed: the engine pastes only when focus is unknown, and this driver always reports focus.
    }

    /// The image pasteboard goes through the runner (R5).
    public func setPasteboard(image: Data) -> Bool { false }

    /// Home; the action and camera buttons go through the runner (R6).
    public func pressButton(_ button: HardwareButton) throws -> Bool {
        guard button == .home else {
            throw RunnerFailure(code: RunnerFailure.Code.unsupported,
                                message: "the \(button) button goes through the runner for now; \(Self.useRunner)")
        }
        try gestures.sender.button(usage: Self.homeUsage, down: true)
        pause(Self.homeHold)
        try gestures.sender.button(usage: Self.homeUsage, down: false)
        return true
    }

    public func rotate(to orientation: DeviceOrientation) throws {
        throw RunnerFailure(code: RunnerFailure.Code.unsupported,
                            message: "rotation goes through the runner for now; \(Self.useRunner)")
    }
}
