// A probe screen that shows what survives a fresh start (quit, uninstall, install, launch): a count the app stored,
// a keychain item, and the Photos grant.
import Photos
import Security
import SwiftUI

struct DataProbeView: View {
    @State private var stored = 0
    @State private var keychain = false
    @State private var photos = ""

    var body: some View {
        Form {
            Section("App data") {
                Text("stored: \(stored)")
                    .accessibilityIdentifier("storedCount")
                Button("Store one more") { stored = DataProbe.storeOneMore() }
                    .accessibilityIdentifier("storeButton")
            }
            Section("Keychain") {
                Text("keychain: \(keychain ? "yes" : "no")")
                    .accessibilityIdentifier("keychainState")
                Button("Add the keychain item") {
                    DataProbe.addKeychainItem()
                    keychain = DataProbe.hasKeychainItem()
                }
                .accessibilityIdentifier("keychainButton")
            }
            Section("Photos") {
                Text("photos: \(photos)")
                    .accessibilityIdentifier("photosState")
                Button("Ask for Photos access") {
                    Task {
                        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                        photos = DataProbe.words(status)
                    }
                }
                .accessibilityIdentifier("askPhotosProbe")
            }
        }
        .onAppear {
            stored = UserDefaults.standard.integer(forKey: DataProbe.countKey)
            keychain = DataProbe.hasKeychainItem()
            photos = DataProbe.words(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        }
    }
}

/// Reads and writes what the probe screen shows. Each keychain call prints its status to the app's output, so a
/// failure can be told apart from an item that is not there. The project builds with `CODE_SIGNING_ALLOWED = NO`,
/// so the app has no `application-identifier` entitlement and every keychain call fails with
/// errSecMissingEntitlement (-34018): `keychainState` reads `keychain: no` until the app target is signed.
enum DataProbe {
    static let countKey = "probeCount"
    static let service = "dev.xcdev.SampleApp.probe"

    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "probe"]
    }

    static func storeOneMore() -> Int {
        let count = UserDefaults.standard.integer(forKey: countKey) + 1
        UserDefaults.standard.set(count, forKey: countKey)
        return count
    }

    static func hasKeychainItem() -> Bool {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        print("SampleApp keychain read status=\(status)")
        return status == errSecSuccess
    }

    /// Adding it again is no change: errSecDuplicateItem means it is already there.
    static func addKeychainItem() {
        var query = item
        query[kSecValueData as String] = Data("probe".utf8)
        let status = SecItemAdd(query as CFDictionary, nil)
        print("SampleApp keychain add status=\(status)")
    }

    static func words(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "not determined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorized: "authorized"
        case .limited: "limited"
        @unknown default: "unknown \(status.rawValue)"
        }
    }
}
