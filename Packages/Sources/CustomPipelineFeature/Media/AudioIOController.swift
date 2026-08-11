@preconcurrency import AVFoundation
import Foundation
import Observation

/// Audio graph work is serialized on `audioQueue`. Keeping this off `@MainActor`
/// avoids libdispatch "expected to execute on queue" traps when AVAudioSession
/// callbacks race MainActor-isolated engine mutations during openVoice.
@Observable
final class AudioIOController: @unchecked Sendable {
    private let audioQueue = DispatchQueue(label: "voice.agent.audio")
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playbackFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: false)!
    private(set) var isCapturing = false
    private(set) var scheduledSamples: UInt64 = 0
    private(set) var voiceProcessingEnabled = false

    init() {
        audioQueue.sync {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        }
    }

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Capabilities for configure without touching the audio graph (safe during WS open).
    func probeCapabilities(requestVoiceProcessing _: Bool) -> AudioCapabilities {
        AudioCapabilities(
            voiceProcessingSupported: true,
            voiceProcessingEnabled: voiceProcessingEnabled,
            route: currentRoute()
        )
    }

    func prepareVoiceSession(requestVoiceProcessing: Bool) -> AudioCapabilities {
        audioQueue.sync {
            if engine.isRunning {
                engine.stop()
            }
            let audioSession = AVAudioSession.sharedInstance()
            do {
                try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try audioSession.setActive(true)
            } catch {
                voiceProcessingEnabled = false
                return AudioCapabilities(voiceProcessingSupported: false, voiceProcessingEnabled: false, route: "unknown")
            }
            var enabled = engine.inputNode.isVoiceProcessingEnabled
            do {
                if enabled != requestVoiceProcessing {
                    try engine.inputNode.setVoiceProcessingEnabled(requestVoiceProcessing)
                }
                enabled = engine.inputNode.isVoiceProcessingEnabled
            } catch {
                enabled = engine.inputNode.isVoiceProcessingEnabled
            }
            voiceProcessingEnabled = enabled
            return AudioCapabilities(
                voiceProcessingSupported: requestVoiceProcessing ? enabled : true,
                voiceProcessingEnabled: enabled,
                route: Self.routeName(audioSession.currentRoute)
            )
        }
    }

    func currentRoute() -> String {
        Self.routeName(AVAudioSession.sharedInstance().currentRoute)
    }

    func startCapture(onPCM: @escaping @Sendable (Data, UInt32) -> Void) throws {
        try audioQueue.sync {
            guard !isCapturing else { return }
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try audioSession.setActive(true)
            let input = engine.inputNode
            let sourceFormat = input.outputFormat(forBus: 0)
            let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
            guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
                throw AudioError.converterUnavailable
            }
            input.installTap(onBus: 0, bufferSize: 1_024, format: sourceFormat) { source, _ in
                let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
                let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 1
                guard let target = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
                var conversionError: NSError?
                let inputState = ConverterInputState(buffer: source)
                converter.convert(to: target, error: &conversionError) { _, status in
                    inputState.take(status: status)
                }
                guard conversionError == nil, let channel = target.int16ChannelData?[0], target.frameLength > 0 else { return }
                let byteCount = Int(target.frameLength) * MemoryLayout<Int16>.size
                onPCM(Data(bytes: channel, count: byteCount), UInt32(target.frameLength))
            }
            if !engine.isRunning { try engine.start() }
            isCapturing = true
        }
    }

    func stopCapture() {
        audioQueue.sync {
            guard isCapturing else { return }
            engine.inputNode.removeTap(onBus: 0)
            isCapturing = false
        }
    }

    func schedule(_ frame: AudioFrameV1) throws {
        try audioQueue.sync {
            guard frame.lane == 2 else { throw AudioError.invalidLane }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: frame.sampleCount),
                  let target = buffer.int16ChannelData?[0] else { throw AudioError.bufferUnavailable }
            buffer.frameLength = frame.sampleCount
            _ = frame.pcm.copyBytes(to: UnsafeMutableBufferPointer(start: target, count: Int(frame.sampleCount)))
            player.scheduleBuffer(buffer)
            scheduledSamples = max(scheduledSamples, frame.clockOrStartSample + UInt64(frame.sampleCount))
            if !engine.isRunning { try engine.start() }
            if !player.isPlaying { player.play() }
        }
    }

    func beginPlayback() {
        audioQueue.sync {
            player.stop()
            scheduledSamples = 0
        }
    }

    func stopPlayback() -> UInt64 {
        audioQueue.sync {
            let cursor = playedSamplesUnlocked()
            player.stop()
            return cursor
        }
    }

    func playedSamples() -> UInt64 {
        audioQueue.sync { playedSamplesUnlocked() }
    }

    func stopAll() {
        audioQueue.sync {
            if isCapturing {
                engine.inputNode.removeTap(onBus: 0)
                isCapturing = false
            }
            player.stop()
            if engine.isRunning {
                engine.stop()
            }
            if engine.inputNode.isVoiceProcessingEnabled {
                try? engine.inputNode.setVoiceProcessingEnabled(false)
            }
            voiceProcessingEnabled = engine.inputNode.isVoiceProcessingEnabled
            scheduledSamples = 0
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func playedSamplesUnlocked() -> UInt64 {
        guard let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime),
              playerTime.sampleTime > 0 else { return 0 }
        return min(scheduledSamples, UInt64(playerTime.sampleTime))
    }

    private static func routeName(_ route: AVAudioSessionRouteDescription) -> String {
        guard let output = route.outputs.first else { return "unknown" }
        switch output.portType {
        case .builtInSpeaker, .builtInReceiver: return "built_in"
        case .bluetoothHFP: return "bluetooth_hfp"
        case .headphones, .headsetMic, .bluetoothA2DP: return "headphones"
        default: return "unknown"
        }
    }

    enum AudioError: Error { case converterUnavailable, bufferUnavailable, invalidLane }
}

struct AudioCapabilities: Sendable {
    let voiceProcessingSupported: Bool
    let voiceProcessingEnabled: Bool
    let route: String
}

private final class ConverterInputState: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: AVAudioPCMBuffer?

    init(buffer: AVAudioPCMBuffer) { self.buffer = buffer }

    func take(status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        lock.lock()
        defer { lock.unlock() }
        guard let buffer else {
            status.pointee = .noDataNow
            return nil
        }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}
