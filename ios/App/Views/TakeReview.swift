import KaraokeCore
import SwiftUI

struct TakeReview: View {
    let song: Song
    let take: Take
    @Environment(\.dismiss) private var dismiss
    @State private var mixer: TakeMixer?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                if let mixer {
                    MixerView(song: song, take: take, mixer: mixer)
                } else if let problem {
                    Text(problem).padding(32).multilineTextAlignment(.center)
                }
            }
            .navigationTitle("Nghe lại")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } } }
        }
        .onAppear {
            guard mixer == nil else { return }
            do { mixer = try TakeMixer(song: song, take: take) } catch {
                problem = "Không mở được bản thu này. \(error.localizedDescription)"
            }
        }
        .onDisappear { mixer?.pause() }
    }
}

private struct MixerView: View {
    let song: Song
    let take: Take
    @Bindable var mixer: TakeMixer
    @Environment(SongLibrary.self) private var library
    @State private var exported: URL?
    @State private var isExporting = false
    @State private var problem: String?
    @State private var confirmsDelete = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                HStack(spacing: 16) {
                    CoverImage(song: song, size: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(song.manifest.title).font(.title3.bold())
                        Text("Tông \(Format.key(take.key)), \(Format.date(take.createdAt))")
                            .font(.subheadline).foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 0)
                }
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    playback(mixer.time)
                }
                Panel {
                    LabeledSlider(title: "Giọng bạn", value: $mixer.mix.voice)
                    LabeledSlider(title: "Nhạc nền", value: $mixer.mix.music)
                    LabeledSlider(title: "Độ vang", value: $mixer.mix.reverb)
                    LabeledSlider(
                        title: "Giọng sớm hoặc muộn", value: $mixer.mix.voiceOffset, range: -0.5...0.5, step: 0.02,
                        format: Format.offset)
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.recording) }
                if let exported {
                    ShareLink(item: exported) { Text("Chia sẻ file") }.buttonStyle(PrimaryButtonStyle())
                } else {
                    Button(isExporting ? "Đang xuất…" : "Xuất file âm thanh", action: export)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(isExporting)
                }
                Button("Xoá bản thu", role: .destructive) { confirmsDelete = true }.frame(minHeight: 44)
            }
            .padding(20)
        }
        .onChange(of: mixer.mix) { _, mix in
            exported = nil
            var updated = take
            updated.mix = mix
            do { try library.save(updated, of: song) } catch { problem = "Chưa lưu được phần chỉnh. \(error.localizedDescription)" }
        }
        .confirmationDialog("Xoá bản thu này?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Xoá bản thu", role: .destructive) {
                mixer.pause()
                library.deleteTake(take.id, of: song)
                dismiss()
            }
        }
    }

    private func playback(_ time: Double) -> some View {
        HStack(spacing: 14) {
            Button {
                if mixer.isPlaying {
                    mixer.pause()
                } else {
                    do { try mixer.play() } catch { problem = "Không phát được. \(error.localizedDescription)" }
                }
            } label: {
                Image(systemName: mixer.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 56, height: 56)
                    .background(Theme.accent, in: Circle())
            }
            .accessibilityLabel(mixer.isPlaying ? "Tạm dừng" : "Phát")
            VStack(spacing: 2) {
                Slider(value: Binding(get: { time }, set: { mixer.seek(to: $0) }), in: 0...mixer.duration)
                    .accessibilityLabel("Vị trí trong bản thu")
                HStack {
                    Text(Format.time(time))
                    Spacer()
                    Text(Format.time(mixer.duration))
                }
                .font(.caption).monospacedDigit().foregroundStyle(Theme.dim)
            }
        }
        .onChange(of: time) { mixer.checkEnd() }
    }

    private func export() {
        isExporting = true
        problem = nil
        Task {
            do { exported = try await mixer.export() } catch { problem = error.localizedDescription }
            isExporting = false
        }
    }
}
