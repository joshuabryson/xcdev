import Foundation
import XcdevKit

/// An element of a fake accessibility tree: its process, what each attribute number answers, and its children.
public final class FakeAXElement: AXElementHandle {
    public let pid: Int32
    public var values: [Int: Any]
    public var children: [FakeAXElement]

    public init(pid: Int32, values: [Int: Any] = [:], children: [FakeAXElement] = []) {
        self.pid = pid
        self.values = values
        self.children = children
    }
}

/// An `AXChannel` over fake elements. It answers at once, as the translator answers: a lookup with an element, and
/// an attributes request with a dictionary keyed by attribute number holding only the asked keys, with the
/// children (attribute 8) as handles.
public final class FakeAXChannel: AXChannel {
    public var frontmostElement: FakeAXElement?
    public var applications: [Int32: FakeAXElement] = [:]
    /// The element at a point, given as x and y.
    public var hits: (Double, Double) -> FakeAXElement? = { _, _ in nil }
    public var abandoned = 0
    /// While false, every request goes unanswered: it comes back nil and counts as abandoned.
    public var answering = true
    /// Runs before an element's attributes are answered, e.g. to change what a later read sees.
    public var onAttributes: ((FakeAXElement) -> Void)?
    /// The size of each `sendAll` call, in order.
    public private(set) var batches: [Int] = []
    /// The attribute list of each attributes request, in order.
    public private(set) var asked: [[Int]] = []
    /// The kind of every request, answered or not, in order.
    public private(set) var kinds: [AXRequestKind] = []

    public init() { /* every element is set by the test */ }

    public func send(_ request: AXRequest, timeout: Double) -> Any? {
        answer(request)
    }

    public func sendAll(_ requests: [AXRequest], timeout: Double) -> [Any?] {
        batches.append(requests.count)
        return requests.map(answer)
    }

    private func answer(_ request: AXRequest) -> Any? {
        kinds.append(request.kind)
        guard answering else {
            abandoned += 1
            return nil
        }
        switch request.kind {
        case .frontmost:
            return frontmostElement
        case .application:
            return (request.parameters["pid"] as? NSNumber).flatMap { applications[$0.int32Value] }
        case .hitTest:
            guard let point = (request.parameters["point"] as? NSValue)?.pointValue else { return nil }
            return hits(Double(point.x), Double(point.y))
        case .attributes:
            let attributes = (request.parameters["attributes"] as? [NSNumber])?.map(\.intValue) ?? []
            asked.append(attributes)
            guard let element = request.element as? FakeAXElement else { return nil }
            onAttributes?(element)
            let answer = NSMutableDictionary()
            for attribute in attributes {
                let value: Any? = attribute == 8 ? element.children : element.values[attribute]
                if let value { answer[NSNumber(value: attribute)] = value }
            }
            return answer
        }
    }
}
