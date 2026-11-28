import Foundation
import XcdevKit

/// Compares a tree the UI driver read with the XCUITest runner's saved one (`Tests/IntegrationTests/RunnerTrees`).
/// The saved trees hold `<udid>`, `<home>`, `<clock>`, and `<date>` where `scripts/record-runner-trees.sh` (deleted in
/// plan 13b, in git history) replaced what changes from run to run; the agent's tree gets the same replacements, and a
/// token in the saved tree stands for any value.
private struct SavedTreeBody: Decodable { let tree: TreeResult }

private struct SavedTreeEnvelope: Decodable { let data: SavedTreeBody }

public enum RunnerTreeComparison {
    /// How closely a tree must match.
    public enum Bar {
        /// The same elements in the same order, with every field equal and frames within 0.5 pt.
        case exact
        /// The same named elements with the same roles and frames, and each `id:` and `label:` target resolving to the
        /// same element. `ignoring` names elements the saved tree has and a run may not.
        case loose(ignoring: @Sendable (TreeElement) -> Bool)
    }

    public static let framePoints = 0.5

    /// The package's folder: this file sits in `Tests/XcdevTestSupport`.
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path

    /// The labels of the sample app's tab buttons.
    public static let tabs: Set = ["Sample", "Controls", "Touch", "Web", "Lists"]

    /// Loads `<name>.json` from the saved trees.
    public static func saved(_ name: String) throws -> [TreeElement] {
        let url = URL(fileURLWithPath: repoRoot + "/Tests/IntegrationTests/RunnerTrees/\(name).json")
        return try JSONDecoder().decode(SavedTreeEnvelope.self, from: Data(contentsOf: url)).data.tree.elements
    }

    /// A scroll bar: how many there are, and what they say, varies with how far content has loaded.
    @Sendable public static func scrollBar(_ element: TreeElement) -> Bool { element.label.contains("scroll bar") }

    /// What a run may lack of the Photos alert: the scroll bars, the alert's image (named by a path in the clone), and
    /// the permission extension's own texts, which load late and which even the runner misses at times.
    @Sendable public static func photosAlertExtras(_ element: TreeElement) -> Bool {
        scrollBar(element) || (element.source == .system && (element.role == "image" || element.depth >= 18))
    }

    // MARK: Normalising

    /// The port of `normalize` in `scripts/record-runner-trees.sh` (in git history): the clone's udid, the home folder
    /// in front of a path in the clone, a status bar clock, and a weekday date.
    static func normalized(_ text: String, udid: String) -> String {
        var text = text
        let devices = "/Library/Developer/CoreSimulator/Devices/"
        if !udid.isEmpty, let range = text.range(of: devices + udid) {
            text = "<home>" + text[range.lowerBound...]
        }
        if !udid.isEmpty { text = text.replacingOccurrences(of: udid, with: "<udid>") }
        let clock = #"^\d{1,2}:\d{2}( [AP]M)?$"#
        let days = "Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday"
        if text.range(of: clock, options: .regularExpression) != nil { return "<clock>" }
        if text.range(of: "^(\(days)), [A-Za-z]+ \\d{1,2}$", options: .regularExpression) != nil { return "<date>" }
        return text
    }

    static func normalized(_ elements: [TreeElement], udid: String) -> [TreeElement] {
        elements.map { element in
            var element = element
            element.label = normalized(element.label, udid: udid)
            element.identifier = normalized(element.identifier, udid: udid)
            element.value = element.value.map { normalized($0, udid: udid) }
            return element
        }
    }

    /// Whether the saved text and the run's agree; a token in the saved text agrees with anything.
    static func same(_ saved: String?, _ actual: String?) -> Bool {
        saved == actual || (saved.map { ["<clock>", "<date>"].contains($0) } ?? false)
    }

    static func near(_ saved: ScreenRect, _ actual: ScreenRect) -> Bool {
        [saved.x - actual.x, saved.y - actual.y, saved.w - actual.w, saved.h - actual.h]
            .allSatisfy { abs($0) <= framePoints }
    }

