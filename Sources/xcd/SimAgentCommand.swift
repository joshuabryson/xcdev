import ArgumentParser
import XcdevKit

/// The resident agent a `ui` command starts for an iOS 27 clone it drives. Hidden from help. Its stdout and stderr are
/// `driver.log`. It is dispatched before `Interrupts` is installed, so the SIGTERM that stops it ends it plainly.
struct SimAgentCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: SimAgents.marker, abstract: "Serve one simulator clone's UI requests until it is not booted.",
        shouldDisplay: false)
    @Argument(help: "The clone's udid.") var udid: String
    @Option(name: .customLong("developer-dir"), help: "The Xcode whose CoreSimulator reaches the clone.")
    var developerDir: String

    func run() async throws {
        let code = await SimAgents.runAgent(udid: udid, developerDir: developerDir)
        if code != 0 { throw ExitCode(code) }
    }
}
