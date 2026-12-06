import Foundation
import Testing
@testable import XcdevKit

@Suite final class StepLibraryTests {
    private var roots: [String] = []

    deinit {
        for root in roots { try? FileManager.default.removeItem(atPath: root) }
    }

    static let yaml = """
    version: 1
    project: App.xcodeproj
    presets:
      seeded: { args: [-seed] }
      empty: { env: { EMPTY: "1" } }
    deeplinks:
      routes:
        item: { description: Item, url: "app://item/{id}", params: { id: {} }, expect: "id:item" }
        fresh: { description: Fresh, url: "app://home", preset: seeded, expect: "id:home" }
        login: { description: Login, launch: { args: [-login] }, expect: "id:login" }
        reset: { description: Reset, run: ./reset.sh }
    """

    var config: XcdevConfig {
        get throws { try ConfigLoader.parse(main: Self.yaml) }
    }

    func library(_ files: [String: String]) throws -> StepLibrary {
        let root = NSTemporaryDirectory() + "steplib-" + UUID().uuidString
        roots.append(root)
        for (path, text) in files {
            let full = root + "/" + path
            try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try text.write(toFile: full, atomically: true, encoding: .utf8)
        }
        return StepLibrary(worktreeRoot: root, parse: StepTestParser.parse)
    }

    func issues(_ files: [String: String], journey: String = "j") async throws -> [String] {
        let lib = try library(files)
        let file = try await lib.file(.journey, named: journey).get()
        guard case .failure(let found) = await lib.plan(file, config: try config) else {
            Issue.record("the plan was accepted")
            return []
        }
        return found.issues.map(\.text)
    }

