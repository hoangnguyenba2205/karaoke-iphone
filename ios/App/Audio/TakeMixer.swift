import AVFoundation
import KaraokeCore
import Observation

/// Trộn giọng đã thu với nhạc nền. Nghe thử và xuất file dùng chung một sơ đồ nên nghe giống nhau.
@MainActor @Observable
final class TakeMixer {
    private(set) var isPlaying = false
    var mix: Take.Mix { didSet { apply(movedVoice: mix.voiceOffset != oldValue.voiceOffset) } }
    let duration: Double

    @ObservationIgnored private let graph: Graph
    @ObservationIgnored private var offset = 0.0
    @ObservationIgnored private var startedAt = 0.0
    @ObservationIgnored private let song: Song
    @ObservationIgnored private let take: Take

    init(song: Song, take: Take) throws {
        self.song = song
        self.take = take
        mix = take.mix
        graph = try Graph(song: song, take: take)
        duration = graph.duration
        graph.apply(take.mix)
    }

    var time: Double {
        guard isPlaying else { return offset }
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        return min(duration, max(offset, offset + now - startedAt))
    }

    func play() throws {
        try AudioSession.activate(recording: false)
        if offset >= duration - 0.2 { offset = 0 }
        try graph.engine.start()
        try graph.schedule(from: offset, voiceOffset: mix.voiceOffset)
        let host = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.15)
        startedAt = AVAudioTime.seconds(forHostTime: host)
        graph.play(at: AVAudioTime(hostTime: host))
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        offset = time
        graph.stop()
        isPlaying = false
    }

    func seek(to target: Double) {
        let resume = isPlaying
        pause()
        offset = min(max(0, target), duration)
        if resume { try? play() }
    }

    /// Gọi định kỳ khi đang hiện màn hình, để dừng khi hết bài.
    func checkEnd() {
        if isPlaying, time >= duration { pause() }
    }

    private func apply(movedVoice: Bool) {
        graph.apply(mix)
        if movedVoice, isPlaying { seek(to: time) }
    }

    /// Xuất file M4A để chia sẻ. Chạy nhanh hơn thời gian thực và không chặn giao diện.
    func export() async throws -> URL {
        let song = song, take = take, mix = mix
        return try await Task.detached(priority: .userInitiated) {
            try Graph(song: song, take: take).render(mix, title: song.manifest.title)
        }.value
    }
}

private final class Graph {
    let engine = AVAudioEngine()
    let duration: Double
    private let music = AVAudioPlayerNode()
    private let voice = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let voiceMixer = AVAudioMixerNode()
    private let gain = AVAudioUnitEQ(numberOfBands: 0)
    private let reverb = AVAudioUnitReverb()
    private let musicFile: AVAudioFile
    private let voices: [(file: AVAudioFile, start: Double)]
    private let output: AVAudioFormat

    init(song: Song, take: Take) throws {
        musicFile = try AVAudioFile(forReading: song.instrumentalURL)
        let folder = song.takeFolder(take.id)
        voices = try take.segments.map {
            (try AVAudioFile(forReading: folder.appendingPathComponent($0.file)), $0.songStart)
        }
        guard let first = voices.first else { throw StudioError(errorDescription: "Bản thu này không có giọng.") }
        let whole = Double(musicFile.length) / musicFile.processingFormat.sampleRate
        duration = max(1, min(whole, take.end + 1.5))
        output = musicFile.processingFormat

        for node in [music, voice, pitch, voiceMixer, gain, reverb] as [AVAudioNode] { engine.attach(node) }
        engine.connect(music, to: pitch, format: output)
        engine.connect(pitch, to: engine.mainMixerNode, format: output)
        engine.connect(voice, to: voiceMixer, format: first.file.processingFormat)
        engine.connect(voiceMixer, to: gain, format: output)
        engine.connect(gain, to: reverb, format: output)
        engine.connect(reverb, to: engine.mainMixerNode, format: output)
        reverb.loadFactoryPreset(.mediumHall)
        pitch.pitch = Float(take.key) * 100
    }

    func apply(_ mix: Take.Mix) {
        music.volume = Float(mix.music)
        // Giọng qua micro iPhone thường nhỏ hơn nhạc nên mức 100% tương ứng tăng gấp đôi.
        // Bộ trộn chỉ nhận tới 1.0, vì vậy phần tăng thêm phải làm bằng EQ.
        gain.globalGain = mix.voice > 0.001 ? Float(max(-96, 20 * log10(mix.voice * 2))) : -96
        reverb.wetDryMix = Float(mix.reverb) * 60
    }

    func schedule(from origin: Double, voiceOffset: Double) throws {
        let rate = musicFile.processingFormat.sampleRate
        let start = AVAudioFramePosition(origin * rate)
        let count = min(musicFile.length, AVAudioFramePosition(duration * rate)) - start
        if count > 0 {
            music.scheduleSegment(musicFile, startingFrame: start, frameCount: AVAudioFrameCount(count), at: nil)
        }
        for (file, songStart) in voices {
            // Nhạc đi qua bộ chỉnh tông nên ra trễ; đẩy giọng trễ đúng bằng khoảng đó.
            let place = RecordingClock.placement(start: songStart + voiceOffset + pitch.latency, from: origin)
            let rate = file.processingFormat.sampleRate
            let skip = AVAudioFramePosition(place.skip * rate)
            guard file.length > skip else { continue }
            voice.scheduleSegment(
                file, startingFrame: skip, frameCount: AVAudioFrameCount(file.length - skip),
                at: AVAudioTime(sampleTime: AVAudioFramePosition(place.delay * rate), atRate: rate))
        }
    }

    func play(at time: AVAudioTime?) {
        music.play(at: time)
        voice.play(at: time)
    }

    func stop() {
        music.stop()
        voice.stop()
        engine.stop()
    }

    func render(_ mix: Take.Mix, title: String) throws -> URL {
        let frames: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: output, maximumFrameCount: frames)
        apply(mix)
        try engine.start()
        try schedule(from: 0, voiceOffset: mix.voiceOffset)
        play(at: nil)
        defer { stop() }

        let name = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: " ")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(name.isEmpty ? "Ban thu" : name).m4a")
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: output.sampleRate,
            AVNumberOfChannelsKey: output.channelCount,
            AVEncoderBitRateKey: 192_000,
        ], commonFormat: output.commonFormat, interleaved: output.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames) else {
            throw StudioError(errorDescription: "Không đủ bộ nhớ để xuất file.")
        }
        let total = AVAudioFramePosition(duration * output.sampleRate)
        while engine.manualRenderingSampleTime < total {
            let count = min(frames, AVAudioFrameCount(total - engine.manualRenderingSampleTime))
            switch try engine.renderOffline(count, to: buffer) {
            case .success: try file.write(from: buffer)
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext: continue
            case .error: throw StudioError(errorDescription: "Xuất file bị lỗi. Hãy thử lại.")
            @unknown default: throw StudioError(errorDescription: "Xuất file bị lỗi. Hãy thử lại.")
            }
        }
        return url
    }
}
