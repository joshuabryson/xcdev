import Foundation
import Testing
@testable import XcdevKit

/// `devices.<name>.udid`: a phone, named by its hardware UDID, that takes no other key.
extension ConfigTests {
    static let udid = "00008130-000A1B2C3D4E5F60"

    @Test func aDeviceWithAUdidIsAPhone() throws {
        let config = try ConfigLoader.parse(main: "version: 1\nproject: App.xcodeproj\ndefaultDevice: phone\n"
            + "devices:\n  iphone: { type: \"iPhone 18 Pro\" }\n  phone: { udid: \(Self.udid) }\n")
        let phone = try #require(config.allDevices["phone"])
        #expect(phone.udid == Self.udid && phone.isPhone && !phone.isMac)
        #expect(config.devicesOnThisMac.keys.sorted() == ["iphone"])
    }

    @Test(arguments: ["type: \"iPhone 18 Pro\"", "runtime: latest", "platform: macOS", "pairWith: iphone",
                      "isolation: suffix",
    ])
    func aPhoneTakesNoOtherKey(other: String) throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: "version: 1\nproject: App.xcodeproj\ndevices:\n"
                + "  iphone: { type: \"iPhone 18 Pro\" }\n  phone: { udid: \(Self.udid), \(other) }\n")
        }
        let key = String(other.prefix { $0 != ":" })
        #expect(error.code == .configInvalid)
        #expect(error.details == ["devices.phone.\(key): is not for a phone (a device with udid)"])
    }

    /// A bare `udid:` still names a phone, so it reads as an empty UDID rather than a device missing its type.
    @Test(arguments: ["  phone: { udid: \"\" }\n", "  phone:\n    udid:\n"])
    func anEmptyUdidIsInvalid(entry: String) throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: "version: 1\nproject: App.xcodeproj\ndevices:\n" + entry)
        }
        #expect(error.details == [
            "devices.phone.udid: is empty; `xcrun devicectl list devices` prints the phone's UDID",
        ])
    }

    @Test func aWatchCannotPairWithAPhone() throws {
        let error = try #require(throws: XcdError.self) {
            try ConfigLoader.parse(main: "version: 1\nproject: App.xcodeproj\ndevices:\n"
                + "  phone: { udid: \(Self.udid) }\n"
                + "  watch: { type: \"Apple Watch Series 11 (46mm)\", pairWith: phone }\n")
        }
        #expect(error.details == ["devices.watch.pairWith: 'phone' is a phone and cannot be paired"])
    }
}
