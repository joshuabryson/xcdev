import Foundation
import XcdevKit

extension FixtureEdit {
    /// Switches a copy of the sample app from ad hoc signing to automatic signing with `team`, so it builds for a
    /// phone. Every `CODE_SIGNING_ALLOWED = NO;`, `CODE_SIGN_IDENTITY = "-";`, and `CODE_SIGN_STYLE = Manual;` in
    /// `pbxproj` changes. A project without one of them throws: it is not signed the way this edit expects.
    public static func signForPhone(pbxproj: String, team: String) throws {
        let automatic = "CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = \(team);"
        let edits = [
            (from: "CODE_SIGNING_ALLOWED = NO;", to: "CODE_SIGNING_ALLOWED = YES; " + automatic),
            (from: #"CODE_SIGN_IDENTITY = "-";"#, to: #"CODE_SIGN_IDENTITY = "Apple Development";"#),
            (from: "CODE_SIGN_STYLE = Manual;", to: automatic),
        ]
        var text = try String(contentsOfFile: pbxproj, encoding: .utf8)
        if let missing = edits.first(where: { !text.contains($0.from) }) {
            throw XcdError(.internalError, "\(pbxproj) has no `\(missing.from)` to change for a phone")
        }
        for edit in edits { text = text.replacingOccurrences(of: edit.from, with: edit.to) }
        try text.write(toFile: pbxproj, atomically: true, encoding: .utf8)
    }
}
