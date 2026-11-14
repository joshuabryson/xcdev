// Copyright (c) Meta Platforms, Inc. and affiliates.
//
// This source code is licensed under the MIT license found in the
// THIRD_PARTY_NOTICES file in the root directory of this source tree.
// Adapted from idb FBSimulatorAX/Translation/AXTranslationTransport.swift at c793afad.
// Adapted from idb FBSimulatorAX/Translation/AXRawTranslationReader.swift at c793afad.
// Adapted from idb FBSimulatorBridgeProtocol/BridgeAXClientType.swift at c793afad.

import Foundation
import Synchronization

/// The real `AXChannel`: translator requests sent through CoreSimulator's own client,
/// `-[SimDevice sendAccessibilityRequestAsync:completionQueue:completionHandler:]`.
///
/// A sent request cannot be withdrawn. One not answered in time is counted as abandoned: the service still answers
/// it, one at a time, ahead of anything sent after it.
final class TranslatorChannel: AXChannel {
    /// Sends one request and hands its answer, at most once and on any thread, to the closure it is given. The answer
    /// is `sending`: it moves to the thread waiting for it, so nothing else may keep using it.
    typealias Send = (AXRequest, @escaping @Sendable (sending Any?) -> Void) -> Void

    private let rawSend: Send
    /// Never falls, so a caller can tell whether a request was abandoned since it last looked.
    private let givenUp = Mutex(0)

    init(send: @escaping Send) {
        rawSend = send
    }

    var abandoned: Int { givenUp.withLock { $0 } }

    func send(_ request: AXRequest, timeout: Double) -> Any? {
        sendAll([request], timeout: timeout)[0]
    }

    /// Sends every request before waiting for any, then waits up to `timeout` seconds for all of them.
    func sendAll(_ requests: [AXRequest], timeout: Double) -> [Any?] {
        guard !requests.isEmpty else { return [] }
        let batch = Batch(count: requests.count)
        for (index, request) in requests.enumerated() {
            rawSend(request) { batch.take($0, at: index) }
        }
        let (answers, unanswered) = batch.close(after: timeout)
        if unanswered > 0 { givenUp.withLock { $0 += unanswered } }
        return answers
    }
}

/// One batch's answers, taken from any thread until its sender stops waiting. An answer after that is dropped.
private final class Batch: Sendable {
    /// One request's answer. A slot is Sendable, so the batch's lock can store it: a closure cannot store a captured
    /// non-Sendable answer in a `Mutex`, even one passed in as `sending`.
    private final class Slot: Sendable {
        private let answer: Mutex<Any?>

        init(_ answer: sending Any?) { self.answer = Mutex(answer) }

        /// Moves the answer out.
        func take() -> Any? {
            answer.withLock { stored in
                let answer = stored
                stored = nil
                return answer
            }
        }
    }

    private struct State {
        /// nil until the request at that index answers.
        var slots: [Slot?]
        var waiting: Int
        var closed = false
    }

    private let state: Mutex<State>
    private let allIn = DispatchSemaphore(value: 0)

    init(count: Int) {
        state = Mutex(State(slots: Array(repeating: nil, count: count), waiting: count))
    }

    func take(_ answer: sending Any?, at index: Int) {
        let slot = Slot(answer)
        let last = state.withLock { state in
            guard !state.closed, state.slots[index] == nil else { return false }
            state.slots[index] = slot
            state.waiting -= 1
            return state.waiting == 0
        }
        if last { allIn.signal() }
    }

    /// Waits up to `timeout` seconds for every answer, then takes no more: the answers, and how many never came.
    func close(after timeout: Double) -> (answers: [Any?], unanswered: Int) {
        _ = allIn.wait(timeout: .now() + timeout)
        let (slots, unanswered) = state.withLock { state in
            state.closed = true
            return (state.slots, state.waiting)
        }
        return (slots.map { $0?.take() }, unanswered)
    }
}

extension TranslatorChannel {
    /// The client the requests say they come from: XCTest, so the app answers with the tree XCTest reads.
    static let xcTestClient: UInt64 = 4
    /// The translator's children attribute, whose elements an answer hands back as handles.
    static let childrenAttribute = 8

