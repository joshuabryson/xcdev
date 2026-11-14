import Foundation
import Testing
@testable import XcdevKit
import XcdevTestSupport

/// The sim driver's channel to the accessibility translator, driven through its raw send: no simulator, and no
/// private framework loaded.
@Suite struct TranslatorChannelTests {
    /// A request a test's raw send can tell apart from the others, by its place in a batch.
    func numbered(_ index: Int) -> AXRequest {
        AXRequest(kind: .attributes, element: nil, parameters: ["index": index])
    }

    @Test func simDriverErrorsNameTheirStep() {
        let error = SimDriverError(step: "load AccessibilityPlatformTranslation", detail: "image not found")
        #expect(error.description == "sim driver, load AccessibilityPlatformTranslation: image not found")
        #expect(error.failure.code == RunnerFailure.Code.internal && error.failure.issues == ["image not found"])
    }

    @Test func anAnswerIsTakenByAttributeNumber() {
        let answer = AXAnswer(NSDictionary(dictionary: [
            NSNumber(value: 33): "Sign In", NSNumber(value: 27): NSNumber(value: true),
        ]))
        #expect(answer?[33] as? String == "Sign In" && (answer?[27] as? NSNumber)?.boolValue == true
                    && answer?[25] == nil)
    }

    @Test func onlyADictionaryIsAnAnswerAndANullValueIsAbsent() {
        #expect(AXAnswer(nil) == nil)
        #expect(AXAnswer(NSString(string: "not read")) == nil)
        let answer = AXAnswer(NSDictionary(dictionary: [NSNumber(value: 53): NSNull(), NSNumber(value: 33): ""]))
        #expect(answer?[53] == nil && answer?[33] as? String == "")
    }

    @Test func aRequestThatNeverAnswersIsAbandonedAndCounted() {
        let channel = TranslatorChannel { _, _ in /* never answers */ }
        #expect(channel.send(AXRequest(kind: .frontmost, element: nil, parameters: [:]), timeout: 0.05) == nil)
        #expect(channel.abandoned == 1)
    }

    @Test func severalRequestsAnswerInTheirOrder() {
        // The raw send answers request i after (3 - i) × 10 ms, so the answers arrive in reverse.
        let answers = DispatchQueue(label: "TranslatorChannelTests.answers")
        let arrivals = Shared<[Int]>([])
        let channel = TranslatorChannel { request, answer in
            let index = request.parameters["index"] as? Int ?? -1
            answers.asyncAfter(deadline: .now() + .milliseconds((3 - index) * 10)) {
                arrivals.change { $0.append(index) }
                answer("answer \(index)")
            }
        }
        let got = channel.sendAll([numbered(0), numbered(1), numbered(2)], timeout: 1)
        #expect(arrivals.value == [2, 1, 0])
        #expect(got.map { $0 as? String } == ["answer 0", "answer 1", "answer 2"])
        #expect(channel.abandoned == 0)
    }

    @Test func aBatchGivesNilForEachRequestThatDidNotAnswerAndDropsItsLateAnswer() {
        let late = Shared<(@Sendable (sending Any?) -> Void)?>(nil)
        let channel = TranslatorChannel { request, answer in
            let index = request.parameters["index"] as? Int ?? -1
            if index == 1 { late.set(answer) } else { answer(index) }
        }
        let got = channel.sendAll([numbered(0), numbered(1), numbered(2)], timeout: 0.05)
        #expect(got.map { $0 as? Int } == [0, nil, 2])
        #expect(channel.abandoned == 1)
        late.value?("too late")
        #expect(channel.send(numbered(3), timeout: 0.05) as? Int == 3)
        #expect(channel.abandoned == 1)
    }

    @Test func aSecondAnswerToOneRequestIsDropped() {
        let answers = DispatchQueue(label: "TranslatorChannelTests.second")
        let channel = TranslatorChannel { request, answer in
            let index = request.parameters["index"] as? Int ?? -1
            if index == 0 {
                answer("first")
                answer("second")
            } else {
                answers.asyncAfter(deadline: .now() + .milliseconds(20)) { answer("later") }
            }
        }
        let got = channel.sendAll([numbered(0), numbered(1)], timeout: 1)
        #expect(got.map { $0 as? String } == ["first", "later"] && channel.abandoned == 0)
    }

    @Test func anEmptyBatchSendsNothing() {
        let sent = Shared(0)
        let channel = TranslatorChannel { _, answer in sent.change { $0 += 1 }; answer(nil) }
        #expect(channel.sendAll([], timeout: 1).isEmpty && sent.value == 0)
    }

    @Test func translationObjectsInAnAnswerBecomeHandles() throws {
        final class Translation: NSObject { let pid: Int32; init(pid: Int32) { self.pid = pid } }
        let wrap = { (object: AnyObject) -> (any AXElementHandle)? in
            (object as? Translation).map { FakeAXElement(pid: $0.pid) }
        }
        let bare = TranslatorChannel.handles(in: Translation(pid: 7), wrap: wrap)
        #expect((bare as? any AXElementHandle)?.pid == 7)

        let dictionary = NSDictionary(dictionary: [
            NSNumber(value: 33): "Rows", NSNumber(value: 8): [Translation(pid: 8), Translation(pid: 9)],
        ])
        let answer = try #require(AXAnswer(TranslatorChannel.handles(in: dictionary, wrap: wrap)))
        let children = try #require(answer[8] as? [any AXElementHandle])
        #expect(children.map(\.pid) == [8, 9] && answer[33] as? String == "Rows")
        #expect(TranslatorChannel.handles(in: NSString(string: "not read"), wrap: wrap) as? String == "not read")
        #expect(TranslatorChannel.handles(in: nil, wrap: wrap) == nil)
    }

    @Test func theFakeChannelAnswersOnlyTheAskedKeysWithChildHandles() throws {
        let child = FakeAXElement(pid: 10, values: [33: "Gear Shape"])
        let root = FakeAXElement(pid: 10, values: [33: "Settings", 25: "root", 21: NSValue(rect: .zero)],
                                 children: [child])
        let channel = FakeAXChannel()
        channel.frontmostElement = root
        channel.applications = [10: root]
        channel.hits = { x, y in x == 201 && y == 366 ? child : nil }

        #expect(channel.send(AXRequest(kind: .frontmost, element: nil, parameters: ["displayId": 0]),
                             timeout: 5) as? FakeAXElement === root)
        #expect(channel.send(AXRequest(kind: .application, element: nil, parameters: ["pid": Int32(10)]),
                             timeout: 5) as? FakeAXElement === root)
        let point = NSValue(point: NSPoint(x: 201, y: 366))
        #expect(channel.send(AXRequest(kind: .hitTest, element: nil, parameters: ["point": point, "displayId": 0]),
                             timeout: 5) as? FakeAXElement === child)

        let answers = channel.sendAll([
            AXRequest(kind: .attributes, element: root, parameters: ["attributes": [33, 8]]),
            AXRequest(kind: .attributes, element: child, parameters: ["attributes": [NSNumber(value: 25)]]),
        ], timeout: 5)
        let rootAnswer = try #require(AXAnswer(answers[0]))
        #expect(rootAnswer.values.keys.sorted() == [8, 33] && rootAnswer[33] as? String == "Settings")
        #expect((rootAnswer[8] as? [any AXElementHandle])?.first === child)
        #expect(try #require(AXAnswer(answers[1])).values.isEmpty)
        #expect(channel.batches == [2] && channel.asked == [[33, 8], [25]])
    }

    /// The completion block `ObjCMessages.sendAsync` makes is called as Objective-C calls a block, with the answer at
    /// +0, so it must not release the answer. Loads no private framework: `objc_msgSend` is libobjc's.
    @Test func theCompletionBlockLeavesTheAnswersRetainCountAlone() throws {
        let messages = ObjCMessages(msgSend: try PrivateSymbols.symbol("objc_msgSend"))
        let answer = NSObject()
        // An extra retain, never given back, so an over-release shows as a count and cannot free the object.
        _ = Unmanaged.passRetained(answer)
        let standIn = AccessibilityStandIn(answer: answer)
        let before = CFGetRetainCount(answer)
        var delivered = false
        autoreleasepool {
            messages.sendAsync(standIn, AccessibilityStandIn.selector, NSObject(),
                               queue: DispatchQueue(label: "TranslatorChannelTests.completion")) { response in
                delivered = response === answer
            }
        }
        // Read outside `#expect`, which holds its own reference while it evaluates.
        let after = CFGetRetainCount(answer)
        #expect(delivered)
        #expect(after == before)
    }
}

/// An Objective-C method shaped like `-[SimDevice sendAccessibilityRequestAsync:completionQueue:completionHandler:]`.
/// It calls the handler on the queue with its answer, which the caller keeps owning, as CoreSimulator does.
private final class AccessibilityStandIn: NSObject {
    static let selector = "sendRequest:completionQueue:completionHandler:"
    let answer: NSObject

    init(answer: NSObject) { self.answer = answer }

    @objc(sendRequest:completionQueue:completionHandler:)
    func send(_ request: AnyObject, completionQueue queue: DispatchQueue,
              completionHandler handler: @escaping @convention(block) (AnyObject?) -> Void) {
        queue.sync { handler(answer) }
    }
}