    /// A tab button's identifier is empty after a fresh launch and a symbol name later, in both readers alike.
    static func isTabButton(_ element: TreeElement) -> Bool {
        element.role == "button" && tabs.contains(element.label)
    }

    // MARK: Comparing

    /// What differs, empty when the trees match to `bar`. `keepTabIdentifiers` compares the tab buttons' identifiers
    /// too, for a screen read in a fresh launch before any typing.
    public static func differences(saved: [TreeElement], actual: [TreeElement], udid: String, bar: Bar,
                                   keepTabIdentifiers: Bool = false) -> [String] {
        let actual = normalized(actual, udid: udid)
        switch bar {
        case .exact:
            return exact(saved, actual, keepTabIdentifiers: keepTabIdentifiers)
        case .loose(let ignoring):
            return loose(saved.filter { !ignoring($0) }, actual.filter { !ignoring($0) })
        }
    }

    static func exact(_ saved: [TreeElement], _ actual: [TreeElement], keepTabIdentifiers: Bool) -> [String] {
        guard saved.count == actual.count else {
            let first = firstDifference(saved, actual)
            return ["\(actual.count) elements, the runner saw \(saved.count): first difference at \(first)"]
        }
        var found: [String] = []
        for (index, pair) in zip(saved, actual).enumerated() {
            let (was, now) = pair
            let skipRole = was.role == "key" || now.role == "key"
            let skipId = isTabButton(was) && !keepTabIdentifiers
            let checks: [(String, Bool)] = [
                ("role", skipRole || was.role == now.role),
                ("label", same(was.label, now.label)),
                ("identifier", skipId || same(was.identifier, now.identifier)),
                ("value", same(was.value, now.value)),
                ("placeholder", was.placeholder == now.placeholder),
                ("enabled", was.enabled == now.enabled),
                ("selected", was.selected == now.selected),
                ("frame", near(was.frame, now.frame)),
            ]
            for (field, matches) in checks where !matches {
                found.append("#\(index) \(field): runner \(describe(was)) / agent \(describe(now))")
            }
        }
        return Array(found.prefix(25))
    }

    static func loose(_ saved: [TreeElement], _ actual: [TreeElement]) -> [String] {
        func named(_ element: TreeElement) -> Bool { !element.label.isEmpty || !element.identifier.isEmpty }
        var found: [String] = []
        for was in saved where named(was) {
            let candidates = actual.filter {
                $0.role == was.role && same(was.identifier, $0.identifier) && same(was.label, $0.label)
            }
            if !candidates.contains(where: { near(was.frame, $0.frame) }) {
                found.append("missing \(describe(was)); same name and role: "
                    + "\(candidates.map { describe($0) + " at \($0.frame)" })")
            }
        }
        for target in Set(saved.map(\.identifier).filter { !$0.isEmpty }) {
            found += resolution("id:\(target)", saved.first { $0.identifier == target },
                                actual.first { $0.identifier == target })
        }
        for target in Set(saved.map(\.label).filter { !$0.isEmpty }) {
            found += resolution("label:\(target)", saved.first { $0.label == target },
                                actual.first { $0.label == target })
        }
        return Array(found.prefix(25))
    }

    /// A target must name the same element in both trees.
    static func resolution(_ target: String, _ saved: TreeElement?, _ actual: TreeElement?) -> [String] {
        guard let saved, let actual else { return actual == nil ? ["\(target) resolves to nothing"] : [] }
        let same = saved.role == actual.role && near(saved.frame, actual.frame)
        return same ? [] : ["\(target) resolves to \(describe(actual)), the runner's is \(describe(saved))"]
    }

    public static func describe(_ element: TreeElement) -> String {
        "\(element.role) \"\(element.label)\" id=\"\(element.identifier)\" value=\(element.value ?? "nil") "
            + "at \(element.frame.x),\(element.frame.y) \(element.frame.w)x\(element.frame.h)"
    }

