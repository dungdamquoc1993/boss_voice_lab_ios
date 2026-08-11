import Foundation
import SwiftData
import Testing
@testable import OpenAIRealtimeFeature

@MainActor
struct PersistenceTests {
    @Test
    func canonicalItemsUpsertAndAdvanceWatermark() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: CachedSession.self,
            CachedConversationItem.self,
            PendingMutation.self,
            configurations: configuration
        )
        let repository = ConversationRepository(
            context: ModelContext(container)
        )
        let now = Date(timeIntervalSince1970: 100)
        let session = SessionView(
            id: "session-1",
            status: "open",
            activeMode: "text",
            stateVersion: 1,
            agentProfileID: "default_voice_agent",
            nextItemPosition: 2,
            lastSequence: 0,
            captureStatus: "ok",
            failureCode: nil,
            failureDetail: nil,
            createdAt: now,
            updatedAt: now,
            closedAt: nil,
            activeRealtimeSessionID: nil,
            activeTurnID: nil
        )
        try repository.cache(session: session)
        let first = item(text: "draft", status: "completed", updatedAt: now)
        try repository.cache(items: [first], sessionID: session.id)

        let changed = item(
            text: "played prefix",
            status: "interrupted",
            updatedAt: now.addingTimeInterval(1)
        )
        try repository.cache(items: [changed], sessionID: session.id)
        let stored = try repository.items(sessionID: session.id)

        #expect(stored.count == 1)
        #expect(stored[0].portableText == "played prefix")
        #expect(stored[0].status == "interrupted")
        #expect(try repository.cursor(sessionID: session.id).position == 1)
    }

    private func item(
        text: String,
        status: String,
        updatedAt: Date
    ) -> ConversationItemView {
        ConversationItemView(
            id: "item-1",
            sessionID: "session-1",
            turnID: "turn-1",
            modelRunID: nil,
            position: 1,
            kind: "message",
            role: "assistant",
            status: status,
            sourceMode: "realtime",
            content: [["type": .string("output_text"), "text": .string(text)]],
            portableText: text,
            provenance: [:],
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: updatedAt
        )
    }
}
