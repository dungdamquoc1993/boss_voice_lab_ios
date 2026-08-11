import Foundation

enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .null }
        else if let value = try? box.decode(Bool.self) { self = .bool(value) }
        else if let value = try? box.decode(Double.self) { self = .number(value) }
        else if let value = try? box.decode(String.self) { self = .string(value) }
        else if let value = try? box.decode([String: JSONValue].self) { self = .object(value) }
        else { self = .array(try box.decode([JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .string(let value): try box.encode(value)
        case .number(let value): try box.encode(value)
        case .bool(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        case .array(let value): try box.encode(value)
        case .null: try box.encodeNil()
        }
    }

    var string: String? { if case .string(let value) = self { value } else { nil } }
    var int: Int? { if case .number(let value) = self { Int(value) } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var object: [String: JSONValue]? {
        if case .object(let value) = self { value } else { nil }
    }

    var foundationValue: Any {
        switch self {
        case .string(let value): value
        case .number(let value): value
        case .bool(let value): value
        case .object(let value): value.mapValues(\.foundationValue)
        case .array(let value): value.map(\.foundationValue)
        case .null: NSNull()
        }
    }
}

struct SessionDTO: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let status: String
    let activeMode: String
    let stateVersion: Int
    let policySnapshot: [String: JSONValue]
    let createdAt: String
    let closedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, status
        case activeMode = "active_mode"
        case stateVersion = "state_version"
        case policySnapshot = "policy_snapshot"
        case createdAt = "created_at"
        case closedAt = "closed_at"
    }
}

struct TurnDTO: Codable, Equatable, Sendable {
    let id: String
    let sessionID: String
    let clientTurnID: String
    let sourceChannel: String
    let status: String
    let inputText: String
    let outputText: String

    enum CodingKeys: String, CodingKey {
        case id, status
        case sessionID = "session_id"
        case clientTurnID = "client_turn_id"
        case sourceChannel = "source_channel"
        case inputText = "input_text"
        case outputText = "output_text"
    }
}

struct HistoryItemDTO: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let position: Int
    let kind: String
    let role: String?
    let status: String
    let sourceChannel: String
    let text: String?
    let content: [String: JSONValue]
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, position, kind, role, status, text, content
        case sourceChannel = "source_channel"
        case createdAt = "created_at"
    }
}

struct HistoryDTO: Codable, Equatable, Sendable {
    let session: SessionDTO
    let items: [HistoryItemDTO]
}

struct VoiceTokenDTO: Codable, Equatable, Sendable {
    let token: String
    let expiresAt: Int
    let sessionID: String
    let websocketPath: String
    let webrtcOfferPath: String

    enum CodingKeys: String, CodingKey {
        case token
        case expiresAt = "expires_at"
        case sessionID = "session_id"
        case websocketPath = "websocket_path"
        case webrtcOfferPath = "webrtc_offer_path"
    }
}

struct RuntimeEnvelope: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let sessionID: String
    let runtimeID: String?
    let turnID: String?
    let eventID: Int
    let generation: Int
    let type: String
    let payload: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case type, payload, generation
        case protocolVersion = "protocol_version"
        case sessionID = "session_id"
        case runtimeID = "runtime_id"
        case turnID = "turn_id"
        case eventID = "event_id"
    }
}

struct ClientControl: Encodable, Sendable {
    let type: String
    var protocolVersion = 1
    let payload: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case type, payload
        case protocolVersion = "protocol_version"
    }
}

struct SSEEvent: Equatable, Sendable {
    let id: Int?
    let type: String
    let data: String
}

enum APIError: LocalizedError, Sendable {
    case invalidResponse
    case server(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "The backend returned an invalid response."
        case .server(let status, let body): "Backend error \(status): \(body)"
        }
    }
}
