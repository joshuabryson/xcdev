import Foundation
import Synchronization
@testable import XcdevKit

/// A process with no terminal, started with default signal handling, stdin from /dev/null, and stdout and stderr
/// on the given descriptors (nil: closed).
final class Spawned: Sendable {
    let pid: pid_t
    private let exit = Mutex<PseudoTerminal.Exit?>(nil)

    private init(pid: pid_t) { self.pid = pid }

    /// The descriptors the process's stdout and stderr go to (nil: closed).
    struct Outputs {
        let stdout: Int32?
        let stderr: Int32?
    }

    /// The child is never watched, so only `waitForExit` reaps it.
    static func start(_ executable: String, _ arguments: [String], directory: String, environment: [String: String],
                      outputs: Outputs) throws -> Spawned {
        let command = ChildProcess.Command(executable: executable, arguments: arguments, environment: environment,
                                           workingDirectory: directory)
        let actions: [ChildProcess.FileAction?] = [
            outputs.stdout.map { .duplicate($0, to: 1) }, outputs.stderr.map { .duplicate($0, to: 2) },
            .openNull(0, flags: O_RDONLY),
        ]
        return Spawned(pid: try ChildProcess.spawn(command, fileActions: actions.compactMap { $0 },
                                                   leadsGroup: false).pid)
    }

    func waitForExit(timeout: Duration = .seconds(30)) -> PseudoTerminal.Exit? {
        exit.withLock { exit in
            if exit == nil { exit = .reaping(pid, timeout: timeout) { usleep(20_000) } }
            return exit
        }
    }

    /// Kills the process if it is still running: it is this test's unreaped child, so its pid is still its own.
    func stop() {
        guard exit.withLock({ $0 }) == nil else { return }
        kill(pid, SIGKILL)
        _ = waitForExit(timeout: .seconds(5))
    }
}
