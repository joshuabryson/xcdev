import Foundation
import Testing
@testable import XcdevKit

/// The envelopes dtuhidd decodes, read back from the built XPC objects.
@Suite struct HIDMessagesTests {
    func string(_ object: xpc_object_t, _ key: String) -> String? {
        xpc_dictionary_get_string(object, key).map { String(cString: $0) }
    }

    func payload(_ message: xpc_object_t) throws -> xpc_object_t {
        try #require(xpc_dictionary_get_value(message, "payload"))
    }

    func isUInt64(_ object: xpc_object_t, _ key: String) -> Bool {
        xpc_dictionary_get_value(object, key).map { xpc_get_type($0) == XPC_TYPE_UINT64 } ?? false
    }

    @Test func aTouchEnvelopeCarriesPanelFractions() throws {
        let message = HIDMessages.touch(.moved, x: 0.5, y: 0.25)
        #expect(string(message, "messageType") == "IndigoDigitizerEvent")
        #expect(string(message, "featureIdentifier") == "com.apple.coredevice.feature.remote.hid.digitizer")
        #expect(xpc_dictionary_get_bool(message, "isBarrier") == false)
        let body = try payload(message)
        let point = try #require(xpc_dictionary_get_value(body, "pointOne"))
        #expect(xpc_dictionary_get_double(point, "x") == 0.5 && xpc_dictionary_get_double(point, "y") == 0.25)
        #expect(xpc_get_type(try #require(xpc_dictionary_get_value(point, "x"))) == XPC_TYPE_DOUBLE)
        #expect(xpc_dictionary_get_uint64(body, "eventType") == 1)
        #expect(["eventType", "edge", "target"].allSatisfy { isUInt64(body, $0) })
    }

    @Test func keysAndButtonsUseTheirUsagePages() throws {
        let key = HIDMessages.key(0x04, down: true)
        #expect(string(key, "messageType") == "IndigoKeyboardButtonEvent")
        #expect(string(key, "featureIdentifier") == "com.apple.coredevice.feature.remote.hid.keyboard")
        let keyBody = try payload(key)
        #expect(xpc_dictionary_get_uint64(keyBody, "usagePage") == 7)
        #expect(xpc_dictionary_get_uint64(keyBody, "usageCode") == 4)
        #expect(xpc_dictionary_get_uint64(keyBody, "state") == 1)

        let button = HIDMessages.button(0x40, down: false)
        #expect(string(button, "messageType") == "IndigoButtonEvent")
        #expect(string(button, "featureIdentifier") == "com.apple.coredevice.feature.remote.hid.button")
        let buttonBody = try payload(button)
        #expect(xpc_dictionary_get_uint64(buttonBody, "usagePage") == 12)
        #expect(xpc_dictionary_get_uint64(buttonBody, "state") == 2)
        #expect(["usagePage", "usageCode", "state"].allSatisfy { isUInt64(buttonBody, $0) })
    }

    /// A daemon that restarts interrupts its connections rather than invalidating them, and a barrier can still come
    /// back while nothing lands: either error ends the agent, so the next command gets one with fresh connections.
    @Test func anInterruptedOrInvalidatedConnectionIsDead() {
        let interrupted = HIDConnection.ends(XPC_ERROR_CONNECTION_INTERRUPTED)
        let invalid = HIDConnection.ends(XPC_ERROR_CONNECTION_INVALID)
        let imminent = HIDConnection.ends(XPC_ERROR_TERMINATION_IMMINENT)
        let message = HIDConnection.ends(xpc_dictionary_create(nil, nil, 0))
        #expect(interrupted && invalid)
        #expect(!imminent && !message)
    }
}
