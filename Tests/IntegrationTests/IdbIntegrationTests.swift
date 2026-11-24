import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

private let enabled = ProcessInfo.processInfo.environment["XCD_INTEGRATION"] == "1"

/// The simulator UI driver over idb's companion, end to end, on an iPhone 18 Pro clone on iOS 27.2. Run `swift build`
/// first, and run the suite alone, only between 23:00 and 05:00 with the Mac left alone: touches and keys go to the
/// simulator. Each test builds the sample app on a new clone of its own and deletes it afterwards. Needs
/// `idb_companion` (`brew install meta/fb/idb-companion`).
///
/// Measured times go to the test output as `MEASURED …` lines.
@Suite(.enabled(if: enabled, "set XCD_INTEGRATION=1 to run (needs idb_companion and an iOS 27.2 simulator runtime)"),
       .serialized)
struct IdbIntegrationTests {
    let runner = SystemProcessRunner()
    let xcdPath = repoRoot + "/.build/debug/xcd"
}
