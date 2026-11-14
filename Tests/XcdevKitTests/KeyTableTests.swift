import Foundation
import Testing
@testable import XcdevKit

@Suite struct KeyTableTests {
    func stroke(_ usage: Int, shift: Bool = false) -> KeyStroke {
        KeyStroke(usage: usage, shift: shift, command: false)
    }

    /// The characters a failed lookup names; fails the test when the text was typeable.
    func gap(_ text: String) throws -> KeyTableGap {
        guard case .failure(let gap) = KeyTable.strokes(for: text) else {
            throw Missing()
        }
        return gap
    }

    struct Missing: Error {}

    @Test func asciiTextBecomesStrokesWithShift() throws {
        let strokes = try KeyTable.strokes(for: "Hi!").get()
        #expect(strokes == [stroke(0x0B, shift: true), stroke(0x0C), stroke(0x1E, shift: true)])
    }

    @Test func everyPrintableAsciiCharacterHasAStroke() throws {
        let printable = String((0x20...0x7E).map { Character(UnicodeScalar($0)!) })
        #expect(try KeyTable.strokes(for: printable).get().count == printable.count)
    }

    @Test func symbolsShareTheKeyOfTheirUnshiftedForm() throws {
        let strokes = try KeyTable.strokes(for: "-_[{").get()
        #expect(strokes == [stroke(0x2D), stroke(0x2D, shift: true), stroke(0x2F), stroke(0x2F, shift: true)])
    }

    @Test func textOutsideTheKeyTableNamesEveryMissingCharacter() throws {
        #expect(try gap("héllo 日本") == KeyTableGap(characters: ["é", "日", "本"]))
        #expect(try gap("ééé") == KeyTableGap(characters: ["é"]))
    }

    @Test func newlineAndTabAreReturnAndTab() throws {
        #expect(try KeyTable.strokes(for: "\n\t").get() == [stroke(0x28), stroke(0x2B)])
    }

    @Test func namedKeysCoverTheEnginesKeys() {
        #expect(KeyTable.named("a", command: true) == KeyStroke(usage: 0x04, shift: false, command: true))
        #expect(KeyTable.named("\u{8}", command: false)?.usage == 0x2A)
        #expect(KeyTable.named("\r", command: false)?.usage == 0x28)
        #expect(KeyTable.named("\t", command: false)?.usage == 0x2B)
        let arrows = ["\u{F700}", "\u{F701}", "\u{F702}", "\u{F703}"]
        #expect(arrows.compactMap { KeyTable.named($0, command: false)?.usage } == [0x52, 0x51, 0x50, 0x4F])
        #expect(KeyTable.named("é", command: false) == nil && KeyTable.named("ab", command: false) == nil)
    }
}
