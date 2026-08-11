import SwiftUI

struct ConversationView: View {
    @Bindable var store: AppStore
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(store.history) { item in
                    if let text = item.text, !text.isEmpty {
                        MessageRow(role: item.role ?? item.kind, text: text)
                    }
                }
                if !store.streamingText.isEmpty { MessageRow(role: "assistant", text: store.streamingText) }
            }
            HStack(alignment: .bottom) {
                TextField("Message", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...5)
                Button("Send") {
                    let value = draft; draft = ""
                    Task { await store.sendText(value) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.mode.state != .idleText || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
    }
}

private struct MessageRow: View {
    let role: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(role.uppercased()).font(.caption2).foregroundStyle(.secondary)
            Text(text).textSelection(.enabled)
        }
    }
}
