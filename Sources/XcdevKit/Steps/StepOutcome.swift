import Foundation

/// A step that ran and held, with how long it took.
public struct StepDone: Codable, Sendable, Equatable {
    public let file: String
    public let line: Int
    public let text: String
    public let ms: Int
}

extension StepDone {
    init(_ step: PlannedStep, ms: Int) {
        self.init(file: step.file, line: step.line.number, text: step.line.text, ms: ms)
    }
}

/// Why a run stopped.
public enum StepFailureKind: String, Codable, Sendable {
    /// A step or check inside a path, or an `open` line's arrival check, failed: the way in moved.
    case unreachable
    /// An action outside a path failed.
    case stepFailed = "step_failed"
    /// An `expect` outside a path did not hold.
    case checkFailed = "check_failed"
    /// The relaunch, or a leading `open` that restarts the app, did not leave the app running. So does a plain leading
    /// `open` that finds the app stopped after a relaunch or after the caller's start.
    case startFailed = "start_failed"
}

/// The step a run stopped at, its error, and the evidence: the tree as `ui tree` prints it and a screenshot, or a
/// note for each that could not be had.
public struct StepFailure: Codable, Sendable {
    public let kind: StepFailureKind
    /// Where the step is; nil for a relaunch, which no line asks for.
    public let file: String?
    public let line: Int?
    public let text: String?
    public let error: XcdError
    public var tree: String?
    /// The screenshot's path.
    public var screenshot: String?
    public var notes: [String]
}

extension StepFailure {
    init(_ kind: StepFailureKind, at step: PlannedStep?, error: XcdError) {
        self.init(kind: kind, file: step?.file, line: step?.line.number, text: step?.line.text, error: error,
                  tree: nil, screenshot: nil, notes: [])
    }

    private enum CodingKeys: String, CodingKey {
        case kind, file, line, text, error, tree, screenshot, notes
    }

    /// The error is read and written as the JSON envelope writes its own (`ErrorBody`).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let body = try container.decode(ErrorBody.self, forKey: .error)
        guard let error = body.error else {
            throw DecodingError.dataCorruptedError(forKey: .error, in: container,
                                                   debugDescription: "'\(body.code)' is not an error code")
        }
        self.init(kind: try container.decode(StepFailureKind.self, forKey: .kind),
                  file: try container.decodeIfPresent(String.self, forKey: .file),
                  line: try container.decodeIfPresent(Int.self, forKey: .line),
                  text: try container.decodeIfPresent(String.self, forKey: .text),
                  error: error,
                  tree: try container.decodeIfPresent(String.self, forKey: .tree),
                  screenshot: try container.decodeIfPresent(String.self, forKey: .screenshot),
                  notes: try container.decode([String].self, forKey: .notes))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(file, forKey: .file)
        try container.encodeIfPresent(line, forKey: .line)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encode(ErrorBody(error), forKey: .error)
        try container.encodeIfPresent(tree, forKey: .tree)
        try container.encodeIfPresent(screenshot, forKey: .screenshot)
        try container.encode(notes, forKey: .notes)
    }
}

/// What a run did: the steps that held, in order, and the failure it stopped at, if any.
public struct StepRunOutcome: Sendable {
    public var done: [StepDone]
    public var failure: StepFailure?
    public var ms: Int
}
