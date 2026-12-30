import AVFoundation

/// Ghi micro ra file. Hàm xử lý chạy trên luồng âm thanh nên lớp này không thuộc MainActor.
final class MicRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var firstHostTime: UInt64?
    private var frames: AVAudioFramePosition = 0
    private var peak: Float = 0
    private let sampleRate: Double

    init(url: URL, format: AVAudioFormat) throws {
        sampleRate = format.sampleRate
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitRatePerChannelKey: 128_000,
        ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }

    func install(on input: AVAudioInputNode, format: AVAudioFormat) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [self] buffer, when in
            write(buffer, at: when)
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime) {
        lock.lock()
        defer { lock.unlock() }
        guard let file else { return }
        if firstHostTime == nil, when.isHostTimeValid { firstHostTime = when.hostTime }
        guard (try? file.write(from: buffer)) != nil else { return }
        frames += AVAudioFramePosition(buffer.frameLength)
        if let samples = buffer.floatChannelData?[0] {
            var top: Float = 0
            for index in 0..<Int(buffer.frameLength) { top = max(top, abs(samples[index])) }
            peak = max(top, peak * 0.8)
        }
    }

    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }

    /// Đóng file; trả về thời điểm của mẫu đầu tiên và độ dài, hoặc nil nếu chưa thu được gì.
    func finish() -> (firstSampleAt: Double, duration: Double)? {
        lock.lock()
        defer { lock.unlock() }
        file = nil
        guard let firstHostTime, frames > 0 else { return nil }
        return (AVAudioTime.seconds(forHostTime: firstHostTime), Double(frames) / sampleRate)
    }
}
