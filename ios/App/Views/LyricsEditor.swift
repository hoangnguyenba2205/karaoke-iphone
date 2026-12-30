import KaraokeCore
import SwiftUI

struct LyricsEditor: View {
    let song: Song
    let player: SongPlayer
    @Environment(SongLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [LyricLine] = []
    @State private var saved: [LyricLine] = []
    @State private var selected: Int?
    @State private var stopAt: Double?
    @State private var showsText = false
    @State private var tapping: TapStart?
    @State private var confirmsClose = false
    @State private var problem: String?

    struct TapStart: Identifiable { let id: Int }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(lines.indices, id: \.self) { index in row(index) }
                } footer: {
                    if !lines.isEmpty {
                        Text("Chạm vào một dòng để nghe và chỉnh. Dòng có dấu chấm vàng là chỗ máy không chắc.")
                    }
                }
                .listRowBackground(Theme.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .overlay {
                if lines.isEmpty {
                    VStack(spacing: 16) {
                        Text("Bài này chưa có lời").font(.title3.bold())
                        Button("Nhập lời") { showsText = true }.buttonStyle(PrimaryButtonStyle()).frame(maxWidth: 240)
                    }
                }
            }
            .navigationTitle("Sửa lời")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { if lines == saved { close() } else { confirmsClose = true } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Lưu", action: save).disabled(lines == saved) }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Sửa chữ") { showsText = true }
                    Spacer()
                    Button("Gõ nhịp cả bài") { startTapping(0) }.disabled(lines.isEmpty)
                }
            }
            .confirmationDialog("Bỏ các thay đổi chưa lưu?", isPresented: $confirmsClose, titleVisibility: .visible) {
                Button("Bỏ thay đổi", role: .destructive, action: close)
            }
            .alert("Chưa lưu được", isPresented: .constant(problem != nil)) {
                Button("Đóng") { problem = nil }
            } message: { Text(problem ?? "") }
        }
        .sheet(isPresented: $showsText) {
            LyricTextEditor(song: song, lines: lines) { updated in
                lines = updated
                selected = nil
            }
        }
        .fullScreenCover(item: $tapping) { start in
            TapSyncView(player: player, lines: lines, firstLine: start.id) { lines = $0 }
        }
        .onAppear {
            player.pause()
            lines = library.lyrics(of: song).lines
            saved = lines
        }
        .task {
            while !Task.isCancelled {
                if let end = stopAt, player.state == .playing, player.time >= end {
                    player.pause()
                    stopAt = nil
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func row(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                selected = selected == index ? nil : index
                if selected == index { listen(index) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(Format.time(lines[index].start)).font(.footnote).monospacedDigit().foregroundStyle(Theme.dim)
                    Text(lines[index].text).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                    if lines[index].confidence < 0.5 {
                        Circle().fill(Theme.accent).frame(width: 8, height: 8).accessibilityLabel("Nên kiểm tra lại")
                    }
                }
                .contentShape(Rectangle())
            }
            if selected == index {
                HStack {
                    Button("Sớm hơn") { shift(index, -0.1) }
                    Button("Muộn hơn") { shift(index, 0.1) }
                    Spacer()
                    Button("Nghe") { listen(index) }
                    Button("Gõ nhịp từ đây") { startTapping(index) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .font(.footnote)
            }
        }
        .padding(.vertical, 4)
    }

    private func shift(_ index: Int, _ seconds: Double) {
        lines[index] = lines[index].shifted(by: seconds)
        listen(index)
    }

    private func listen(_ index: Int) {
        player.pause()
        player.seek(to: max(0, lines[index].start - 0.5))
        stopAt = lines[index].end + 0.4
        player.play()
    }

    private func startTapping(_ index: Int) {
        stopAt = nil
        player.pause()
        tapping = TapStart(id: index)
    }

    private func save() {
        do {
            try library.save(Lyrics(lines: lines), of: song)
            if var manifest = library.song(song.id)?.manifest, manifest.needsTiming {
                manifest.lyricsTiming = "manual"
                manifest.warnings.removeAll { $0 == "no_guide_vocal" }
                try library.save(manifest, for: song)
            }
            close()
        } catch { problem = error.localizedDescription }
    }

    private func close() {
        player.stop()
        dismiss()
    }
}

private struct LyricTextEditor: View {
    let song: Song
    let lines: [LyricLine]
    let apply: ([LyricLine]) -> Void
    @Environment(StudioConnection.self) private var studio
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var isWorking = false
    @State private var problem: String?

    init(song: Song, lines: [LyricLine], apply: @escaping ([LyricLine]) -> Void) {
        self.song = song
        self.lines = lines
        self.apply = apply
        _text = State(initialValue: Lyrics(lines: lines).text)
    }

    private var canAlign: Bool { song.manifest.hasGuideVocal && studio.link != nil }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.corner))
                if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.recording) }
                if canAlign {
                    Button(isWorking ? "Đang khớp…" : "Khớp lại bằng máy tính", action: align).buttonStyle(PrimaryButtonStyle())
                }
                Button("Giữ thời gian cũ, chỉ đổi chữ") {
                    apply(LyricEditing.retimed(lines, text: text, duration: song.manifest.duration))
                    dismiss()
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .disabled(isWorking)
            .padding(20)
            .background(Theme.background)
            .navigationTitle("Mỗi câu một dòng")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } } }
        }
    }

    private func align() {
        isWorking = true
        problem = nil
        Task {
            do {
                apply(try await studio.align(song, text: text).lyrics.lines)
                dismiss()
            } catch { problem = error.localizedDescription }
            isWorking = false
        }
    }
}

