import AppKit
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension MacIsolationIntegrationTests {
    // MARK: Setting up and cleaning up

    /// A project whose Mac device has `isolation: <mode>`, committed, so every worktree has it.
    func project(isolation: String) throws -> TempProject {
        try TempProject.make(config: """
        version: 1
        project: SampleApp.xcodeproj
        schemes: { app: SampleApp, test: SampleApp }
        defaultDevice: mac
        devices:
          mac: { platform: macOS, isolation: \(isolation) }
        """, name: "Mac Isolation \(UUID().uuidString.prefix(6))",
             fixture: repoRoot + "/Fixtures/SampleApp", parent: testsHome)
    }

    /// Worktree `name` of the project, made with git and opened by xcd from its folder as an agent's checkout is, with
    /// the fixture recorded as its Mac build.
    func checkout(_ name: String, of project: TempProject, fixture: String) async throws -> Checkout {
        let path = project.base + "/wt/" + name
        try TempProject.git(["worktree", "add", "-q", "-b", name, path], in: project.root)
        let svc = Services(runner: runner, globalPaths: GlobalPaths(base: project.home), currentDirectory: path,
                           environment: [:])
        let ctx = try await svc.open(worktree: nil)
        try #require(ctx.state.name == name, "xcd named the checkout at \(path) \(ctx.state.name)")
        let built = try await installMacProbe(in: ctx, from: fixture, runner)
        return Checkout(name: name, svc: svc, ctx: ctx, built: built)
    }

    /// Runs `body` on a new project with the fixture built once into the project's folder, with the App Sandbox
    /// entitlement (so a copy gets a container) or without (so a shared launch makes none for the real bundle id); then
    /// always stops every copy of the fixture under the project's folder (the worktrees' builds and copies, and the
    /// user's stand-in), removes the containers the copies made, and deletes the project.
    func withProject(isolation: String, sandboxed: Bool,
                     _ body: (TempProject, String) async throws -> Void) async throws {
        let project = try project(isolation: isolation)
        defer { project.remove() }
        let fixture = try await buildMacProbe(into: project.base + "/fixture", sandboxed: sandboxed, runner)
        var failure: (any Error)?
        do { try await body(project, fixture) } catch { failure = error }
        await stopCopies(under: project.base)
        let left = try await step("remove the copies' containers") { removeContainers() }
        if !left.isEmpty { print("MacIsolation measured: containers left after the cleanup: \(left)") }
        if let failure { throw failure }
    }

    /// Stops every copy of the fixture whose executable lies under `folder`, chosen by its full path, never by name.
    func stopCopies(under folder: String) async {
        let copies = fixtureApps().filter { $0.executableURL?.path.hasPrefix(resolved(folder) + "/") == true }
        for copy in copies {
            _ = try? await runner.run(Invocation("/bin/kill", ["-TERM", String(copy.processIdentifier)]))
        }
        for copy in copies { _ = try? await ended(copy.processIdentifier) }
    }

    /// Removes the containers suffixed copies of the fixture made, and only those. Returns the ones still there (macOS
    /// may refuse to delete a container), for the run's record.
    func removeContainers() -> [String] {
        let root = NSHomeDirectory() + "/Library/Containers"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        let made = names.filter { $0.hasPrefix(Self.bundleId + ".xcd-") }
        for name in made { try? FileManager.default.removeItem(atPath: root + "/" + name) }
        return made.filter { FileManager.default.fileExists(atPath: root + "/" + $0) }
    }

    /// What the run needs, checked before anything starts: each missing one is one issue that says what to do.
    func ready() -> Bool {
        let host = MacHostApp.live()
        let lock = MacScreenLock.refusal
        let running = fixturePids()
        let missing = [
            MacScreenLock.isLocked() ? "\(lock.message); \(lock.next ?? "")" : nil,
            SystemAccessibility().isTrusted
                ? nil : "\(host) has no Accessibility permission; \(MacPermissions.accessibilityNext(host))",
            running.isEmpty
                ? nil : "a copy of the fixture already runs (pids \(running.sorted())); quit it first, "
                    + "since a shared launch would count it",
        ].compactMap { $0 }
        for problem in missing { Issue.record(Comment(rawValue: problem)) }
        return missing.isEmpty
    }

    // MARK: Reading what came out

    /// The worktree's suffixed bundle id, and the container a sandboxed copy under it gets.
    func suffixedId(of checkout: Checkout) -> String { Self.bundleId + ".xcd-" + checkout.name }
    func container(of checkout: Checkout) -> String {
        NSHomeDirectory() + "/Library/Containers/\(suffixedId(of: checkout))/Data"
    }

    /// The launch ran the worktree's own copy: the report names the suffixed id and notes it, the copy's Info.plist has
    /// it, and `.xcdev/mac` holds the copy alone (no `.partial`, no entitlements file).
    func ranItsOwnCopy(_ checkout: Checkout, _ report: RunReport) {
        let id = suffixedId(of: checkout)
        #expect(report.bundleId == id && report.note == "isolation: \(id)", "\(report.text)")
        #expect(suffixedCopy(of: checkout).bundleId == id,
                "the copy in \(checkout.name): \(suffixedCopy(of: checkout))")
        let copies = try? FileManager.default.contentsOfDirectory(atPath: checkout.ctx.paths.macCopies)
        #expect(copies == ["MacProbeApp.app"], "\(checkout.ctx.paths.macCopies) holds \(String(describing: copies))")
    }

    /// The worktree's suffixed copy: its bundle id, and when its executable was last written (the copy's
    /// re-sign writes it).
    func suffixedCopy(of checkout: Checkout) -> (bundleId: String?, written: Date?) {
        let app = checkout.ctx.paths.macCopies + "/MacProbeApp.app"
        let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
        let attributes = try? FileManager.default.attributesOfItem(atPath: app + "/Contents/MacOS/MacProbeApp")
        return (info?["CFBundleIdentifier"] as? String, attributes?[.modificationDate] as? Date)
    }

    /// The `home=` the app logged at launch (`launched pid=… home=… hidden=…`): its container when sandboxed. Each
    /// launch writes its own log, and the last such line is read, so a log that held two launches would give the later
    /// one. The line is there once the crash watch has passed; this looks for up to 5 s more.
    func home(loggedIn appLog: String?) async throws -> String? {
        let log = try #require(appLog, "the launch named no app log")
        for _ in 0..<20 {
            let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
            if let line = text.split(separator: "\n").last(where: { $0.hasPrefix("launched pid=") }),
               let start = line.range(of: " home="), let end = line.range(of: " hidden=") {
                return String(line[start.upperBound..<end.lowerBound])
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    func lastPid(_ checkout: Checkout) -> Int32? { (try? AppStateStore.load(checkout.ctx.paths))?.lastLaunch?.pid }
    func alive(_ pid: Int32?) -> Bool { pid.map { kill($0, 0) == 0 } ?? false }

    /// Waits up to 5 s for the process to end; true when it did.
    func ended(_ pid: Int32?) async throws -> Bool {
        for _ in 0..<20 where alive(pid) { try await Task.sleep(for: .milliseconds(250)) }
        return !alive(pid)
    }

    /// `path` with every link resolved, `/private` kept, as macOS gives a running app's executable.
    func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// The bundle ids a copy of the fixture runs under in this suite: its own, and the two worktrees' suffixed ones.
    static let ids = [bundleId, bundleId + ".xcd-alpha", bundleId + ".xcd-beta"]

    /// Every running copy of the fixture under those ids. `runningApplications(withBundleIdentifier:)` asks afresh each
    /// time, as `MacUIIntegrationTests` and `SystemRunningApps` do; `NSWorkspace`'s list changes only while a main run
    /// loop runs, which a test process does not promise.
    func fixtureApps() -> [NSRunningApplication] {
        Self.ids.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
    }
    func fixturePids() -> Set<Int32> { Set(fixtureApps().map(\.processIdentifier)) }
}
