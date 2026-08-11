import SwiftUI

struct VoiceView: View {
    @Bindable var store: AppStore
    @State private var pressing = false

    private var canCapture: Bool {
        switch store.mode.state {
        case .voiceReady, .capturing, .voiceBusy: true
        default: false
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            Picker("Turn policy", selection: $store.selectedTurnPolicy) {
                Text("Push to talk").tag("manual_commit")
                Text("Hands-free").tag("vad_half_duplex")
                Text("Full duplex").tag("full_duplex")
            }
            .pickerStyle(.segmented)
            .disabled(store.mode.state.voiceActive)
            #if DEBUG
                Picker("Transport", selection: $store.selectedTransport) {
                    ForEach(VoiceTransportKind.allCases) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(store.mode.state.voiceActive)
            #else
                LabeledContent("Transport", value: "WebSocket")
            #endif
            Text(store.voiceStatus).font(.headline).monospaced()
            if !store.partialTranscript.isEmpty {
                Text(store.partialTranscript).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if !store.streamingText.isEmpty {
                ScrollView { Text(store.streamingText).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 180).padding().background(.thinMaterial, in: .rect(cornerRadius: 12))
            }
            if store.mode.state == .openingVoice {
                ProgressView("Connecting voice…")
                Button("Cancel", role: .destructive) { Task { await store.closeVoice() } }
            } else if canCapture && store.selectedTurnPolicy == "manual_commit" {
                Circle()
                    .fill(pressing ? Color.red : Color.accentColor)
                    .frame(width: 130, height: 130)
                    .overlay(Image(systemName: "mic.fill").font(.largeTitle).foregroundStyle(.white))
                    .accessibilityLabel("Hold to talk")
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !pressing else { return }
                            pressing = true
                            Task { await store.beginPushToTalk() }
                        }
                        .onEnded { _ in
                            pressing = false
                            Task { await store.commitPushToTalk() }
                        })
                Text("Hold to talk").foregroundStyle(.secondary)
                Button("Close voice mode", role: .destructive) { Task { await store.closeVoice() } }
            } else if canCapture {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 96))
                    .foregroundStyle(Color.accentColor)
                Text("Hands-free microphone is active").foregroundStyle(.secondary)
                Button("Close voice mode", role: .destructive) { Task { await store.closeVoice() } }
            } else {
                Button("Open voice mode") { Task { await store.openVoice() } }.buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .padding()
    }
}
