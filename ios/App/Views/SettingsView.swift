import KaraokeCore
import SwiftUI

struct SettingsView: View {
    @Environment(SongLibrary.self) private var library
    @Environment(StudioConnection.self) private var studio
    @Environment(\.dismiss) private var dismiss
    @State private var available: [SongManifest] = []
    @State private var problem: String?
    @State private var fetching: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let link = studio.link {
                        Panel {
                            Text("Máy tính").font(.headline)
                            Text(link.url.absoluteString).monospaced().foregroundStyle(Theme.dim)
                            Text(studio.isReachable == true ? "Đang kết nối" : "Chưa thấy máy tính")
                                .foregroundStyle(studio.isReachable == true ? Theme.accent : Theme.recording)
                            Text("Nếu địa chỉ máy tính thay đổi, quét lại mã QR để kết nối.")
                                .font(.footnote).foregroundStyle(Theme.dim)
                            Button("Bỏ ghép nối", role: .destructive) { studio.forget() }
                        }
                        if !available.isEmpty {
                            Panel {
                                Text("Có trên máy tính, chưa có ở đây").font(.headline)
                                ForEach(available) { song in
                                    HStack {
                                        Text(song.title).lineLimit(1)
                                        Spacer()
                                        Button(fetching == song.id ? "Đang tải…" : "Tải về") { fetch(song.id) }
                                            .disabled(fetching != nil)
                                    }
                                    .frame(minHeight: 44)
                                }
                            }
                        }
                    } else {
                        PairingHelp()
                    }
                    if let problem { Text(problem).foregroundStyle(Theme.recording) }
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } } }
            .task {
                guard studio.link != nil else { return }
                available = (try? await studio.available(in: library)) ?? []
            }
        }
    }

    private func fetch(_ id: String) {
        fetching = id
        problem = nil
        Task {
            do {
                try await studio.fetch(id, into: library)
                available.removeAll { $0.id == id }
            } catch { problem = error.localizedDescription }
            fetching = nil
        }
    }
}
