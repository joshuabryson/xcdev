import Foundation

/// Which XCUITest element type each element of idb's tree is, so the engine sees the roles the XCUITest runner gave.
/// idb's read names an element's accessibility `type`, `subrole`, and `traits`, not XCUITest's element type, so the
/// rules below were found by pairing idb's reads of the fixture screens with the runner's trees of the same screens.
/// Most roles follow from the element itself; the rest from where it sits in the tree.
enum IdbRoles {
    private static let other = 1, application = 2, window = 4, alert = 7, button = 9, keyboard = 19, key = 20
    private static let navigationBar = 21, tabBar = 22, toolbar = 24, statusBar = 25, collectionView = 32
    private static let slider = 33, icon = 44, text = 48, webView = 58, cell = 75, stepper = 79

    /// Types that name one element type whatever the traits.
    private static let plainTypes = [
        "Application": application, "PopUpButton": button, "RadioButton": button, "StaticText": text, "Image": 43,
        "Link": 42, "TabGroup": 37, "ScrollArea": 46,
    ]

    /// The XCUITest element type of an element of idb's tree, from its own fields and its children.
    static func elementType(type: String, subrole: String?, traits: [String], children: [IdbElement]) -> Int {
        let traits = Set(traits)
        // A key that is also a button (shift, return, emoji, dictation) is a button to XCUITest.
        if traits.contains("KeyboardKey") { return traits.contains("Button") ? button : key }
        if let plain = plainTypes[type] { return plain }
        switch type {
        case "Button": return traits.contains("LaunchIcon") ? icon : button
        case "CheckBox": return subrole == "AXSwitch" ? 40 : other
        case "TextField": return subrole == "AXSecureTextField" ? 50 : 49
        // A scroll bar reads as a slider that holds its thumb; XCUITest calls it other. A slider has no children.
        case "Slider": return children.isEmpty ? slider : other
        case "Sheet": return traits.contains("Alert") ? alert : other
        // SwiftUI's stepper is the one adjustable element idb gives no type.
        case "": return traits.contains("Adjustable") ? stepper : other
        case "Heading", "Group": return headingOrGroupType(type: type, traits: traits, children: children)
        default: return other
        }
    }

    /// A list's row, a web view, or a list; otherwise a heading is text, and a group nothing in particular.
    private static func headingOrGroupType(type: String, traits: Set<String>, children: [IdbElement]) -> Int {
        if isCell(type: type, traits: traits, children: children) { return cell }
        if type == "Heading" { return text }
        // A web view: the group that offers text operations around the page's scroll area.
        if offersText(traits) && children.contains(where: { $0.type == "ScrollArea" }) { return webView }
        let rows = children.contains {
            isCell(type: $0.type ?? "", traits: Set($0.traits ?? []), children: $0.children ?? [])
        }
        return rows ? collectionView : other
    }

    /// A list's row: a group or heading that offers text operations, other than web content (every element of a page
    /// offers them) and a web view.
    private static func isCell(type: String, traits: Set<String>, children: [IdbElement]) -> Bool {
        (type == "Group" || type == "Heading") && offersText(traits) && !traits.contains("WebContent")
            && !children.contains { $0.type == "ScrollArea" }
    }

    private static func offersText(_ traits: Set<String>) -> Bool { traits.contains("TextOperationsAvailable") }

    // MARK: The tree's rules

    /// Every element's XCUITest element type, in `tree`'s order: `elementType`, then the rules that need the
    /// element's place in the tree.
    static func elementTypes(in tree: IdbTree) -> [Int] {
        let elements = tree.elements
        var types = elements.map {
            elementType(type: $0.type ?? "", subrole: $0.subrole, traits: $0.traits ?? [], children: $0.children ?? [])
        }
        for index in elements.indices {
            if let named = namedType(elements[index]) { types[index] = named }
            guard let parent = tree.parents[index] else { continue }
            if let placed = placedType(elements[index], parent: elements[parent], parentType: types[parent]) {
                types[index] = placed
            }
        }
        for bar in tabBars(in: tree, types: types) { types[bar] = tabBar }
        for (trait, type) in [("KeyboardKey", keyboard), ("StatusBarElement", statusBar)] {
            if let container = container(of: trait, in: tree, types: types) { types[container] = type }
        }
        return types
    }

    /// A group UIKit names: a toolbar is called "Toolbar", and a navigation bar after the title it holds.
    private static func namedType(_ element: IdbElement) -> Int? {
        guard element.type == "Group", let name = element.identifier, !name.isEmpty else { return nil }
        if name == "Toolbar" { return toolbar }
        let titled = (element.children ?? []).contains { $0.type == "Heading" && $0.label == name }
        return titled ? navigationBar : nil
    }

    /// What an element is because of its parent. Parents come first in the tree's order, so `parentType` is final.
    /// A window is a group right under the application; SpringBoard's live tree on a foldable has no windows, and its
    /// icons sit there instead.
    private static func placedType(_ element: IdbElement, parent: IdbElement, parentType: Int) -> Int? {
        if parent.type == "Application" { return element.type == "Group" ? window : nil }
        // A widget in a stack on the Home Screen: a labelled group inside a launch icon.
        if element.type == "Group", !(element.label ?? "").isEmpty, (parent.traits ?? []).contains("LaunchIcon") {
            return icon
        }
        // A web view's scroll view, and the content view inside that, are web views too.
        if parentType == webView && (element.type == "ScrollArea"
            || parent.type == "ScrollArea" && offersText(Set(element.traits ?? []))) {
            return webView
        }
        return nil
    }

    /// The tab bars: the nearest labelled group above each tab button that is not a segment (a segment's parent is a
    /// `TabGroup`). On the iPhone Duo the tab bar floats with no labelled group of its own, and the nearest is the
    /// screen-wide toolbar, which stays a toolbar.
    private static func tabBars(in tree: IdbTree, types: [Int]) -> Set<Int> {
        let elements = tree.elements
        var bars: Set<Int> = []
        for index in elements.indices where elements[index].subrole == "AXTabButton" {
            guard let parent = tree.parents[index], elements[parent].type != "TabGroup" else { continue }
            var current: Int? = parent
            while let above = current, !(elements[above].type == "Group" && !(elements[above].label ?? "").isEmpty) {
                current = tree.parents[above]
            }
            if let bar = current, types[bar] != toolbar { bars.insert(bar) }
        }
        return bars
    }

    /// The container of the elements with `trait` (keyboard keys, status bar items): the parent of the most of them,
    /// and then the outermost of the parents with the same frame above it, short of a window.
    private static func container(of trait: String, in tree: IdbTree, types: [Int]) -> Int? {
        var counts: [Int: Int] = [:]
        for index in tree.elements.indices where (tree.elements[index].traits ?? []).contains(trait) {
            if let parent = tree.parents[index] { counts[parent, default: 0] += 1 }
        }
        // The first of the parents with the most, so a tie always picks the same one.
        guard var top = counts.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) })?.key else { return nil }
        while let parent = tree.parents[top], ![window, application].contains(types[parent]),
              tree.elements[parent].frame == tree.elements[top].frame {
            top = parent
        }
        return top
    }
}