    /// The channel to `runtime`'s clone. It throws a `SimDriverError` when AccessibilityPlatformTranslation lacks a
    /// class or method the channel sends.
    static func live(_ runtime: SimDriverRuntime) throws -> TranslatorChannel {
        let translator = try Translator(runtime.messages)
        let token = UUID().uuidString
        let queue = DispatchQueue(label: "dev.xcdev.sim-driver.accessibility", autoreleaseFrequency: .workItem)
        return TranslatorChannel { request, answer in
            autoreleasepool {
                guard let built = translator.request(for: request, token: token) else {
                    answer(nil)
                    return
                }
                runtime.sendAccessibility(built, queue: queue) { response in
                    // The one claim here the compiler cannot check: the answer may move to the waiting thread. It is
                    // safe because CoreSimulator does nothing more with the response once it has called this block.
                    nonisolated(unsafe) let read = translator.answer(from: response)
                    answer(read)
                }
            }
        }
    }

    /// `resultData` with each translation object in it, bare or among the children, wrapped by `wrap` as a handle.
    static func handles(in resultData: Any?, wrap: (AnyObject) -> (any AXElementHandle)?) -> Any? {
        if let dictionary = resultData as? NSDictionary {
            let key = NSNumber(value: childrenAttribute)
            guard let children = dictionary[key] as? [AnyObject] else { return dictionary }
            let answer = NSMutableDictionary(dictionary: dictionary)
            answer[key] = children.compactMap(wrap)
            return answer
        }
        guard let resultData else { return nil }
        return wrap(resultData as AnyObject) ?? resultData
    }
}

/// A translator element: the `AXPTranslationObject` an answer named, and its process and object number, read once
/// with `-pid` and `-objectID`. Every answer makes a new handle, so the element is told by its process and number.
final class TranslationHandle: AXElementHandle {
    private struct Identity: Hashable {
        let pid: Int32
        let objectID: UInt64
    }

    let object: AnyObject
    let pid: Int32
    let identity: AnyHashable

    init(_ object: AnyObject, pid: Int32, objectID: UInt64) {
        self.object = object
        self.pid = pid
        identity = Identity(pid: pid, objectID: objectID)
    }
}

/// AccessibilityPlatformTranslation's request and element classes, checked for every method the channel sends them.
private struct Translator: Sendable {
    let messages: ObjCMessages
    let requestClass: AnyClass
    let translationClass: AnyClass

    init(_ messages: ObjCMessages) throws {
        let framework = "AccessibilityPlatformTranslation"
        self.messages = messages
        requestClass = try SimDriverRuntime.requireClass(
            "AXPTranslatorRequest", methods: ["setRequestType:", "setClientType:", "setParameters:"],
            classMethods: ["requestWithTranslation:"], in: framework)
        translationClass = try SimDriverRuntime.requireClass(
            "AXPTranslationObject", methods: ["setBridgeDelegateToken:", "pid", "objectID"], in: framework)
        _ = try SimDriverRuntime.requireClass("AXPTranslatorResponse", methods: ["resultData"], in: framework)
    }

    /// The `AXPTranslatorRequest` for `request`, with the XCTest client. The lookups that start from no element get a
    /// fresh translation object, and the application lookup none, as the translator sends them; an element's own
    /// object carries the channel's token. Nil for an element that is not a `TranslationHandle`.
    func request(for request: AXRequest, token: String) -> AnyObject? {
        let translation: AnyObject?
        switch request.kind {
        case .application:
            translation = nil
        case .frontmost, .hitTest:
            translation = messages.new(translationClass)
        case .attributes:
            guard let handle = request.element as? TranslationHandle else { return nil }
            messages.set(handle.object, "setBridgeDelegateToken:", token as NSString)
            translation = handle.object
        }
        guard let built = messages.object(requestClass as AnyObject, "requestWithTranslation:", translation) else {
            return nil
        }
        messages.set(built, "setRequestType:", request.kind.rawValue)
        messages.set(built, "setClientType:", TranslatorChannel.xcTestClient)
        messages.set(built, "setParameters:", request.parameters as NSDictionary)
        return built
    }

    /// The response's `resultData`, with its translation objects wrapped as handles.
    func answer(from response: AnyObject?) -> Any? {
        let resultData = NSSelectorFromString("resultData")
        guard let response = response as? NSObject, response.responds(to: resultData) else { return nil }
        return TranslatorChannel.handles(in: messages.object(response, "resultData")) { object in
            guard (object as? NSObject)?.isKind(of: translationClass) == true else { return nil }
            return TranslationHandle(
                object, pid: messages.int32(object, "pid"), objectID: messages.uint64(object, "objectID"))
        }
    }
}
