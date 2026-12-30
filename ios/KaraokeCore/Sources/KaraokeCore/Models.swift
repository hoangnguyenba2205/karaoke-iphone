import Foundation

/// Các cấu trúc dưới đây khớp với docs/bundle-format.md.
public struct SongManifest: Codable, Identifiable, Hashable, Sendable {
    public struct Source: Codable, Hashable, Sendable {
        public var type: String
        public var videoId: String?
    }

    public var version: Int
    public var id: String
    public var title: String
    public var artist: String
    public var duration: Double
    public var hasGuideVocal: Bool
    public var lyricsSource: String
    public var lyricsTiming: String
    public var warnings: [String]
    public var source: Source
    public var createdAt: Double

    public var needsTiming: Bool { lyricsTiming == "estimated" }
}

public struct LyricWord: Codable, Hashable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Double

    public init(text: String, start: Double, end: Double, confidence: Double = 1) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

public struct LyricLine: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var words: [LyricWord]

    public init(words: [LyricWord]) {
        self.words = words
        start = words.first?.start ?? 0
        end = words.last?.end ?? 0
    }

    public var text: String { words.map(\.text).joined(separator: " ") }

    /// Độ tin cậy trung bình khi khớp tự động; dưới 0,5 thì nên xem lại.
    public var confidence: Double {
        words.isEmpty ? 1 : words.map(\.confidence).reduce(0, +) / Double(words.count)
    }

    public func shifted(by seconds: Double) -> LyricLine {
        LyricLine(words: words.map {
            LyricWord(text: $0.text, start: max(0, $0.start + seconds), end: max(0, $0.end + seconds), confidence: 1)
        })
    }
}

public struct Lyrics: Codable, Hashable, Sendable {
    public var version: Int
    public var lines: [LyricLine]

    public init(version: Int = 1, lines: [LyricLine]) {
        self.version = version
        self.lines = lines
    }

    public var text: String { lines.map(\.text).joined(separator: "\n") }
}

/// Đường cao độ của giọng mẫu, để dành cho phần chấm điểm.
public struct GuidePitch: Codable, Hashable, Sendable {
    public var version: Int
    public var hop: Double
    public var midi: [Double?]
}

/// Tuỳ chọn riêng của từng bài, giữ lại cho lần hát sau.
public struct SongSettings: Codable, Hashable, Sendable {
    public static let keyRange = -7...7

    public var key: Int
    public var guideVolume: Double
    public var lyricOffset: Double

    public init(key: Int = 0, guideVolume: Double = 0, lyricOffset: Double = 0) {
        self.key = key
        self.guideVolume = guideVolume
        self.lyricOffset = lyricOffset
    }
}

/// Một lần thu. Giữ nguyên giọng thô và tông đã hát để sau này chấm điểm được.
public struct Take: Codable, Identifiable, Hashable, Sendable {
    public struct Segment: Codable, Hashable, Sendable {
        public var file: String
        /// Vị trí trong bài ứng với mẫu âm thanh đầu tiên của file; có thể hơi âm.
        public var songStart: Double
        public var duration: Double

        public init(file: String, songStart: Double, duration: Double) {
            self.file = file
            self.songStart = songStart
            self.duration = duration
        }
    }

    public struct Mix: Codable, Hashable, Sendable {
        public var voice: Double
        public var music: Double
        public var reverb: Double
        public var voiceOffset: Double

        public init(voice: Double = 1, music: Double = 0.7, reverb: Double = 0.25, voiceOffset: Double = 0) {
            self.voice = voice
            self.music = music
            self.reverb = reverb
            self.voiceOffset = voiceOffset
        }
    }

    public var id: String
    public var createdAt: Double
    public var key: Int
    public var segments: [Segment]
    public var mix: Mix

    public init(id: String, createdAt: Double, key: Int, segments: [Segment], mix: Mix = Mix()) {
        self.id = id
        self.createdAt = createdAt
        self.key = key
        self.segments = segments
        self.mix = mix
    }

    public var end: Double { segments.map { $0.songStart + $0.duration }.max() ?? 0 }
}