private struct TapSyncView: View {
    let player: SongPlayer
    let finish: ([LyricLine]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sync: TapSync
    private let startTime: Double

    init(player: SongPlayer, lines: [LyricLine], firstLine: Int, finish: @escaping ([LyricLine]) -> Void) {
        self.player = player
        self.finish = finish
        _sync = State(initialValue: TapSync(lines: lines, startingAtLine: firstLine))
        startTime = firstLine == 0 ? 0 : max(0, lines[firstLine - 1].start)
    }

    var body: some View {
        VStack(spacing: 24) {
            HStack {
                Button("Huỷ") { leave() }
                Spacer()
                Text("Gõ nhịp").font(.headline)
                Spacer()
                Button("Dùng") {
                    finish(sync.lines)
                    leave()
                }
                .disabled(sync.cursor == 0)
            }
            .frame(minHeight: 44)
            Text("Chạm vào ô lớn đúng lúc từng từ được hát.").font(.subheadline).foregroundStyle(Theme.dim)
            Spacer()
            words
            Spacer()
            HStack(spacing: 12) {
                Button("Làm lại dòng này") {
                    let time = sync.rewindLine()
                    player.pause()
                    player.seek(to: max(time, startTime))
                    player.play()
                }
                .buttonStyle(SecondaryButtonStyle())
                Button(player.state == .playing ? "Tạm dừng" : "Phát nhạc") {
                    player.state == .playing ? player.pause() : player.play()
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            Text(sync.isFinished ? "Xong. Chọn Dùng để áp dụng." : "Chạm theo từng từ")
                .font(.title2.bold())
                .foregroundStyle(Theme.onAccent)
                .frame(maxWidth: .infinity, minHeight: 180)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 24))
                // Nhận ngay khi ngón tay chạm xuống, vì chờ nhấc tay sẽ làm lời trễ.
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in press() }.onEnded { _ in isPressed = false })
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { press(); isPressed = false }
        }
        .padding(20)
        .background(Theme.background)
        .onAppear {
            player.seek(to: startTime)
            player.play()
        }
    }

    @State private var isPressed = false

    private func press() {
        guard !isPressed, player.state == .playing else { return }
        isPressed = true
        sync.tap(at: player.time)
    }

    @ViewBuilder
    private var words: some View {
        if let current = sync.current {
            VStack(spacing: 20) {
                FlowLayout(spacing: 10, lineSpacing: 8) {
                    ForEach(Array(sync.lines[current.line].words.enumerated()), id: \.offset) { index, word in
                        Text(word.text)
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .foregroundStyle(index < current.word ? Theme.accent : index == current.word ? Theme.text : Theme.dim)
                            .underline(index == current.word)
                    }
                }
                if sync.lines.indices.contains(current.line + 1) {
                    Text(sync.lines[current.line + 1].text).font(.title3).foregroundStyle(Theme.dim)
                }
            }
        }
    }

    private func leave() {
        player.stop()
        dismiss()
    }
}
