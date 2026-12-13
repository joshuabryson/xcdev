import Foundation

/// xcdev's own failure categories. Diagnostics from underlying tools pass through unchanged
/// inside results and are never mapped to these codes. A code never changes meaning once released.
public enum ErrorCode: String, Codable, Sendable, CaseIterable {
    case usage
    case notInProject = "not_in_project"
    case configMissing = "config_missing"
    case configInvalid = "config_invalid"
    case deviceUnknown = "device_unknown"
    case deviceTypeUnknown = "device_type_unknown"
    case deviceUnavailable = "device_unavailable"
    case worktreeNotFound = "worktree_not_found"
    case worktreeDirty = "worktree_dirty"
    case appNotBuilt = "app_not_built"
    case buildFailed = "build_failed"
    case testFailed = "test_failed"
    case appCrashed = "app_crashed"
    case elementNotFound = "element_not_found"
    case elementNotHittable = "element_not_hittable"
    case waitTimeout = "wait_timeout"
    case arrivalUnproven = "arrival_unproven"
    case elementAmbiguous = "element_ambiguous"
    case staleRef = "stale_ref"
    case platformUnsupported = "platform_unsupported"
    case runnerFailed = "runner_failed"
    case postureFailed = "posture_failed"
    case permissionMissing = "permission_missing"
    case appInUse = "app_in_use"
    case hookFailed = "hook_failed"
    case routeFailed = "route_failed"
    case lintFailed = "lint_failed"
    case formatFailed = "format_failed"
    case notConfigured = "not_configured"
    case toolMissing = "tool_missing"
    case xcodeMissing = "xcode_missing"
    case xcodeRuntimeMismatch = "xcode_runtime_mismatch"
    case runtimeMissing = "runtime_missing"
    case cloneFailed = "clone_failed"
    case simulatorFailed = "simulator_failed"
    case subprocessFailed = "subprocess_failed"
    case gitFailed = "git_failed"
    case stepsInvalid = "steps_invalid"
    case checkFailed = "check_failed"
    case journeyFailed = "journey_failed"
    case approvalNeeded = "approval_needed"
    case timeout
    case doctorProblems = "doctor_problems"
    case internalError = "internal"

    /// 1 = the task failed (fix the code), 2 = fix the invocation or config, 3 = fix the environment: do what `next:`
    /// says (often `xcd doctor`).
    public var exitCode: Int32 {
        switch self {
        case .buildFailed, .testFailed, .appCrashed, .elementNotFound, .elementNotHittable, .waitTimeout, .hookFailed,
             .routeFailed, .lintFailed, .formatFailed, .checkFailed, .journeyFailed, .approvalNeeded:
            return 1
        case .usage, .notInProject, .configMissing, .configInvalid, .deviceUnknown,
             .deviceTypeUnknown, .worktreeNotFound, .worktreeDirty, .appNotBuilt, .elementAmbiguous, .staleRef,
             .platformUnsupported, .notConfigured, .arrivalUnproven, .stepsInvalid:
            return 2
        case .xcodeMissing, .xcodeRuntimeMismatch, .runtimeMissing, .cloneFailed, .simulatorFailed,
             .subprocessFailed, .gitFailed, .timeout, .doctorProblems, .internalError, .runnerFailed, .toolMissing,
             .postureFailed, .permissionMissing, .appInUse, .deviceUnavailable:
            return 3
        }
    }

