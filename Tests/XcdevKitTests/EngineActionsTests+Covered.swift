import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// Taps and other touches on what a sheet, dialog, popover or the app's own alert covers.
extension EngineActionsTests {
    /// A screen with a sheet up, in the order iOS lists it: the screen's own buttons, the dismiss region, then the
    /// sheet with `sheetButtons`.
    static func sheetApp(_ sheetButtons: [SnapshotNode]) -> SnapshotNode {
        node(2, label: "SampleApp", screen, [
            node(4, screen, [
                node(1, screen, [
                    node(9, id: "showSheet", label: "Show sheet", ScreenRect(x: 16, y: 355, w: 370, h: 52)),
                    node(9, id: "closeBehind", label: "Close", ScreenRect(x: 16, y: 420, w: 370, h: 52)),
                ]),
                node(1, ScreenRect(x: 8, y: 415, w: 386, h: 459),
                     [node(1, id: CoverRule.dismissRegion, label: "dismiss popup", screen)] + sheetButtons),
            ]),
        ])
    }

    static let sheetClose = node(9, id: "closeSheet", label: "Close", ScreenRect(x: 24, y: 600, w: 100, h: 44))
    static let secondSheetClose = node(9, id: "closeSheetTwo", label: "Close",
                                       ScreenRect(x: 24, y: 700, w: 100, h: 44))

    @Test func aTapOnACoveredElementIsRefusedWithItsCover() {
        let (engine, device) = make(Self.sheetApp([Self.sheetClose]))
        let tap = engine.tap(request(.id("showSheet"), timeout: 0.3))
        let press = engine.longPress(request(.id("showSheet"), timeout: 0.3))
        for result in [tap, press] {
            guard case .failure(let refused) = result else { Issue.record("touched"); continue }
            #expect(refused.code == RunnerFailure.Code.notHittable
                    && refused.message == "the element is behind a sheet, dialog or popover")
            #expect(refused.frame == ScreenRect(x: 16, y: 355, w: 370, h: 52))
        }
        #expect(device.events.isEmpty && device.nodeEvents.isEmpty)
    }

    @Test func aTargetOnTheScreenAndItsSheetTakesTheSheets() throws {
        let (engine, device) = make(Self.sheetApp([Self.sheetClose]))
        let tapped = try engine.tap(request(.label("Close"))).get()
        #expect(tapped.element?.identifier == "closeSheet" && device.events == ["tap 74,622"])
    }

    /// `--index` counts from 0, among the matches nothing covers.
    @Test func indexCountsUncoveredMatchesOnly() throws {
        let (engine, device) = make(Self.sheetApp([Self.sheetClose, Self.secondSheetClose]))
        var second = request(.label("Close"))
        second.index = 1
        #expect(try engine.tap(second).get().element?.identifier == "closeSheetTwo")
        var third = request(.label("Close"), timeout: 0.3)
        third.index = 2
        guard case .failure(let none) = engine.tap(third) else { Issue.record("tapped"); return }
        #expect(none.code == RunnerFailure.Code.notFound && device.events == ["tap 74,722"])
    }

    /// A ref names one element, so `--index` has nothing to pick among, as before covers were set aside.
    @Test func aRefTakesNoIndex() throws {
        let (engine, device) = make(Self.sheetApp([Self.sheetClose]))
        let tree = try engine.tree(TreeRequest(bundleId: Self.bundle, system: false, all: false)).get()
        var tap = request(.ref(try #require(tree.elements.first { $0.identifier == "closeSheet" }?.ref)))
        tap.index = 1
        _ = try engine.tap(tap).get()
        #expect(device.events == ["tap 74,622"])
    }

    @Test func twoUncoveredMatchesAreStillAmbiguous() {
        let (engine, device) = make(Self.sheetApp([Self.sheetClose, Self.secondSheetClose]))
        guard case .failure(let several) = engine.tap(request(.label("Close"))) else { Issue.record("tapped"); return }
        #expect(several.code == RunnerFailure.Code.ambiguous
                && several.candidates.map(\.identifier) == ["closeSheet", "closeSheetTwo"])
        #expect(device.events.isEmpty)
    }

    @Test func theOnScreenListLeavesCoveredElementsOut() {
        let (engine, _) = make(Self.sheetApp([Self.sheetClose]))
        guard case .failure(let missing) = engine.tap(request(.id("nowhere"), timeout: 0.3)) else {
            Issue.record("tapped"); return
        }
        #expect(missing.code == RunnerFailure.Code.notFound && missing.seen.contains("closeSheet"))
        for name in ["showSheet", "Show sheet", "closeBehind"] { #expect(!missing.seen.contains(name), "\(name)") }
    }

    /// A state check matches as a tap does: the sheet's element is checked, and a covered one is not on screen.
    @Test func aStateCheckSetsCoveredMatchesAside() throws {
        let (engine, _) = make(Self.sheetApp([Self.sheetClose]))
        let close = try engine.expect(ExpectRequest(target: request(.label("Close")), condition: .enabled)).get()
        #expect(close.element?.identifier == "closeSheet")
        let behind = engine.expect(ExpectRequest(target: request(.id("showSheet"), timeout: 0.3), condition: .enabled))
        guard case .failure(let failure) = behind else { Issue.record("checked"); return }
        #expect(failure.code == RunnerFailure.Code.notFound)
    }
}
