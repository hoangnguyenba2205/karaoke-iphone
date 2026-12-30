import KaraokeCore
import SwiftUI

/// Mở file nhạc rồi mới dựng màn hình hát, để lỗi file hiện ra rõ ràng.
struct SingScreen: View {
    let song: Song
    @Environment(SongLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var player: SongPlayer?
    @State private var problem: String?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let player {
                SingView(song: song, player: player)
            } else if let problem {
                VStack(spacing: 20) {
                    Text(problem).multilineTextAlignment(.center)
                    Button("Đóng") { dismiss() }.buttonStyle(SecondaryButtonStyle())
                }
                .padding(32)
            }
        }
        .onAppear {
            guard player == nil else { return }
            do {
                player = try SongPlayer(song: song, settings: library.settings(of: song))
            } catch {
                problem = "Không mở được bài này. Hãy xoá rồi tải lại từ máy tính."
            }
        }
        .onDisappear { player?.shutdown() }
    }
}

private struct SingView: View {
    let song: Song
    @Bindable var player: SongPlayer
    @Environment(SongLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var lines: [LyricLine] = []
    @State private var lyricOffset = 0.0
    @State private var recordingTake: String?
    @State private var reviewed: Take?
    @State private var showsOptions = false
    @State private var showsEditor = false
    @State private var scrubbing: Double?
    @State private var problem: String?
    @AppStorage("filtersSpeaker") private var filtersSpeaker = true

    var body: some View {
        TimelineView(.animation(paused: player.state != .playing)) { _ in
            let time = scrubbing ?? player.time
            VStack(spacing: 0) {
                header
                Spacer(minLength: 8)
                stage(time)
                Spacer(minLength: 8)
                footer(time)
            }
        }
        .onAppear(perform: load)
        .onChange(of: player.state) { _, state in
            UIApplication.shared.isIdleTimerDisabled = state == .playing
            if state == .finished { finish() }
        }
        .onChange(of: player.key) { saveSettings() }
        .onChange(of: player.guideVolume) { saveSettings() }
        .onChange(of: lyricOffset) { saveSettings() }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            abandonRecording()
        }
        .sheet(isPresented: $showsOptions) {
            SingOptions(song: song, player: player, lyricOffset: $lyricOffset) {
                showsOptions = false
                showsEditor = true
            }
        }
        .fullScreenCover(isPresented: $showsEditor, onDismiss: load) {
            LyricsEditor(song: song, player: player)
        }
        .fullScreenCover(item: $reviewed) { TakeReview(song: song, take: $0) }
    }

    // MARK: Các phần

