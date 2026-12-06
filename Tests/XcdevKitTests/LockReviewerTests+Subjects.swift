import Foundation
import Testing
@testable import XcdevKit

/// Presets, routes and the hook that paths and journeys use: the entries they get, and their statuses.
extension LockReviewerTests {
    static let subjectsConfig = """
        version: 1
        project: App.xcodeproj
        presets:
          seeded: { args: [-seed] }
        deeplinks:
          vars: { scheme: app }
          routes:
            item: { description: Item, url: "{scheme}://item/{id}", params: { id: {} }, expect: "id:item" }
        hooks:
          post-launch: ./scripts/after.sh

        """

    /// A rig with `config`, the hook's script, and journey `j`, all in one commit. By default `j` uses the preset and
    /// the route.
    func subjectsRig(config: String = LockReviewerTests.subjectsConfig,
                     journey: String = "preset seeded\nopen item id=1\nexpect id:x\n") throws -> LockReviewRig {
        let rig = try LockReviewRig(config: config)
        try rig.write("scripts/after.sh", "echo after\n")
        try rig.write("xcdev/journeys/j.steps", journey)
        try rig.commit()
        return rig
    }

    /// `<kind> <name> <status>` for each.
    func described(_ files: [ReviewedFile]) -> [String] {
        files.map { "\($0.kind.rawValue) \($0.name) \($0.status.rawValue)" }
    }

    /// The fingerprint of the preset `seeded` with these args.
    private func seeded(_ args: String) throws -> String {
        let config = try ConfigLoader.parse(main: Self.subjectsConfig.replacingOccurrences(of: "[-seed]", with: args))
        return try #require(Fingerprints.preset(config.presets?["seeded"]))
    }

