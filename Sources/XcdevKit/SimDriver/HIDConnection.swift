// Copyright (c) Meta Platforms, Inc. and affiliates.
//
// This source code is licensed under the MIT license found in the
// THIRD_PARTY_NOTICES file in the root directory of this source tree.
// Adapted from idb FBSimulatorControl/HID/SimulatorDTUHIDConnection.swift at c793afad.

import Foundation
import Synchronization

/// One connection to a clone's dtuhidd feature over sim2host XPC, with a synchronous send: the message, then a barrier
/// that proves it left xcd. Built the way `VendorEventConnection` builds the hinge route's.
final class HIDConnection {
    static let barrierLimit = 3.0

    private let connection: xpc_connection_t
    /// Whether the event handler has seen this connection invalidated or interrupted, shared with the `@Sendable`
    /// handler.
    private let invalidation = DeadFlag()

    /// `senderDead` is set too when this connection dies: it stands for every connection of a sender.
    init(runtime: SimDriverRuntime, feature: String, senderDead: DeadFlag) throws {
        let port = try runtime.servicePort(feature)
        connection = xpc_connection_create_from_endpoint(runtime.symbols.endpointFromPort(port))
        runtime.symbols.enableSim2Host(connection)
        let invalidation = invalidation
        xpc_connection_set_event_handler(connection) { event in
            guard HIDConnection.ends(event) else { return }
            invalidation.set()
            senderDead.set()
        }
        xpc_connection_resume(connection)
    }

    /// Whether an event leaves the connection dead. A daemon that restarts interrupts its connections instead of
    /// invalidating them, and a barrier can still come back while nothing lands, so both end the agent: the next
    /// command gets one with fresh connections.
    static func ends(_ event: xpc_object_t) -> Bool {
        event === XPC_ERROR_CONNECTION_INVALID || event === XPC_ERROR_CONNECTION_INTERRUPTED
    }

    /// True once the connection has been invalidated or interrupted; no later send is trusted to arrive.
    var invalidated: Bool { invalidation.isSet }

    /// Sends, then waits up to 3 s for the barrier. Throws `SimDriverError(step: "barrier", …)` when it does not come.
    func send(_ message: xpc_object_t) throws {
        xpc_connection_send_message(connection, message)
        let done = DispatchSemaphore(value: 0)
        xpc_connection_send_barrier(connection) { done.signal() }
        guard done.wait(timeout: .now() + Self.barrierLimit) == .success else {
            throw SimDriverError(step: "barrier", detail: invalidated
                ? "the connection to the simulator's HID daemon was invalidated or interrupted"
                : "the HID daemon did not take the message within 3 s")
        }
    }

    func close() { xpc_connection_cancel(connection) }
}

/// The `HIDSending` over real connections, one per feature, each opened when first used.
final class LiveHIDSender: HIDSending {
    private let runtime: SimDriverRuntime
    private let connections = Mutex<[String: HIDConnection]>([:])
    /// Set when any connection this sender opened dies. It is apart from `connections`, so the agent's watch
    /// reads it on its own thread without waiting for a connection being opened.
    let dead = DeadFlag()

    init(runtime: SimDriverRuntime) { self.runtime = runtime }

    /// True when any connection this sender opened is invalidated or interrupted: the HID side is dead.
    var invalidated: Bool { dead.isSet }

    func touch(_ phase: TouchPhase, fractionX: Double, fractionY: Double) throws {
        try connection(HIDMessages.digitizer).send(HIDMessages.touch(phase, x: fractionX, y: fractionY))
    }

    func key(_ usage: Int, down: Bool) throws {
        try connection(HIDMessages.keyboard).send(HIDMessages.key(usage, down: down))
    }

    func button(usage: Int, down: Bool) throws {
        try connection(HIDMessages.button).send(HIDMessages.button(usage, down: down))
    }

    func close() { connections.withLock { $0.values.forEach { $0.close() } } }

    private func connection(_ feature: String) throws -> HIDConnection {
        try connections.withLock { open in
            if let existing = open[feature] { return existing }
            let made = try HIDConnection(runtime: runtime, feature: feature, senderDead: dead)
            open[feature] = made
            return made
        }
    }
}

extension HIDSending {
    /// One event on each connection the agent uses, each changing nothing: a shift key going up, a touch ending at the
    /// panel's centre, and Home going up, with no key, finger, or button down. A connection makes its dtuhidd peer on
    /// its first message, and the peer takes 0.2–0.8 s to open its devices; events sent before that are delivered back
    /// to back, so a 30 ms hold, or Home's 100 ms, would collapse. The agent sends these at its start, and waits 1 s
    /// before it serves.
    func warmUp() throws {
        try key(KeyTable.shiftUsage, down: false)
        try touch(.ended, fractionX: 0.5, fractionY: 0.5)
        try button(usage: SimDriver.homeUsage, down: false)
    }
}
