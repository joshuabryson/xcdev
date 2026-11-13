import Foundation
import Testing
@testable import XcdevKit

extension RouteReportsTests {
    @Test func aResultSaysWhatHappenedToTheApp() throws {
        var report = try report("item", ["id": "3F2A", "tab": "notes"])
        report.app = OpenReport.App(state: .running, pid: 4312, bundleId: "dev.x.App", log: nil)
        report.check = OpenReport.Check(target: "id:item-detail", outcome: .appeared, seconds: 0.6, reason: nil)
        #expect(report.text == """
        opened item  device=iphone (iPhone 18 Pro, iOS 27.0)  app=running  pid=4312
        url: sampleapp://sampleapp/item?id=3F2A&tab=notes
        check: id:item-detail appeared after 0.6s
        """)
        report.check = OpenReport.Check(target: "id:item-detail", outcome: .skipped, seconds: nil,
                                        reason: "not an iPhone or iPad")
        report.app = OpenReport.App(state: .started, pid: 9, bundleId: "dev.x.App", log: "/w/app.log")
        #expect(report.text.hasSuffix("check: skipped (not an iPhone or iPad)\nlog: /w/app.log"))
        #expect(report.failure == nil)
    }

    /// An element that never showed, and a check that could not run: the report still says what was sent, and the
    /// failure is the check's.
    @Test func aFailedCheckIsInTheReportAndIsTheFailure() throws {
        var report = try report("item", ["id": "3F2A"])
        report.app = OpenReport.App(state: .running, pid: 4312, bundleId: "dev.x.App", log: nil)
        report.linkSent = true
        report.check = OpenReport.Check(target: "id:item-detail", outcome: .missing, seconds: 10, reason: nil)
        report.checkFailure = XcdError(.waitTimeout,
                                       "the link was sent, but id:item-detail did not appear within 10.0s",
                                       next: "run `xcd ui tree`")
        #expect(report.text.hasSuffix("\ncheck: id:item-detail did not appear within 10.0s"))
        #expect(report.failure?.code == .waitTimeout)
        let json = Renderer.report(report, command: "open", format: .json)
        #expect(json.contains(#""check":{"outcome":"missing","seconds":10,"target":"id:item-detail"}"#))
        #expect(json.contains(#""error":{"code":"wait_timeout""#) && json.contains(#""ok":false"#)
                && !json.contains("checkFailure"))
        report.check = OpenReport.Check(target: "id:item-detail", outcome: .failed, seconds: nil,
                                        reason: "the runner did not start")
        #expect(report.text.hasSuffix("\ncheck: could not run (the runner did not start)"))
        // A crash is the failure, whatever the check saw.
        report.exitedAfter = 1
        #expect(report.failure?.code == .appCrashed)
    }

    /// Text may be all an agent sees. A check that could not run shows the error's details there, under the
    /// `check:` line, as `xcd ui wait` shows them for the same failure: the runner log's path and its last lines.
    @Test func aCheckThatCouldNotRunShowsTheErrorsDetailsInText() throws {
        var report = try report("item", ["id": "3F2A"])
        report.app = OpenReport.App(state: .started, pid: 9, bundleId: "dev.x.App", log: "/w/app.log")
        report.linkSent = true
        let reason = "the iphone UI runner did not start within 2m00s"
        report.check = OpenReport.Check(target: "id:item-detail", outcome: .failed, seconds: nil, reason: reason)
        let details = ["log: /w/runner.log", "Testing failed:", "  SampleApp is not installed"]
        report.checkFailure = XcdError(.runnerFailed,
                                       "the link was sent, but the arrival check could not run: " + reason,
                                       next: "run `xcd doctor`", details: details)
        #expect(report.text == """
        opened item  device=iphone (iPhone 18 Pro, iOS 27.0)  app=started  pid=9
        url: sampleapp://sampleapp/item?id=3F2A
        check: could not run (the iphone UI runner did not start within 2m00s)
          log: /w/runner.log
          Testing failed:
            SampleApp is not installed
        log: /w/app.log
        """)
        #expect(Renderer.report(report, command: "open", format: .text)
                    .hasSuffix("\nlog: /w/app.log\nnext: run `xcd doctor`"))
        // A check that failed with no details adds no lines.
        report.checkFailure = XcdError(.waitTimeout,
                                       "the link was sent, but id:item-detail did not appear within 10.0s",
                                       next: "run `xcd ui tree`")
        #expect(report.text.hasSuffix("\ncheck: could not run (the iphone UI runner did not start within 2m00s)"
                                      + "\nlog: /w/app.log"))
    }

    @Test func aNoteComesBeforeTheLog() throws {
        var report = try report("item", ["id": "1"])
        report.app = OpenReport.App(state: .started, pid: 9, bundleId: "dev.x.App", log: "/w/app.log")
        report.note = "nothing checked where this link went"
        #expect(report.text.hasSuffix("\nnote: nothing checked where this link went\nlog: /w/app.log"))
        #expect(Renderer.report(report, command: "open", format: .json)
                    .contains(#""note":"nothing checked where this link went""#))
    }

    @Test func aURLGivenDirectlyIsCalledALink() throws {
        var report = OpenReport(.direct("myapp://x"), device: "iphone", dryRun: false, worktree: "feat")
        report.deviceSummary = "iphone (iPhone 18 Pro, iOS 27.0)"
        report.app = OpenReport.App(state: .startedByLink, pid: 7, bundleId: "dev.x.App", log: nil)
        #expect(report.text
                == "opened link  device=iphone (iPhone 18 Pro, iOS 27.0)  app=started-by-link  pid=7\nurl: myapp://x")
        #expect(report.route == nil && report.kind == .url)
    }

    @Test func aCrashIsAFailureThatSaysTheLinkWasSent() throws {
        var report = try report("item", ["id": "1"])
        report.app = OpenReport.App(state: .running, pid: 4312, bundleId: "dev.x.App", log: "/w/app.log")
        report.exitedAfter = 0.25
        report.crash = CrashReport(path: "/r/App.ips", processName: "App", pid: 4312, bundleId: "dev.x.App",
                                   exception: "EXC_BREAKPOINT (SIGTRAP)", termination: "Trace/BPT trap: 5",
                                   frames: ["App  handle(_:)"])
        report.appOutput = ["Fatal error: boom"]
        #expect(report.text == """
        opened item  device=iphone (iPhone 18 Pro, iOS 27.0)  app=running  pid=4312
        url: sampleapp://sampleapp/item?id=1
        app crashed 0.2s later
        crash: EXC_BREAKPOINT (SIGTRAP), Trace/BPT trap: 5
          App  handle(_:)
        app output (last lines):
          Fatal error: boom
        report: /r/App.ips
        log: /w/app.log
        """)
        #expect(report.failure?.code == .appCrashed)
        #expect(report.failure?.message == "the link was sent, and the app crashed 0.2s later")
        report.crash = nil
        #expect(report.failure?.message == "the link was sent, and the app exited 0.2s later without a crash report")
        #expect(report.text.contains("\napp exited 0.2s later (no crash report found)\n"))
        var launched = try self.report("onboarding")
        launched.exitedAfter = 1
        #expect(launched.failure?.message == "the app was started with the route's arguments, and the app exited "
                + "1.0s later without a crash report")
    }

    /// The copy xcd started was gone before its link could be sent, so the failure must not say the link was sent.
    @Test func aCrashBeforeTheLinkSaysTheLinkWasNotSent() throws {
        var report = try report("item", ["id": "1"])
        report.app = OpenReport.App(state: .started, pid: 9, bundleId: "dev.x.App", log: "/w/app.log")
        report.linkSent = false
        report.exitedAfter = 0
        #expect(report.failure?.code == .appCrashed)
        #expect(report.failure?.message
                == "xcd started the app, and it exited 0.0s later without a crash report, before the link was sent")
        #expect(report.text.contains("\napp exited 0.0s later (no crash report found), before the link was sent\n"))
        report.crash = CrashReport(path: "/r/App.ips", processName: "App", pid: 9, bundleId: "dev.x.App",
                                   exception: "EXC_BREAKPOINT (SIGTRAP)", termination: nil, frames: [])
        #expect(report.failure?.message == "xcd started the app, and it crashed 0.0s later, before the link was sent")
        #expect(report.text.contains("\napp crashed 0.0s later, before the link was sent\n"))
        #expect(Renderer.report(report, command: "open", format: .json).contains(#""linkSent":false"#))
    }

    @Test func aResultAsJSON() throws {
        var report = try report("item", ["id": "1"])
        report.app = OpenReport.App(state: .running, pid: 4312, bundleId: "dev.x.App", log: nil)
        let json = Renderer.report(report, command: "open", format: .json)
        #expect(json == #"{"command":"open","data":{"app":{"bundleId":"dev.x.App","pid":4312,"state":"running"},"#
                + #""device":"iphone","deviceSummary":"iphone (iPhone 18 Pro, iOS 27.0)","dryRun":false,"kind":"url","#
                + #""route":"item","url":"sampleapp://sampleapp/item?id=1","worktree":"feat"},"ok":true,"#
                + #""worktree":"feat"}"#)
    }
}