    /// Where two trees of different length first differ, to say what was added or lost.
    static func firstDifference(_ saved: [TreeElement], _ actual: [TreeElement]) -> String {
        for (index, pair) in zip(saved, actual).enumerated()
        where pair.0.role != pair.1.role || pair.0.label != pair.1.label {
            return "#\(index): runner \(describe(pair.0)) / agent \(describe(pair.1))"
        }
        let longer = saved.count > actual.count ? saved : actual
        let name = saved.count > actual.count ? "only the runner" : "only the agent"
        return "#\(min(saved.count, actual.count)): \(name) has \(describe(longer[min(saved.count, actual.count)]))"
    }
}

// MARK: Known differences

/// Where a tool's tree differs from the runner's saved one on purpose. The contract suite checks that each is still
/// seen in the recorded reads, and the live parity test allows exactly these, so the two never drift apart.
extension RunnerTreeComparison {
    public enum KnownDifference: CaseIterable, Sendable {
        case tabButtonIdentifier, datePicker, pageIndicator, scrollBars, appBehindAlert, statusBarClock, runnerIcon,
             runnerInputView

        public var reason: String {
            switch self {
            case .tabButtonIdentifier:
                "a tab bar button carries its SF Symbol name as identifier; the runner's saved trees have none"
            case .datePicker:
                "the compact date picker reads as a plain group around its button; nothing in it says date picker"
            case .pageIndicator:
                "SpringBoard's page dots read as a slider with no children, as a slider control does"
            case .appBehindAlert:
                "the runner read the app under a system alert; a tool that reads only what is in front gives a bare "
                    + "root for the app"
            case .statusBarClock:
                "the clock's place and width follow the time it shows"
            case .scrollBars:
                "how many scroll bars there are, and what they say, varies with how far content has loaded"
            case .runnerIcon:
                "the runner's saved Home Screen has the runner app's own icon and the label inside it, since the "
                    + "runner was installed when it was saved; a clone without the runner has neither"
            case .runnerInputView:
                "the runner's saved Home Screen has the running runner's `inputView`, three times; a clone without "
                    + "the runner has none"
            }
        }
    }

    /// The runner's saved tree in the terms of the tool's: the roles it cannot tell apart, no scroll bars, and none of
    /// the runner's own elements.
    public static func runnerTree(_ screen: String) throws -> [TreeElement] {
        let elements = try saved(screen)
        let runnersOwn = runnersOwn(in: elements)
        return elements.compactMap { element in
            guard !scrollBar(element), !runnersOwn(element) else { return nil }
            var element = element
            switch element.role {
            case "datePicker": element.role = "other"
            case "pageIndicator": element.role = "slider"
            default: break
            }
            return element
        }
    }

    /// The identifier of the runner app's Home Screen icon.
    public static let runnerIcon = "XcdRunner-Runner"

    /// Whether an element is the runner's own, in a tree saved while the runner was installed and running, which its
    /// icon being there shows (runnerIcon, runnerInputView): the icon, the label view inside the icon's frame, and the
    /// `inputView`s. In a tree without the icon, no element is.
    static func runnersOwn(in elements: [TreeElement]) -> (TreeElement) -> Bool {
        let icons = elements.filter { $0.role == "icon" && $0.identifier == runnerIcon }.map(\.frame)
        guard !icons.isEmpty else { return { _ in false } }
        return { element in
            element.identifier == runnerIcon || element.identifier == "inputView"
                || (element.identifier == "label-view" && icons.contains { holds($0, element.frame) })
        }
    }

    /// Whether `inner` lies within `outer`.
    static func holds(_ outer: ScreenRect, _ inner: ScreenRect) -> Bool {
        inner.x >= outer.x && inner.y >= outer.y
            && inner.x + inner.w <= outer.x + outer.w && inner.y + inner.h <= outer.y + outer.h
    }

    /// The tool's tree without scroll bars, and with the identifiers it gives tab bar buttons taken off.
    public static func toolTree(_ elements: [TreeElement]) -> [TreeElement] {
        var tabBarDepths: [Int] = []
        return elements.compactMap { element in
            guard !scrollBar(element) else { return nil }
            tabBarDepths.removeAll { $0 >= element.depth }
            var element = element
            if element.role == "tabBar" { tabBarDepths.append(element.depth) }
            if element.role == "button", !tabBarDepths.isEmpty, tabs.contains(element.label) {
                element.identifier = ""
            }
            return element
        }
    }
}
