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
                        next: signingFailedOnAPhone
                            ? "run the app on this phone from Xcode once, so the phone is registered and has a "
                                + "profile; then run `xcd build --device \(target)`"
                            : Diagnostic.next(after: errors, rerun: "xcd build"))
    }

    /// A phone build failed on signing: xcd never registers a phone, so an unregistered one has no profile. "signing"
    /// counts only as a whole word, so "assigning" and identifiers that hold it don't.
    private var signingFailedOnAPhone: Bool {
        guard phoneUdid != nil else { return false }
        return errors.contains { error in
            error.message.range(of: #"\bsigning\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                || error.message.range(of: "provisioning profile", options: .caseInsensitive) != nil
        }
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
