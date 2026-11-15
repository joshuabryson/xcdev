import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// Text the key table cannot type, refused by the engine before it sends anything.
extension SimDriverTests {
    /// A focused text field, with no keyboard on screen.
    static func focusedField() -> FakeAXElement {
        FakeAXElement(pid: 10, values: [61: 49, 25: "name", 33: "", 21: NSValue(rect: goFrame), 28: true])
    }

    /// No focusing tap, no Command-A for `--clear`, and no key: the field is never left half typed or selected.
    @Test func refusedTextSendsNoEventAtAll() {
        channel.frontmostElement = Self.app(content: [Self.focusedField()])
        let engine = RunnerEngine(device: makeDriver())
        let scope = ActionScope(bundleId: "app", system: false, timeout: 1, tree: false)
        let into = ElementQuery(target: .id("name"), role: nil, index: nil)
        let typed = engine.enterText(TypeRequest(scope: scope, text: "é", into: into, clear: true, submit: false))
        let refusal = RunnerFailure(
            code: RunnerFailure.Code.unsupported,
            message: "this text has characters xcd cannot type yet: é; use `--driver runner` for it")
        #expect(throws: refusal) { try typed.get() }
        #expect(sender.events == [])
    }

    /// Text the table covers goes on to the usual focus, Command-A, and keys.
    @Test func coveredTextIsClearedAndTyped() throws {
        channel.frontmostElement = Self.app(content: [Self.focusedField()])
        let engine = RunnerEngine(device: makeDriver())
        let scope = ActionScope(bundleId: "app", system: false, timeout: 1, tree: false)
        _ = try engine.enterText(TypeRequest(scope: scope, text: "a", into: nil, clear: true, submit: false)).get()
        let keys = sender.events.filter { $0.hasPrefix("key") }
        #expect(Array(keys.prefix(4)) == ["key 227 down", "key 4 down", "key 4 up", "key 227 up"])
        #expect(keys.suffix(2) == ["key 4 down", "key 4 up"])
    }
}
