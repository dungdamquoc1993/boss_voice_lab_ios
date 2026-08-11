import SharedBetaCore
import SwiftData
import SwiftUI

public struct OpenAIRealtimeFeatureView: View {
    private let configuration: EngineConfiguration
    private let onExit: @MainActor () -> Void
    private let container: ModelContainer?
    private let startupError: String?

    public init(
        configuration: EngineConfiguration,
        onExit: @escaping @MainActor () -> Void
    ) {
        self.configuration = configuration
        self.onExit = onExit
        do {
            container = try ModelContainer(
                for: CachedSession.self,
                CachedConversationItem.self,
                PendingMutation.self
            )
            startupError = nil
        } catch {
            container = nil
            startupError = error.localizedDescription
        }
    }

    public var body: some View {
        Group {
            if let container {
                OpenAIRealtimeRoot(configuration: configuration, onExit: onExit)
                    .modelContainer(container)
            } else {
                ContentUnavailableView(
                    "Cache unavailable",
                    systemImage: "externaldrive.badge.exclamationmark",
                    description: Text(startupError ?? "SwiftData could not start.")
                )
            }
        }
    }
}

private struct OpenAIRealtimeRoot: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: AppStore?
    @State private var isExiting = false

    let configuration: EngineConfiguration
    let onExit: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            engineHeader
            Divider()
            Group {
                if let store {
                    if !store.hasBackend {
                        BackendSetupView(store: store)
                    } else if store.currentSession != nil {
                        ConversationView(store: store)
                    } else {
                        SessionListView(store: store)
                    }
                } else {
                    ProgressView("Starting OpenAI Realtime…")
                }
            }
        }
        .task {
            guard store == nil else { return }
            let created = AppStore(modelContext: modelContext, configuration: configuration)
            store = created
            await created.reconnectSavedBackend()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, let store else { return }
            Task { await store.handleBackground() }
        }
    }

    private var engineHeader: some View {
        HStack {
            Button {
                guard !isExiting else { return }
                isExiting = true
                Task {
                    await EngineExitSequencer.shutdownThenExit(
                        shutdown: { await store?.shutdown() },
                        onExit: onExit
                    )
                }
            } label: {
                Label("Engines", systemImage: "chevron.left")
            }
            .disabled(isExiting)
            Spacer()
            Label("OpenAI Realtime", systemImage: "bolt.horizontal.circle.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.blue.opacity(0.14), in: .capsule)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}
