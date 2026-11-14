import Foundation

/// A step of the sim driver that failed: loading a private framework, finding the clone, or talking to one of its
/// services. It names the step, as `VendorEventError` does for the direct posture route.
struct SimDriverError: Error, Equatable, CustomStringConvertible {
    let step: String
    let detail: String

    var description: String { "sim driver, \(step): \(detail)" }

    /// The failure the engine reports for it, which xcd shows as `runner_failed`.
    var failure: RunnerFailure {
        RunnerFailure(code: RunnerFailure.Code.internal, message: description, issues: [detail])
    }
}
