// Copyright (c) Meta Platforms, Inc. and affiliates.
//
// This source code is licensed under the MIT license found in the
// THIRD_PARTY_NOTICES file in the root directory of this source tree.
// Adapted from idb FBSimulatorControl/HID/DTUHIDModels.swift at c793afad.

import Foundation

/// The envelopes dtuhidd decodes: `{messageType, featureIdentifier, isBarrier, payload}`, integers as xpc uint64 (the
/// daemon's Codable decode rejects int64 and strings) and coordinates as doubles.
enum HIDMessages {
    static let prefix = "com.apple.coredevice.feature.remote.hid."
    static let digitizer = prefix + "digitizer"
    static let keyboard = prefix + "keyboard"
    static let button = prefix + "button"
    static let keyboardPage: UInt64 = 7
    static let buttonPage: UInt64 = 12

    /// A touch at `x`, `y`, as fractions of the portrait panel.
    static func touch(_ phase: TouchPhase, x: Double, y: Double) -> xpc_object_t {
        let point = dictionary()
        xpc_dictionary_set_double(point, "x", x)
        xpc_dictionary_set_double(point, "y", y)
        let payload = dictionary()
        xpc_dictionary_set_value(payload, "pointOne", point)
        xpc_dictionary_set_uint64(payload, "eventType", phase.rawValue)
        xpc_dictionary_set_uint64(payload, "edge", 0)
        xpc_dictionary_set_uint64(payload, "target", 0)
        return envelope("IndigoDigitizerEvent", feature: digitizer, payload: payload)
    }

    /// A keyboard usage (page 7) going down or up.
    static func key(_ usage: Int, down: Bool) -> xpc_object_t {
        usageEvent("IndigoKeyboardButtonEvent", feature: keyboard, page: keyboardPage, usage: usage, down: down)
    }

    /// A hardware button usage (page 12) going down or up.
    static func button(_ usage: Int, down: Bool) -> xpc_object_t {
        usageEvent("IndigoButtonEvent", feature: button, page: buttonPage, usage: usage, down: down)
    }

    private static func usageEvent(_ type: String, feature: String, page: UInt64, usage: Int,
                                   down: Bool) -> xpc_object_t {
        let payload = dictionary()
        xpc_dictionary_set_uint64(payload, "usagePage", page)
        xpc_dictionary_set_uint64(payload, "usageCode", UInt64(usage))
        xpc_dictionary_set_uint64(payload, "state", down ? 1 : 2)
        return envelope(type, feature: feature, payload: payload)
    }

    private static func envelope(_ type: String, feature: String, payload: xpc_object_t) -> xpc_object_t {
        let message = dictionary()
        xpc_dictionary_set_string(message, "messageType", type)
        xpc_dictionary_set_string(message, "featureIdentifier", feature)
        xpc_dictionary_set_bool(message, "isBarrier", false)
        xpc_dictionary_set_value(message, "payload", payload)
        return message
    }

    private static func dictionary() -> xpc_object_t { xpc_dictionary_create(nil, nil, 0) }
}
