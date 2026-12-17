import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// `xcd wt list` with details: each worktree's branch, devices, and their boot state.
extension WorktreeServiceTests {
    @Test func listDetailsShowsBranchDevicesAndBootState() async throws {
        let project = try TempProject.make(config: Self.config)
        defer { project.remove() }
        let sims = try FakeSimulators(runner: fake, catalogJSON: Fixture.string("simctl-list.json"))
        let svc = service(project)
        var main = try await svc.open(from: project.root)
        _ = try await svc.create(name: "feat", in: main)
        let (doomed, _) = try await svc.create(name: "doomed", in: main)
        let phone = try #require(sims.devices.first)
        try await SimctlClient(runner: fake, developerDir: nil).boot(udid: phone.udid)
        main.state.devices = [
            "watch": ProvisionedDevice(udid: "GONE", deviceType: "W", deviceTypeIdentifier: "w", runtime: "watchOS",
                                       runtimeIdentifier: "r"),
            "iphone": ProvisionedDevice(udid: phone.udid, deviceType: "P", deviceTypeIdentifier: "p", runtime: "iOS",
                                        runtimeIdentifier: "r"),
        ]
        try WorktreeStateStore.save(main.state, main.paths)
        try FileManager.default.removeItem(atPath: doomed.path)

        let items = try await svc.listDetails(projectRoot: project.root)
        #expect(items.map(\.name) == ["doomed", "feat", "main"])
        #expect(items[0].status == .missing && items[0].branch == nil && items[0].devices.isEmpty)
        #expect(items[1].status == .ready && items[1].branch == "feat" && items[1].devices.isEmpty)
        #expect(items[2].branch == "main")
        #expect(items[2].devices.map(\.name) == ["iphone", "watch"])
        #expect(items[2].devices.map(\.state) == ["Booted", "gone"])
        #expect(fake.commandLines.filter { $0.hasPrefix("xcrun simctl list") }.count == 1)
        #expect(WorktreeListReport(worktrees: items, includeProject: false).text.hasSuffix(
            "main  ready  branch=main  devices=iphone:Booted,watch:gone  \(project.root)"))
    }

    @Test func listDetailsSurvivesSimctlFailure() async throws {
        let project = try TempProject.make(config: Self.config)
        defer { project.remove() }
        fake.stub(["xcrun", "simctl", "list"], exitCode: 1, stderr: "CoreSimulator is sad")
        let svc = service(project)
        var main = try await svc.open(from: project.root)
        main.state.devices = [
            "iphone": ProvisionedDevice(udid: "U", deviceType: "P", deviceTypeIdentifier: "p", runtime: "iOS",
                                        runtimeIdentifier: "r"),
        ]
        try WorktreeStateStore.save(main.state, main.paths)
        let items = try await svc.listDetails(projectRoot: project.root)
        #expect(items.map(\.devices) == [[WorktreeListItem.Device(name: "iphone", udid: "U", state: "unknown")]])
    }

    @Test func listDetailsMeasuresNoSizesUnlessAsked() async throws {
        let project = try TempProject.make(config: Self.config)
        defer { project.remove() }
        let svc = service(project)
        let main = try await svc.open(from: project.root)
        _ = try await svc.create(name: "feat", in: main)
        let items = try await svc.listDetails(projectRoot: project.root)
        let everyProject = try await svc.listDetails(projectRoot: nil)
        #expect(!fake.commandLines.contains { $0.hasPrefix("du ") })
        #expect((items + everyProject).allSatisfy { $0.diskBytes == nil })
        #expect(!WorktreeListReport(worktrees: items, includeProject: false).text.contains("disk="))
    }

    @Test func listDetailsSkipsSimctlWithoutDevices() async throws {
        let project = try TempProject.make(config: Self.config)
        defer { project.remove() }
        let svc = service(project)
        _ = try await svc.open(from: project.root)
        #expect(try await svc.listDetails(projectRoot: project.root).map(\.name) == ["main"])
        #expect(!fake.commandLines.contains { $0.hasPrefix("xcrun simctl") })
    }
}
