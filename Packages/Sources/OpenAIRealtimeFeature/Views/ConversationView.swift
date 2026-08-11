import PhotosUI
import SwiftUI

struct ConversationView: View {
    @Bindable var store: AppStore
    @State private var draft = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var showDebug = false
    @State private var audioErrorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isRealtimeVisible {
                    VoiceView(store: store)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                timeline
                Divider()
                composer
            }
            .navigationTitle("Conversation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await store.leaveConversation() }
                    } label: {
                        Label("Sessions", systemImage: "chevron.left")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task {
                            if isRealtimeVisible {
                                await store.closeRealtime(reason: "user_requested")
                            } else {
                                await store.openRealtime()
                            }
                        }
                    } label: {
                        Image(
                            systemName: isRealtimeVisible
                                ? "waveform.circle.fill" : "waveform.circle"
                        )
                    }
                    .disabled(store.mode.state.isTransitioning)

                    Button {
                        showDebug = true
                    } label: {
                        Image(systemName: "ladybug")
                    }
                }
            }
            .sheet(isPresented: $showDebug) {
                DebugView(store: store)
            }
            .alert(
                "Operation failed",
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

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(store.items) { item in
                        ConversationItemRow(item: item)
                            .id(item.id)
                    }
                    if !store.streamedText.isEmpty {
                        HStack {
                            Text(store.streamedText)
                                .padding(12)
                                .background(.gray.opacity(0.13), in: .rect(cornerRadius: 14))
                            Spacer(minLength: 50)
                        }
                        .id("stream")
                    }
                }
                .padding()
            }
            .onChange(of: store.items.count) {
                if let last = store.items.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .onChange(of: store.streamedText) {
                withAnimation { proxy.scrollTo("stream", anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if store.recorder.isRecording {
                recordingBanner
            } else if imageData != nil || store.recorder.recordingURL != nil {
                HStack {
                    if imageData != nil {
                        Label("Image ready", systemImage: "photo")
                    }
                    if store.recorder.recordingURL != nil {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Audio ready", systemImage: "waveform")
                                .fontWeight(.semibold)
                            Text("Tap Send to transcribe and submit")
                                .font(.caption2)
                        }
                    }
                    Spacer()
                    Button("Clear") {
                        imageData = nil
                        photoItem = nil
                        store.recorder.clear()
                    }
                    .font(.caption)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let audioErrorMessage {
                Label(audioErrorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom) {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Image(systemName: "photo")
                        .frame(width: 32, height: 36)
                }
                .onChange(of: photoItem) { _, item in
                    Task {
                        imageData = try? await item?.loadTransferable(type: Data.self)
                    }
                }

                Button {
                    Task {
                        do {
                            audioErrorMessage = nil
                            try await store.recorder.toggle()
                        } catch {
                            audioErrorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label(
                        store.recorder.isRecording ? "Stop" : "Record",
                        systemImage: store.recorder.isRecording
                            ? "stop.fill" : "mic.fill"
                    )
                    .labelStyle(.iconOnly)
                    .frame(width: 32, height: 36)
                }
                .buttonStyle(.borderedProminent)
                .tint(store.recorder.isRecording ? .red : .accentColor)
                .accessibilityLabel(
                    store.recorder.isRecording
                        ? "Stop audio recording" : "Start audio recording"
                )

                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)

                if case .streamingText = store.mode.state {
                    Button {
                        Task { await store.cancelText() }
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button {
                        let text = draft
                        let image = imageData
                        let audio = store.recorder.recordingURL
                        Task {
                            await store.send(
                                text: text,
                                imageData: image,
                                audioURL: audio
                            )
                            if store.errorMessage == nil {
                                draft = ""
                                imageData = nil
                                photoItem = nil
                            }
                        }
                    } label: {
                        Label(
                            store.recorder.recordingURL != nil
                                ? "Send audio" : "Send",
                            systemImage: "arrow.up"
                        )
                        .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel(
                        store.recorder.recordingURL != nil
                            ? "Send audio for transcription" : "Send message"
                    )
                    .disabled(
                        !store.canMutate
                            || (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && imageData == nil
                                && store.recorder.recordingURL == nil)
                            || store.recorder.isRecording
                            || isRealtimeVisible
                    )
                }
            }
        }
        .padding()
    }

    private var recordingBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Recording…")
                    .font(.subheadline.bold())
                Text("Speak now, then tap the red Stop button")
                    .font(.caption)
            }
            Spacer()
            if let startedAt = store.recorder.recordingStartedAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(elapsedTime(from: startedAt, to: context.date))
                        .font(.system(.body, design: .monospaced).bold())
                }
            }
        }
        .foregroundStyle(.red)
        .padding(10)
        .background(.red.opacity(0.1), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func elapsedTime(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var isRealtimeVisible: Bool {
        switch store.mode.state {
        case .openingRealtime, .realtimeReady, .closingRealtime:
            true
        default:
            false
        }
    }
}

private struct ConversationItemRow: View {
    let item: ConversationItemView

    var body: some View {
        HStack {
            if item.role == "user" { Spacer(minLength: 44) }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.role ?? item.kind)
                        .font(.caption.bold())
                    Text(item.sourceMode)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if item.status != "completed" {
                        Text(item.status)
                            .font(.caption2.bold())
                            .foregroundStyle(statusColor)
                    }
                }
                if let text = item.portableText, !text.isEmpty {
                    Text(text)
                        .textSelection(.enabled)
                } else {
                    Label(item.kind, systemImage: symbol)
                        .foregroundStyle(.secondary)
                }
                if item.status == "interrupted" {
                    Label(
                        "AI output was stopped; only the part already shown or played is kept.",
                        systemImage: "pause.circle"
                    )
                    .font(.caption2)
                    .foregroundStyle(.orange)
                }
                Text("#\(item.position)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(
                item.role == "user" ? Color.blue.opacity(0.14) : Color.gray.opacity(0.13),
                in: .rect(cornerRadius: 14)
            )
            if item.role != "user" { Spacer(minLength: 44) }
        }
    }

    private var symbol: String {
        switch item.kind {
        case "function_call": "hammer"
        case "function_output": "checkmark.square"
        case "summary": "text.badge.checkmark"
        default: "bubble.left"
        }
    }

    private var statusColor: Color {
        item.status == "failed" ? .red : .orange
    }
}
