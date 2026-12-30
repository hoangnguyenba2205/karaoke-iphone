import KaraokeCore
import SwiftUI
import UniformTypeIdentifiers

struct AddSongView: View {
    @Environment(SongLibrary.self) private var library
    @Environment(StudioConnection.self) private var studio
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var lyrics = ""
    @State private var problem: String?
    @State private var isSending = false
    @State private var picksFile = false

    private static let songType = UTType(exportedAs: "com.hoang.karaoke.song")

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if studio.link == nil {
                        PairingHelp()
                    } else {
                        form
                    }
                    if let problem {
                        Text(problem).foregroundStyle(Theme.recording)
                    }
                    Button("Chọn file nhạc hoặc file bài hát", systemImage: "folder") { picksFile = true }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(isSending)
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("Thêm bài")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } } }
            .fileImporter(isPresented: $picksFile, allowedContentTypes: [.audio, Self.songType]) { result in
                if case let .success(url) = result { use(url) }
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Link YouTube").font(.subheadline).foregroundStyle(Theme.dim)
                HStack {
                    TextField("https://youtu.be/…", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { items in
                        guard let text = items.first else { return }
                        Task { @MainActor in link = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                }
                .padding(12)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.corner))
                Text("Nên chọn bản có ca sĩ hát: máy cần nghe giọng để khớp lời từng chữ.")
                    .font(.footnote).foregroundStyle(Theme.dim)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Lời bài hát (không bắt buộc)").font(.subheadline).foregroundStyle(Theme.dim)
                TextEditor(text: $lyrics)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 140)
                    .padding(8)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.corner))
                Text("Để trống thì máy tự tìm lời. Dán lời đúng vào đây sẽ cho kết quả tốt nhất.")
                    .font(.footnote).foregroundStyle(Theme.dim)
            }
            Button(isSending ? "Đang gửi…" : "Tạo bản karaoke") {
                send { try await studio.create(url: link, lyrics: lyrics) }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(link.isEmpty || isSending)
            if studio.isReachable == false {
                Text("Không thấy máy tính. Hãy mở Karaoke Studio và kiểm tra hai máy dùng chung Wi-Fi.")
                    .font(.footnote).foregroundStyle(Theme.recording)
            }
        }
    }

    private func use(_ url: URL) {
        if url.pathExtension.lowercased() == "karaoke" {
            do {
                try library.add(bundle: url)
                dismiss()
            } catch { problem = error.localizedDescription }
        } else {
            send { try await studio.create(file: url, lyrics: lyrics) }
        }
    }

    private func send(_ action: @escaping () async throws -> Void) {
        problem = nil
        isSending = true
        Task {
            do {
                try await action()
                await studio.refresh(into: library)
                dismiss()
            } catch { problem = error.localizedDescription }
            isSending = false
        }
    }
}

struct PairingHelp: View {
    var body: some View {
        Panel {
            Text("Ghép nối với máy tính").font(.headline)
            Text("1. Trên máy tính, chạy start.bat để mở Karaoke Studio.")
            Text("2. Cho iPhone và máy tính dùng chung Wi-Fi.")
            Text("3. Mở app Camera trên iPhone, quét mã QR trên màn hình máy tính và chọn mở bằng Karaoke.")
        }
        .foregroundStyle(Theme.text)
    }
}
