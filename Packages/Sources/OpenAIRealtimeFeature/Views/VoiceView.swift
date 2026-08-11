import SwiftUI

struct VoiceView: View {
    @Bindable var store: AppStore

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: voiceSymbol)
                    .font(.title2)
                    .symbolEffect(.pulse, isActive: isActive)
                VStack(alignment: .leading) {
                    Text(title)
                        .font(.headline)
                    if !store.liveTranscript.isEmpty {
                        Text(store.liveTranscript)
                            .font(.caption)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Button {
                    store.setMuted(!store.isMuted)
                } label: {
                    Image(systemName: store.isMuted ? "mic.slash.fill" : "mic.fill")
                }
                .buttonStyle(.bordered)
                .disabled(!isReady)
                Button("End") {
                    Task { await store.closeRealtime(reason: "user_requested") }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!isReady)
            }
        }
        .padding()
        .background(.blue.opacity(0.09))
    }

    private var title: String {
        switch store.mode.state {
        case .openingRealtime:
            return "Connecting and hydrating…"
        case .realtimeReady:
            if store.realtimeEvents.last?.type == "input_audio_buffer.speech_started" {
                return "Listening"
            }
            return "Voice connected"
        case .closingRealtime:
            return "Reconciling voice context…"
        default:
            return "Voice"
        }
    }

    private var voiceSymbol: String {
        isReady ? "waveform.circle.fill" : "arrow.triangle.2.circlepath.circle"
    }

    private var isReady: Bool {
        if case .realtimeReady = store.mode.state { return true }
        return false
    }

    private var isActive: Bool { isReady && !store.isMuted }
}
