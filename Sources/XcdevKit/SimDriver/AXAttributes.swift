// Copyright (c) Meta Platforms, Inc. and affiliates.
//
// This source code is licensed under the MIT license found in the
// THIRD_PARTY_NOTICES file in the root directory of this source tree.
// Adapted from idb FBSimulatorBridgeProtocol/BridgeAXTranslatorAttribute.swift at c793afad.
// Adapted from idb FBSimulatorAX/Translation/AXRawTranslationReader.swift at c793afad.

import Foundation

/// The translator's attribute numbers, the sets a read asks for, and how an answer's raw values become what the
/// XCUITest runner reports: an element type, and a value text.
enum AXAttributes {
    static let children = 8
    static let frame = 21
    static let identifier = 25
    static let enabled = 27
    static let focused = 28
    static let selected = 30
    static let label = 33
    static let placeholder = 42
    static let value = 53
    static let automationType = 61
    static let remote = 66
    static let traits = 77

    /// Everything a snapshot node holds, with the role, subrole and remote flag the roles are read from.
    static let full = [61, 45, 51, 33, 25, 53, 42, 21, 27, 28, 30, 77, 66, 8]
    /// What a lookup needs: no value, placeholder or role, but the traits the element type depends on.
    static let lookup = [61, 33, 25, 21, 27, 28, 66, 77, 8]

    /// Set while the element is being edited. Grafted web content answers attribute 28 true whatever it is doing.
    static let editing: UInt64 = 1 << 21
    /// An element of this type with no children is where another process's web content is joined.
    static let webView = 58

    private static let button: UInt64 = 1 << 0
    private static let staticText: UInt64 = 1 << 6
    private static let webContent: UInt64 = 1 << 17
    private static let textEntry: UInt64 = 1 << 18
    private static let secureTextField: UInt64 = 1 << 24
    private static let tabButton: UInt64 = 1 << 28

    /// The XCUITest element type of a translator element. These are the rules of the paired trees' table, in its
    /// order: the first that fits decides. A type the runner has no role for is `other` (1).
    /// `grafted` is an element of a window the tree took from another process.
    static func elementType(automationType: Int?, traits: UInt64, grafted: Bool) -> Int {
        let automation = automationType ?? 0
        if automation == 2 && grafted { return 1 }
        if traits & textEntry != 0 { return traits & secureTextField != 0 ? 50 : 49 }
        if automation == 20 && traits & button != 0 { return 9 }
        if traits & staticText != 0 { return 48 }
        switch automation {
        case 0: return 1
        case 1: return 2
        case 2: return 4
        case 3: return 7
        case 14: return 9
        default: return ElementRole.names[automation] == nil ? 1 : automation
        }
    }

    /// The value XCUITest reports for a translator's raw value. Only the kinds measured are turned into text; a
    /// number on any other element has none.
    static func valueText(_ raw: Any?, elementType: Int, traits: UInt64, placeholder: String?) -> String? {
        switch raw {
        case let string as String:
            let native = traits & textEntry != 0 && traits & webContent == 0
            return native && string == placeholder ? nil : string
        case let number as NSNumber where String(cString: number.objCType) == "f" && elementType == 33:
            return "\(Int((number.doubleValue * 100).rounded()))%"
        case is NSNumber where elementType == 9:
            return traits & tabButton != 0 ? nil : ""
        default:
            return nil
        }
    }
}
