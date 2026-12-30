import AVFoundation

/// Ghi micro ra file mono. Hàm xử lý chạy trên luồng âm thanh nên lớp này không thuộc MainActor.
///
/// Khi bật lọc tiếng loa, iOS có thể trả về nhiều kênh; giọng đã lọc luôn ở kênh đầu.
final class MicRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var firstHostTime: UInt64?
    private var frames: AVAudioFramePosition = 0
    private var peak: Float = 0
    private let mono: AVAudioFormat

    init(url: URL, format: AVAudioFormat) throws {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else {
            throw StudioError(errorDescription: "Micro dùng định dạng âm thanh chưa hỗ trợ.")
        }
        self.mono = mono
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: mono.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRatePerChannelKey: 128_000,
        ], commonFormat: mono.commonFormat, interleaved: mono.isInterleaved)
    }

    func install(on input: AVAudioInputNode, format: AVAudioFormat) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [self] buffer, when in
            write(buffer, at: when)
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime) {
        lock.lock()
        defer { lock.unlock() }
        guard let file, let samples = buffer.floatChannelData?[0],
              let copy = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
              let target = copy.floatChannelData?[0]
        else { return }
        copy.frameLength = buffer.frameLength
        let stride = buffer.stride
        var top: Float = 0
        for index in 0..<Int(buffer.frameLength) {
            let sample = samples[index * stride]
            target[index] = sample
            top = max(top, abs(sample))
        }
        if firstHostTime == nil, when.isHostTimeValid { firstHostTime = when.hostTime }
        guard (try? file.write(from: copy)) != nil else { return }
        frames += AVAudioFramePosition(copy.frameLength)
        peak = max(top, peak * 0.8)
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
        return (AVAudioTime.seconds(forHostTime: firstHostTime), Double(frames) / mono.sampleRate)
    }
}
