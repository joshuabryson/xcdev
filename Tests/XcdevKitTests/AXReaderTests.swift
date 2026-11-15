import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// The sim driver's tree reader, over a fake channel. The rows in the tables below are copied from
/// `Tests/IntegrationTests/RunnerTrees/automation-types.json` and `value-formats.json`, never read from there.
@Suite struct AXReaderTests {
    let channel = FakeAXChannel()

    func element(_ label: String, pid: Int32 = 10, type: Int = 9, children: [FakeAXElement] = []) -> FakeAXElement {
        let frame = NSValue(rect: CGRect(x: 1, y: 2, width: 3, height: 4))
        return FakeAXElement(pid: pid, values: [61: type, 33: label, 21: frame], children: children)
    }

    @Test func aTreeIsReadLevelByLevelWithChildrenAskedTogether() throws {
        let grandchildren = [element("a"), element("b"), element("c")]
        let root = element("root", children: [element("first"), element("second", children: grandchildren)])
        let node = try AXReader(channel: channel).read(root, attributes: AXAttributes.full)
        #expect(channel.batches == [1, 2, 3])
        #expect(node.children.count == 2 && node.children[1].children.map(\.label) == ["a", "b", "c"])
        #expect(node.children.map(\.label) == ["first", "second"])
    }

