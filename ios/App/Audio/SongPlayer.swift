import AVFoundation
import KaraokeCore
import Observation

/// Phát nhạc nền và giọng mẫu với tông tuỳ chỉnh, đồng thời thu giọng hát.
@MainActor @Observable
final class SongPlayer {
    enum State { case idle, playing, paused, finished }

    private(set) var state: State = .idle
    private(set) var isRecording = false
    private(set) var problem: String?
    let duration: Double

    var key: Int { didSet { pitch.pitch = Float(key) * 100 } }
    var guideVolume: Double { didSet { guide.volume = Float(guideVolume) } }

    private let engine = AVAudioEngine()
    private let music = AVAudioPlayerNode()
    private let guide = AVAudioPlayerNode()
    private let blend = AVAudioMixerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let musicFile: AVAudioFile
    private let guideFile: AVAudioFile
    private var offset = 0.0
    private var startedAt = 0.0
    private var generation = 0
    private var recorder: MicRecorder?
    private var takeFolder: URL?
    private var filtersSpeaker = false
    private var segments: [Take.Segment] = []
    private var observers: [NSObjectProtocol] = []

    init(song: Song, settings: SongSettings) throws {
        musicFile = try AVAudioFile(forReading: song.instrumentalURL)
        guideFile = try AVAudioFile(forReading: song.vocalsURL)
        duration = Double(musicFile.length) / musicFile.processingFormat.sampleRate
        key = settings.key
        guideVolume = settings.guideVolume
        for node in [music, guide, blend, pitch] as [AVAudioNode] { engine.attach(node) }
        engine.connect(music, to: blend, format: musicFile.processingFormat)
        engine.connect(guide, to: blend, format: guideFile.processingFormat)
        engine.connect(blend, to: pitch, format: musicFile.processingFormat)
        engine.connect(pitch, to: engine.mainMixerNode, format: musicFile.processingFormat)
        pitch.pitch = Float(settings.key) * 100
        guide.volume = Float(settings.guideVolume)
        observe()
    }

    var hasRecording: Bool { !segments.isEmpty }
    var microphoneLevel: Double { Double(recorder?.level ?? 0) }

    /// Vị trí đang nghe thấy, đã trừ độ trễ của tai nghe và bộ chỉnh tông.
    var time: Double {
        guard state == .playing else { return offset }
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        return min(duration, max(offset, offset + now - startedAt - outputDelay))
    }

    private var outputDelay: Double {
        let session = AVAudioSession.sharedInstance()
        return session.outputLatency + session.ioBufferDuration + pitch.latency
    }

    // MARK: Điều khiển

    /// Bật thu vào thư mục này từ lần phát kế tiếp.
    /// `filtersSpeaker`: nhờ iOS lọc tiếng nhạc từ loa ngoài lọt vào micro.
    func prepareRecording(in folder: URL, filtersSpeaker: Bool) {
        takeFolder = folder
        self.filtersSpeaker = filtersSpeaker
        segments = []
    }

    func play() {
        guard state != .playing else { return }
        problem = nil
        do {
            let recording = takeFolder != nil
            try AudioSession.activate(recording: recording)
            if recording { try startMicrophone() }
            engine.prepare()
            try engine.start()
            schedule(from: offset)
            state = .playing
        } catch {
            stopMicrophone(keep: false)
            engine.stop()
            problem = "Không mở được âm thanh. \(error.localizedDescription)"
        }
    }

    func pause() {
        guard state == .playing else { return }
        let position = time
        halt()
        offset = position
        state = .paused
    }

    func seek(to target: Double) {
        guard !isRecording else { return }
        let resume = state == .playing
        if resume { halt() }
        offset = min(max(0, target), max(0, duration - 0.5))
        state = .paused
        if resume { play() }
    }

    /// Dừng hẳn; trả về các đoạn đã thu.
    @discardableResult
    func stop() -> [Take.Segment] {
        if state == .playing { halt() }
        offset = 0
        state = .idle
        takeFolder = nil
        AudioSession.deactivate()
        return segments
    }

    func discardRecording() { segments = [] }

    private func schedule(from position: Double) {
        generation += 1
        let current = generation
        for (node, file) in [(music, musicFile), (guide, guideFile)] {
            let start = AVAudioFramePosition(position * file.processingFormat.sampleRate)
            let count = file.length - start
            guard count > 0 else { continue }
            if node === music {
                node.scheduleSegment(
                    file, startingFrame: start, frameCount: AVAudioFrameCount(count), at: nil,
                    completionCallbackType: .dataPlayedBack
                ) { [weak self] _ in
                    Task { @MainActor in self?.reachedEnd(current) }
                }
            } else {
                node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(count), at: nil)
            }
        }
        // Hẹn chung một thời điểm để nhạc và giọng mẫu bắt đầu cùng lúc.
        let host = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.15)
        startedAt = AVAudioTime.seconds(forHostTime: host)
        music.play(at: AVAudioTime(hostTime: host))
        guide.play(at: AVAudioTime(hostTime: host))
    }

    private func reachedEnd(_ finished: Int) {
        guard finished == generation, state == .playing else { return }
        halt()
        offset = duration
        state = .finished
    }

    private func halt() {
        generation += 1
        stopMicrophone(keep: true)
        music.stop()
        guide.stop()
        engine.stop()
    }

    // MARK: Micro

    private func startMicrophone() throws {
        guard let takeFolder else { return }
        let input = engine.inputNode
        // Có tai nghe thì không lọc, để giữ giọng tự nhiên nhất.
        let filters = filtersSpeaker && !AudioSession.hasHeadphones
        if input.isVoiceProcessingEnabled != filters {
            try input.setVoiceProcessingEnabled(filters)
        }
        if filters {
            // Bộ lọc làm cho cuộc gọi hay tự tăng giảm âm lượng, làm hỏng chỗ hát to nhỏ.
            input.isVoiceProcessingAGCEnabled = false
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw StudioError(errorDescription: "Micro đang được app khác sử dụng.")
        }
        let recorder = try MicRecorder(url: takeFolder.appendingPathComponent(nextSegmentName), format: format)
        recorder.install(on: input, format: format)
        self.recorder = recorder
        isRecording = true
    }

    private var nextSegmentName: String { "voice-\(segments.count).m4a" }

    private func stopMicrophone(keep: Bool) {
        guard let recorder else { return }
        engine.inputNode.removeTap(onBus: 0)
        self.recorder = nil
        isRecording = false
        guard let captured = recorder.finish(), keep else { return }
        let start = RecordingClock.songStart(
            firstSampleAt: captured.firstSampleAt, playbackStartedAt: startedAt, playbackOffset: offset,
            outputDelay: outputDelay, inputDelay: AVAudioSession.sharedInstance().inputLatency)
        segments.append(Take.Segment(file: nextSegmentName, songStart: start, duration: captured.duration))
    }

    // MARK: Gián đoạn

    private func observe() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
                if began { MainActor.assumeIsolated { self?.pause() } }
            },
            // Rút hoặc cắm tai nghe làm engine tự dừng, nên tạm dừng để người hát tiếp tục khi sẵn sàng.
            // Thông báo này cũng có thể đến ngay sau khi bật micro; lúc đó engine vẫn chạy nên bỏ qua.
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.engine.isRunning else { return }
                    self.pause()
                }
            },
        ]
    }

    func shutdown() {
        stop()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }
}
