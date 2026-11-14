// Copyright (c) Meta Platforms, Inc. and affiliates.
//
// This source code is licensed under the MIT license found in the
// THIRD_PARTY_NOTICES file in the root directory of this source tree.
// Adapted from idb FBSimulatorBridgeProtocol/BridgeAXTranslatorAttribute.swift at c793afad.
// Adapted from idb FBSimulatorBridgeProtocol/BridgeAXTranslatorAnswer.swift at c793afad.

import Foundation

/// An element of a simulator's accessibility tree, as the channel hands it back: something to send requests about.
public protocol AXElementHandle: AnyObject {
    /// The process the element belongs to.
    var pid: Int32 { get }
    /// What tells this element from every other, however many handles name it: a reader keeps it to stop at an
    /// element listed among its own ancestors. A handle is its own identity unless it says otherwise.
    var identity: AnyHashable { get }
}

extension AXElementHandle {
    public var identity: AnyHashable { ObjectIdentifier(self) }
}

/// What the translator is asked for. Raw values are the request types `-[AXPTranslator processTranslatorRequest:]`
/// dispatches on. Each lookup answers with an element; reading the element is a request of its own.
public enum AXRequestKind: UInt64, Sendable {
    /// An application, by `parameters["pid"]`.
    case application = 1
    /// The frontmost application. The handler reads no parameters; the translator sends `displayId` anyway.
    case frontmost = 4
    /// Several attributes of `element`, by number under `parameters["attributes"]`, answered as a dictionary keyed
    /// by the same numbers.
    case attributes = 5
    /// The element at `parameters["point"]` (an `NSValue` point) on `parameters["displayId"]`.
    case hitTest = 6
}

/// One translator request.
public struct AXRequest {
    public let kind: AXRequestKind
    /// The element an attributes request is about; nil for the lookups.
    public let element: (any AXElementHandle)?
    public let parameters: [String: Any]

    public init(kind: AXRequestKind, element: (any AXElementHandle)?, parameters: [String: Any]) {
        self.kind = kind
        self.element = element
        self.parameters = parameters
    }
}

/// One element's answer to an attributes request, taken by attribute number.
struct AXAnswer {
    let values: [Int: Any]

    /// Nil unless `resultData` is a dictionary, which is how the translator reports an element it could not read
    /// rather than one without values. A null value reads as absent.
    init?(_ resultData: Any?) {
        guard let dictionary = resultData as? NSDictionary else { return nil }
        var values: [Int: Any] = [:]
        for case let (key as NSNumber, value) in dictionary where !(value is NSNull) {
            values[key.intValue] = value
        }
        self.values = values
    }

    subscript(_ attribute: Int) -> Any? { values[attribute] }
}

/// A request and answer channel to a simulator's accessibility translator. Its calls block the calling thread.
public protocol AXChannel: AnyObject {
    /// One request; nil when nothing came back within `timeout` seconds.
    func send(_ request: AXRequest, timeout: Double) -> Any?
    /// Several at once; answers in request order, nil for each that did not come back.
    func sendAll(_ requests: [AXRequest], timeout: Double) -> [Any?]
    /// Requests sent that never answered; later requests queue behind them.
    var abandoned: Int { get }
}
