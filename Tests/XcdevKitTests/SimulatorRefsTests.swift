import Foundation
import Testing
@testable import XcdevKit

@Suite struct SimulatorRefsTests {
    let paths = WorktreePaths(root: NSTemporaryDirectory() + "xcd-sim-refs-\(UUID().uuidString)")

    private func node(_ label: String, children: [SnapshotNode] = []) -> SnapshotNode {
        SnapshotNode(elementType: 9, identifier: "id-\(label)", label: label, value: "v", placeholder: nil,
                     frame: ScreenRect(x: 1, y: 2, w: 3, h: 4), enabled: true, selected: false, children: children)
    }

    private func sample(bootedAt: Double) -> SimulatorRefs {
        let signature = RefSignature(role: "button", identifier: "go", label: "Go", path: [2, 0], source: .app)
        let flat = FlatNode(role: "button", identifier: "go", label: "Go", value: nil, placeholder: nil,
                            frame: ScreenRect(x: 0, y: 0, w: 10, h: 10), enabled: true, selected: false, depth: 1,
                            source: .app, parent: 0, signature: signature, inKeyboard: false, window: 0,
                            focused: nil, handle: nil)
        return SimulatorRefs(refs: ["e1": signature], lastRef: 1, refNodes: ["e1": flat],
                             refScreen: ScreenRect(x: 0, y: 0, w: 390, h: 844),
                             memory: DriverMemory(lastGesture: 12.5, appPids: ["com.example": 42]),
                             bootedAt: bootedAt)
    }

    @Test func refsRoundTripThroughTheFile() throws {
        defer { try? FileManager.default.removeItem(atPath: paths.root) }
        let file = SimulatorRefStore.file(paths, device: "iPhone")
        let refs = sample(bootedAt: 1000)
        try SimulatorRefStore.save(refs, to: file)
        #expect(SimulatorRefStore.load(file, bootedAt: 1000) == refs)
    }

    @Test func refsSavedUnderAnotherBootAreEmpty() throws {
        defer { try? FileManager.default.removeItem(atPath: paths.root) }
        let file = SimulatorRefStore.file(paths, device: "iPhone")
        try SimulatorRefStore.save(sample(bootedAt: 1000), to: file)
        #expect(SimulatorRefStore.load(file, bootedAt: 2000) == .empty)
    }

    @Test func aMissingOrUnreadableRefFileIsEmpty() throws {
        defer { try? FileManager.default.removeItem(atPath: paths.root) }
        let file = SimulatorRefStore.file(paths, device: "iPhone")
        #expect(SimulatorRefStore.load(file, bootedAt: 1000) == .empty)
        try Disk.makeFolder(paths.stateDirectory)
        try Data("not json".utf8).write(to: URL(fileURLWithPath: file))
        #expect(SimulatorRefStore.load(file, bootedAt: 1000) == .empty)
    }

    @Test func forgettingRemovesTheFile() throws {
        defer { try? FileManager.default.removeItem(atPath: paths.root) }
        let file = SimulatorRefStore.file(paths, device: "iPhone")
        try SimulatorRefStore.save(sample(bootedAt: 1000), to: file)
        SimulatorRefStore.forget(file)
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test func theRefFileSitsBesideTheMacOnes() {
        #expect(SimulatorRefStore.file(paths, device: "iPhone") == paths.stateDirectory + "/ui-sim-iPhone.json")
    }

    @Test func aScreenElementsSnapshotNestsItsChildren() {
        let child = ScreenElement(node: node("child"), pid: 7, children: [])
        let parent = ScreenElement(node: node("parent"), pid: 7, children: [child])
        let expected = node("parent", children: [node("child")])
        #expect(parent.snapshot == expected)
    }
}
