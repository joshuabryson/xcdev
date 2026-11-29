import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Typing corrections off on xcd's own clones before xcd boots them (R15).
extension DeviceProvisionerTests {
    /// Before xcd boots its own clone, the clone's typing corrections are turned off, on both boot paths; a simulator
    /// xcd did not create is never changed.
    @Test(arguments: [false, true])
    func typingCorrectionsAreTurnedOffOnXcdsCloneBeforeItsBoot(throughUI: Bool) async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let sims = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        let usersOwn = try #require(sims.device(named: "iPhone 18 Pro")?.udid)
        let usersFile = try SimctlClientTests.keyboardFile(dir + "/sims", udid: usersOwn,
                                                           settings: ["KeyboardAutocorrection": true])
        var ctx = try context()
        let clone = try await provisioner.ensure("iphone", in: &ctx)
        let cloneFile = try SimctlClientTests.keyboardFile(dir + "/sims", udid: clone.udid)
        if throughUI {
            _ = try await provisioner.uiClone("iphone", in: &ctx)
        } else {
            _ = try await provisioner.boot("iphone", in: &ctx)
        }
        let settings = try SimctlClientTests.settings(in: cloneFile)
        #expect(SimctlClientTests.typingKeys.allSatisfy { settings[$0] as? Bool == false }, "the clone's: \(settings)")
        let users = try SimctlClientTests.settings(in: usersFile)
        #expect(NSDictionary(dictionary: users).isEqual(to: ["KeyboardAutocorrection": true]), "the user's: \(users)")
    }

    /// Keyboard settings that cannot be read are never replaced, and never stop the boot: the clone boots, and the
    /// command's notes say its typing corrections were left on.
    @Test func keyboardSettingsThatCannotBeReadAreNotedAndTheCloneBoots() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let sims = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        var ctx = try context()
        let clone = try await provisioner.ensure("iphone", in: &ctx)
        let file = try SimctlClientTests.keyboardFile(dir + "/sims", udid: clone.udid)
        let notADictionary = try PropertyListSerialization.data(fromPropertyList: ["not", "a", "dictionary"],
                                                                format: .binary, options: 0)
        try notADictionary.write(to: file)
        let notes = Notes()
        _ = try await Notes.$current.withValue(notes) { try await provisioner.boot("iphone", in: &ctx) }
        #expect(sims.devices.first { $0.udid == clone.udid }?.state == "Booted")
        #expect(notes.all == [
            "typing corrections left on: could not read the keyboard settings in \(file.path); "
                + "`ui type` text may be autocorrected or capitalized on this clone",
        ])
        #expect(try Data(contentsOf: file) == notADictionary, "settings that could not be read were replaced")
    }

    /// A clone that is already booted is left as it is: the write is for a boot, and a running one reads it at its
    /// next.
    @Test func aBootedCloneIsNotWritten() async throws {
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let sims = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        var ctx = try context()
        let clone = try await provisioner.ensure("iphone", in: &ctx)
        let file = try SimctlClientTests.keyboardFile(dir + "/sims", udid: clone.udid)
        sims.setState("Booted", udid: clone.udid)
        _ = try await provisioner.boot("iphone", in: &ctx)
        #expect(!FileManager.default.fileExists(atPath: file.path), "a booted clone's keyboard settings were written")
    }
}
