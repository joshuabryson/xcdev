import Testing

@testable import XcdevKit

struct IdbProtoTests {
    @Test func theTrimmedProtoKeepsUpstreamNumbers() {
        #expect(Idb_AccessibilityInfoRequest.Backend.axCoresimulator.rawValue == 4)
        #expect(Idb_AccessibilityInfoRequest.ClientType.xctest.rawValue == 5)
        #expect(Idb_AccessibilityInfoRequest.Format.nested.rawValue == 1)
        #expect(Idb_AccessibilityInfoRequest.Format.complete.rawValue == 2)
        #expect(Idb_HIDEvent.HIDButtonType.home.rawValue == 1)
    }

    @Test func theClientCallsUpstreamMethodPaths() {
        #expect(
            Idb_CompanionService.Method.accessibility_info.descriptor.fullyQualifiedMethod
                == "idb.CompanionService/accessibility_info")
        #expect(Idb_CompanionService.Method.hid.descriptor.fullyQualifiedMethod == "idb.CompanionService/hid")
    }
}