    private var header: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Đóng")
            VStack(spacing: 2) {
                Text(song.manifest.title).font(.headline).lineLimit(1)
                Text(song.manifest.artist).font(.footnote).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            Button { showsOptions = true } label: {
                Image(systemName: "slider.horizontal.3").font(.headline).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Tuỳ chọn")
            .disabled(recordingTake != nil)
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func stage(_ time: Double) -> some View {
        if lines.isEmpty {
            VStack(spacing: 16) {
                Text("Bài này chưa có lời").font(.title3.bold())
                Button("Thêm lời") { showsEditor = true }.buttonStyle(SecondaryButtonStyle()).frame(maxWidth: 220)
            }
        } else {
            LyricsStage(lines: lines, time: time - lyricOffset)
        }
    }

    private func footer(_ time: Double) -> some View {
        VStack(spacing: 14) {
            if let message = problem ?? player.problem {
                Text(message).font(.footnote).foregroundStyle(Theme.recording).multilineTextAlignment(.center)
            }
            if player.isRecording {
                RecordingBadge(level: player.microphoneLevel)
            }
            progress(time)
            if player.state == .idle, recordingTake == nil {
                startControls
            } else {
                playControls
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private func progress(_ time: Double) -> some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(get: { min(time, player.duration) }, set: { scrubbing = $0 }),
                in: 0...max(1, player.duration)
            ) { editing in
                if !editing, let target = scrubbing {
                    player.seek(to: target)
                    scrubbing = nil
                }
            }
            .disabled(recordingTake != nil)
            .accessibilityLabel("Vị trí trong bài")
            HStack {
                Text(Format.time(time))
                Spacer()
                Text(Format.time(player.duration))
            }
            .font(.caption).monospacedDigit().foregroundStyle(Theme.dim)
        }
    }

    private var startControls: some View {
        VStack(spacing: 12) {
            KeyStepper(key: $player.key)
            if verticalSize != .compact, !AudioSession.hasHeadphones {
                Text(filtersSpeaker
                    ? "Đang dùng loa ngoài. App sẽ lọc bớt tiếng nhạc lọt vào micro."
                    : "Đang dùng loa ngoài. Bản thu sẽ lẫn cả tiếng nhạc.")
                    .font(.footnote).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Button("Chỉ hát") { player.play() }.buttonStyle(SecondaryButtonStyle())
                Button("Hát và thu âm") { startRecording() }.buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private var playControls: some View {
        HStack(spacing: 16) {
            if recordingTake == nil {
                KeyStepper(key: $player.key, isCompact: true)
            } else {
                Button("Hát lại") { restart() }.buttonStyle(SecondaryButtonStyle())
            }
            Button {
                player.state == .playing ? player.pause() : player.play()
            } label: {
                Image(systemName: player.state == .playing ? "pause.fill" : "play.fill")
                    .font(.title)
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 68, height: 68)
                    .background(Theme.accent, in: Circle())
            }
            .accessibilityLabel(player.state == .playing ? "Tạm dừng" : "Hát tiếp")
            Button(recordingTake == nil ? "Dừng" : "Xong") { finish() }.buttonStyle(SecondaryButtonStyle())
        }
    }

    // MARK: Hành động

    private func load() {
        lines = library.lyrics(of: song).lines
        lyricOffset = library.settings(of: song).lyricOffset
    }

    private func saveSettings() {
        library.save(SongSettings(key: player.key, guideVolume: player.guideVolume, lyricOffset: lyricOffset), of: song)
    }

    private func startRecording() {
        problem = nil
        Task {
            guard await AudioSession.requestMicrophone() else {
                problem = "Chưa có quyền dùng micro. Mở Cài đặt của iPhone, chọn Karaoke rồi bật Micro."
                return
            }
            do {
                let (id, folder) = try library.newTakeFolder(for: song)
                recordingTake = id
                player.prepareRecording(in: folder, filtersSpeaker: filtersSpeaker)
                player.play()
                if player.problem != nil { abandonRecording() }
            } catch {
                problem = "Không tạo được file thu. Kiểm tra dung lượng trống của iPhone."
            }
        }
    }

    private func restart() {
        abandonRecording()
        startRecording()
    }

    private func abandonRecording() {
        guard let id = recordingTake else { return }
        player.stop()
        player.discardRecording()
        library.deleteTake(id, of: song)
        recordingTake = nil
    }

    private func finish() {
        let segments = player.stop()
        guard let id = recordingTake else { return }
        guard segments.contains(where: { $0.duration > 1 }) else {
            abandonRecording()
            return
        }
        recordingTake = nil
        player.discardRecording()
        let take = Take(id: id, createdAt: Date().timeIntervalSince1970, key: player.key, segments: segments)
        do {
            try library.save(take, of: song)
            reviewed = take
        } catch {
            problem = "Chưa lưu được bản thu. \(error.localizedDescription)"
        }
    }
}

private struct RecordingBadge: View {
    let level: Double

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.recording).frame(width: 10, height: 10)
            Text("Đang thu").font(.footnote.weight(.semibold))
            GeometryReader { proxy in
                Capsule().fill(Theme.raised)
                Capsule().fill(Theme.recording).frame(width: proxy.size.width * min(1, level * 1.6))
            }
            .frame(width: 80, height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Đang thu âm")
    }
}

struct KeyStepper: View {
    @Binding var key: Int
    var isCompact = false

    var body: some View {
        HStack(spacing: isCompact ? 2 : 12) {
            step("minus", "Hạ tông", -1)
            VStack(spacing: 0) {
                Text("Tông").font(.caption2).foregroundStyle(Theme.dim)
                Text(Format.key(key)).font(.headline).monospacedDigit()
            }
            .frame(minWidth: isCompact ? 36 : 64)
            .onTapGesture(count: 2) { key = 0 }
            step("plus", "Nâng tông", 1)
        }
        .frame(maxWidth: isCompact ? .infinity : nil, minHeight: 52)
        .padding(.horizontal, isCompact ? 0 : 8)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.corner))
        .accessibilityElement(children: .contain)
    }

    private func step(_ icon: String, _ label: String, _ change: Int) -> some View {
        Button { key += change } label: {
            Image(systemName: icon).font(.headline).frame(width: isCompact ? 34 : 48, height: 48)
        }
        .disabled(!SongSettings.keyRange.contains(key + change))
        .accessibilityLabel(label)
        .accessibilityValue(Format.key(key))
    }
}

private struct SingOptions: View {
    let song: Song
    @Bindable var player: SongPlayer
    @Binding var lyricOffset: Double
    let editLyrics: () -> Void
    @Environment(SongLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var takes: [Take] = []
    @State private var opened: Take?
    @AppStorage("filtersSpeaker") private var filtersSpeaker = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ForEach(notes, id: \.self) { note in
                        Panel { Text(note).font(.subheadline) }
                    }
                    Panel {
                        if song.manifest.hasGuideVocal {
                            LabeledSlider(title: "Giọng ca sĩ hát mẫu", value: $player.guideVolume)
                        }
                        LabeledSlider(
                            title: "Lời hiện sớm hoặc muộn", value: $lyricOffset, range: -2...2, step: 0.05, format: Format.offset)
                        Button("Sửa lời và thời gian", action: editLyrics)
                    }
                    Panel {
                        Toggle("Lọc tiếng nhạc khi thu bằng loa ngoài", isOn: $filtersSpeaker)
                        Text("Tắt nếu giọng thu bị méo hoặc nhạc phát nhỏ đi. Đeo tai nghe thì không cần lọc.")
                            .font(.footnote).foregroundStyle(Theme.dim)
                    }
                    if !takes.isEmpty {
                        Panel {
                            Text("Bản thu của bài này").font(.headline)
                            ForEach(takes) { take in
                                HStack {
                                    Button {
                                        player.pause()
                                        opened = take
                                    } label: {
                                        VStack(alignment: .leading) {
                                            Text(Format.date(take.createdAt)).foregroundStyle(Theme.text)
                                            Text("Tông \(Format.key(take.key)), dài \(Format.time(take.end))")
                                                .font(.footnote).foregroundStyle(Theme.dim)
                                        }
                                    }
                                    Spacer()
                                    Button("Xoá", systemImage: "trash", role: .destructive) {
                                        library.deleteTake(take.id, of: song)
                                        takes = library.takes(of: song)
                                    }
                                    .labelStyle(.iconOnly)
                                    .frame(width: 44, height: 44)
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("Tuỳ chọn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear { takes = library.takes(of: song) }
        .fullScreenCover(item: $opened, onDismiss: { takes = library.takes(of: song) }) {
            TakeReview(song: song, take: $0)
        }
    }

    private var notes: [String] {
        song.manifest.warnings.compactMap {
            switch $0 {
            case "lyrics_from_listening": "Không tìm thấy lời có sẵn nên máy tự nghe ra lời. Nên đọc lại và sửa chữ sai."
            case "lyrics_missing_part": "Có đoạn ca sĩ hát mà chưa có lời, thường là điệp khúc lặp lại. Hãy bổ sung trong phần sửa lời."
            case "no_guide_vocal": "Bản nhạc này không có giọng hát nên thời gian của lời chỉ là ước lượng. Hãy gõ nhịp để khớp lời."
            default: nil
            }
        }
    }
}
