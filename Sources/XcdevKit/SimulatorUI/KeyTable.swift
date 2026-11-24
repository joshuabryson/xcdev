import Foundation

/// One key press: a usage on page 7, with shift or command held around it.
public struct KeyStroke: Equatable, Sendable {
    public let usage: Int
    public let shift: Bool
    public let command: Bool

    public init(usage: Int, shift: Bool, command: Bool) {
        self.usage = usage
        self.shift = shift
        self.command = command
    }
}

/// The characters the table has no key for.
struct KeyTableGap: Error, Equatable {
    let characters: [Character]
}

/// Text to HID keyboard usages for a US layout, and the named keys the engine sends.
enum KeyTable {
    static let shiftUsage = 0xE1
    static let commandUsage = 0xE3

    private static let unshifted: [Character: Int] = {
        var table: [Character: Int] = [:]
        for (offset, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() { table[letter] = 0x04 + offset }
        for (offset, digit) in "1234567890".enumerated() { table[digit] = 0x1E + offset }
        let punctuation: [(Character, Int)] = [
            (" ", 0x2C), ("-", 0x2D), ("=", 0x2E), ("[", 0x2F), ("]", 0x30), ("\\", 0x31), (";", 0x33), ("'", 0x34),
            ("`", 0x35), (",", 0x36), (".", 0x37), ("/", 0x38),
        ]
        for (character, usage) in punctuation { table[character] = usage }
        return table
    }()

    /// Each shifted symbol over the unshifted key it shares.
    private static let shifted: [Character: Character] = Dictionary(
        uniqueKeysWithValues: zip("!@#$%^&*()_+{}|:\"~<>?", "1234567890-=[]\\;'`,./"))

    /// Return, Delete, Tab, and UIKit's arrow characters (up, down, left, right).
    private static let namedKeys: [Character: Int] = [
        "\r": 0x28, "\n": 0x28, "\u{8}": 0x2A, "\t": 0x2B,
        "\u{F700}": 0x52, "\u{F701}": 0x51, "\u{F702}": 0x50, "\u{F703}": 0x4F,
    ]

    /// Strokes for `text`, or every character (once, in order) the table cannot type.
    static func strokes(for text: String) -> Result<[KeyStroke], KeyTableGap> {
        var strokes: [KeyStroke] = []
        var missing: [Character] = []
        for character in text {
            if let stroke = stroke(for: character) {
                strokes.append(stroke)
            } else if !missing.contains(character) {
                missing.append(character)
            }
        }
        return missing.isEmpty ? .success(strokes) : .failure(KeyTableGap(characters: missing))
    }

    /// The stroke for a key named by its character: a letter or digit for a chord, or Delete, Return, Tab, an arrow.
    static func named(_ key: String, command: Bool) -> KeyStroke? {
        guard key.count == 1, let character = key.first else { return nil }
        let usage = namedKeys[character] ?? key.lowercased().first.flatMap { unshifted[$0] }
        return usage.map { KeyStroke(usage: $0, shift: false, command: command) }
    }

    private static func stroke(for character: Character) -> KeyStroke? {
        if let usage = namedKeys[character] ?? unshifted[character] {
            return KeyStroke(usage: usage, shift: false, command: false)
        }
        if let base = shifted[character], let usage = unshifted[base] {
            return KeyStroke(usage: usage, shift: true, command: false)
        }
        if character.isUppercase, let lower = character.lowercased().first, let usage = unshifted[lower] {
            return KeyStroke(usage: usage, shift: true, command: false)
        }
        return nil
    }
}
