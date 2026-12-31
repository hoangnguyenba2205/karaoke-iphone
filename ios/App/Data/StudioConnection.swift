import Foundation
import KaraokeCore
import Observation

struct StudioJob: Codable, Identifiable, Hashable {
    var id: String
    var label: String
    var stage: String
    var progress: Double
    var status: String
    var error: String
    var songId: String

    var isActive: Bool { status == "queued" || status == "running" }

    var stageName: String {
        switch stage {
        case "download": "Đang tải nhạc"
        case "separate": "Đang tách giọng"
        case "lyrics": "Đang khớp lời"
        case "package": "Đang đóng gói"
        default: "Đang chờ"
        }
    }
}

struct AlignedLyrics: Codable {
    var lyrics: Lyrics
    var manifest: SongManifest
}

private struct StudioProblem: Decodable { var detail: String }

struct StudioError: LocalizedError {
    var errorDescription: String?
}

/// Kết nối tới Karaoke Studio trên máy tính. Chỉ cần khi tạo bài hoặc khớp lại lời.
@MainActor @Observable
final class StudioConnection {
    private(set) var link: StudioLink?
    private(set) var jobs: [StudioJob] = []
    private(set) var isReachable: Bool?
    private var downloading: Set<String> = []
    private static let storageKey = "studioLink"
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }()

    init() {
        link = UserDefaults.standard.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode(StudioLink.self, from: $0) }
    }

    func pair(_ link: StudioLink) async throws -> String {
        struct Health: Decodable { var name: String }
        let health: Health = try await call("api/health", link: link)
        self.link = link
        isReachable = true
        UserDefaults.standard.set(try JSONEncoder().encode(link), forKey: Self.storageKey)
        return health.name
    }

    func forget() {
        link = nil
        jobs = []
        isReachable = nil
        UserDefaults.standard.removeObject(forKey: Self.storageKey)
    }

    func create(url: String, lyrics: String) async throws {
        let body = ["url": url, "lyrics": lyrics]
        let _: StudioJob = try await call("api/jobs", method: "POST", body: try JSONEncoder().encode(body))
    }

    func create(file: URL, lyrics: String) async throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let boundary = "karaoke-\(UUID().uuidString)"
        let name = file.lastPathComponent.replacingOccurrences(of: "\"", with: "'")
        var body = Data()
        func add(_ text: String) { body.append(Data(text.utf8)) }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"lyrics\"\r\n\r\n\(lyrics)\r\n")
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\n")
        add("Content-Type: application/octet-stream\r\n\r\n")
        body.append(try Data(contentsOf: file, options: .mappedIfSafe))
        add("\r\n--\(boundary)--\r\n")
        let _: StudioJob = try await call(
            "api/jobs/upload", method: "POST", body: body, type: "multipart/form-data; boundary=\(boundary)")
    }

    func align(_ song: Song, text: String) async throws -> AlignedLyrics {
        try await call("api/songs/\(song.id)/align", method: "POST", body: try JSONEncoder().encode(["text": text]))
    }

    /// Cập nhật tiến độ và tự tải những bài vừa làm xong về máy.
    func refresh(into library: SongLibrary) async {
        guard link != nil else { return }
        do {
            jobs = try await call("api/jobs")
            isReachable = true
            for job in jobs where job.status == "done" && library.song(job.songId) == nil && !hidden.contains(job.songId) {
                try await fetch(job.songId, into: library)
            }
        } catch is CancellationError {
        } catch {
            isReachable = false
        }
    }

    func available(in library: SongLibrary) async throws -> [SongManifest] {
        let all: [SongManifest] = try await call("api/songs")
        return all.filter { library.song($0.id) == nil }
    }

    func fetch(_ id: String, into library: SongLibrary) async throws {
        guard let link, downloading.insert(id).inserted else { return }
        defer { downloading.remove(id) }
        let (file, response) = try await Self.session.download(for: request("api/songs/\(id)/bundle", link: link))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw StudioError(errorDescription: "Không tải được bài từ máy tính.")
        }
        try library.add(bundle: file)
        hidden.remove(id)
    }

    /// Bài đã xoá trên iPhone thì không tự tải về lại.
    private var hidden: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "hiddenSongs") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "hiddenSongs") }
    }

    func hide(_ id: String) { hidden.insert(id) }

    private func request(_ path: String, link: StudioLink) -> URLRequest {
        var request = URLRequest(url: link.url.appendingPathComponent(path))
        request.setValue("Bearer \(link.token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func call<Value: Decodable>(
        _ path: String, method: String = "GET", body: Data? = nil, type: String = "application/json", link: StudioLink? = nil
    ) async throws -> Value {
        guard let link = link ?? self.link else {
            throw StudioError(errorDescription: "Chưa ghép nối với máy tính.")
        }
        var request = self.request(path, link: link)
        request.httpMethod = method
        request.httpBody = body
        if body != nil {
            request.setValue(type, forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 120
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else {
            let detail = (try? JSONDecoder().decode(StudioProblem.self, from: data))?.detail
            throw StudioError(errorDescription: detail ?? "Máy tính báo lỗi. Hãy thử lại.")
        }
        return try JSONDecoder().decode(Value.self, from: data)
    }
}
