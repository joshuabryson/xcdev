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

    func issues(_ files: [String: String], journey: String = "j") throws -> [String] {
        let lib = try library(files)
        let file = try lib.file(.journey, named: journey).get()
        guard case .failure(let found) = lib.plan(file, config: try config) else {
            Issue.record("the plan was accepted")
            return []
        }
        return found.issues.map(\.text)
    }

    @Test func aJourneyRunsItsPathsFirstWithThePathLinesMarked() throws {
        let lib = try library(["xcdev/paths/cart.steps": "from home\ntap id:cart\nwait id:cartList\n",
                               "xcdev/paths/home.steps": "preset seeded\ntap id:home\nwait id:homeList\n",
                               "xcdev/journeys/checkout.steps": "from cart\ntap id:pay\nexpect id:done\n",
            ])
        let journey = try lib.file(.journey, named: "checkout").get()
        let plan = try lib.plan(journey, config: try config).get()
        #expect(plan.preset == "seeded" && !plan.restartsAtStart)
        #expect(plan.steps.map(\.line.text) == ["tap id:home", "wait id:homeList", "tap id:cart", "wait id:cartList",
                                                "tap id:pay", "expect id:done",
            ])
        #expect(plan.steps.map(\.inPath) == [true, true, true, true, false, false])
        #expect(plan.files == ["xcdev/paths/home.steps", "xcdev/paths/cart.steps", "xcdev/journeys/checkout.steps"])
    }

    // Review Focus 5
    @Test func theSamePresetNamedTwiceIsOnePreset() throws {
        let lib = try library(["xcdev/paths/home.steps": "preset seeded\nwait id:home\n",
                               "xcdev/journeys/j.steps": "from home\npreset seeded\nexpect id:x\n",
            ])
        #expect(try lib.plan(lib.file(.journey, named: "j").get(), config: try config).get().preset == "seeded")
    }

    @Test func twoPresetsAreRefused() throws {
        let found = try issues(["xcdev/paths/home.steps": "preset seeded\nwait id:home\n",
                                "xcdev/journeys/j.steps": "from home\npreset empty\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/journeys/j.steps:2: two presets: 'seeded' (xcdev/paths/home.steps:1) and 'empty' "
            + "(xcdev/journeys/j.steps:2); a journey and the paths it starts from name at most one",
            ])
    }

    @Test func aCycleIsRefused() throws {
        let found = try issues(["xcdev/paths/a.steps": "from b\nwait id:a\n",
                                "xcdev/paths/b.steps": "from a\nwait id:b\n",
                                "xcdev/journeys/j.steps": "from a\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/b.steps:1: from: the paths start from each other: a → b → a"])
    }

    @Test func aMissingPathIsNamedWithASuggestion() throws {
        let found = try issues(["xcdev/paths/cart.steps": "wait id:cart\n",
                                "xcdev/journeys/j.steps": "from crat\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/journeys/j.steps:1: from: no path named 'crat' in xcdev/paths; "
            + "did you mean 'cart'?",
            ])
    }

    @Test func aMissingPathWithNothingCloseHasNoSuggestion() throws {
        let found = try issues(["xcdev/journeys/j.steps": "from zzzzzzzz\nexpect id:x\n"])
        #expect(found == ["xcdev/journeys/j.steps:1: from: no path named 'zzzzzzzz' in xcdev/paths"])
    }

    @Test func aJourneyCannotStartFromAJourney() throws {
        let found = try issues(["xcdev/journeys/other.steps": "expect id:o\n",
                                "xcdev/journeys/j.steps": "from other\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/journeys/j.steps:1: from: 'other' is a journey; "
            + "a journey starts from a path, never another journey",
            ])
    }

    @Test func aBadPathNameIsRefused() throws {
        let found = try issues(["xcdev/journeys/j.steps": "from ../Home\nexpect id:x\n"])
        #expect(found == ["xcdev/journeys/j.steps:1: from: '../Home' is not a path name: use lower case letters, "
            + "digits, and -, with / between folders",
            ])
    }

    @Test func anUnknownPresetOrRouteIsRefused() throws {
        let found = try issues(["xcdev/journeys/j.steps": "preset nope\nopen nowhere\nexpect id:x\n"])
        #expect(found == ["xcdev/journeys/j.steps:1: preset: no preset named 'nope' in .xcdev.yml",
                          "xcdev/journeys/j.steps:2: open: no route named 'nowhere' in .xcdev.yml",
            ])
    }

    @Test func aScriptRouteIsRefused() throws {
        let found = try issues(["xcdev/journeys/j.steps": "open reset\nexpect id:x\n"])
        #expect(found == ["xcdev/journeys/j.steps:1: open: 'reset' runs a project script, which a step file can't "
            + "use: write its steps in a path instead",
            ])
    }

    @Test func aRestartingRouteMustComeFirst() throws {
        let lib = try library(["xcdev/journeys/j.steps": "open fresh\nexpect id:home\n",
                               "xcdev/journeys/k.steps": "open login\nexpect id:login\n",
            ])
        let fresh = try lib.plan(lib.file(.journey, named: "j").get(), config: try config).get()
        #expect(fresh.restartsAtStart && fresh.preset == "seeded")
        let login = try lib.plan(lib.file(.journey, named: "k").get(), config: try config).get()
        #expect(login.restartsAtStart && login.preset == nil)

        let later = try issues(["xcdev/journeys/j.steps": "tap id:a\nopen fresh\nexpect id:home\n"])
        #expect(later == ["xcdev/journeys/j.steps:2: open: 'fresh' restarts the app, so it must be the first step"])
        let launch = try issues(["xcdev/journeys/j.steps": "tap id:a\nopen login\nexpect id:home\n"])
        #expect(launch == ["xcdev/journeys/j.steps:2: open: 'login' restarts the app, so it must be the first step"])
        let afterPath = try issues(["xcdev/paths/home.steps": "wait id:home\n",
                                    "xcdev/journeys/j.steps": "from home\nopen fresh\nexpect id:home\n",
            ])
        #expect(afterPath == ["xcdev/journeys/j.steps:2: open: 'fresh' restarts the app, so it must be the first step"])
    }

    @Test func aRoutesPresetCountsAsTheFilesPreset() throws {
        let found = try issues(["xcdev/journeys/j.steps": "preset empty\nopen fresh\nexpect id:home\n"])
        #expect(found == ["xcdev/journeys/j.steps:2: two presets: 'empty' (xcdev/journeys/j.steps:1) and 'seeded' "
            + "(xcdev/journeys/j.steps:2); a journey and the paths it starts from name at most one",
            ])
    }

    @Test func aPlainRouteMayComeAnywhere() throws {
        let lib = try library(["xcdev/journeys/j.steps": "tap id:a\nopen item id=3\nexpect id:item\n"])
        let plan = try lib.plan(lib.file(.journey, named: "j").get(), config: try config).get()
        #expect(!plan.restartsAtStart && plan.preset == nil && plan.steps.count == 3)
    }

    @Test func routeParametersAreChecked() throws {
        let found = try issues(["xcdev/journeys/j.steps": "open item\nexpect id:x\n"])
        let message = try #require(found.first)
        #expect(found.count == 1 && message.hasPrefix("xcdev/journeys/j.steps:1: open: route 'item' needs id"))
    }

    @Test func aPathFileIsHeldToItsArrivalRule() throws {
        let found = try issues(["xcdev/paths/home.steps": "tap id:home\n",
                                "xcdev/journeys/j.steps": "from home\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/home.steps: a path must end with a wait or an expect that shows it arrived"])
    }

    @Test func everyProblemInEveryFileIsReportedAtOnce() throws {
        let found = try issues(["xcdev/paths/home.steps": "tap id:home\n",
                                "xcdev/journeys/j.steps": "from home\nopen nowhere\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/home.steps: a path must end with a wait or an expect that shows it arrived",
                          "xcdev/journeys/j.steps:2: open: no route named 'nowhere' in .xcdev.yml",
        ])
    }

    @Test func aJourneysOwnProblemsAndItsChainsAreReportedTogether() throws {
        let lib = try library(["xcdev/paths/cart.steps": "tap @1,2\nwait id:cart\n",
                               "xcdev/journeys/j.steps": "from cart\ntap @1,2\nexpect id:x\n",
            ])
        guard case .failure(let found) = lib.plan(.journey, named: "j", config: try config) else {
            Issue.record("the plan was accepted")
            return
        }
        let point = "is a point, which taps whatever is there: name an element with id:, label:, or label~"
        #expect(found.issues.map(\.text) == ["xcdev/journeys/j.steps:2: '@1,2' " + point,
                                              "xcdev/paths/cart.steps:1: '@1,2' " + point,
        ])
    }

    @Test func aPathThatStartsFromItselfIsACycle() throws {
        let found = try issues(["xcdev/paths/a.steps": "from a\nwait id:a\n",
                                "xcdev/journeys/j.steps": "from a\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/a.steps:1: from: the paths start from each other: a → a"])
    }

    @Test func aBadRouteInTheMiddleOfTheChainIsReported() throws {
        let found = try issues(["xcdev/paths/a.steps": "wait id:a\n",
                                "xcdev/paths/b.steps": "from a\nopen nowhere\nwait id:b\n",
                                "xcdev/journeys/j.steps": "from b\nexpect id:x\n",
            ])
        #expect(found == ["xcdev/paths/b.steps:2: open: no route named 'nowhere' in .xcdev.yml"])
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
