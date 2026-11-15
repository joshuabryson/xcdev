import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// A ref tap that skips its read: an element disabled since the tree is left to the full read, which refuses it as
/// the runner does.
extension SimDriverTests {
    @Test func aDisabledRefIsNotStillThere() throws {
        let root = Self.app()
        channel.frontmostElement = root
        let driver = makeDriver()
        let goButton = try goNode(readBy: driver)
        let button = root.children[0].children[0]
        channel.hits = { _, _ in button }
        #expect(driver.stillThere(goButton))
        button.values[27] = false
        #expect(!driver.stillThere(goButton))
    }

    @Test func aRefTapOnAButtonDisabledSinceTheTreeIsRefused() throws {
        let root = Self.app()
        channel.frontmostElement = root
        let engine = RunnerEngine(device: makeDriver())
        let tree = try engine.tree(TreeRequest(bundleId: "app", system: false, all: false)).get()
        let ref = try #require(tree.elements.first { $0.identifier == "Go" }?.ref)
        let button = root.children[0].children[0]
        button.values[27] = false
        channel.hits = { _, _ in button }
        let request = TargetRequest(bundleId: "app", system: false, target: .ref(ref), role: nil, index: nil,
                                    timeout: 0, gone: false)
        guard case .failure(let refused) = engine.tap(request) else {
            Issue.record("the disabled button was tapped")
            return
        }
        #expect(refused.code == RunnerFailure.Code.notHittable && refused.message == "the element is disabled")
        #expect(!sender.events.contains { $0.hasPrefix("touch") })
    }
}
