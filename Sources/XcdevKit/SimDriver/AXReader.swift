// Copyright (c) Meta Platforms, Inc. and affiliates.
//
// This source code is licensed under the MIT license found in the
// THIRD_PARTY_NOTICES file in the root directory of this source tree.
// Adapted from idb FBSimulatorAX/Translation/AXRawTranslationReader.swift at c793afad.

import Foundation

/// What a hit test found: the element's process, XCUITest type, name and frame.
struct AXHit: Equatable {
    let pid: Int32
    let elementType: Int
    let identifier: String
    let label: String
    let frame: ScreenRect
    /// Whether the element takes touches; true when the translator does not say, as in a read.
    var enabled = true
}

/// Reads an app's accessibility tree through an `AXChannel` into the engine's `SnapshotNode`, as the XCUITest runner
/// reports it. A level of the tree is asked for at once, so a read costs one round trip per level.
final class AXReader {
    /// The longest a whole read may take, and a single request.
    static let readBudget = 10.0
    static let requestTimeout = 5.0
    /// Attributes a hit test asks about its element: type, name, frame, whether it is enabled, and the traits the type
    /// depends on.
    static let hitAttributes = [61, 33, 25, 21, 27, 77]

    private let channel: any AXChannel
    private let clock: () -> Double

    init(channel: any AXChannel, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.channel = channel
        self.clock = clock
    }

    // MARK: - Roots

    /// The frontmost application; nil when none is named.
    func frontmost() throws -> (any AXElementHandle)? {
        channel.send(frontmostRequest, timeout: Self.requestTimeout) as? any AXElementHandle
    }

    private var frontmostRequest: AXRequest {
        AXRequest(kind: .frontmost, element: nil, parameters: ["displayId": NSNumber(value: 0)])
    }

    /// Requests the channel gave up waiting for; the count never falls.
    var abandoned: Int { channel.abandoned }

    /// Whether the service still answers: a frontmost lookup comes back within `timeout` seconds, whatever it names.
    /// One that does not is abandoned like any other request.
    func answers(within timeout: Double) -> Bool {
        let before = channel.abandoned
        _ = channel.send(frontmostRequest, timeout: timeout)
        return channel.abandoned == before
    }

    /// The application with this process id; nil when the translator names none.
    func application(pid: Int32) throws -> (any AXElementHandle)? {
        let request = AXRequest(kind: .application, element: nil, parameters: ["pid": NSNumber(value: pid)])
        return channel.send(request, timeout: Self.requestTimeout) as? any AXElementHandle
    }

    /// The element at a point of the portrait panel, with its type, name, frame, and whether it is enabled; nil when
    /// nothing is there.
    func hit(panelX: Double, panelY: Double) throws -> AXHit? {
        let point = NSValue(point: NSPoint(x: panelX, y: panelY))
        let lookup = AXRequest(kind: .hitTest, element: nil,
                               parameters: ["point": point, "displayId": NSNumber(value: 0)])
        guard let element = channel.send(lookup, timeout: Self.requestTimeout) as? any AXElementHandle else {
            return nil
        }
        let read = AXRequest(kind: .attributes, element: element, parameters: attributes(Self.hitAttributes))
        guard let answer = AXAnswer(channel.send(read, timeout: Self.requestTimeout)) else { return nil }
        let node = node(from: answer, grafted: false)
        return AXHit(pid: element.pid, elementType: node.elementType, identifier: node.identifier, label: node.label,
                     frame: node.frame, enabled: node.enabled)
    }

    // MARK: - Reading

    /// One element waiting to be read: its place in the arena, and the elements above it.
    private struct Pending {
        let slot: Int
        let handle: any AXElementHandle
        let ancestors: Set<AnyHashable>
        /// Whether the element is part of another process's window the tree took in.
        let grafted: Bool
    }

    /// The tree below `root`, read a level at a time. An element listed among its own ancestors is not read again; one
    /// listed in two places is read at both. An element that does not answer is a node of type `other`, so one silent
    /// element never fails a read. `grafted` says the root came from another process's window, as do all below it. The
    /// read throws once its 10 s are spent.
    func read(_ root: any AXElementHandle, attributes wanted: [Int], grafted: Bool = false) throws -> SnapshotNode {
        try readTree(root, attributes: wanted, grafted: grafted) { _ in nil }
    }

