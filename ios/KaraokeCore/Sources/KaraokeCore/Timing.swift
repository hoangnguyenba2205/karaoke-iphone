import Foundation

public enum LyricClock {
    /// Dòng cần hiện tại thời điểm này: dòng đang hát, hoặc dòng sắp tới khi đang nghỉ.
    public static func lineIndex(in lines: [LyricLine], at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        let current = low - 1
        guard current >= 0 else { return 0 }
        let next = current + 1
        if next < lines.count, time > lines[current].end + 0.4 { return next }
        return current
    }

    /// Phần đã hát của một từ, từ 0 đến 1.
    public static func progress(of word: LyricWord, at time: Double) -> Double {
        if time <= word.start { return 0 }
        if time >= word.end || word.end <= word.start { return 1 }
        return (time - word.start) / (word.end - word.start)
    }

    /// Số giây còn lại trước khi vào hát, chỉ báo khi đoạn nghỉ đủ dài.
    public static func countdown(in lines: [LyricLine], at time: Double, minimumRest: Double = 5) -> Int? {
        guard let next = lines.firstIndex(where: { $0.start > time }) else { return nil }
        let previousEnd = next == 0 ? 0 : lines[next - 1].end
        let remaining = lines[next].start - time
        guard lines[next].start - previousEnd >= minimumRest, time >= previousEnd, remaining <= 3 else { return nil }
        return Int(remaining.rounded(.up))
    }
}

public enum RecordingClock {
    /// Vị trí trong bài ứng với mẫu đầu tiên micro thu được.
    ///
    /// Người hát nghe nhạc trễ hơn lúc máy phát (loa, tai nghe, bộ chỉnh tông), và micro cũng
    /// ghi trễ hơn lúc họ hát. Bù cả hai để giọng và nhạc khớp nhau khi nghe lại.
    public static func songStart(
        firstSampleAt captured: Double, playbackStartedAt started: Double, playbackOffset: Double,
        outputDelay: Double, inputDelay: Double
    ) -> Double {
        playbackOffset + (captured - inputDelay) - (started + outputDelay)
    }

    /// Cách đặt một đoạn giọng lên trục thời gian: bỏ bao nhiêu giây đầu, bắt đầu ở giây nào.
    public static func placement(start: Double, from origin: Double) -> (skip: Double, delay: Double) {
        let relative = start - origin
        return relative >= 0 ? (0, relative) : (-relative, 0)
    }
}

/// Gõ nhịp để đặt thời gian cho từng từ.
public struct TapSync: Sendable {
    public private(set) var lines: [LyricLine]
    public private(set) var cursor = 0
    private let positions: [(line: Int, word: Int)]
    private var taps: [Double] = []

    public init(lines: [LyricLine], startingAtLine first: Int = 0) {
        self.lines = lines
        positions = lines.indices.filter { $0 >= first }.flatMap { line in
            lines[line].words.indices.map { (line, $0) }
        }
    }

    public var isFinished: Bool { cursor >= positions.count }
    public var current: (line: Int, word: Int)? { isFinished ? nil : positions[cursor] }

    public mutating func tap(at time: Double) {
        guard let position = current else { return }
        let time = max(time, taps.last ?? 0)
        if cursor > 0 {
            let previous = positions[cursor - 1]
            let old = lines[previous.line].words[previous.word]
            // Trong cùng dòng thì từ trước kéo tới từ sau; qua dòng mới thì không ngân quá 1,5 giây.
            let limit = previous.line == position.line ? time : min(time, old.start + 1.5)
            setEnd(limit, at: previous)
        }
        var words = lines[position.line].words
        words[position.word] = LyricWord(text: words[position.word].text, start: time, end: time + 0.5)
        lines[position.line].words = words
        refresh(position.line)
        taps.append(time)
        cursor += 1
    }

    /// Lùi về đầu dòng đang gõ (hoặc dòng trước nếu vừa sang dòng). Trả về thời điểm nên phát lại.
    public mutating func rewindLine() -> Double {
        guard cursor > 0 else { return 0 }
        let line = positions[cursor - 1].line
        while cursor > 0, positions[cursor - 1].line == line {
            cursor -= 1
            taps.removeLast()
        }
        return max(0, (taps.last ?? 0) - 1)
    }

    private mutating func setEnd(_ end: Double, at position: (line: Int, word: Int)) {
        lines[position.line].words[position.word].end = max(end, lines[position.line].words[position.word].start)
        refresh(position.line)
    }

    private mutating func refresh(_ line: Int) {
        lines[line] = LyricLine(words: lines[line].words)
    }
}

public enum LyricEditing {
    public static func split(_ text: String) -> [[String]] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { !$0.isEmpty }
    }

    /// Giữ thời gian của những từ không đổi, chia đều khoảng trống cho từ mới.
    /// Dùng khi không có máy tính để khớp lại.
    public static func retimed(_ old: [LyricLine], text: String, duration: Double) -> [LyricLine] {
        let rows = split(text)
        let new = rows.flatMap { $0 }
        let source = old.flatMap(\.words)
        guard !new.isEmpty else { return [] }

        var matched = [LyricWord?](repeating: nil, count: new.count)
        let changes = new.map { $0.lowercased() }.difference(from: source.map { $0.text.lowercased() })
        let removed = Set(changes.removals.map(\.offset)), inserted = Set(changes.insertions.map(\.offset))
        let kept = source.indices.filter { !removed.contains($0) }
        for (index, origin) in zip(new.indices.filter { !inserted.contains($0) }, kept) {
            matched[index] = source[origin]
        }

        var words: [LyricWord] = []
        var index = 0
        while index < new.count {
            if let word = matched[index] {
                words.append(LyricWord(text: new[index], start: word.start, end: word.end, confidence: word.confidence))
                index += 1
                continue
            }
            let stop = matched[index...].firstIndex { $0 != nil } ?? new.count
            let begin = words.last?.end ?? max(0, (stop < new.count ? matched[stop]!.start : 0) - Double(stop - index) * 0.4)
            let limit = stop < new.count ? matched[stop]!.start : duration
            let step = max(0, min(0.4, (limit - begin) / Double(stop - index)))
            for offset in index..<stop {
                let start = begin + Double(offset - index) * step
                words.append(LyricWord(text: new[offset], start: start, end: start + step, confidence: 0))
            }
            index = stop
        }

        var cursor = 0
        return rows.map { row in
            defer { cursor += row.count }
            return LyricLine(words: Array(words[cursor..<cursor + row.count]))
        }
    }
}

extension CollectionDifference.Change {
    var offset: Int {
        switch self {
        case let .insert(offset, _, _), let .remove(offset, _, _): offset
        }
    }
}
