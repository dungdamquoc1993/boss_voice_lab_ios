import Foundation
import SwiftData

@Model
final class CachedSession {
    @Attribute(.unique) var id: String
    var agentProfileID: String
    var status: String
    var activeMode: String
    var lastItemPosition: Int
    var lastSSESequence: Int
    var lastOpenedAt: Date

    init(
        id: String,
        agentProfileID: String,
        status: String,
        activeMode: String,
        lastItemPosition: Int = 0,
        lastSSESequence: Int = 0,
        lastOpenedAt: Date = .now
    ) {
        self.id = id
        self.agentProfileID = agentProfileID
        self.status = status
        self.activeMode = activeMode
        self.lastItemPosition = lastItemPosition
        self.lastSSESequence = lastSSESequence
        self.lastOpenedAt = lastOpenedAt
    }
}

@Model
final class CachedConversationItem {
    @Attribute(.unique) var id: String
    var sessionID: String
    var position: Int
    var kind: String
    var role: String?
    var status: String
    var sourceMode: String
    var portableText: String?
    var rawJSON: Data
    var updatedAt: Date

    init(item: ConversationItemView, rawJSON: Data) {
        id = item.id
        sessionID = item.sessionID
        position = item.position
        kind = item.kind
        role = item.role
        status = item.status
        sourceMode = item.sourceMode
        portableText = item.portableText
        self.rawJSON = rawJSON
        updatedAt = item.updatedAt
    }
}

@Model
final class PendingMutation {
    @Attribute(.unique) var id: String
    var sessionID: String
    var kind: String
    var idempotencyKey: String
    var createdAt: Date

    init(
        id: String = UUID().uuidString,
        sessionID: String,
        kind: String,
        idempotencyKey: String,
        createdAt: Date = .now
    ) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.idempotencyKey = idempotencyKey
        self.createdAt = createdAt
    }
}
