import SwiftUI

struct DebugView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var store: AppStore

    var body: some View {
        NavigationStack {
            List {
                if let session = store.currentSession {
                    Section("Canonical session") {
                        copyable("Session", session.id)
                        LabeledContent("Status", value: session.status)
                        LabeledContent("Mode", value: session.activeMode)
                        LabeledContent(
                            "Capture", value: session.captureStatus
                        )
                        LabeledContent(
                            "State version", value: String(session.stateVersion)
                        )
                        LabeledContent(
                            "Next position", value: String(session.nextItemPosition)
                        )
                        LabeledContent(
                            "Last sequence", value: String(session.lastSequence)
                        )
                        if let turn = session.activeTurnID {
                            copyable("Active turn", turn)
                        }
                        if let runtime = session.activeRealtimeSessionID {
                            copyable("Active runtime", runtime)
                        }
                        if let code = session.failureCode {
                            copyable("Failure code", code)
                        }
                        if let detail = session.failureDetail {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Failure detail")
                                    .font(.caption.bold())
                                Text(detail)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }

                Section("Client state") {
                    Text(String(describing: store.mode.state))
                        .font(.caption.monospaced())
                    LabeledContent("Cached items", value: String(store.items.count))
                    LabeledContent(
                        "Realtime events",
                        value: String(store.realtimeEvents.count)
                    )
                }

                Section("Realtime event tail") {
                    ForEach(store.realtimeEvents.suffix(60).reversed()) { event in
                        VStack(alignment: .leading) {
                            Text(event.type)
                                .font(.caption.monospaced().bold())
                            Text(event.id)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Button("Prepare export") {
                        Task { await store.prepareExport() }
                    }
                    if let url = store.exportURL {
                        ShareLink(item: url) {
                            Label("Share export v2", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .navigationTitle("Debug")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func copyable(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
        }
    }
}