    @Test func aCommittedJourneysPresetRouteAndHookGetUnreviewedEntries() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        let review = try await rig.review()
        #expect(review.added.map(\.key) == ["journey:j", "preset:seeded", "route:item", "hook:post-launch"])
        #expect(review.added.allSatisfy { $0.state == .unreviewed && rig.log.matches($0, in: rig.log.records()) })
        #expect(described(review.subjects)
                == ["preset seeded unreviewed", "route item unreviewed", "hook post-launch unreviewed"])
        #expect(review.status(.journey, "j")?.status == .unreviewed)
        let lock = try JourneyLock.load(worktreeRoot: rig.root)
        let config = try ConfigLoader.parse(main: Self.subjectsConfig)
        #expect(lock[.preset, "seeded"]?.fingerprint == Fingerprints.preset(config.presets?["seeded"]))
        #expect(lock[.route, "item"]?.fingerprint == Fingerprints.route(config.routes["item"], vars: config.linkVars))
        #expect(lock[.hook, "post-launch"]?.fingerprint
                == Fingerprints.hook(command: "./scripts/after.sh", worktreeRoot: rig.root))
    }

    @Test func aChangedPresetBlocksEveryUserAndNamesIt() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/k.steps", "preset seeded\nexpect id:k\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.editConfig("[-seed]", "[-seed, -more]")
        let review = try await rig.review()
        #expect(review.status(.preset, "seeded")?.status == .changed)
        for name in ["j", "k"] {
            #expect(review.status(.journey, name)?.status == .blocked)
            #expect(review.status(.journey, name)?.because == ["preset seeded (changed)"])
        }
        #expect(described(review.waiting(for: nil)) == ["preset seeded changed"])
        #expect(review.added.isEmpty && review.flagged.isEmpty)
    }

    @Test func aChangedVarBlocksTheRouteThatNamesIt() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        _ = try await rig.review()
        try rig.editConfig("{ scheme: app }", "{ scheme: beta }")
        let review = try await rig.review()
        #expect(review.status(.route, "item")?.status == .changed)
        #expect(review.status(.journey, "j")?.status == .blocked)
        #expect(review.status(.journey, "j")?.because == ["route item (changed)"])
    }

    @Test func aChangedUnusedVarDoesNot() async throws {
        let config = Self.subjectsConfig.replacingOccurrences(of: "{ scheme: app }", with: "{ scheme: app, host: one }")
        let rig = try subjectsRig(config: config)
        defer { rig.remove() }
        _ = try await rig.review()
        try rig.editConfig("host: one", "host: two")
        let review = try await rig.review()
        #expect(review.status(.route, "item")?.status == .unreviewed)
        #expect(review.status(.journey, "j")?.status == .unreviewed)
        #expect(review.status(.journey, "j")?.because == [])
    }

    @Test func aChangedHookScriptBlocksEveryJourney() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/k.steps", "expect id:k\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.write("scripts/after.sh", "echo changed\n")
        let review = try await rig.review()
        #expect(review.status(.hook, "post-launch")?.status == .changed)
        for name in ["j", "k"] {
            #expect(review.status(.journey, name)?.status == .blocked)
            #expect(review.status(.journey, name)?.because == ["hook post-launch (changed)"])
        }
    }

    /// The hook's script is read from the commit that first committed a journey, as `.xcdev.yml` is, so a script
    /// changed before the first review still reads changed.
    @Test func aHookScriptChangedBeforeTheFirstReviewIsChanged() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        try rig.write("scripts/after.sh", "echo changed\n")
        try rig.commit()
        let review = try await rig.review()
        #expect(review.status(.hook, "post-launch")?.status == .changed)
        #expect(review.status(.journey, "j")?.because == ["hook post-launch (changed)"])
    }

    @Test func aLocalOverrideOverridesItsUsers() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        try rig.write("xcdev/journeys/k.steps", "expect id:k\n")
        try rig.commit()
        _ = try await rig.review()
        try rig.write(".xcdev.local.yml", "presets:\n  seeded: { args: [-local] }\n")
        let review = try await rig.review()
        #expect(review.status(.preset, "seeded")?.status == .overridden)
        #expect(review.status(.journey, "j")?.status == .overridden)
        #expect(review.status(.journey, "j")?.because == ["preset seeded (overridden)"])
        #expect(review.status(.journey, "k")?.status == .unreviewed)
        #expect(review.status(.route, "item")?.status == .unreviewed)
        #expect(review.waiting(for: nil).isEmpty)
    }

    /// With `.xcdev.yml` missing or invalid alone, nothing can be fingerprinted from it, so every used subject is
    /// overridden.
    @Test func aTrackedConfigThatIsMissingOrInvalidOverridesEverySubject() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        _ = try await rig.review()
        let merged = try ConfigLoader.parse(main: Self.subjectsConfig)
        let review = try await rig.reviewer.review(tracked: nil, merged: merged)
        #expect(described(review.subjects)
                == ["preset seeded overridden", "route item overridden", "hook post-launch overridden"])
        #expect(review.status(.journey, "j")?.status == .overridden)
        #expect(review.status(.journey, "j")?.because
                == ["preset seeded (overridden)", "route item (overridden)", "hook post-launch (overridden)"])
    }

    @Test func aSubjectOnlyNewFilesUseIsNew() async throws {
        let rig = try LockReviewRig(config: Self.subjectsConfig)
        defer { rig.remove() }
        try rig.commit()
        try rig.write("xcdev/journeys/j.steps", "preset seeded\nopen item id=1\nexpect id:x\n")
        let review = try await rig.review()
        #expect(described(review.subjects) == ["preset seeded new", "route item new", "hook post-launch new"])
        #expect(review.status(.journey, "j")?.status == .new)
        #expect(review.added.isEmpty && rig.lockText == nil)
    }

    /// The cost the spec's rule accepts, pinned so it stays deliberate: a subject's first fingerprint comes from the
    /// commit that first committed a file using it, whose `.xcdev.yml` had no such preset.
    @Test func aPresetCommittedAfterItsJourneyIsChangedUntilApproved() async throws {
        let without = Self.subjectsConfig.replacingOccurrences(of: "presets:\n  seeded: { args: [-seed] }\n", with: "")
        let rig = try subjectsRig(config: without)
        defer { rig.remove() }
        try rig.write(".xcdev.yml", Self.subjectsConfig)
        try rig.commit()
        let review = try await rig.review()
        #expect(review.status(.preset, "seeded")?.status == .changed)
        #expect(review.status(.journey, "j")?.status == .blocked)
        #expect(review.status(.journey, "j")?.because == ["preset seeded (changed)"])
        #expect(review.added.map(\.key) == ["journey:j", "route:item", "hook:post-launch"])
        try await rig.approve(LockEntry(fingerprint: try seeded("[-seed]"), state: .approved, kind: .preset,
                                        name: "seeded"))
        let approved = try await rig.review()
        #expect(approved.status(.preset, "seeded")?.status == .approved)
        #expect(approved.status(.journey, "j")?.status == .unreviewed)
    }

    /// Ruling L: the user approved preset v2. Writing v1 back and deleting the preset's line must not make v1 run as
    /// unreviewed: the entry comes back from the newest record, not from the first commit's config.
    @Test func aRevertedApprovedPresetWithItsLineDeletedIsChanged() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        _ = try await rig.review()
        try rig.editConfig("[-seed]", "[-seed2]")
        try rig.commit()
        let approved = LockEntry(fingerprint: try seeded("[-seed2]"), state: .approved, kind: .preset, name: "seeded")
        try await rig.approve(approved)
        try rig.editConfig("[-seed2]", "[-seed]")
        try rig.removeLockLine(.preset, "seeded")
        let review = try await rig.review()
        #expect(review.status(.preset, "seeded")?.status == .changed)
        #expect(review.status(.journey, "j")?.status == .blocked)
        #expect(review.status(.journey, "j")?.because == ["preset seeded (changed)"])
        #expect(review.added.isEmpty && review.flagged.isEmpty)
        #expect(try JourneyLock.load(worktreeRoot: rig.root)[.preset, "seeded"] == approved)
    }

    /// A record with no fingerprint can't give the preset's entry back, and its first version must not stand in for
    /// it: the removal stays flagged, and the preset reads changed.
    @Test func aSubjectRecordWithoutAFingerprintLeavesTheRemovalFlagged() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        let recorded = LockEntry(fingerprint: try seeded("[-seed]"), state: .approved, kind: .preset, name: "seeded")
        try await rig.log.append([recorded], now: LockReviewRig.when)
        let text = try String(contentsOfFile: rig.log.file, encoding: .utf8)
        try text.replacingOccurrences(of: "\"\(recorded.fingerprint)\"", with: "null")
            .write(toFile: rig.log.file, atomically: true, encoding: .utf8)
        let review = try await rig.review()
        #expect(review.flagged == [
            "preset seeded was removed from xcdev/journeys.lock, but its deletion was never approved",
        ])
        #expect(review.status(.preset, "seeded")?.status == .changed)
        #expect(review.status(.journey, "j")?.because == ["preset seeded (changed)"])
        #expect(review.added.map(\.key) == ["journey:j", "route:item", "hook:post-launch"])
    }

    /// Ruling I for subjects: nothing is written while the lock has a line xcd did not write, and each subject takes
    /// the status its would-be entry gives.
    @Test func anUnreadableLockGetsNoSubjectEntries() async throws {
        let rig = try subjectsRig()
        defer { rig.remove() }
        try rig.writeLock(Self.header + "\n<<<<<<< HEAD\n")
        let recorded = LockEntry(fingerprint: try seeded("[-seed]"), state: .approved, kind: .preset, name: "seeded")
        try await rig.log.append([recorded], now: LockReviewRig.when)
        let before = rig.lockText
        let review = try await rig.review()
        #expect(described(review.subjects)
                == ["preset seeded approved", "route item unreviewed", "hook post-launch unreviewed"])
        #expect(review.added.isEmpty && rig.log.records().count == 1 && rig.lockText == before)
    }

    /// The lock holds a name as one field, so a preset whose name has a space can never get an entry: what uses it
    /// waits, and no line xcd can't read is written.
    @Test func aPresetNameTheLockCantHoldBlocksItsUsers() async throws {
        let config = Self.subjectsConfig.replacingOccurrences(of: "seeded:", with: "\"seeded one\":")
        let rig = try subjectsRig(config: config, journey: "preset \"seeded one\"\nexpect id:x\n")
        defer { rig.remove() }
        let review = try await rig.review()
        #expect(review.status(.preset, "seeded one")?.status == .changed)
        #expect(review.status(.journey, "j")?.because == ["preset seeded one (changed)"])
        #expect(review.added.map(\.key) == ["journey:j", "hook:post-launch"])
        #expect(try JourneyLock.load(worktreeRoot: rig.root).unreadable.isEmpty)
    }

    /// A route's preset counts as a preset the file names.
    @Test func usesNamesTheFromPathThePresetsAndTheRoutes() async throws {
        let config = try ConfigLoader.parse(main: """
            version: 1
            project: App.xcodeproj
            presets:
              seeded: { args: [-seed] }
              empty: {}
            deeplinks:
              routes:
                fresh: { description: Fresh, url: "app://home", preset: empty }
                item: { description: Item, url: "app://item/{id}", params: { id: {} } }

            """)
        let text = "from home\npreset seeded\nopen fresh\nopen item id=1\nopen item id=2\nexpect id:x\n"
        let (file, _) = await StepFileReader.read(text, file: "xcdev/journeys/j.steps", name: "j", kind: .journey,
                                                  parse: StepTestParser.parse)
        #expect(LockReviewer.uses(of: file, config: config)
                == Uses(paths: ["home"], presets: ["empty", "seeded"], routes: ["fresh", "item"]))
    }
}
