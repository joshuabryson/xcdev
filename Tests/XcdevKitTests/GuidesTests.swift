import Foundation
import Testing
@testable import XcdevKit

@Suite struct GuidesTests {
    static let guidesDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/agents/guides").path

    /// The embedded guides are generated from docs/agents/guides; this fails until `scripts/embed-guides.sh` is re-run.
    @Test func embeddedGuidesMatchTheMarkdownInTheRepo() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.guidesDirectory)
            .filter { $0.hasSuffix(".md") }.sorted()
        let expectedTopics: [String] = ["start"] + files.map { String($0.dropLast(3)) }.filter { $0 != "start" }
        #expect(Guides.all.map(\.topic) == expectedTopics)
        for file in files {
            let markdown = try String(contentsOfFile: Self.guidesDirectory + "/" + file, encoding: .utf8)
            let guide = try Guides.guide(String(file.dropLast(3)))
            #expect(guide.markdown + "\n" == markdown, "run scripts/embed-guides.sh: \(file) changed")
        }
    }

    /// The guide an agent reads first: its checkout, what the notes about it mean, and when to ask the user.
    @Test func startGuideCoversTheCheckoutTheCommandsAndWhenToAsk() throws {
        let guide = try Guides.guide("start")
        #expect(guide.summary == "Start here: Apple-platform work with xcd")
        for text in [
            "The checkout you are in is yours", "`xcd wt create <name>`) only when the user asks", "hook=pending",
            "has no `.xcdev.yml`", "uncommitted changes", "\"elsewhere\"", "`xcd doctor --restart-simulators`",
            "`xcd guide setup`", "`xcd init --agents`", "## Everyday commands", "## Reading results",
            "| Open in Xcode | `xcd xcode` opens this worktree's project",
        ] {
            #expect(guide.markdown.contains(text), "the start guide doesn't say \(text)")
        }
    }

    /// The journeys guide: what an agent does before it says a change is done, and what it never does.
    @Test func theJourneysGuideIsListed() throws {
        #expect(Guides.all.map(\.topic).contains("journeys"))
        let guide = try Guides.guide("journeys").markdown
        for text in [
            "xcd journey run", "never edit, rename, or delete an existing path or journey",
            "never touch xcdev/journeys.lock", "unreachable", "step_failed", "check_failed", "start_failed",
            "ask the user to run `xcd journey approve <kind>:<name>` in their own terminal",
            "`xcd journey approve --all`", "`xcd journey go <path>`", "`xcd journey list`",
            "A named run is partial", "Keychain items survive", "`unused`", "refuses a path that does not run",
            "then the run is `journey_failed`", "One `xcd journey run` or `xcd journey go` at a time",
            "Commit the changes xcd makes to `xcdev/journeys.lock`", "says nothing about code changed since that build",
            "finds the app stopped after the fresh start",
        ] {
            #expect(guide.contains(text), "the journeys guide doesn't say \(text)")
        }
        #expect(try Guides.guide("start").markdown.contains("xcd guide journeys"))
        #expect(try Guides.guide("ui").markdown.contains("xcd journey go"))
    }

    @Test func setupGuideWalksThroughInitPlanAndExplain() throws {
        let guide = try Guides.guide("setup")
        #expect(guide.summary == "Set up xcd in a project")
        for step in [
            "xcd init --plan", "xcd config explain", "xcd init --set", "xcd init --defaults", "xcd config show",
            "xcd doctor", "xcd init --agents", "`agents`",
        ] {
            #expect(guide.markdown.contains(step), "setup guide doesn't mention \(step)")
        }
        // The reference covers every top-level section of the config.
        guard case .object(_, let fields) = ConfigSchema.v1 else { return }
        for field in fields where field.name != "version" {
            #expect(guide.markdown.contains("| `\(field.name)` |"), "setup guide has no row for \(field.name)")
        }
    }

    /// The guide names every `xcd ui` driving command, every target form, and every error an agent can get from them.
    @Test func uiGuideCoversTheCommandsTargetsAndErrors() throws {
        let guide = try Guides.guide("ui")
        #expect(guide.summary == "See and drive the app's UI")
        let commands = ["tree", "tap", "long-press", "type", "swipe", "button", "rotate", "wait", "screenshot", "stop"]
        for command in commands {
            #expect(guide.markdown.contains("`xcd ui \(command)"), "the ui guide doesn't mention xcd ui \(command)")
        }
        for form in [
            "`id:<identifier>`", "`label:<text>`", "`label~<text>`", "`ref:e<N>`", "`@x,y`", "--tree", "--system",
            "--bundle",
        ] {
            #expect(guide.markdown.contains(form), "the ui guide doesn't mention \(form)")
        }
        let codes: [ErrorCode] = [
            .elementNotFound, .elementNotHittable, .elementAmbiguous, .staleRef, .waitTimeout, .appCrashed,
            .runnerFailed, .toolMissing,
        ]
        for code in codes {
            #expect(guide.markdown.contains("| `\(code.rawValue)` |"), "the ui guide has no row for \(code.rawValue)")
        }
    }

    @Test func theUIGuideDescribesStepFiles() throws {
        let guide = try Guides.guide("ui").markdown
        for text in ["## Step files", "`xcd ui steps`", "expect <target> value \"", "never a point or a ref"] {
            #expect(guide.contains(text), "the ui guide doesn't say \(text)")
        }
    }

    /// A text's words are its label, so the example checks the label; and where a leading `open` and a later one run.
    @Test func theUIGuidesStepExampleChecksALabel() throws {
        let guide = try Guides.guide("ui").markdown
        #expect(guide.contains("expect id:welcome label \"Welcome back\"") && !guide.contains("value~\"welcome back\""))
        #expect(guide.contains("A text's words are its label. `value` is what a field, a switch, or a slider holds."))
        #expect(guide.contains("A first-step `open` runs before the other steps. One that restarts the app takes the "
                                   + "place of the relaunch, and starts the app with the file's preset."))
        #expect(guide.contains("An `open` after the first step sends to the running app. When the app is not "
                                   + "running, that step fails (`app_crashed`), and the app is not started."))
    }

    /// What idb's companion cannot do on a simulator: type outside a US keyboard (and the way round it), press the
    /// action and camera buttons, or paste; and installing it is the user's call, with all three lines.
    @Test func uiGuideSaysWhatTheSimulatorDriverCannotDo() throws {
        let guide = try Guides.guide("ui").markdown
        #expect(guide.contains("only characters on a US keyboard") && guide.contains(SimulatorDriver.untypeable)
                && guide.contains("`xcd sim pasteboard set --text …`, long-press the field, and tap Paste"))
        #expect(!guide.contains("by paste") && !guide.contains("only on devices that have them"))
        #expect(guide.contains("`action` and `camera` are refused on every simulator"))
        for line in CompanionSupervisor.installLines {
            #expect(guide.contains("`\(line)`"), "the ui guide doesn't give `\(line)`")
        }
        #expect(guide.contains("ask the user to install it"))
    }

    /// On a Mac, `--show` takes the person's focus at every launch, so the guide says what to do instead: open a window
    /// from the app's menus, and use the window's own controls for what a window menu does.
    @Test func uiGuideKeepsAgentsOffShowOnAMac() throws {
        let guide = try Guides.guide("ui").markdown
        #expect(guide.contains("`--show` takes the person's keyboard focus"))
        #expect(guide.contains("`xcd ui menu \"File > New Window\"`")
                && guide.contains("read disabled while the app is in the background"))
        #expect(!guide.contains("pointing to `xcd ui …` after `xcd run --device mac` "
                                + "and to `xcd launch --device mac --show`"))
    }

    /// On a Mac: the two data modes and what refuses them, the container, and the grant commands only the user may
    /// ask for.
    @Test func uiGuideCoversMacIsolationTheContainerAndTheGrants() throws {
        let guide = try Guides.guide("ui")
        for word in [
            "`isolation: shared`", "`isolation: suffix`", "`app_in_use`", "`.xcd-<worktree>`", "`config_invalid`",
            "`xcd sim container --device mac`", "`xcd doctor --grant-accessibility`",
            "`xcd doctor --grant-screen-recording`", "| `app_in_use` |",
        ] {
            #expect(guide.markdown.contains(word), "the ui guide doesn't mention \(word)")
        }
        // What an agent would otherwise get wrong: running a grant unasked, and expecting Screen Recording at once.
        for advice in ["only when the user says to", "quit and reopened", "never blocks a launch", "keychain"] {
            #expect(guide.markdown.contains(advice), "the ui guide doesn't say: \(advice)")
        }
        #expect(try Guides.guide("start").markdown.contains("a sandboxed Mac app's container"))
    }

    /// The guide names each kind of route, every key and flag, the script's variables, and every error `xcd open`
    /// gives.
    @Test func deeplinksGuideCoversRoutesFlagsAndErrors() throws {
        let guide = try Guides.guide("deeplinks")
        #expect(guide.summary == "Open the app's links and routes")
        for key in [
            "`url`", "`launch`", "`run`", "`params`", "`preset`", "`expect`", "`timeout`", "`vars`", "`values`",
            "`default`", "`optional`", "raw: true",
        ] {
            #expect(guide.markdown.contains(key), "the deeplinks guide doesn't mention \(key)")
        }
        for word in [
            "--cold", "--dry-run", "--device \"$XCD_DEVICE\"", "`XCD_ROUTE`", "`XCD_PARAM_<NAME>`",
            "`xcd sim open-url`", "onOpenURL", "CFBundleURLTypes", "applinks:", ".xcdev.local.yml",
            "`check: inconclusive`", "NSUserActivity",
        ] {
            #expect(guide.markdown.contains(word), "the deeplinks guide doesn't mention \(word)")
        }
        // What an agent would otherwise learn by failing: the first check is slow, how to get past an inconclusive one,
        // that opening the route again after a runner failure sends the link twice, and that a script must be
        // executable.
        for advice in [
            "The first check takes longer", "For a definite answer", "sends the link a second time",
            "chmod +x scripts/open-about.sh", "A script route's check",
        ] {
            #expect(guide.markdown.contains(advice), "the deeplinks guide doesn't say: \(advice)")
        }
        for state in [AppArrival.running, .started, .restarted, .startedByLink, .untouched] {
            #expect(guide.markdown.contains("`\(state.rawValue)`"),
                    "the deeplinks guide doesn't explain app=\(state.rawValue)")
        }
        let codes: [ErrorCode] = [
            .usage, .configInvalid, .appNotBuilt, .platformUnsupported, .appCrashed, .waitTimeout, .arrivalUnproven,
            .routeFailed, .runnerFailed,
        ]
        for code in codes {
            #expect(guide.markdown.contains("| `\(code.rawValue)` |"),
                    "the deeplinks guide has no row for \(code.rawValue)")
        }
    }

    /// The guide names each scope, says which findings to leave alone, and has a row for every way lint can fail to
    /// run.
    @Test func qualityGuideCoversTheScopesTheResultAndTheErrors() throws {
        let guide = try Guides.guide("quality")
        #expect(guide.summary == "Format and lint the code you changed")
        for word in [
            "`xcd lint`", "xcd lint --files", "xcd lint --all", "--base <ref>", "tool: swiftlint",
            #"run: ./scripts/lint.sh "$@""#, "`.swiftlint.yml`", "`.xcdev.local.yml`", "`xcd doctor --fix`",
            "`xcd config explain lint`", "(lint.tool is none)", "older findings",
        ] {
            #expect(guide.markdown.contains(word), "the quality guide doesn't mention \(word)")
        }
        // What an agent would otherwise get wrong: fixing findings that were there before, choosing a linter for the
        // user, installing one, and trusting findings made with the linter's default rules.
        for advice in [
            "Leave the older ones alone", "theirs to decide", "Do not install it yourself",
            "on a line you did not touch", "its default rules", #"one with no `"$@"` gets no files"#,
        ] {
            #expect(guide.markdown.contains(advice), "the quality guide doesn't say: \(advice)")
        }
        for code in [ErrorCode.notConfigured, .toolMissing, .lintFailed, .usage, .configInvalid, .subprocessFailed] {
            #expect(guide.markdown.contains("| `\(code.rawValue)` |"),
                    "the quality guide has no row for \(code.rawValue)")
        }
        #expect(try Guides.guide("setup").markdown.contains("`lint.tool`"))
    }

    /// The same guide for `xcd format`: the order of the two commands, each scope and the check, what is left alone,
    /// and a row for the way it fails.
    @Test func qualityGuideCoversFormatBesideLint() throws {
        let guide = try Guides.guide("quality")
        for word in [
            "`xcd format`", "xcd format --files", "xcd format --all", "xcd format --check", "tool: swiftformat",
            "swift-format (Apple's, inside Xcode)", #"run: ./scripts/format.sh "$@""#,
            #"check: ./scripts/format.sh --dry "$@""#, "`.swiftformat`", "`.swift-format`",
            "`xcd config explain format`", "(format.tool is none)", "format: nothing to reformat",
            "has Windows line endings (CRLF)",
        ] {
            #expect(guide.markdown.contains(word), "the quality guide doesn't mention \(word)")
        }
        // What an agent would otherwise get wrong: linting before formatting, reformatting code the change did not
        // touch, committing a reformat unread, and reformatting a whole file with other line endings unasked.
        for advice in [
            "Run `xcd format` first, then `xcd lint`", "Older code that is not in the project's format is left alone",
            "Read the diff before you commit it", "ask the user first", "numbered in the file as it is now",
        ] {
            #expect(guide.markdown.contains(advice), "the quality guide doesn't say: \(advice)")
        }
        #expect(guide.markdown.contains("| `\(ErrorCode.formatFailed.rawValue)` |"))
        #expect(try Guides.guide("setup").markdown.contains("`format.tool`"))
    }

    @Test func theGuidesSayWhenToShutTheCloneDown() throws {
        let rule = "When your work on the device is finished (the change is done, committed, or the investigation is "
            + "over), run `xcd sim shutdown --all`."
        let failsafe = "A clone nobody has used for 10 minutes shuts itself down; the next command boots it again in "
            + "about 15 seconds, with the app still installed."
        for topic in ["start", "ui"] {
            let guide = try Guides.guide(topic)
            #expect(guide.markdown.contains(rule) && guide.markdown.contains(failsafe), "\(topic)")
        }
        #expect(agentSnippet.contains(rule) && agentSnippet.contains(failsafe))
        let idle = "`xcd run --idle 1m` for a run that knows its end; "
            + "`--idle off` while a person is using the clone by hand."
        #expect(try Guides.guide("ui").markdown.contains(idle))
    }

    /// The XCUITest runner is gone: no guide and not the agents snippet may name it.
    @Test func noGuideNamesTheUIRunner() throws {
        for guide in Guides.all {
            #expect(!guide.markdown.contains("UI runner"), "\(guide.topic)")
        }
        #expect(!agentSnippet.contains("UI runner"))
    }

    @Test func listingAndUnknownTopic() throws {
        #expect(try GuideReport(topic: nil).text == """
        start      Start here: Apple-platform work with xcd
        deeplinks  Open the app's links and routes
        journeys   Check your work with journeys
        quality    Format and lint the code you changed
        setup      Set up xcd in a project
        ui         See and drive the app's UI
        read one: xcd guide <topic>
        """)
        #expect(try GuideReport(topic: "setup").text.hasPrefix("# Set up xcd in a project\n"))
        let error = #expect(throws: XcdError.self) { try Guides.guide("setpu") }
        #expect(error?.code == .usage)
        #expect(error?.next == "did you mean `xcd guide setup`?")
    }
}
