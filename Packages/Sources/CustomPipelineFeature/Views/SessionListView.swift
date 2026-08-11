import SwiftUI

struct SessionListView: View {
    @Bindable var store: AppStore

    var body: some View {
        List {
            Section("Backend") {
                Text(store.baseURLText)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }
            Section {
                Button { Task { await store.createSession() } } label: { Label("New session", systemImage: "plus") }
            }
            Section("Canonical sessions") {
                ForEach(store.sessions) { session in
                    Button { Task { await store.select(session) } } label: {
                        VStack(alignment: .leading) {
                            Text(session.id).font(.caption.monospaced()).lineLimit(1)
                            Text(session.status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .task { await store.loadSessions() }
        .refreshable { await store.loadSessions() }
    }
}
