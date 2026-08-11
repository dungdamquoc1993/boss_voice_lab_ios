import Foundation

enum AudioFrameError: Error, Equatable { case shortFrame, invalidHeader, invalidLane, invalidPayload }

struct AudioFrameV1: Equatable, Sendable {
    static let headerSize = 32
    static let magic = Data([0x56, 0x41, 0x46, 0x31])

    let lane: UInt8
    var flags: UInt16 = 0
    let streamEpoch: UInt32
    let sequence: UInt64
    let clockOrStartSample: UInt64
    let sampleCount: UInt32
    let pcm: Data

    func encode() throws -> Data {
        guard lane == 1 || lane == 2 else { throw AudioFrameError.invalidLane }
        guard pcm.count == Int(sampleCount) * 2 else { throw AudioFrameError.invalidPayload }
        var result = Self.magic
        result.append(1)
        result.append(lane)
        result.append(contentsOf: networkBytes(UInt64(flags), count: 2))
        result.append(contentsOf: networkBytes(UInt64(streamEpoch), count: 4))
        result.append(contentsOf: networkBytes(sequence, count: 8))
        result.append(contentsOf: networkBytes(clockOrStartSample, count: 8))
        result.append(contentsOf: networkBytes(UInt64(sampleCount), count: 4))
        result.append(pcm)
        return result
    }

    static func decode(_ data: Data) throws -> AudioFrameV1 {
        guard data.count >= headerSize else { throw AudioFrameError.shortFrame }
        guard data.prefix(4) == magic, data[4] == 1 else { throw AudioFrameError.invalidHeader }
        let lane = data[5]
        guard lane == 1 || lane == 2 else { throw AudioFrameError.invalidLane }
        let flags = UInt16(readNetwork(data, at: 6, count: 2))
        let epoch = UInt32(readNetwork(data, at: 8, count: 4))
        let sequence = readNetwork(data, at: 12, count: 8)
        let clock = readNetwork(data, at: 20, count: 8)
        let samples = UInt32(readNetwork(data, at: 28, count: 4))
        let pcm = data.dropFirst(headerSize)
        guard pcm.count == Int(samples) * 2 else { throw AudioFrameError.invalidPayload }
        return AudioFrameV1(
            lane: lane,
            flags: flags,
            streamEpoch: epoch,
            sequence: sequence,
            clockOrStartSample: clock,
            sampleCount: samples,
            pcm: Data(pcm)
        )
    }
}

private func networkBytes(_ value: UInt64, count: Int) -> [UInt8] {
    (0..<count).map { index in
        UInt8(truncatingIfNeeded: value >> UInt64((count - index - 1) * 8))
    }
}

private func readNetwork(_ data: Data, at offset: Int, count: Int) -> UInt64 {
    (0..<count).reduce(0) { result, index in
        (result << 8) | UInt64(data[offset + index])
    }
}
