import Foundation
import KaraokeCore
import Observation

struct Song: Identifiable, Hashable {
    var manifest: SongManifest
    let folder: URL

    var id: String { manifest.id }
    var instrumentalURL: URL { folder.appendingPathComponent("instrumental.m4a") }
    var vocalsURL: URL { folder.appendingPathComponent("vocals.m4a") }
    var lyricsURL: URL { folder.appendingPathComponent("lyrics.json") }
    var coverURL: URL { folder.appendingPathComponent("cover.jpg") }
    var takesURL: URL { folder.appendingPathComponent("takes", isDirectory: true) }
    func takeFolder(_ id: String) -> URL { takesURL.appendingPathComponent(id, isDirectory: true) }
}

/// Mọi bài hát và bản thu nằm trong Documents/Songs, mỗi bài một thư mục.
@MainActor @Observable
final class SongLibrary {
    private(set) var songs: [Song] = []
    private let root: URL
    private let files = FileManager.default

    init() {
        root = URL.documentsDirectory.appendingPathComponent("Songs", isDirectory: true)
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let folders = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        songs = folders.compactMap { folder in
            Self.read(SongManifest.self, folder.appendingPathComponent("manifest.json")).map { Song(manifest: $0, folder: folder) }
        }
        .sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    func song(_ id: String) -> Song? { songs.first { $0.id == id } }

    @discardableResult
    func add(bundle: URL) throws -> Song {
        let scoped = bundle.startAccessingSecurityScopedResource()
        defer { if scoped { bundle.stopAccessingSecurityScopedResource() } }
        let staging = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        let manifest = try SongBundle.unpack(bundle, into: staging)
        let target = root.appendingPathComponent(manifest.id, isDirectory: true)
        if files.fileExists(atPath: target.path) {
            // Tải lại bài đã có: chỉ thay phần nhạc và lời, giữ bản thu và tuỳ chọn.
            for name in SongBundle.files {
                _ = try files.replaceItemAt(target.appendingPathComponent(name), withItemAt: staging.appendingPathComponent(name))
            }
        } else {
            try files.moveItem(at: staging, to: target)
        }
        reload()
        let song = Song(manifest: manifest, folder: target)
        Task { await fetchCover(for: song) }
        return song
    }

    func delete(_ song: Song) {
        try? files.removeItem(at: song.folder)
        reload()
    }

    func rename(_ song: Song, title: String, artist: String) throws {
        var manifest = song.manifest
        manifest.title = title
        manifest.artist = artist
        try save(manifest, for: song)
    }

    func save(_ manifest: SongManifest, for song: Song) throws {
        try Self.write(manifest, song.folder.appendingPathComponent("manifest.json"))
        reload()
    }

    // MARK: Lời và tuỳ chọn

    func lyrics(of song: Song) -> Lyrics { Self.read(Lyrics.self, song.lyricsURL) ?? Lyrics(lines: []) }

    func save(_ lyrics: Lyrics, of song: Song) throws { try Self.write(lyrics, song.lyricsURL) }

    func settings(of song: Song) -> SongSettings {
        Self.read(SongSettings.self, song.folder.appendingPathComponent("settings.json")) ?? SongSettings()
    }

    func save(_ settings: SongSettings, of song: Song) {
        try? Self.write(settings, song.folder.appendingPathComponent("settings.json"))
    }

    // MARK: Bản thu

    func takes(of song: Song) -> [Take] {
        let folders = (try? files.contentsOfDirectory(at: song.takesURL, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { Self.read(Take.self, $0.appendingPathComponent("take.json")) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func newTakeFolder(for song: Song) throws -> (id: String, folder: URL) {
        let id = UUID().uuidString
        let folder = song.takeFolder(id)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return (id, folder)
    }

    func save(_ take: Take, of song: Song) throws {
        try Self.write(take, song.takeFolder(take.id).appendingPathComponent("take.json"))
    }

    func deleteTake(_ id: String, of song: Song) {
        try? files.removeItem(at: song.takeFolder(id))
    }

    // MARK: Nội bộ

    private func fetchCover(for song: Song) async {
        guard let video = song.manifest.source.videoId, !files.fileExists(atPath: song.coverURL.path),
              let url = URL(string: "https://i.ytimg.com/vi/\(video)/hqdefault.jpg"),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return }
        try? data.write(to: song.coverURL, options: .atomic)
        reload()
    }

    private static func read<Value: Decodable>(_ type: Value.Type, _ url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func write(_ value: some Encodable, _ url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