    @Test func aNodeTakesItsValuesFromTheAnswer() throws {
        let root = FakeAXElement(pid: 10, values: [
            61: 9, 33: "Gear Shape", 25: "gearButton", 21: NSValue(rect: CGRect(x: 16, y: 340, width: 370, height: 52)),
            27: false, 30: true, 28: true, 42: "hint", 53: "text",
        ])
        let node = try AXReader(channel: channel).read(root, attributes: AXAttributes.full)
        #expect(node == SnapshotNode(elementType: 9, identifier: "gearButton", label: "Gear Shape", value: "text",
                                     placeholder: "hint", frame: ScreenRect(x: 16, y: 340, w: 370, h: 52),
                                     enabled: false, selected: true, children: [], focused: true))
    }

    @Test func missingValuesTakeTheirDefaults() throws {
        let node = try AXReader(channel: channel).read(FakeAXElement(pid: 10), attributes: AXAttributes.full)
        #expect(node == SnapshotNode(elementType: 1, identifier: "", label: "", value: nil, placeholder: nil,
                                     frame: ScreenRect(x: 0, y: 0, w: 0, h: 0), enabled: true, selected: false,
                                     children: [], focused: false))
        #expect(node.handle == nil)
    }

    /// The engine takes a nil focus for "the device can't say" and pastes; this reader always says.
    @Test func anElementWithoutFocusReadsUnfocused() throws {
        let unasked = try AXReader(channel: channel).read(element("plain"), attributes: AXAttributes.lookup)
        #expect(unasked.focused == false)
        let root = element("root")
        let reader = AXReader(channel: SilentChannel(silent: FakeAXElement(pid: 10), root: root))
        #expect(try reader.read(root, attributes: AXAttributes.full).children.map(\.focused) == [false])
    }

    @Test func automationTypesBecomeXCUITestElementTypes() {
        func type(_ automation: Int?, _ traits: UInt64 = 0, grafted: Bool = false) -> Int {
            AXAttributes.elementType(automationType: automation, traits: traits, grafted: grafted)
        }
        #expect(type(0) == 1 && type(nil) == 1 && type(83) == 1)
        #expect(type(1) == 2 && type(2) == 4 && type(2, grafted: true) == 1)
        #expect(type(0, 1 << 18) == 49 && type(0, 0x2200060000) == 49 && type(52, 0x2200040000) == 49)
        #expect(type(0, 1 << 18 | 1 << 24) == 50 && type(50, 0x2201040000) == 50 && type(49, 0x2200040000) == 49)
        #expect(type(20, 0x200000039) == 9 && type(20, 0x200000031) == 9 && type(20, 0x200000030) == 20)
        #expect(type(20, 0x240000030) == 20)
        #expect(type(42, 0x2200020002) == 42 && type(42, 0x2200020042) == 48)
        #expect(type(3, 0x100000200000000) == 7 && type(14, 0x10200000001) == 9)
        for same in [9, 19, 21, 22, 24, 25, 32, 33, 34, 37, 40, 43, 44, 46, 48, 51, 58, 75, 79] {
            #expect(type(same) == same)
        }
        #expect(type(48, 0x200000040) == 48 && type(40, 0x20000200000001) == 40)
    }

    /// One row per rule of value-formats.json.
    @Test func valuesAreWrittenAsXCUITestWritesThem() {
        func text(_ raw: Any?, _ type: Int, _ traits: UInt64, _ placeholder: String? = nil) -> String? {
            AXAttributes.valueText(raw, elementType: type, traits: traits, placeholder: placeholder)
        }
        #expect(text(nil, 9, 0x200000001) == nil)
        // A slider's float is a percentage.
        #expect(text(NSNumber(value: Float(0.27062222361564636)), 33, 0x200001000) == "27%")
        #expect(text(NSNumber(value: Float(0.33728888630867004)), 33, 0x200001000) == "34%")
        #expect(text(NSNumber(value: Float(0.5)), 33, 0x200001000) == "50%")
        // A tab button's 1 is nil, a segment's is "".
        #expect(text(NSNumber(value: 1), 9, 0x210000009) == nil && text(NSNumber(value: 0), 9, 0x210000001) == nil)
        #expect(text(NSNumber(value: 1), 9, 0x200000009) == "" && text(NSNumber(value: 0), 9, 0x200000001) == "")
        // A native field's placeholder is not a value, and what was typed is.
        #expect(text("Email", 49, 0x2200040000, "Email") == nil)
        #expect(text("Password", 50, 0x2201040000, "Password") == nil)
        #expect(text("Email", 49, 0x2200240000, "Email") == nil)
        #expect(text("a@b.co", 49, 0x2200240000, "Email") == "a@b.co")
        #expect(text("two words", 49, 0x2200040000, nil) == "two words")
        #expect(text("••••", 50, 0x2201040000, "Password") == "••••")
        // Web content keeps its string; the tree's builder turns one equal to the placeholder into "".
        #expect(text("Search the web", 49, 0x2200060000, "Search the web") == "Search the web")
        #expect(text("Web heading", 48, 0x2200030040, "") == "Web heading")
        #expect(text("", 9, 0x2200020001, "") == "")
        // Any other string stays as it is.
        #expect(text("0", 40, 0x20000200000001) == "0" && text("100%", 1, 0x200001000) == "100%")
        #expect(text("Nov 14, 2023", 9, 0x200000001) == "Nov 14, 2023")
    }

    @Test func anElementListedAmongItsOwnAncestorsIsNotReadAgain() throws {
        let child = element("child")
        let root = element("root", children: [child])
        child.children = [root]
        let node = try AXReader(channel: channel).read(root, attributes: AXAttributes.full)
        #expect(node.label == "root" && node.children.count == 1)
        #expect(node.children[0].label == "child" && node.children[0].children.isEmpty)
        #expect(channel.batches == [1, 1])
    }

    @Test func anElementListedTwiceElsewhereIsReadAtEachPlace() throws {
        let shared = element("bar")
        let root = element("root", children: [element("one", children: [shared]), element("two", children: [shared])])
        let node = try AXReader(channel: channel).read(root, attributes: AXAttributes.full)
        #expect(node.children.map { $0.children.map(\.label) } == [["bar"], ["bar"]])
    }

    @Test func handlesNamingOneTranslationObjectAreOneElement() {
        let object = NSObject()
        let first = TranslationHandle(object, pid: 10, objectID: 7)
        #expect(first.identity == TranslationHandle(NSObject(), pid: 10, objectID: 7).identity)
        #expect(first.identity != TranslationHandle(object, pid: 10, objectID: 8).identity)
        #expect(first.identity != TranslationHandle(object, pid: 11, objectID: 7).identity)
        let fake = FakeAXElement(pid: 10)
        #expect(fake.identity != FakeAXElement(pid: 10).identity && fake.identity == fake.identity)
    }

    @Test func theLookupSetAsksForFewerAttributes() throws {
        let root = element("root", children: [element("child")])
        _ = try AXReader(channel: channel).read(root, attributes: AXAttributes.lookup)
        #expect(!channel.asked.isEmpty && channel.asked.allSatisfy { $0 == AXAttributes.lookup })
        #expect(AXAttributes.lookup.count < AXAttributes.full.count)
    }

    @Test func anElementThatDoesNotAnswerIsAnOtherNodeAndTheReadGoesOn() throws {
        let root = element("root")
        let silent = FakeAXElement(pid: 10)
        let reader = AXReader(channel: SilentChannel(silent: silent, root: root))
        let node = try reader.read(root, attributes: AXAttributes.full)
        #expect(node.children.count == 1 && node.children[0].elementType == 1 && node.children[0].label.isEmpty)
    }

    @Test func aReadThatSpendsItsBudgetThrows() {
        var now = 0.0
        let root = element("root", children: [element("child")])
        let reader = AXReader(channel: channel, clock: { defer { now += 6 }; return now })
        #expect(throws: SimDriverError(step: "read", detail: "the accessibility service did not answer within 10 s")) {
            try reader.read(root, attributes: AXAttributes.full)
        }
    }

    @Test func aHitNamesItsProcessTypeFrameAndWhetherItIsEnabled() throws {
        let gear = FakeAXElement(pid: 10, values: [
            61: 20, 77: UInt64(0x200000039), 25: "gearButton", 33: "Gear Shape",
            21: NSValue(rect: CGRect(x: 16, y: 340, width: 370, height: 52)),
        ])
        channel.hits = { x, y in x == 201 && y == 366 ? gear : nil }
        let reader = AXReader(channel: channel)
        let hit = try reader.hit(panelX: 201, panelY: 366)
        #expect(hit == AXHit(pid: 10, elementType: 9, identifier: "gearButton", label: "Gear Shape",
                             frame: ScreenRect(x: 16, y: 340, w: 370, h: 52)))
        #expect(channel.asked == [[61, 33, 25, 21, 27, 77]])
        #expect(try reader.hit(panelX: 1, panelY: 1) == nil)
        gear.values[27] = false
        #expect(try reader.hit(panelX: 201, panelY: 366)?.enabled == false)
    }

    @Test func rootsAreTheFrontmostApplicationOrOneByPid() throws {
        let reader = AXReader(channel: channel)
        #expect(try reader.frontmost() == nil)
        #expect(try reader.application(pid: 10) == nil)
        let root = element("app")
        channel.frontmostElement = root
        channel.applications = [10: root]
        #expect(try reader.frontmost() === root)
        #expect(try reader.application(pid: 10) === root)
        #expect(try reader.application(pid: 11) == nil)
    }

    /// A web view with no children, and the page another process holds for it: a root (type 0) over a heading and a
    /// field that is being edited.
    func webFixture() -> (app: FakeAXElement, page: FakeAXElement) {
        let editing = FakeAXElement(pid: 20, values: [61: 0, 33: "Web field", 77: UInt64(0x2200260000), 28: true])
        let idle = FakeAXElement(pid: 20, values: [61: 0, 33: "Web idle", 77: UInt64(0x2200060000), 28: true])
        let heading = FakeAXElement(pid: 20, values: [61: 2, 33: "Web heading", 28: true])
        let page = FakeAXElement(pid: 20, values: [61: 83, 33: "page"], children: [heading, editing, idle])
        let web = element("web", type: 58)
        web.values[21] = NSValue(rect: CGRect(x: 0, y: 100, width: 402, height: 600))
        return (element("app", children: [web]), page)
    }

    @Test func aWebViewsPageIsJoinedUnderIt() throws {
        let (app, page) = webFixture()
        var asked: [ScreenRect] = []
        let node = try AXReader(channel: channel).read(app, attributes: AXAttributes.full) { frame in
            asked.append(frame)
            return page
        }
        #expect(asked == [ScreenRect(x: 0, y: 100, w: 402, h: 600)])
        let joined = node.children[0].children
        #expect(joined.map(\.label) == ["page"] && joined[0].elementType == 1)
        #expect(joined[0].children.map(\.label) == ["Web heading", "Web field", "Web idle"])
    }

    @Test func everyNodeOfJoinedContentIsGrafted() throws {
        let (app, page) = webFixture()
        let node = try AXReader(channel: channel).read(app, attributes: AXAttributes.full) { _ in page }
        let leaves = node.children[0].children[0].children
        // Type 2 reads as other in grafted content, and focus is the editing bit, not attribute 28.
        #expect(leaves.map(\.elementType) == [1, 49, 49])
        #expect(leaves.map(\.focused) == [false, true, false])
        // Nodes of the app itself keep attribute 28, false when absent.
        #expect(node.focused == false && node.children[0].focused == false)
    }

    @Test func aWebViewWithChildrenOrWithoutAPageIsLeftAlone() throws {
        let (app, page) = webFixture()
        let withChild = element("web", type: 58, children: [element("own")])
        let kept = try AXReader(channel: channel).read(element("app", children: [withChild]),
                                                       attributes: AXAttributes.full) { _ in page }
        #expect(kept.children[0].children.map(\.label) == ["own"])
        let declined = try AXReader(channel: channel).read(app, attributes: AXAttributes.full) { _ in nil }
        #expect(declined.children[0].children.isEmpty)
        #expect(try AXReader(channel: channel).read(app, attributes: AXAttributes.full).children[0].children.isEmpty)
    }

    @Test func noFrontmostApplicationIsNil() throws {
        #expect(try AXReader(channel: channel).frontmost() == nil)
    }
}

/// A channel whose root lists one element that never answers.
private final class SilentChannel: AXChannel {
    let silent: FakeAXElement
    let root: FakeAXElement
    let abandoned = 0

    init(silent: FakeAXElement, root: FakeAXElement) {
        self.silent = silent
        self.root = root
    }

    func send(_ request: AXRequest, timeout: Double) -> Any? { sendAll([request], timeout: timeout)[0] }

    func sendAll(_ requests: [AXRequest], timeout: Double) -> [Any?] {
        requests.map { request in
            guard request.element === root else { return nil }
            return NSDictionary(dictionary: [NSNumber(value: 8): [silent]])
        }
    }
}
