import KaraokeCore
import SwiftUI

@main
struct KaraokeApp: App {
    @State private var library = SongLibrary()
    @State private var studio = StudioConnection()
    @State private var message: String?

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
                .environment(studio)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
                .onOpenURL(perform: open)
                .alert("Karaoke", isPresented: .constant(message != nil)) {
                    Button("Đóng") { message = nil }
                } message: {
                    Text(message ?? "")
                }
        }
    }

    private func open(_ url: URL) {
        if let link = StudioLink(pairing: url) {
            Task {
                do {
                    let name = try await studio.pair(link)
                    message = "Đã ghép nối với \(name)."
                } catch {
                    message = "Chưa kết nối được. Kiểm tra hai máy dùng chung Wi-Fi rồi quét lại mã. (\(error.localizedDescription))"
                }
            }
        } else if url.isFileURL {
            do {
                let song = try library.add(bundle: url)
                message = "Đã thêm bài \(song.manifest.title)."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
