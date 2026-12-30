import XCTest
@testable import KaraokeCore

final class CoreTests: XCTestCase {
    private func line(_ start: Double, _ words: String...) -> LyricLine {
        LyricLine(words: words.enumerated().map {
            LyricWord(text: $1, start: start + Double($0), end: start + Double($0) + 1)
        })
    }

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "karaoke"))
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// File mẫu do công cụ trên máy tính tạo ra, nên phép thử này giữ hai bên khớp nhau.
    func testUnpacksStudioBundle() throws {
        let target = try folder()
        let manifest = try SongBundle.unpack(fixture("sample"), into: target)
        XCTAssertEqual(manifest.title, "Bài thử")
        XCTAssertEqual(manifest.duration, 30)
        XCTAssertTrue(manifest.hasGuideVocal)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("vocals.m4a")), Data("audio".utf8))
        let lyrics = try JSONDecoder().decode(Lyrics.self, from: Data(contentsOf: target.appendingPathComponent("lyrics.json")))
        XCTAssertEqual(lyrics.lines[0].words[0].text, "Cũng")
        let pitch = try JSONDecoder().decode(GuidePitch.self, from: Data(contentsOf: target.appendingPathComponent("pitch.json")))
        XCTAssertEqual(pitch.hop, 0.02)
        XCTAssertEqual(pitch.midi.count, 1500)
        XCTAssertNil(pitch.midi[0])
        XCTAssertTrue(pitch.midi.contains { $0 != nil })
    }

    func testRejectsBadBundles() throws {
        let target = try folder()
        XCTAssertThrowsError(try SongBundle.unpack(fixture("compressed"), into: target))
        let good = try Data(contentsOf: fixture("sample"))
        for size in [0, 10, 200, good.count - 30, good.count - 1] {
            let cut = target.appendingPathComponent("cut")
            try good.prefix(size).write(to: cut)
            XCTAssertThrowsError(try SongBundle.unpack(cut, into: target), "\(size)")
        }
    }

    func testLineIndex() {
        let lines = [line(10, "a", "b"), line(20, "c")]
        XCTAssertNil(LyricClock.lineIndex(in: [], at: 1))
        XCTAssertEqual(LyricClock.lineIndex(in: lines, at: 0), 0)
        XCTAssertEqual(LyricClock.lineIndex(in: lines, at: 11), 0)
        XCTAssertEqual(LyricClock.lineIndex(in: lines, at: 12.2), 0)
        XCTAssertEqual(LyricClock.lineIndex(in: lines, at: 13), 1)
        XCTAssertEqual(LyricClock.lineIndex(in: lines, at: 99), 1)
    }

    func testProgressAndCountdown() {
        let word = LyricWord(text: "a", start: 2, end: 4)
        XCTAssertEqual([1, 3, 5].map { LyricClock.progress(of: word, at: $0) }, [0, 0.5, 1])
        XCTAssertEqual(LyricClock.progress(of: LyricWord(text: "a", start: 2, end: 2), at: 2.1), 1)
        let lines = [line(10, "a"), line(12, "b"), line(30, "c")]
        XCTAssertEqual(LyricClock.countdown(in: lines, at: 7.5), 3)
        XCTAssertNil(LyricClock.countdown(in: lines, at: 5))
        XCTAssertNil(LyricClock.countdown(in: lines, at: 11.5), "đoạn nghỉ ngắn thì không đếm")
        XCTAssertEqual(LyricClock.countdown(in: lines, at: 29.5), 1)
    }

    func testRecordingAlignment() {
        // Nhạc phát lúc 100 s, tai nghe trễ 0,2 s, micro trễ 0,01 s: nốt ở giây 5 được nghe lúc 105,2
        // và hiện trong micro lúc 105,21.
        let start = RecordingClock.songStart(
            firstSampleAt: 105.21, playbackStartedAt: 100, playbackOffset: 0, outputDelay: 0.2, inputDelay: 0.01)
        XCTAssertEqual(start, 5, accuracy: 1e-9)
        XCTAssertEqual(RecordingClock.placement(start: -0.3, from: 0).skip, 0.3, accuracy: 1e-9)
        XCTAssertEqual(RecordingClock.placement(start: 4, from: 1).delay, 3, accuracy: 1e-9)
    }

    func testTapSync() {
        var sync = TapSync(lines: [line(0, "a", "b"), line(0, "c")])
        sync.tap(at: 1)
        sync.tap(at: 1.6)
        sync.tap(at: 6)
        XCTAssertTrue(sync.isFinished)
        XCTAssertEqual(sync.lines[0].words.map(\.start), [1, 1.6])
        XCTAssertEqual(sync.lines[0].words[0].end, 1.6)
        XCTAssertEqual(sync.lines[0].end, 3.1, accuracy: 1e-9)
        XCTAssertEqual(sync.lines[1].start, 6)
        XCTAssertEqual(sync.rewindLine(), 0.6, accuracy: 1e-9)
        XCTAssertEqual(sync.current?.line, 1)
        XCTAssertEqual(sync.rewindLine(), 0)
        XCTAssertEqual(sync.cursor, 0)
    }

    func testRetimeKeepsUnchangedWords() {
        let old = [line(10, "mưa", "vẫn", "mưa"), line(20, "bay")]
        let new = LyricEditing.retimed(old, text: "Mưa vẫn rơi mưa\n\nbay", duration: 60)
        XCTAssertEqual(new.map(\.text), ["Mưa vẫn rơi mưa", "bay"])
        XCTAssertEqual(new[0].words[0].start, 10)
        XCTAssertEqual(new[0].words[3].start, 12)
        XCTAssertEqual(new[0].words[2].confidence, 0)
        XCTAssertEqual(new[1].start, 20)
        XCTAssertEqual(LyricEditing.retimed([], text: "một hai", duration: 60)[0].words.count, 2)
        XCTAssertTrue(LyricEditing.retimed(old, text: " \n", duration: 60).isEmpty)
        let starts = LyricEditing.retimed(old, text: "x y mưa vẫn mưa bay z", duration: 60).flatMap(\.words).map(\.start)
        XCTAssertEqual(starts, starts.sorted())
    }

    func testPairingLink() throws {
        let link = try XCTUnwrap(StudioLink(pairing: URL(string: "karaoke://pair?url=http%3A%2F%2F192.168.1.5%3A8765&token=ab-c")!))
        XCTAssertEqual(link.url.absoluteString, "http://192.168.1.5:8765")
        XCTAssertEqual(link.token, "ab-c")
        for bad in ["karaoke://pair?url=ftp%3A%2F%2Fx&token=a", "karaoke://pair?token=a", "https://pair?url=http%3A%2F%2Fx&token=a"] {
            XCTAssertNil(StudioLink(pairing: URL(string: bad)!))
        }
    }
}
