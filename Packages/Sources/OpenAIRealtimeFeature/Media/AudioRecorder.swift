import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class AudioRecorder {
    private var recorder: AVAudioRecorder?
    private(set) var isRecording = false
    private(set) var recordingURL: URL?
    private(set) var recordingStartedAt: Date?

    func toggle() async throws {
        if isRecording {
            stop()
        } else {
            try await start()
        }
    }

    func start() async throws {
        let granted = await AVAudioApplication.requestRecordPermission()
        NSLog("[AudioRecorder] microphone permission granted=%@", String(granted))
        guard granted else {
            throw RecordingError.permissionDenied
        }
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .default)
            NSLog(
                "[AudioRecorder] session configured category=%@ mode=%@",
                audioSession.category.rawValue,
                audioSession.mode.rawValue
            )
        } catch {
            NSLog("[AudioRecorder] session configuration failed: %@", error.localizedDescription)
            throw RecordingError.audioSessionConfiguration(error)
        }
        do {
            try audioSession.setActive(true)
            NSLog("[AudioRecorder] session activated")
        } catch {
            NSLog("[AudioRecorder] session activation failed: %@", error.localizedDescription)
            throw RecordingError.audioSessionActivation(error)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("input-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder: AVAudioRecorder
        do {
            recorder = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            NSLog("[AudioRecorder] recorder creation failed: %@", error.localizedDescription)
            throw RecordingError.recorderCreation(error)
        }
        recorder.prepareToRecord()
        guard recorder.record() else {
            NSLog("[AudioRecorder] recorder.record() returned false")
            throw RecordingError.couldNotStart
        }
        NSLog("[AudioRecorder] recording started")
        self.recorder = recorder
        recordingURL = url
        recordingStartedAt = .now
        isRecording = true
    }

    func stop() {
        recorder?.stop()
        if recorder != nil {
            NSLog("[AudioRecorder] recording stopped")
        }
        recorder = nil
        isRecording = false
        recordingStartedAt = nil
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    func clear() {
        stop()
        if let recordingURL {
            try? FileManager.default.removeItem(at: recordingURL)
        }
        recordingURL = nil
    }

    enum RecordingError: LocalizedError {
        case permissionDenied
        case couldNotStart
        case audioSessionConfiguration(Error)
        case audioSessionActivation(Error)
        case recorderCreation(Error)

        var errorDescription: String? {
            switch self {
            case .permissionDenied: "Microphone permission is required."
            case .couldNotStart: "Audio recording could not start."
            case let .audioSessionConfiguration(error):
                "Could not configure audio input: \(error.localizedDescription)"
            case let .audioSessionActivation(error):
                "Could not activate audio input: \(error.localizedDescription)"
            case let .recorderCreation(error):
                "Could not create audio recorder: \(error.localizedDescription)"
            }
        }
    }
}