    /// What the code means, for `xcd help errors`. The switch is exhaustive, so a new code can't ship undocumented.
    public var summary: String {
        switch self {
        case .usage: return "The command line is wrong: an unknown flag, a bad value, or a missing argument."
        case .notInProject: return "The current directory isn't inside a git repository "
            + "(or has no Xcode project for init)."
        case .configMissing: return "The project has no .xcdev.yml; run `xcd guide setup`."
        case .configInvalid: return ".xcdev.yml (or .xcdev.local.yml, or an init answer) has an unknown key or a bad "
            + "value, or the project's lint config names a path by an absolute path, which `xcd lint` cannot follow."
        case .deviceUnknown: return "--device names a device that isn't under devices: in .xcdev.yml."
        case .deviceTypeUnknown: return "A device's type isn't a simulator device type installed with this Xcode."
        case .deviceUnavailable: return "A phone xcd needs is not connected, not paired, or locked."
        case .worktreeNotFound: return "No worktree with that name, or its checkout was deleted outside xcd."
        case .worktreeDirty: return "The worktree has uncommitted changes, so it wasn't removed."
        case .appNotBuilt: return "The command needs a build (or launch) that hasn't happened in this worktree yet."
        case .buildFailed: return "xcodebuild reported build errors; they are listed in compiler format."
        case .testFailed: return "Tests failed, or no tests ran."
        case .appCrashed: return "The app crashed or exited during the crash window after launch, "
            + "or a UI action ended it."
        case .elementNotFound: return "No element on screen matched the target within the timeout."
        case .elementNotHittable: return "The element exists but is off screen, disabled, or covered by a system alert "
            + "or the keyboard, so it wasn't acted on."
        case .waitTimeout: return "`xcd ui wait` gave up: the element didn't appear (or, with --gone, didn't go away). "
            + "Also a route's `expect` that didn't appear after `xcd open`."
        case .arrivalUnproven: return "`xcd open` found the route's `expect` on screen but cannot show that the link "
            + "brought it: it was there before the link was sent, or xcd could not look before."
        case .elementAmbiguous: return "More than one element matched the target; the error lists them with refs."
        case .staleRef: return "A ref from an earlier `xcd ui tree` no longer names one element; read the tree again."
        case .platformUnsupported: return "The device cannot do this: UI driving works on iPhone and iPad simulators "
            + "(iOS 18+) and on Mac apps, where point taps, drags, hardware buttons, rotation, and --system are "
            + "refused; some hardware buttons exist only on some devices; a watchOS simulator opens no custom-scheme "
            + "link; only the iPhone Duo has a hinge; and `sim` commands need a simulator."
        case .runnerFailed: return "The UI driver (idb's companion) or the Mac driver could not be started, "
            + "or stopped answering."
        case .postureFailed: return "A foldable's hinge could not be set: idb's companion failed at a step, or the "
            + "simulator did not show the new posture within 5 s; details say what was seen."
        case .permissionMissing: return "A Mac `ui` command needs Accessibility (every command) or Screen Recording "
            + "(screenshot and record) for the app that runs xcd, or `xcd doctor --grant-…` ended without the grant; "
            + "the error names the app, the System Settings pane, and the grant command."
        case .appInUse: return "A Mac launch found the same app running from another worktree: under isolation: shared "
            + "the same bundle id (both would share its data), under suffix a copy whose worktree name slugs to the "
            + "same suffix; the error names that worktree. isolation: suffix gives each worktree its own copy, and "
            + "worktrees whose names slug alike need renaming."
        case .hookFailed: return "A hook from .xcdev.yml exited non-zero; the error names the hook and its log."
        case .routeFailed: return "A route's script failed, or its link did not start the app."
        case .lintFailed: return "`xcd lint` showed a finding the linter marks as an error, or the project's lint "
            + "command exited non-zero."
        case .formatFailed: return "`xcd format --check` found code the formatter would change, the formatter could "
            + "not process a file, or the project's format command exited non-zero."
        case .notConfigured: return "The command needs a section of .xcdev.yml that the project does not have; `next:` "
            + "gives the lines to add."
        case .toolMissing: return "The linter or formatter that .xcdev.yml names, or idb's companion, "
            + "is not installed (or the companion is older than xcd needs), or a `path` names nothing."
        case .xcodeMissing: return "The Xcode that .xcdev.yml or --xcode asks for isn't installed."
        case .xcodeRuntimeMismatch: return "A simulator runtime is newer than the selected Xcode supports."
        case .runtimeMissing: return "No installed simulator runtime matches the device's runtime setting."
        case .cloneFailed: return "simctl could not create, clone, or pair a simulator."
        case .simulatorFailed: return "A simctl command failed (boot, install, launch, …)."
        case .subprocessFailed: return "An external tool failed in a way xcd doesn't recognize; details carry its "
            + "command, exit code, and stderr."
        case .gitFailed: return "git itself failed, rather than answering \"no\"; git's message follows."
        case .stepsInvalid: return "A step file (a journey, a path, or xcd ui steps input) has a line xcd refuses; "
            + "each problem is listed with its file and line."
        case .checkFailed: return "An expect in a step file did not hold within its timeout; the failure shows what "
            + "the element held, the tree, and a screenshot."
        case .journeyFailed: return "xcd journey run ran a journey that failed; each failure says where, which kind, "
            + "and shows the tree and a screenshot."
        case .approvalNeeded: return "A journey, path, preset, route, or hook changed since the user approved it, or "
            + "xcdev/journeys.lock has entries xcd did not write; only the user can approve them, with xcd journey "
            + "approve in their own terminal."
        case .timeout: return "An external command ran past its deadline and was stopped."
        case .doctorProblems: return "`xcd doctor` or `xcd prune` found problems that remain; "
            + "each one says how to fix it."
        case .internalError: return "A bug in xcd, or a corrupt state file."
        }
    }
}

/// `xcd help errors`: every error code with its exit code and meaning.
public struct ErrorsReport: Reportable {
    public struct Row: Codable, Sendable, Equatable {
        public let code: String
        public let exitCode: Int32
        public let summary: String
    }

    public let errors: [Row]

    public init() {
        errors = ErrorCode.allCases.map { Row(code: $0.rawValue, exitCode: $0.exitCode, summary: $0.summary) }
    }

    public var text: String {
        let width = (errors.map(\.code.count).max() ?? 0) + 2
        let legend = "exit codes: 1 = the task failed (fix the code), 2 = fix the command line or config, "
            + "3 = fix the environment: do what `next:` says (often `xcd doctor`)"
        var lines = [legend]
        lines += errors.map { row in
            row.code.padding(toLength: width, withPad: " ", startingAt: 0) + "\(row.exitCode)  " + row.summary
        }
        lines.append("every failure ends with `next:` (JSON: error.next) saying what to do")
        return lines.joined(separator: "\n")
    }
}
