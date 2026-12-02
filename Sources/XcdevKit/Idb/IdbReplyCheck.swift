import Foundation

/// The display a COMPLETE reply describes: its turn in degrees, its scale, and its id, which `describe` lists.
struct IdbReplyDisplay: Decodable {
    var rotation: Double?
    var scale: Double?
    /// Absent before iOS 27.
    var uniqueID: String?

    enum CodingKeys: String, CodingKey {
        case rotation, scale
        case uniqueID = "unique_id"
    }
}

/// An element of a COMPLETE reply, as far as its header reads it: its process and traits.
struct IdbReplyElement: Decodable {
    enum CodingKeys: String, CodingKey { case pid, traits }

    var pid: Int32?
    var traits: [String]?

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pid = try? container.decodeIfPresent(Int32.self, forKey: .pid)
        traits = try? container.decodeIfPresent([String].self, forKey: .traits)
    }
}

/// What a COMPLETE reply says about itself, without its tree: who served it, the screen, and the first element's
/// process and traits. A companion too old to know COMPLETE answers in the legacy shape, an array, which is no header.
/// Only the shape decides that: a field of the wrong type reads as missing.
struct IdbReplyHeader: Decodable {
    struct Client: Decodable { var type: String? }

    struct Screen: Decodable { var display: IdbReplyDisplay? }

    enum CodingKeys: String, CodingKey { case backend, client, screen, elements }

    var backend: String?
    /// Null when the read claimed no client.
    var client: Client?
    var screen: Screen?
    var elements: [IdbReplyElement]

    /// The header of `json`; nil when it is not an object with `elements`.
    init?(json: String) {
        guard let header = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = header
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        elements = try container.decode([IdbReplyElement].self, forKey: .elements)
        backend = try? container.decodeIfPresent(String.self, forKey: .backend)
        client = try? container.decodeIfPresent(Client.self, forKey: .client)
        screen = try? container.decodeIfPresent(Screen.self, forKey: .screen)
    }
}

/// Whether a reply comes from what xcd asks for: the XCUITest tree, served through CoreSimulator's own accessibility
/// client. A companion that predates that silently serves another tree, and says so only in a COMPLETE reply's
/// provenance, or by answering in the legacy shape.
enum IdbReplyCheck {
    enum Verdict: Equatable {
        case passed
        case legacyShape
        case otherProvenance(backend: String, client: String)
    }

    static let backend = "ax-coresimulator"
    static let client = "xctest"

    static func verdict(completeJSON json: String) -> Verdict {
        IdbReplyHeader(json: json).map { verdict(of: $0) } ?? .legacyShape
    }

    /// `client` is the one asked for; empty is none, as a read that claims no client is answered.
    static func verdict(of header: IdbReplyHeader, client wanted: String = client) -> Verdict {
        let backend = header.backend ?? ""
        let client = header.client?.type ?? ""
        return backend == Self.backend && client == wanted
            ? .passed : .otherProvenance(backend: backend, client: client)
    }

    /// The header of a reply that passed, for `client` (empty: none). One that did not shows idb's companion is too
    /// old for xcd.
    static func checked(_ json: String, client wanted: String = client) throws -> IdbReplyHeader {
        guard let header = IdbReplyHeader(json: json) else {
            throw tooOld("idb's companion answered in the legacy shape, which names no provenance")
        }
        if case .otherProvenance(let backend, let client) = verdict(of: header, client: wanted) {
            throw tooOld("idb's companion served backend \"\(backend)\" for client \"\(client)\", not \(Self.backend) "
                + (wanted.isEmpty ? "for no client" : "for \(wanted)"))
        }
        return header
    }

    private static func tooOld(_ message: String) -> BackendError {
        BackendError(kind: .tooOld, step: "version check", message: message)
    }
}
