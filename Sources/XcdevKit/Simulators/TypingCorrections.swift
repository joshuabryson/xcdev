import Foundation

/// Autocorrection and auto-capitalization off on xcd's own clones (R15), so `ui type` enters exactly the text it is
/// given: with them on, `ui type --clear --submit new` read "New" in 2 of 4 night runs (13a).
extension SimctlClient {
    /// Turns off autocorrection and auto-capitalization in the simulator's keyboard settings. xcd calls it before
    /// each boot it makes of one of its own clones, and never on another simulator. It is safe to repeat.
    ///
    /// Measured on iOS 27.2 (plan 13b, Task 12):
    /// - The keyboard reads both switches from `com.apple.keyboard.preferences`, where Settings writes them; the
    ///   same keys in `com.apple.Preferences` change nothing.
    /// - Written into the device's file while it is shut down, before its first boot or a later one, both are off
    ///   from that boot on, in every app and in Settings, with nothing posted.
    /// - The file is written here, not with `defaults write <path>`: on macOS 27.2 a `defaults write` to a path in
    ///   the home folder's `Library` writes the Mac's own domain of that name instead.
    ///
    /// The file is read first and written only when a switch is not already off, with every other key kept, so a
    /// clone already set costs one read of a small file and no process. A device with no folder in the device set
    /// is left alone, and a file that cannot be read is never replaced.
    public func turnOffTypingCorrections(udid: String) async throws {
        let data = devicesDirectory + "/" + udid + "/data"
        guard FileManager.default.fileExists(atPath: data) else { return }
        let folder = data + "/Library/Preferences"
        let file = folder + "/" + Self.keyboardDomain + ".plist"
        var settings = try Self.keyboardSettings(at: file)
        guard Self.typingCorrectionKeys.contains(where: { settings[$0] as? Bool != false }) else { return }
        for key in Self.typingCorrectionKeys { settings[key] = false }
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
                .write(to: URL(fileURLWithPath: file), options: .atomic)
        } catch {
            throw XcdError(.simulatorFailed, "could not turn off typing corrections in \(file)",
                           details: [error.localizedDescription])
        }
    }

    /// The keyboard's settings in `file`; none when the device has never written them.
    private static func keyboardSettings(at file: String) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: file) else { return [:] }
        let contents = try? Data(contentsOf: URL(fileURLWithPath: file))
        guard let contents,
              let settings = try? PropertyListSerialization.propertyList(from: contents, format: nil) as? [String: Any]
        else {
            throw XcdError(.simulatorFailed, "could not read the keyboard settings in \(file)")
        }
        return settings
    }

    /// The domain the keyboard and Settings keep the switches in (iOS 27.2).
    static let keyboardDomain = "com.apple.keyboard.preferences"
    static let typingCorrectionKeys = ["KeyboardAutocorrection", "KeyboardAutocapitalization"]
}
