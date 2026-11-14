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
    /// Whether the event handler has seen the connection invalidated, shared with the `@Sendable` handler.
    private final class Invalidation: Sendable { let flag = Mutex(false) }

    static let barrierLimit = 3.0

    private let connection: xpc_connection_t
    private let invalidation = Invalidation()

    init(runtime: SimDriverRuntime, feature: String) throws {
        let port = try runtime.servicePort(feature)
        connection = xpc_connection_create_from_endpoint(runtime.symbols.endpointFromPort(port))
        runtime.symbols.enableSim2Host(connection)
        let invalidation = invalidation
        xpc_connection_set_event_handler(connection) { event in
            if event === XPC_ERROR_CONNECTION_INVALID { invalidation.flag.withLock { $0 = true } }
        }
        xpc_connection_resume(connection)
    }

    /// True once the connection has been invalidated; no later send can arrive.
    var invalidated: Bool { invalidation.flag.withLock { $0 } }

    /// Sends, then waits up to 3 s for the barrier. Throws `SimDriverError(step: "barrier", …)` when it does not come.
    func send(_ message: xpc_object_t) throws {
        xpc_connection_send_message(connection, message)
        let done = DispatchSemaphore(value: 0)
        xpc_connection_send_barrier(connection) { done.signal() }
        guard done.wait(timeout: .now() + Self.barrierLimit) == .success else {
            throw SimDriverError(step: "barrier", detail: invalidated
                ? "the connection to the simulator's HID daemon was invalidated"
                : "the HID daemon did not take the message within 3 s")
        }
    }

    func close() { xpc_connection_cancel(connection) }
}

/// The `HIDSending` over real connections, one per feature, each opened when first used.
final class LiveHIDSender: HIDSending {
    private let runtime: SimDriverRuntime
    private let connections = Mutex<[String: HIDConnection]>([:])

    init(runtime: SimDriverRuntime) { self.runtime = runtime }

    /// True when any connection this sender opened is invalidated: the HID side is dead.
    var invalidated: Bool { connections.withLock { $0.values.contains { $0.invalidated } } }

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
            let made = try HIDConnection(runtime: runtime, feature: feature)
            open[feature] = made
            return made
        }
    }
}
