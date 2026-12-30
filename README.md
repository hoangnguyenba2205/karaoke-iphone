# Karaoke

Dán link YouTube hoặc chọn file nhạc, máy tính ở nhà tạo bản karaoke, iPhone lưu lại để hát với tông tuỳ chỉnh.

- `studio/`: chương trình trên Windows. Tải nhạc, tách giọng, khớp lời từng từ, đo cao độ giọng mẫu.
- `ios/`: app iPhone (SwiftUI). Thư viện, hát, chỉnh tông, thu âm, sửa lời. Hát không cần máy tính.
- `docs/bundle-format.md`: định dạng file bài hát dùng chung cho hai phần.

## Chạy trên Windows

1. Tải mã nguồn về và mở `studio\start.bat`. Lần đầu tải khoảng 3 GB thư viện và mô hình.
2. Khi Windows hỏi về tường lửa, chọn cho phép trên mạng riêng (Private).
3. Trang điều khiển tự mở. Dùng Camera của iPhone quét mã QR để ghép nối.

Dữ liệu nằm trong `%LOCALAPPDATA%\KaraokeStudio`. Mã ghép nối là chìa khoá vào chương trình, đừng gửi cho người lạ.

## Build IPA

Chạy tay workflow **Build IPA** trong tab Actions, tải `Karaoke-unsigned.ipa` rồi ký và cài bằng ESign.

## Kiểm thử

```
cd studio && uv run pytest
cd ios/KaraokeCore && swift test
```

## Giấy phép của mô hình

- Tách giọng: HTDemucs, giấy phép MIT.
- Khớp lời: `nguyenvulebinh/lyric-alignment`, giấy phép CC BY-NC 4.0, **không được dùng cho mục đích thương mại**.
- Tải nội dung từ YouTube có thể trái điều khoản của YouTube. Chỉ dùng với nội dung bạn có quyền.