    @Test func aJourneyRunsItsPathsFirstWithThePathLinesMarked() async throws {
        let lib = try library(["xcdev/paths/cart.steps": "from home\ntap id:cart\nwait id:cartList\n",
                               "xcdev/paths/home.steps": "preset seeded\ntap id:home\nwait id:homeList\n",
                               "xcdev/journeys/checkout.steps": "from cart\ntap id:pay\nexpect id:done\n",
            ])
        let journey = try await lib.file(.journey, named: "checkout").get()
        let plan = try await lib.plan(journey, config: try config).get()
        #expect(plan.preset == "seeded" && !plan.restartsAtStart)
        #expect(plan.steps.map(\.line.text) == ["tap id:home", "wait id:homeList", "tap id:cart", "wait id:cartList",
                                                "tap id:pay", "expect id:done",
            ])
        #expect(plan.steps.map(\.inPath) == [true, true, true, true, false, false])
        #expect(plan.files == ["xcdev/paths/home.steps", "xcdev/paths/cart.steps", "xcdev/journeys/checkout.steps"])
    }

    // Review Focus 5
    @Test func theSamePresetNamedTwiceIsOnePreset() async throws {
        let lib = try library(["xcdev/paths/home.steps": "preset seeded\nwait id:home\n",
                               "xcdev/journeys/j.steps": "from home\npreset seeded\nexpect id:x\n",
            ])
        #expect(try await lib.plan(lib.file(.journey, named: "j").get(), config: try config).get().preset == "seeded")
    }

    @Test func twoPresetsAreRefused() async throws {
        let found = try await issues(["xcdev/paths/home.steps": "preset seeded\nwait id:home\n",
                                "xcdev/journeys/j.steps": "from home\npreset empty\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/journeys/j.steps:2: two presets: 'seeded' (xcdev/paths/home.steps:1) and 'empty' "
            + "(xcdev/journeys/j.steps:2); a journey and the paths it starts from name at most one",
            ])
    }

    @Test func aCycleIsRefused() async throws {
        let found = try await issues(["xcdev/paths/a.steps": "from b\nwait id:a\n",
                                "xcdev/paths/b.steps": "from a\nwait id:b\n",
                                "xcdev/journeys/j.steps": "from a\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/b.steps:1: from: the paths start from each other: a → b → a"])
    }

    @Test func aMissingPathIsNamedWithASuggestion() async throws {
        let found = try await issues(["xcdev/paths/cart.steps": "wait id:cart\n",
                                "xcdev/journeys/j.steps": "from crat\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/journeys/j.steps:1: from: no path named 'crat' in xcdev/paths; "
            + "did you mean 'cart'?",
            ])
    }

    @Test func aMissingPathWithNothingCloseHasNoSuggestion() async throws {
        let found = try await issues(["xcdev/journeys/j.steps": "from zzzzzzzz\nexpect id:x\n"])
        #expect(found == ["xcdev/journeys/j.steps:1: from: no path named 'zzzzzzzz' in xcdev/paths"])
    }

    @Test func aJourneyCannotStartFromAJourney() async throws {
        let found = try await issues(["xcdev/journeys/other.steps": "expect id:o\n",
                                "xcdev/journeys/j.steps": "from other\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/journeys/j.steps:1: from: 'other' is a journey; "
            + "a journey starts from a path, never another journey",
            ])
    }

    @Test func aBadPathNameIsRefused() async throws {
        let found = try await issues(["xcdev/journeys/j.steps": "from ../Home\nexpect id:x\n"])
        #expect(found == ["xcdev/journeys/j.steps:1: from: '../Home' is not a path name: use lower case letters, "
            + "digits, and -, with / between folders",
            ])
    }

    @Test func anUnknownPresetOrRouteIsRefused() async throws {
        let found = try await issues(["xcdev/journeys/j.steps": "preset nope\nopen nowhere\nexpect id:x\n"])
        #expect(found == ["xcdev/journeys/j.steps:1: preset: no preset named 'nope' in .xcdev.yml",
                          "xcdev/journeys/j.steps:2: open: no route named 'nowhere' in .xcdev.yml",
            ])
    }

    @Test func aScriptRouteIsRefused() async throws {
        let found = try await issues(["xcdev/journeys/j.steps": "open reset\nexpect id:x\n"])
        #expect(found == ["xcdev/journeys/j.steps:1: open: 'reset' runs a project script, which a step file can't "
            + "use: write its steps in a path instead",
            ])
    }

    @Test func aRestartingRouteMustComeFirst() async throws {
        let lib = try library(["xcdev/journeys/j.steps": "open fresh\nexpect id:home\n",
                               "xcdev/journeys/k.steps": "open login\nexpect id:login\n",
            ])
        let fresh = try await lib.plan(lib.file(.journey, named: "j").get(), config: try config).get()
        #expect(fresh.restartsAtStart && fresh.preset == "seeded")
        let login = try await lib.plan(lib.file(.journey, named: "k").get(), config: try config).get()
        #expect(login.restartsAtStart && login.preset == nil)

        let later = try await issues(["xcdev/journeys/j.steps": "tap id:a\nopen fresh\nexpect id:home\n"])
        #expect(later == ["xcdev/journeys/j.steps:2: open: 'fresh' restarts the app, so it must be the first step"])
        let launch = try await issues(["xcdev/journeys/j.steps": "tap id:a\nopen login\nexpect id:home\n"])
        #expect(launch == ["xcdev/journeys/j.steps:2: open: 'login' restarts the app, so it must be the first step"])
        let afterPath = try await issues(["xcdev/paths/home.steps": "wait id:home\n",
                                    "xcdev/journeys/j.steps": "from home\nopen fresh\nexpect id:home\n",
            ])
        #expect(afterPath == ["xcdev/journeys/j.steps:2: open: 'fresh' restarts the app, so it must be the first step"])
    }

    @Test func aRoutesPresetCountsAsTheFilesPreset() async throws {
        let found = try await issues(["xcdev/journeys/j.steps": "preset empty\nopen fresh\nexpect id:home\n"])
        #expect(found == ["xcdev/journeys/j.steps:2: two presets: 'empty' (xcdev/journeys/j.steps:1) and 'seeded' "
            + "(xcdev/journeys/j.steps:2); a journey and the paths it starts from name at most one",
            ])
    }

    @Test func aPlainRouteMayComeAnywhere() async throws {
        let lib = try library(["xcdev/journeys/j.steps": "tap id:a\nopen item id=3\nexpect id:item\n"])
        let plan = try await lib.plan(lib.file(.journey, named: "j").get(), config: try config).get()
        #expect(!plan.restartsAtStart && plan.preset == nil && plan.steps.count == 3)
    }

    @Test func routeParametersAreChecked() async throws {
        let found = try await issues(["xcdev/journeys/j.steps": "open item\nexpect id:x\n"])
        let message = try #require(found.first)
        #expect(found.count == 1 && message.hasPrefix("xcdev/journeys/j.steps:1: open: route 'item' needs id"))
    }

    @Test func aPathFileIsHeldToItsArrivalRule() async throws {
        let found = try await issues(["xcdev/paths/home.steps": "tap id:home\n",
                                "xcdev/journeys/j.steps": "from home\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/home.steps: a path must end with a wait or an expect that shows it arrived"])
    }

    @Test func everyProblemInEveryFileIsReportedAtOnce() async throws {
        let found = try await issues(["xcdev/paths/home.steps": "tap id:home\n",
                                "xcdev/journeys/j.steps": "from home\nopen nowhere\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/home.steps: a path must end with a wait or an expect that shows it arrived",
                          "xcdev/journeys/j.steps:2: open: no route named 'nowhere' in .xcdev.yml",
        ])
    }

    @Test func aJourneysOwnProblemsAndItsChainsAreReportedTogether() async throws {
        let lib = try library(["xcdev/paths/cart.steps": "tap @1,2\nwait id:cart\n",
                               "xcdev/journeys/j.steps": "from cart\ntap @1,2\nexpect id:x\n",
            ])
        guard case .failure(let found) = await lib.plan(.journey, named: "j", config: try config) else {
            Issue.record("the plan was accepted")
            return
        }
        let point = "is a point, which taps whatever is there: name an element with id:, label:, or label~"
        #expect(found.issues.map(\.text) == ["xcdev/journeys/j.steps:2: '@1,2' " + point,
                                              "xcdev/paths/cart.steps:1: '@1,2' " + point,
        ])
    }

    /// Text read elsewhere (`xcd ui steps`) brings its reader's problems; they come first, and the file is still
    /// planned.
    @Test func theReadersProblemsComeBeforeThePlans() async throws {
        let lib = try library([:])
        let (file, read) = await StepFileReader.read("from nowhere\ntap @1,2\n", file: "<stdin>", name: "<stdin>",
                                                     kind: .scratch, parse: StepTestParser.parse)
        guard case .failure(let found) = await lib.plan(file, readIssues: read, config: try config) else {
            Issue.record("the plan was accepted")
            return
        }
        #expect(found.issues.map(\.line) == [2, 1])
        #expect(found.issues.last?.message == "from: no path named 'nowhere' in xcdev/paths")
        let (clean, none) = await StepFileReader.read("tap id:x\n", file: "<stdin>", name: "<stdin>", kind: .scratch,
                                                      parse: StepTestParser.parse)
        let unread = StepIssue(file: "<stdin>", line: nil, message: "an issue the reader found")
        guard case .failure(let alone) = await lib.plan(clean, readIssues: none + [unread], config: try config) else {
            Issue.record("a plan with the reader's problem was accepted")
            return
        }
        #expect(alone.issues == [unread])
    }

    @Test func aPathThatStartsFromItselfIsACycle() async throws {
        let found = try await issues(["xcdev/paths/a.steps": "from a\nwait id:a\n",
                                "xcdev/journeys/j.steps": "from a\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/a.steps:1: from: the paths start from each other: a → a"])
    }

    @Test func aBadRouteInTheMiddleOfTheChainIsReported() async throws {
        let found = try await issues(["xcdev/paths/a.steps": "wait id:a\n",
                                "xcdev/paths/b.steps": "from a\nopen nowhere\nwait id:b\n",
                                "xcdev/journeys/j.steps": "from b\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/b.steps:2: open: no route named 'nowhere' in .xcdev.yml"])
    }

    /// A file that is missing, that is not UTF-8 text, or that can't be read at all says so in the words `xcd ui steps`
    /// uses for its own file.
    @Test func aFileThatCannotBeReadSaysWhy() async throws {
        let lib = try library(["xcdev/journeys/j.steps": "from home\nexpect id:x\n",
                               "xcdev/journeys/folder.steps/inner.txt": "a folder, not a file",
                               "xcdev/paths/other.steps": "wait id:o\n",
            ])
        let notText = Data("wait id:x ".utf8) + Data([0xC3, 0x28])
        try notText.write(to: URL(fileURLWithPath: lib.worktreeRoot + "/xcdev/paths/home.steps"))
        func issues(_ result: Result<StepFile, StepIssues>) -> [String] {
            guard case .failure(let found) = result else { return ["read"] }
            return found.issues.map(\.text)
        }
        #expect(issues(await lib.file(.journey, named: "nope")) == ["xcdev/journeys/nope.steps: no such file"])
        #expect(issues(await lib.file(.journey, named: "folder")) == ["xcdev/journeys/folder.steps: could not be read"])
        guard case .failure(let found) = await lib.plan(.journey, named: "j", config: try config) else {
            Issue.record("the plan was accepted")
            return
        }
        #expect(found.issues.map(\.text) == ["xcdev/paths/home.steps: could not be read as UTF-8 text"])
    }

    @Test func aFolderNamedLikeAStepFileIsNotListed() throws {
        let lib = try library(["xcdev/paths/x.steps/inner.txt": "no", "xcdev/paths/cart.steps": "wait id:c\n",
            ])
        #expect(lib.names(.path) == ["cart"])
    }

    @Test func namesAreListedSorted() throws {
        let lib = try library(["xcdev/paths/settings/about.steps": "wait id:a\n",
                               "xcdev/paths/cart.steps": "wait id:c\n",
                               "xcdev/paths/README.md": "notes",
            ])
        #expect(lib.names(.path) == ["cart", "settings/about"])
        #expect(lib.names(.journey).isEmpty)
    }

    @Test func aNameThatIsNotValidIsStillListed() throws {
        let lib = try library(["xcdev/paths/Bad Name.steps": "wait id:a\n"])
        #expect(lib.names(.path) == ["Bad Name"] && !StepLibrary.isName("Bad Name"))
    }

    @Test func nameRules() {
        #expect(StepLibrary.isName("cart") && StepLibrary.isName("settings/about-us2"))
        for bad in ["", "/a", "a/", "A"] { #expect(!StepLibrary.isName(bad)) }
    }
}
