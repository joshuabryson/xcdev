import Foundation
import Testing
@testable import XcdevKit

/// The role table: which XCUITest element type an element of idb's tree is. Each row is an element recorded in
/// `Fixtures/Idb` whose role the XCUITest runner's saved tree of the same screen names (`IdbTranslationTests` pairs
/// them all); the traits are copied from the recordings.
@Suite struct IdbRolesTests {
    func type(_ type: String, _ traits: [String], subrole: String? = nil, children: [IdbElement] = []) -> Int {
        IdbRoles.elementType(type: type, subrole: subrole, traits: traits, children: children)
    }

    func element(_ type: String?, _ traits: [String] = ["Scrollable"], label: String? = nil,
                 identifier: String? = nil, children: [IdbElement] = []) -> IdbElement {
        IdbElement(label: label, identifier: identifier, type: type, traits: traits, children: children)
    }

    @Test func theTypeAloneNamesMostRoles() {
        #expect(type("Application", ["None"]) == 2)
        #expect(type("Button", ["Button", "Scrollable"]) == 9)
        #expect(type("Button", ["Button", "NotEnabled", "Scrollable"]) == 9)
        #expect(type("PopUpButton", ["Button", "PopupButton", "Scrollable"]) == 9)
        #expect(type("RadioButton", ["Button", "Selected", "TabButton", "Scrollable"], subrole: "AXTabButton") == 9)
        #expect(type("RadioButton", ["Button", "Scrollable"], subrole: "AXTabButton") == 9)
        #expect(type("CheckBox", ["Button", "Scrollable", "Toggle"], subrole: "AXSwitch") == 40)
        #expect(type("StaticText", ["StaticText", "Scrollable"]) == 48)
        #expect(type("Heading", ["Header", "Scrollable"]) == 48)
        #expect(type("Heading", ["StaticText", "Header", "Scrollable"]) == 48)
        #expect(type("Image", ["Image", "Scrollable"]) == 43)
        #expect(type("TextField", ["TextEntry", "Scrollable", "TextOperationsAvailable"]) == 49)
        #expect(type("TextField", ["TextEntry", "SecureTextField", "Scrollable"], subrole: "AXSecureTextField") == 50)
        #expect(type("TabGroup", ["Scrollable"]) == 37)
        #expect(type("ScrollArea", ["Scrollable"]) == 46)
        #expect(type("Link", ["Link", "StaticText", "WebContent", "Scrollable", "TextOperationsAvailable"]) == 42)
        #expect(type("Group", ["Scrollable"]) == 1)
        #expect(type("Group", ["None"]) == 1)
        #expect(type("GenericElement", ["StatusBarElement", "AllowsLayoutChangeInStatusBar"]) == 1)
    }

    @Test func aLaunchIconIsAnIcon() {
        #expect(type("Button", ["LaunchIcon"]) == 44)
        #expect(type("Button", ["UpdatesFrequently", "LaunchIcon", "Scrollable"]) == 44)
    }

    /// SwiftUI's stepper has no type in idb's read.
    @Test func anAdjustableElementWithoutATypeIsAStepper() {
        #expect(type("", ["Adjustable", "Scrollable"]) == 79)
        #expect(type("", ["Scrollable"]) == 1)
    }

    /// A scroll bar reads as a `Slider` holding its thumb; XCUITest calls it `other`. A slider control has no
    /// children.
    @Test func aScrollBarIsNotASlider() {
        #expect(type("Slider", ["Adjustable", "Scrollable"]) == 33)
        #expect(type("Slider", ["Adjustable", "Scrollable"], children: [element("Group")]) == 1)
    }

    @Test func aKeyIsAKeyUnlessItIsAlsoAButton() {
        #expect(type("Button", ["PlaysSound", "KeyboardKey", "Scrollable"]) == 20)
        #expect(type("Button", ["PlaysSound", "KeyboardKey", "DeleteKey", "Scrollable"]) == 20)
        #expect(type("Button", ["Button", "Selected", "PlaysSound", "KeyboardKey", "Scrollable"]) == 9)
        #expect(type("Button", ["Button", "KeyboardKey", "Scrollable"]) == 9)
    }

    @Test func theSystemAlertsSheetIsAnAlert() {
        #expect(type("Sheet", ["Scrollable", "Alert"]) == 7)
        #expect(type("Sheet", ["Scrollable"]) == 1)
    }

    @Test func aRowIsACellAndItsListACollectionView() {
        let row = element("Group", ["Scrollable", "TextOperationsAvailable"])
        #expect(type("Group", ["Scrollable", "TextOperationsAvailable"]) == 75)
        #expect(type("Heading", ["Header", "Scrollable", "TextOperationsAvailable"]) == 75)
        #expect(type("Group", ["Scrollable"], children: [element("Group"), row]) == 32)
        #expect(type("Group", ["Scrollable"], children: [element("Group"), element("Heading")]) == 1)
    }

    /// Every element of a web page offers text operations; a heading there is text, not a row.
    @Test func webContentIsNeverACell() {
        #expect(type("Heading", ["StaticText", "Header", "WebContent", "Scrollable", "TextOperationsAvailable"]) == 48)
        #expect(type("Group", ["WebContent", "Scrollable", "TextOperationsAvailable"]) == 1)
    }

    @Test func theGroupAroundAWebViewsScrollAreaIsAWebView() {
        let scrollArea = element("ScrollArea", children: [element("Group", ["Scrollable", "TextOperationsAvailable"])])
        #expect(type("Group", ["Scrollable", "TextOperationsAvailable"], children: [scrollArea]) == 58)
    }

    /// On the iPhone Duo the tab bar floats inside the screen-wide toolbar, with no labelled group of its own. The
    /// runner's trees call that group `toolbar` on the iPhone, so it stays one.
    @Test func theToolbarIsNeverTheTabBar() throws {
        for screen in ["duo-closed", "duo-open"] {
            let root = try IdbTranslation.root(fromJSON: Fixture.string("Idb/\(screen)/complete.ax.json"))
            var nodes: [FlatNode] = []
            TreeBuilder.flatten(root.snapshot, source: .app, into: &nodes)
            #expect(nodes.filter { $0.identifier == "Toolbar" }.map(\.role) == ["toolbar"], "\(screen)")
            #expect(!nodes.contains { $0.role == "tabBar" }, "\(screen)")
        }
    }
}
