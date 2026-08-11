import SwiftUI

struct SessionListView: View {
    @Bindable var store: AppStore

    var body: some View {
        NavigationStack {
            List {
                if let health = store.health {
                    Section {
                        LabeledContent("Backend", value: health.status)
                        LabeledContent("Realtime model", value: health.model)
                        LabeledContent(
                            "API key",
                            value: health.apiKeyConfigured ? "configured" : "missing"
                        )
                    }
                }

                Section("Canonical sessions") {
                    if store.sessions.isEmpty {
                        ContentUnavailableView(
                            "No sessions",
                            systemImage: "bubble.left.and.bubble.right",
                            description: Text("Create the first durable conversation.")
                        )
                    }
                    ForEach(store.sessions) { session in
                        Button {
                            Task { await store.openSession(session.id) }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(session.id)
                                        .font(.system(.body, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(session.activeMode)
                                        .font(.caption)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(.blue.opacity(0.12), in: .capsule)
                                }
                                Text(session.updatedAt, style: .relative)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(
                                    "position \(max(0, session.nextItemPosition - 1))"
                                        + " • seq \(session.lastSequence)"
                                )
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Sessions")
            .toolbar {
                #if DEBUG
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        store.disconnectBackend()
                    } label: {
                        Image(systemName: "gear")
                    }
                }
                #endif
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await store.createSession() }
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                }
            }
            .refreshable { await store.refreshSessions() }
            .overlay {
                if store.isLoading {
                    ProgressView()
                        .padding()
                        .background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
            }
            .alert(
                "Request failed",
                isPresented: Binding(
                    get: { store.errorMessage != nil },
                    set: { if !$0 { store.dismissError() } }
                )
            ) {
                Button("OK") { store.dismissError() }
            } message: {
                Text(store.errorMessage ?? "")
            }
        }
    }
}
