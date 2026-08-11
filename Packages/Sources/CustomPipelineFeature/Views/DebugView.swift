import SwiftUI

struct DebugView: View {
    @Bindable var store: AppStore

    var body: some View {
        List {
            Section("Runtime") {
                LabeledContent("Mode", value: String(describing: store.mode.state))
                LabeledContent("Runtime ID", value: store.runtimeID.isEmpty ? "—" : store.runtimeID)
                LabeledContent("Transport", value: store.selectedTransport.label)
                LabeledContent("Requested policy", value: store.selectedTurnPolicy)
                LabeledContent("Effective policy", value: store.effectiveTurnPolicy)
                LabeledContent(
                    "Voice processing",
                    value: store.audio.voiceProcessingEnabled ? "enabled" : "disabled"
                )
                LabeledContent("Scheduled", value: String(store.playback.scheduledThroughSample))
                LabeledContent("Played", value: String(store.playback.playedThroughSample))
            }
            Section("Diagnostics") {
                ShareLink("Share debug log", item: store.debugLogText)
                    .disabled(store.debugEvents.isEmpty)
            }
            Section("Event timeline") {
                ForEach(Array(store.debugEvents.enumerated()), id: \.offset) { _, event in
                    Text(event).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
    }
}
