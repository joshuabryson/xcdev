import Foundation

/// `xcrun devicectl` for a phone named by its hardware UDID. It runs in the background. Every call asks for JSON on
/// stdout (`--json-output -`), so devicectl writes only the JSON there and its own text to stderr; a failure exits 1.
public struct DevicectlClient: Sendable {
    public let runner: any ProcessRunning
    public let developerDir: String?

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

    /// Runs `devicectl <verb…> --device <udid> --json-output - <trailing…>`; `doing` says what the call is for, in
    /// its failure.
    func run(_ verb: [String], udid: String, then trailing: [String] = [], doing: String,
             timeout: Duration) async throws -> ProcessOutput {
        let invocation = Invocation.xcrun(["devicectl"] + verb + ["--device", udid, "--json-output", "-"] + trailing,
                                          developerDir: developerDir, timeout: timeout)
        let output = try await runner.run(invocation)
        guard !output.succeeded else { return output }
        throw Self.failure(invocation, output, udid: udid, doing: doing)
    }

    /// A phone devicectl can't find is `device_unavailable`. Any other failure is `subprocess_failed`, with what
    /// devicectl said: the error in its JSON, else the first line of its text.
    private static func failure(_ invocation: Invocation, _ output: ProcessOutput, udid: String,
                                doing: String) -> XcdError {
        let error = (try? JSONDecoder().decode(DevicectlAnswer.self, from: output.stdout))?.error
        if error?.isDeviceNotFound == true {
            return XcdError.subprocess(invocation, output, code: .deviceUnavailable,
                                       message: "no phone with UDID \(udid) is connected to this Mac",
                                       next: "connect the phone by cable or to this Mac's network and unlock it, "
                                           + "then run it again; `xcrun devicectl list devices` lists the phones "
                                           + "this Mac sees")
        }
        let firstLine = output.stderrString.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        let said = (error?.userInfo?.localizedDescription?.string ?? firstLine).map { ": \($0)" }
            ?? " (exit \(output.exitCode))"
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
