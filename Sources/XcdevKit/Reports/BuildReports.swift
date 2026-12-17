public struct BuildReport: Reportable, ShowsWarnings {
    public let succeeded: Bool
    public let scheme: String
    public let target: String
    public let targetSummary: String
    public let seconds: Double
    public let errors: [Diagnostic]
    /// Every warning xcd knows for this scheme, device, and configuration.
    public let warningCount: Int
    /// Only with `--warnings`: every warning xcd knows, this build's first.
    public let warnings: [Diagnostic]?
    /// The warnings in the files the change touched, this build's first. Nil when those files are not known.
    public var changedFileWarnings: [Diagnostic]?
    /// Touched files whose warnings are not known: they changed, and this build did not compile them.
    public var unknownChangedFiles: [String]?
    public let product: AppProduct?
    public let log: String
    public let resultBundle: String?
    /// The log's last lines, when xcodebuild failed without reporting an error.
    public let logTail: [String]?
    public let worktree: String
    /// What about the worktree's setup the reader should know, e.g. that it slows every build (`SetupNotes`).
    public var notes: [String] = []
    /// The phone's UDID, when the build was for a phone.
    public var phoneUdid: String?

    public init(succeeded: Bool, scheme: String, target: String, targetSummary: String, seconds: Double,
                errors: [Diagnostic], warningCount: Int, warnings: [Diagnostic]?, product: AppProduct?, log: String,
                resultBundle: String?, logTail: [String]?, worktree: String, phoneUdid: String? = nil) {
        self.succeeded = succeeded
        self.scheme = scheme
        self.target = target
        self.targetSummary = targetSummary
        self.seconds = seconds
        self.errors = errors
        self.warningCount = warningCount
        self.warnings = warnings
        self.product = product
        self.log = log
        self.resultBundle = resultBundle
        self.logTail = logTail
        self.worktree = worktree
        self.phoneUdid = phoneUdid
    }

    public var headline: String {
        "build \(succeeded ? "succeeded" : "failed")  scheme=\(scheme) device=\(targetSummary)  "
            + "\(DurationText.format(.seconds(seconds)))"
    }

    /// The warning lines, after the errors, and under the build line of `xcd run`.
    var warningLines: [String] { shownWarnings(errors: succeeded ? nil : errors.count, more: "xcd build --warnings") }

    public var text: String {
        var lines = [headline]
        lines += errors.map(\.text)
        lines += warningLines
        if let product { lines.append("app: \(product.path)  bundle=\(product.bundleId)") }
        lines += (logTail ?? []).map { "  " + $0 }
        lines += notes.map { "note: " + $0 }
        lines.append("log: \(log)")
        return lines.joined(separator: "\n")
    }

    public var envelopeWorktree: String? { worktree }

    public var failure: XcdError? {
        guard !succeeded else { return nil }
        return XcdError(.buildFailed, "build failed with \(errors.count) error\(errors.count == 1 ? "" : "s")",
                        next: phoneSigningNext ?? Diagnostic.next(after: errors, rerun: "xcd build"))
    }

    /// What to do about a phone build that failed on signing; nil for any other build. Ad-hoc signing, or no team,
    /// needs automatic signing and a team in Xcode. Otherwise xcd never registers a phone, so an unregistered one has
    /// no profile.
    private var phoneSigningNext: String? {
        guard phoneUdid != nil else { return nil }
        let rerun = "then run `xcd build --device \(target)`"
        if errors.contains(where: { Self.needsATeam($0.message) }) {
            return "turn on automatic signing and pick a team for the app in Xcode's Signing & Capabilities tab; "
                + rerun
        }
        guard errors.contains(where: { Self.isSigning($0.message) }) else { return nil }
        return "run the app on this phone from Xcode once, so the phone is registered and has a profile; " + rerun
    }

    /// Xcode's words, seen with Xcode 27.3 on a phone build: "Enable development signing" for the ad-hoc identity
    /// ("-"), with or without a team, and "requires a development team" for automatic signing with none. Manual signing
    /// with a team and no profile says neither.
    private static func needsATeam(_ message: String) -> Bool {
        ["Enable development signing", "requires a development team"].contains {
            message.range(of: $0, options: .caseInsensitive) != nil
        }
    }

    /// "signing" counts only as a whole word, so "assigning" and identifiers that hold it don't.
    private static func isSigning(_ message: String) -> Bool {
        message.range(of: #"\bsigning\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            || message.range(of: "provisioning profile", options: .caseInsensitive) != nil
    }
}

public struct CleanReport: Reportable {
    public let deep: Bool
    public let scheme: String?
    /// The DerivedData folder `--deep` deleted, or nil if there was none.
    public let removed: String?
    public let derivedData: String
    public let log: String?
    public let worktree: String

    public var text: String {
        if deep {
            return removed.map { "removed \($0)" } ?? "nothing to remove; \(derivedData) does not exist"
        }
        return "cleaned scheme=\(scheme ?? "-")\nlog: \(log ?? "-")"
    }

    public var envelopeWorktree: String? { worktree }
}
