import Foundation

/// `xcrun devicectl` for a phone named by its hardware UDID. It runs in the background. Every call asks for JSON on
/// stdout with `--json-output -`. devicectl's help text says it then writes only the JSON there and its own text to
/// stderr, and this was checked by hand on Xcode 27.2. A failure exits 1.
public struct DevicectlClient: Sendable {
    let runner: any ProcessRunning
    let developerDir: String?

    public init(runner: any ProcessRunning, developerDir: String?) {
        self.runner = runner
        self.developerDir = developerDir
    }

    /// Whether the phone needs its passcode before it can run tests. An answer without `passcodeRequired` reads as
    /// unlocked, so xcodebuild decides.
    public func isLocked(udid: String) async throws -> Bool {
        let output = try await run(["device", "info", "lockState"], udid: udid, doing: "read the lock state",
                                   timeout: .seconds(30))
        let answer = try? JSONDecoder().decode(DevicectlAnswer.self, from: output.stdout)
        return answer?.result?.passcodeRequired ?? false
    }

    /// Installs the app bundle at `appPath` on the phone, replacing a copy that is there.
    public func install(udid: String, appPath: String) async throws {
        _ = try await run(["device", "install", "app"], udid: udid, then: [appPath], doing: "install the app",
                          timeout: .seconds(600))
    }

    /// Removes the app, and its data, from the phone.
    public func uninstall(udid: String, bundleId: String) async throws {
        _ = try await run(["device", "uninstall", "app"], udid: udid, then: [bundleId], doing: "uninstall the app",
                          timeout: .seconds(120))
    }

    /// Runs `devicectl <verb…> --device <udid> --timeout <seconds> --json-output - <trailing…>`; `doing` says what the
    /// call is for, in its failure. devicectl's own limit is 5 seconds under xcd's `timeout`, so it gives up first and
    /// can say why. A phone put in Airplane Mode failed before either limit, its lock state read after about 19 seconds
    /// and its install after about 15 (checked by hand with Xcode 27.3). A call that still runs past `timeout` reads as
    /// a phone that did not answer.
    func run(_ verb: [String], udid: String, then trailing: [String] = [], doing: String,
             timeout: Duration) async throws -> ProcessOutput {
        let seconds = String(max(timeout.components.seconds - 5, 1))
        let options = ["--device", udid, "--timeout", seconds, "--json-output", "-"]
        let invocation = Invocation.xcrun(["devicectl"] + verb + options + trailing, developerDir: developerDir,
                                          timeout: timeout)
        let output: ProcessOutput
        do {
            output = try await runner.run(invocation)
        } catch let error as XcdError where error.code == .timeout {
            throw Self.unavailable(udid, details: [error.message] + error.details)
        }
        guard !output.succeeded else { return output }
        throw Self.failure(invocation, output, udid: udid, doing: doing)
    }

    /// The phone isn't there for devicectl: not connected, not paired, or not answering.
    private static func unavailable(_ udid: String, _ message: String? = nil, details: [String]) -> XcdError {
        XcdError(.deviceUnavailable, message ?? "no phone with UDID \(udid) is connected to this Mac",
                 next: "connect the phone by cable or to this Mac's network, wake it, and unlock it, then run it "
                     + "again; `xcrun devicectl list devices` lists the phones this Mac sees",
                 details: details)
    }

    /// A phone devicectl can't find or can't reach is `device_unavailable`. Any other failure is `subprocess_failed`,
    /// with what devicectl said: the error in its JSON, else the first line of its text.
    private static func failure(_ invocation: Invocation, _ output: ProcessOutput, udid: String,
                                doing: String) -> XcdError {
        let error = (try? JSONDecoder().decode(DevicectlAnswer.self, from: output.stdout))?.error
        let firstLine = output.stderrString.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        let description = error?.userInfo?.localizedDescription?.string
        if error?.isDeviceNotFound == true {
            return unavailable(udid, details: XcdError.subprocess(invocation, output).details)
        }
        if error?.isUnreachable == true {
            let reason = description.map { ": \($0)" } ?? ""
            return unavailable(udid, "the phone with UDID \(udid) is not reachable\(reason)",
                               details: XcdError.subprocess(invocation, output).details)
        }
        let said = (description ?? firstLine).map { ": \($0)" } ?? " (exit \(output.exitCode))"
        return XcdError.subprocess(invocation, output, message: "devicectl could not \(doing)\(said)",
                                   next: "fix what devicectl says, then run it again")
    }
}

/// The parts of devicectl's JSON that xcd reads: a lock state's `result`, or a failure's `error`.
private struct DevicectlAnswer: Decodable {
    let result: DevicectlLockState?
    let error: DevicectlError?
}

private struct DevicectlLockState: Decodable {
    let passcodeRequired: Bool?
}

private struct DevicectlError: Decodable {
    let code: Int?
    let domain: String?
    let userInfo: DevicectlUserInfo?

    /// CoreDevice's "The specified device was not found", recorded with Xcode 27.2 (devicectl 651.32).
    var isDeviceNotFound: Bool { domain == "com.apple.dt.CoreDeviceError" && code == 1000 }
    /// A paired phone out of reach, recorded by hand with Xcode 27.3 (devicectl 699.4) on a phone put in Airplane
    /// Mode: its first install gave 4000, "A connection to this device could not be established", and a minute later
    /// every call gave 1011, "This device is not currently reachable".
    var isUnreachable: Bool { domain == "com.apple.dt.CoreDeviceError" && [1011, 4000].contains(code) }
}

private struct DevicectlUserInfo: Decodable {
    let localizedDescription: DevicectlText?

    enum CodingKeys: String, CodingKey {
        case localizedDescription = "NSLocalizedDescription"
    }
}

/// devicectl wraps each value in its `userInfo` as `{"string": …}`.
private struct DevicectlText: Decodable {
    let string: String?
}