    /// `read`, where a web view with no children of its own takes the root `remote` names for its frame as its child.
    func readTree(_ root: any AXElementHandle, attributes wanted: [Int], grafted: Bool,
                  remote: (ScreenRect) -> (any AXElementHandle)?) throws -> SnapshotNode {
        let started = clock()
        var tree = Tree(nodes: [Self.silent], childSlots: [[]])
        var level = [Pending(slot: 0, handle: root, ancestors: [root.identity], grafted: grafted)]
        while !level.isEmpty {
            let remaining = Self.readBudget - (clock() - started)
            guard remaining > 0 else { throw Self.timedOut }
            let parameters = attributes(wanted)
            let requests = level.map { AXRequest(kind: .attributes, element: $0.handle, parameters: parameters) }
            let answers = channel.sendAll(requests, timeout: min(Self.requestTimeout, remaining))
            guard Self.readBudget - (clock() - started) > 0 else { throw Self.timedOut }
            level = addLevel(level, answers: answers, to: &tree, remote: remote)
        }
        return tree.node(0)
    }

    /// The nodes of a level and the slots of their children, as the tree is read: a flat list, so the elements can be
    /// read before their parents' nodes are whole.
    private struct Tree {
        var nodes: [SnapshotNode]
        var childSlots: [[Int]]

        /// A new, empty slot under `parent`.
        mutating func addChild(of parent: Int) -> Int {
            nodes.append(AXReader.silent)
            childSlots.append([])
            childSlots[parent].append(nodes.count - 1)
            return nodes.count - 1
        }

        func node(_ slot: Int) -> SnapshotNode {
            var node = nodes[slot]
            node.children = childSlots[slot].map(self.node)
            return node
        }
    }

    /// Fills the level's nodes from their answers, and returns the children still to read. Those of an element that
    /// did not answer are not known; an element among its own ancestors is left out.
    private func addLevel(_ level: [Pending], answers: [Any?], to tree: inout Tree,
                          remote: (ScreenRect) -> (any AXElementHandle)?) -> [Pending] {
        var next: [Pending] = []
        for (pending, raw) in zip(level, answers) {
            guard let answer = AXAnswer(raw) else { continue }
            let node = node(from: answer, grafted: pending.grafted)
            tree.nodes[pending.slot] = node
            var children = (answer[AXAttributes.children] as? [Any] ?? []).compactMap { $0 as? any AXElementHandle }
            var graftedChildren = pending.grafted
            if children.isEmpty, let page = webRoot(for: node, remote: remote) {
                children = [page]
                graftedChildren = true
            }
            for child in children where !pending.ancestors.contains(child.identity) {
                next.append(Pending(slot: tree.addChild(of: pending.slot), handle: child,
                                    ancestors: pending.ancestors.union([child.identity]), grafted: graftedChildren))
            }
        }
        return next
    }

    private static let timedOut = SimDriverError(
        step: "read", detail: "the accessibility service did not answer within 10 s")

    /// What an element that gave no answer reads as. Like every node this reader makes, it says whether it has focus:
    /// the engine takes a nil focus for a device that cannot say, and pastes.
    fileprivate static let silent = SnapshotNode(
        elementType: 1, identifier: "", label: "", value: nil, placeholder: nil,
        frame: ScreenRect(x: 0, y: 0, w: 0, h: 0), enabled: true, selected: false, children: [], focused: false)

    private func attributes(_ numbers: [Int]) -> [String: Any] {
        ["attributes": numbers.map { NSNumber(value: $0) }]
    }

    /// One answer as a node, without its children.
    private func node(from answer: AXAnswer, grafted: Bool) -> SnapshotNode {
        let traits = (answer[AXAttributes.traits] as? NSNumber)?.uint64Value ?? 0
        let placeholder = answer[AXAttributes.placeholder] as? String
        let type = AXAttributes.elementType(
            automationType: (answer[AXAttributes.automationType] as? NSNumber)?.intValue, traits: traits,
            grafted: grafted)
        let rect = (answer[AXAttributes.frame] as? NSValue)?.rectValue ?? .zero
        return SnapshotNode(
            elementType: type, identifier: answer[AXAttributes.identifier] as? String ?? "",
            label: answer[AXAttributes.label] as? String ?? "",
            value: AXAttributes.valueText(answer[AXAttributes.value], elementType: type, traits: traits,
                                          placeholder: placeholder),
            placeholder: placeholder,
            frame: ScreenRect(x: rect.origin.x, y: rect.origin.y, w: rect.size.width, h: rect.size.height),
            enabled: (answer[AXAttributes.enabled] as? NSNumber)?.boolValue ?? true,
            selected: (answer[AXAttributes.selected] as? NSNumber)?.boolValue ?? false, children: [],
            focused: grafted ? traits & AXAttributes.editing != 0
                : (answer[AXAttributes.focused] as? NSNumber)?.boolValue ?? false)
    }
}
