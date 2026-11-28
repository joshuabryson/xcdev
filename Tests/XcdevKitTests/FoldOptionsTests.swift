import Testing
@testable import XcdevKit

/// The words of `xcd sim fold`.
@Suite struct FoldOptionsTests {
    @Test func eachPostureIsAnAngle() {
        #expect(Posture.closed.degrees == 0 && Posture.half.degrees == 90 && Posture.open.degrees == 180)
    }

    @Test func theNearestPostureSplitsAt45And135Degrees() {
        #expect(Posture.nearest(0) == .closed && Posture.nearest(44.9) == .closed)
        #expect(Posture.nearest(45) == .half && Posture.nearest(134.9) == .half)
        #expect(Posture.nearest(135) == .open && Posture.nearest(180) == .open)
    }

    @Test func foldOptionsParseTheWordsAndTheAngle() throws {
        let open = try FoldOptions.parse(posture: "open", angle: nil, route: nil, device: "duo")
        #expect(open.requestedDegrees == 180 && open.device == "duo" && open.route == nil)
        let angle = try FoldOptions.parse(posture: nil, angle: 120, route: "direct", device: nil)
        #expect(angle.requestedDegrees == 120 && angle.route == .direct)
        let report = try FoldOptions.parse(posture: nil, angle: nil, route: nil, device: nil)
        #expect(report.requestedDegrees == nil)
    }

    @Test func foldOptionsRefuseBadWordsAnglesAndRoutes() {
        let word = #expect(throws: XcdError.self) {
            try FoldOptions.parse(posture: "tent", angle: nil, route: nil, device: nil)
        }
        #expect(word?.code == .usage && word?.next == "use one of: closed, half, open, or --angle <degrees>")
        let both = #expect(throws: XcdError.self) {
            try FoldOptions.parse(posture: "open", angle: 90, route: nil, device: nil)
        }
        #expect(both?.message == "a posture and --angle can't be combined")
        let range = #expect(throws: XcdError.self) {
            try FoldOptions.parse(posture: nil, angle: 190, route: nil, device: nil)
        }
        #expect(range?.code == .usage && range?.next == "0 is closed, 90 half open, 180 open flat")
        let route = #expect(throws: XcdError.self) {
            try FoldOptions.parse(posture: nil, angle: nil, route: "carrier-pigeon", device: nil)
        }
        #expect(route?.code == .usage && route?.next == "use one of: direct")
    }

    @Test func postureFailedIsAnEnvironmentFailure() {
        #expect(ErrorCode.postureFailed.rawValue == "posture_failed")
        #expect(ErrorCode.postureFailed.exitCode == 3)
        #expect(ErrorCode.platformUnsupported.summary.contains("hinge"))
    }
}
