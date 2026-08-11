import Foundation
import SwiftData

@MainActor
final class ConversationRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func cache(session: SessionView) throws {
        let id = session.id
        let descriptor = FetchDescriptor<CachedSession>(
            predicate: #Predicate { $0.id == id }
        )
        let cached = try context.fetch(descriptor).first
            ?? CachedSession(
                id: session.id,
                agentProfileID: session.agentProfileID,
                status: session.status,
                activeMode: session.activeMode
            )
        cached.agentProfileID = session.agentProfileID
        cached.status = session.status
        cached.activeMode = session.activeMode
        cached.lastOpenedAt = .now
        if cached.modelContext == nil { context.insert(cached) }
        try context.save()
    }

    func cache(items: [ConversationItemView], sessionID: String) throws {
        for item in items {
            let itemID = item.id
            let descriptor = FetchDescriptor<CachedConversationItem>(
                predicate: #Predicate { $0.id == itemID }
            )
            let raw = try JSONEncoder.backend.encode(item)
            if let cached = try context.fetch(descriptor).first {
                cached.position = item.position
                cached.kind = item.kind
                cached.role = item.role
                cached.status = item.status
                cached.sourceMode = item.sourceMode
                cached.portableText = item.portableText
                cached.rawJSON = raw
                cached.updatedAt = item.updatedAt
            } else {
                context.insert(CachedConversationItem(item: item, rawJSON: raw))
            }
        }
        if let maximum = items.map(\.position).max() {
            let descriptor = FetchDescriptor<CachedSession>(
                predicate: #Predicate { $0.id == sessionID }
            )
            if let session = try context.fetch(descriptor).first {
                session.lastItemPosition = max(session.lastItemPosition, maximum)
            }
        }
        try context.save()
    }

    func items(sessionID: String) throws -> [ConversationItemView] {
        let descriptor = FetchDescriptor<CachedConversationItem>(
            predicate: #Predicate { $0.sessionID == sessionID },
            sortBy: [SortDescriptor(\.position)]
        )
        return try context.fetch(descriptor).compactMap {
            try? JSONDecoder.backend.decode(
                ConversationItemView.self, from: $0.rawJSON
            )
        }
    }

    func cursor(sessionID: String) throws -> (position: Int, sequence: Int) {
        let descriptor = FetchDescriptor<CachedSession>(
            predicate: #Predicate { $0.id == sessionID }
        )
        guard let session = try context.fetch(descriptor).first else {
            return (0, 0)
        }
        return (session.lastItemPosition, session.lastSSESequence)
    }

    func updateSequence(_ sequence: Int, sessionID: String) throws {
        let descriptor = FetchDescriptor<CachedSession>(
            predicate: #Predicate { $0.id == sessionID }
        )
        if let session = try context.fetch(descriptor).first {
            session.lastSSESequence = max(session.lastSSESequence, sequence)
            try context.save()
        }
    }
}
