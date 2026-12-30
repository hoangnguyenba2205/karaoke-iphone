import KaraokeCore
import SwiftUI

struct LibraryView: View {
    @Environment(SongLibrary.self) private var library
    @Environment(StudioConnection.self) private var studio
    @Environment(\.scenePhase) private var scenePhase
    @State private var query = ""
    @State private var singing: Song?
    @State private var editing: Song?
    @State private var showsAdd = false
    @State private var showsSettings = false

    private var shown: [Song] {
        guard !query.isEmpty else { return library.songs }
        return library.songs.filter {
            $0.manifest.title.localizedStandardContains(query) || $0.manifest.artist.localizedStandardContains(query)
        }
    }

    private var pending: [StudioJob] { studio.jobs.filter { $0.isActive || $0.status == "failed" } }

    var body: some View {
        NavigationStack {
            List {
                if !pending.isEmpty, query.isEmpty {
                    Section("Đang tạo trên máy tính") {
                        ForEach(pending) { JobRow(job: $0) }
                    }
                    .listRowBackground(Theme.panel)
                }
                Section {
                    ForEach(shown) { song in
                        Button { singing = song } label: { SongRow(song: song) }
                            .swipeActions {
                                Button("Xoá", role: .destructive) {
                                    studio.hide(song.id)
                                    library.delete(song)
                                }
                                Button("Sửa tên") { editing = song }.tint(Theme.raised)
                            }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(Theme.raised)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .overlay {
                if library.songs.isEmpty, pending.isEmpty {
                    EmptyLibrary(isPaired: studio.link != nil) { showsAdd = true }
                } else if shown.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Bài hát")
            .searchable(text: $query, prompt: "Tên bài hoặc ca sĩ")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cài đặt", systemImage: "gearshape") { showsSettings = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Thêm bài", systemImage: "plus") { showsAdd = true }
                }
            }
        }
        .sheet(isPresented: $showsAdd) { AddSongView() }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .sheet(item: $editing) { RenameView(song: $0) }
        .fullScreenCover(item: $singing) { SingScreen(song: $0) }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await studio.refresh(into: library)
                try? await Task.sleep(for: .seconds(studio.jobs.contains(where: \.isActive) || showsAdd ? 2 : 10))
            }
        }
    }
}

private struct SongRow: View {
    let song: Song

    var body: some View {
        HStack(spacing: 14) {
            CoverImage(song: song)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.manifest.title).font(.headline).foregroundStyle(Theme.text).lineLimit(2)
                Text(song.manifest.artist.isEmpty ? "Chưa rõ ca sĩ" : song.manifest.artist)
                    .font(.subheadline).foregroundStyle(Theme.dim).lineLimit(1)
                if song.manifest.needsTiming {
                    Text("Cần gõ nhịp cho lời").font(.footnote).foregroundStyle(Theme.accent)
                }
            }
            Spacer(minLength: 8)
            Text(Format.time(song.manifest.duration)).font(.footnote).monospacedDigit().foregroundStyle(Theme.dim)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct JobRow: View {
    let job: StudioJob

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(job.label).font(.headline).lineLimit(1)
            if job.isActive {
                ProgressView(value: job.progress)
                Text(job.stageName).font(.footnote).foregroundStyle(Theme.dim)
            } else {
                Text(job.error).font(.footnote).foregroundStyle(Theme.recording)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct EmptyLibrary: View {
    let isPaired: Bool
    let add: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "music.mic").font(.system(size: 52)).foregroundStyle(Theme.accent)
            Text("Chưa có bài hát nào").font(.title2.bold())
            Text(isPaired
                ? "Dán link YouTube, máy tính ở nhà sẽ tạo bản karaoke và gửi về đây."
                : "Mở Karaoke Studio trên máy tính rồi dùng Camera quét mã QR để ghép nối.")
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
            Button("Thêm bài đầu tiên", action: add).buttonStyle(PrimaryButtonStyle()).padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: 420)
    }
}

private struct RenameView: View {
    let song: Song
    @Environment(SongLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var problem: String?

    init(song: Song) {
        self.song = song
        _title = State(initialValue: song.manifest.title)
        _artist = State(initialValue: song.manifest.artist)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Tên bài", text: $title)
                TextField("Ca sĩ", text: $artist)
                if let problem { Text(problem).foregroundStyle(Theme.recording) }
            }
            .navigationTitle("Sửa tên")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        do {
                            try library.rename(song, title: title.trimmingCharacters(in: .whitespaces), artist: artist)
                            dismiss()
                        } catch { problem = "Chưa lưu được. \(error.localizedDescription)" }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
