import Foundation

public enum BundleError: LocalizedError, Equatable {
    case damaged
    case unsupported
    case missing(String)

    public var errorDescription: String? {
        switch self {
        case .damaged: "File bài hát bị hỏng. Hãy tải lại từ máy tính."
        case .unsupported: "File bài hát được tạo bằng phiên bản mới hơn. Hãy cập nhật app."
        case let .missing(name): "File bài hát thiếu phần \(name)."
        }
    }
}

/// Đọc gói .karaoke: một file zip không nén với danh sách file cố định.
public enum SongBundle {
    public static let version = 1
    public static let files = ["manifest.json", "lyrics.json", "pitch.json", "instrumental.m4a", "vocals.m4a"]

    /// Giải nén vào `folder` (phải tồn tại sẵn) và trả về thông tin bài.
    @discardableResult
    public static func unpack(_ archive: URL, into folder: URL) throws -> SongManifest {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        let entries = try read(data)
        for name in files {
            guard let range = entries[name] else { throw BundleError.missing(name) }
            try data[range].write(to: folder.appendingPathComponent(name), options: .atomic)
        }
        let decoder = JSONDecoder()
        guard let manifestRange = entries["manifest.json"],
              let manifest = try? decoder.decode(SongManifest.self, from: Data(data[manifestRange]))
        else { throw BundleError.damaged }
        guard manifest.version <= version else { throw BundleError.unsupported }
        // Mã bài được dùng làm tên thư mục nên chỉ nhận chữ và số.
        guard !manifest.id.isEmpty, manifest.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { throw BundleError.damaged }
        guard let lyricsRange = entries["lyrics.json"],
              (try? decoder.decode(Lyrics.self, from: Data(data[lyricsRange]))) != nil
        else { throw BundleError.damaged }
        return manifest
    }

    static func read(_ data: Data) throws -> [String: Range<Int>] {
        func number(_ offset: Int, _ size: Int) throws -> Int {
            guard offset >= 0, offset + size <= data.count else { throw BundleError.damaged }
            return (0..<size).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << (8 * $1) }
        }
        guard data.count >= 22 else { throw BundleError.damaged }
        var end = data.count - 22
        let lowest = max(0, end - 65535)
        while try number(end, 4) != 0x0605_4B50 {
            end -= 1
            guard end >= lowest else { throw BundleError.damaged }
        }
        let count = try number(end + 10, 2)
        var offset = try number(end + 16, 4)
        var entries: [String: Range<Int>] = [:]
        for _ in 0..<count {
            guard try number(offset, 4) == 0x0201_4B50 else { throw BundleError.damaged }
            let method = try number(offset + 10, 2), size = try number(offset + 24, 4)
            let nameLength = try number(offset + 28, 2)
            let extras = try number(offset + 30, 2) + number(offset + 32, 2)
            let header = try number(offset + 42, 4)
            guard offset + 46 + nameLength <= data.count else { throw BundleError.damaged }
            let nameStart = data.startIndex + offset + 46
            let name = String(decoding: data[nameStart..<nameStart + nameLength], as: UTF8.self)
            guard method == 0 else { throw BundleError.unsupported }
            guard try number(header, 4) == 0x0403_4B50 else { throw BundleError.damaged }
            let body = try header + 30 + number(header + 26, 2) + number(header + 28, 2)
            guard body + size <= data.count else { throw BundleError.damaged }
            entries[name] = data.startIndex + body..<data.startIndex + body + size
            offset += 46 + nameLength + extras
        }
        return entries
    }
}

/// Thông tin kết nối tới máy tính ở nhà, lấy từ mã QR.
public struct StudioLink: Codable, Hashable, Sendable {
    public var url: URL
    public var token: String

    public init?(url: URL, token: String) {
        guard url.scheme == "http" || url.scheme == "https", url.host != nil, !token.isEmpty else { return nil }
        self.url = url
        self.token = token
    }

    /// karaoke://pair?url=http%3A%2F%2F192.168.1.5%3A8765&token=…
    public init?(pairing link: URL) {
        guard link.scheme == "karaoke", link.host == "pair",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let address = items.first(where: { $0.name == "url" })?.value.flatMap(URL.init(string:)),
              let token = items.first(where: { $0.name == "token" })?.value
        else { return nil }
        self.init(url: address, token: token)
    }
}
